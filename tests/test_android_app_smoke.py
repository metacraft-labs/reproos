#!/usr/bin/env python3
"""The adb smoke harness for the Android app corpus, replayed from transcripts.

``tools/reproos-android-smoke.py`` installs, launches and screenshots each app
of a corpus over adb and gives it one verdict from a closed list. This gate
needs no device and no emulator: like the transcript-replay case of
``test-image-boot-smoke`` it feeds the harness adb exchanges from transcripts
checked in under ``tests/fixtures/android-app-smoke/``, through the same code a
live run takes, and asserts the verdicts.

*Fixture provenance.* The transcripts are **synthetic** -- each says so in its
``provenance`` field. They were written from adb's and Android's documented
output formats (``logcat -v threadtime``, ``dumpsys activity activities`` in
the Android 9 and the Android 12+ shape, ``am start -W``, the package
installer's ``Failure [CODE: ...]`` line, debuggerd's ``>>> name <<<`` crash
header), not captured from a device; no Android runtime exists on ReproOS yet.
A host with a device replaces them by running the harness with ``--record``;
the record-and-replay case below proves that path round-trips.

*Replay is strict.* The replay transport answers only the next exchange and
fails when the harness issues a different command, issues one after the
transcript ends, or ends with exchanges left. So a transcript asserts the
exact command sequence as well as the verdict -- for example that an app the
device cannot run is never installed.

*Falsifiability.* The crash and ANR verdicts are shown to depend on the log
records they cite: removing those records from the transcript turns each into
``pass``. A crash of an unrelated package in the same log is not attributed.
Every verdict of the closed list is reached by at least one fixture.

The real corpus, ``tools/android-app-corpus.toml``, is data: names, sources,
ABIs and digests. This gate validates it and checks that no APK is committed.
"""

from __future__ import annotations

import copy
import hashlib
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
TOOL = ROOT / "tools/reproos-android-smoke.py"
SPEC = importlib.util.spec_from_file_location("reproos_android_smoke", TOOL)
assert SPEC and SPEC.loader
smoke = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = smoke
SPEC.loader.exec_module(smoke)

FIXTURES = ROOT / "tests/fixtures/android-app-smoke"
TEST_CORPUS = FIXTURES / "corpus.toml"
REAL_CORPUS = ROOT / "tools/android-app-corpus.toml"
P = "org.example.smoke."
HOST_SERIAL = "127.0.0.1:5555"
USB_SERIAL = "0123456789ABCDEF"

# The options every transcript was written for (see their descriptions).
REPLAY_OPTIONS = dict(resume_timeout=3.0, poll_interval=1.0, settle=2.0)


def fixture_apk_bytes(package: str) -> bytes:
    return f"reproos smoke fixture {package}\n".encode()


class ApkDir:
    """A temporary APK directory holding the test corpus's fixture APKs."""

    def __init__(self, skip: tuple[str, ...] = (P + "absent",),
                 tamper: tuple[str, ...] = (P + "tampered",)) -> None:
        self.tmp = tempfile.TemporaryDirectory(prefix="android-smoke-")
        self.root = Path(self.tmp.name)
        self.apk_dir = self.root / "apks"
        self.out_dir = self.root / "out"
        corpus = smoke.load_corpus(TEST_CORPUS)
        for app in corpus.apps:
            if app.id in skip:
                continue
            for variant in app.apks:
                path = smoke.apk_path(self.apk_dir, app, variant)
                path.parent.mkdir(parents=True, exist_ok=True)
                data = fixture_apk_bytes(app.id)
                path.write_bytes(data + b"tampered\n" if app.id in tamper else data)

    def __enter__(self) -> "ApkDir":
        return self

    def __exit__(self, *exc) -> None:
        self.tmp.cleanup()


def load_transcript(name: str) -> dict:
    return json.loads((FIXTURES / f"{name}.json").read_text(encoding="utf-8"))


def replay(transcript: dict, serial: str, apps: list[str] | None = None,
           apks: ApkDir | None = None) -> dict:
    corpus = smoke.load_corpus(TEST_CORPUS)
    selected = corpus.select(apps or [])
    own = apks is None
    apks = apks or ApkDir()
    try:
        options = smoke.Options(serial=serial, apk_dir=apks.apk_dir, out_dir=apks.out_dir,
                                **REPLAY_OPTIONS)
        transport = smoke.ReplayTransport(transcript, smoke.Substitutions(serial, apks.apk_dir))
        return smoke.run_corpus(selected, transport, options, smoke.VirtualClock())
    finally:
        if own:
            apks.tmp.cleanup()


def verdicts(report: dict) -> dict[str, str]:
    return {r["id"]: r["verdict"] for r in report["results"]}


def without_lines(transcript: dict, needle: str) -> dict:
    """The transcript with every logcat line containing ``needle`` removed."""
    edited = copy.deepcopy(transcript)
    removed = 0
    for exchange in edited["exchanges"]:
        if exchange["argv"][2:4] == ["logcat", "-d"]:
            kept = [line for line in exchange["stdout"] if needle not in line]
            removed += len(exchange["stdout"]) - len(kept)
            exchange["stdout"] = kept
    assert removed, f"no logcat line contains {needle!r}"
    return edited


# Which transcript drives which apps, and the verdicts it must yield.
CASES = {
    "pass": (HOST_SERIAL, [P + "ok"], {P + "ok": "pass"}),
    "crash": (USB_SERIAL, [P + "crashy", P + "nativecrash"],
              {P + "crashy": "crashed", P + "nativecrash": "crashed"}),
    "anr": (HOST_SERIAL, [P + "slow"], {P + "slow": "anr"}),
    "verdicts": (HOST_SERIAL, [
        P + "armonly", P + "newapi", P + "absent", P + "tampered", P + "unknownabi",
        P + "conflict", P + "noactivity", P + "gone", P + "stuck", P + "quitter",
        P + "noshot", P + "legacy"], {
        P + "armonly": "abi-unsupported",
        P + "newapi": "api-unsupported",
        P + "absent": "apk-missing",
        P + "tampered": "digest-mismatch",
        P + "unknownabi": "abi-unsupported",
        P + "conflict": "install-failed",
        P + "noactivity": "launch-failed",
        P + "gone": "launch-failed",
        P + "stuck": "not-resumed",
        P + "quitter": "exited",
        P + "noshot": "screenshot-failed",
        P + "legacy": "pass",
    }),
    "unreachable": (HOST_SERIAL, [P + "ok", P + "slow"],
                    {P + "ok": "device-unreachable", P + "slow": "device-unreachable"}),
    "device-lost": (HOST_SERIAL, [P + "ok", P + "slow", P + "stuck"], {
        P + "ok": "device-unreachable", P + "slow": "device-unreachable",
        P + "stuck": "device-unreachable"}),
}


class ReplayedVerdicts(unittest.TestCase):
    """Each transcript yields its verdicts through the live code path."""

    def run_case(self, name: str) -> dict:
        serial, apps, expected = CASES[name]
        transcript = load_transcript(name)
        self.assertEqual(transcript["provenance"], "synthetic")
        report = replay(transcript, serial, apps)
        self.assertEqual(verdicts(report), expected)
        self.assertEqual(report["schema"], smoke.REPORT_SCHEMA)
        return report

    def test_clean_launch_passes(self) -> None:
        report = self.run_case("pass")
        result = report["results"][0]
        self.assertEqual(result["activity"], P + "ok/.MainActivity")
        self.assertEqual(result["screenshot_size"], [4, 8])
        self.assertEqual(report["device"]["abilist"], ["x86_64", "x86"])
        self.assertEqual(report["device"]["sdk"], 34)

    def test_crash_transcript_yields_crashed(self) -> None:
        report = self.run_case("crash")
        java, native = report["results"]
        self.assertIn("FATAL EXCEPTION", java["detail"])
        self.assertIn(f"Process: {P}crashy", java["detail"])
        self.assertTrue(any("NullPointerException" in line for line in java["evidence"]))
        self.assertIn(f">>> {P}nativecrash <<<", native["detail"])
        self.assertTrue(any("SIGSEGV" in line for line in native["evidence"]))
        # The Java crash happened before the activity resumed: the verdict
        # names the crash, not the missing resume it caused (see the
        # falsifiability case, where removing the record yields not-resumed).

    def test_anr_transcript_yields_anr(self) -> None:
        report = self.run_case("anr")
        result = report["results"][0]
        self.assertIn(f"ANR in {P}slow", result["detail"])
        self.assertTrue(any("Input dispatching timed out" in line for line in result["evidence"]))

    def test_every_other_verdict(self) -> None:
        report = self.run_case("verdicts")
        by_id = {r["id"]: r for r in report["results"]}
        self.assertIn("INSTALL_FAILED_UPDATE_INCOMPATIBLE", by_id[P + "conflict"]["detail"])
        self.assertIn("INSTALL_FAILED_NO_MATCHING_ABIS", by_id[P + "unknownabi"]["detail"])
        self.assertIn("does not exist", by_id[P + "gone"]["detail"])
        self.assertIn("No activity found", by_id[P + "noactivity"]["detail"])
        self.assertEqual(by_id[P + "legacy"]["apk"]["abis"], ["x86"])
        self.assertIn("API 99", by_id[P + "newapi"]["detail"])

    def test_unreachable_endpoint(self) -> None:
        report = self.run_case("unreachable")
        self.assertIn("Connection refused", report["results"][0]["detail"])

    def test_device_lost_mid_run_stops_issuing_commands(self) -> None:
        report = self.run_case("device-lost")
        for result in report["results"]:
            self.assertIn("device offline", result["detail"])

    def test_every_verdict_of_the_closed_list_is_reached(self) -> None:
        reached = set()
        for expected in (case[2] for case in CASES.values()):
            reached.update(expected.values())
        self.assertEqual(reached, set(smoke.VERDICTS))


class ReplayIsFalsifiable(unittest.TestCase):
    """The verdicts come from the records, and replay rejects divergence."""

    def test_crash_verdict_depends_on_the_crash_record(self) -> None:
        transcript = load_transcript("crash")
        edited = without_lines(without_lines(transcript, "AndroidRuntime"), " DEBUG ")
        # Without the records, the Java crasher reads as an activity that
        # never resumed and the native one as a process that exited.
        self.assertEqual(verdicts(replay(edited, USB_SERIAL, CASES["crash"][1])),
                         {P + "crashy": "not-resumed", P + "nativecrash": "exited"})

    def test_anr_verdict_depends_on_the_anr_record(self) -> None:
        edited = without_lines(load_transcript("anr"), "ANR in")
        self.assertEqual(verdicts(replay(edited, HOST_SERIAL, [P + "slow"])),
                         {P + "slow": "pass"})

    def test_a_crash_of_another_package_is_not_attributed(self) -> None:
        transcript = load_transcript("pass")
        log = next(e for e in transcript["exchanges"] if e["argv"][2:4] == ["logcat", "-d"])
        self.assertTrue(any("com.example.unrelated" in line for line in log["stdout"]))
        events = smoke.scan_logcat("\n".join(log["stdout"]), "com.example.unrelated")
        self.assertEqual([e.kind for e in events], ["crash"])

    def test_divergent_command_is_refused(self) -> None:
        transcript = load_transcript("pass")
        edited = copy.deepcopy(transcript)
        install = next(e for e in edited["exchanges"] if "install" in e["argv"])
        install["argv"] = [a.replace("-g", "-t") for a in install["argv"]]
        with self.assertRaisesRegex(smoke.ReplayMismatch, "expected `adb -s \\$SERIAL install -r -t"):
            replay(edited, HOST_SERIAL, [P + "ok"])

    def test_unreplayed_exchanges_are_refused(self) -> None:
        edited = load_transcript("pass")
        edited["exchanges"].append(edited["exchanges"][-1])
        with self.assertRaisesRegex(smoke.ReplayMismatch, "1 exchange\\(s\\) unreplayed"):
            replay(edited, HOST_SERIAL, [P + "ok"])

    def test_a_command_past_the_end_is_refused(self) -> None:
        edited = load_transcript("pass")
        del edited["exchanges"][-1]
        with self.assertRaisesRegex(smoke.ReplayMismatch, "after the transcript's last exchange"):
            replay(edited, HOST_SERIAL, [P + "ok"])

    def test_an_app_the_device_cannot_run_is_never_installed(self) -> None:
        # The verdicts transcript holds no install of armonly; replaying the
        # app against a device that does run arm64 must therefore diverge.
        transcript = load_transcript("verdicts")
        arm = copy.deepcopy(transcript)
        for exchange in arm["exchanges"]:
            if exchange["argv"][-1] == "ro.product.cpu.abilist":
                exchange["stdout"] = ["arm64-v8a"]
        with self.assertRaisesRegex(smoke.ReplayMismatch, f"install -r -g \\$APK_DIR/{P}armonly"):
            replay(arm, HOST_SERIAL, [P + "armonly"])


class CommandLine(unittest.TestCase):
    """The CLI writes the report and screenshots and exits by verdict."""

    def cli(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run([sys.executable, str(TOOL), *args], capture_output=True,
                              text=True, timeout=120, check=False)

    def run_args(self, apks: ApkDir, serial: str, apps: list[str]) -> list[str]:
        args = ["run", "--serial", serial, "--corpus", str(TEST_CORPUS),
                "--apk-dir", str(apks.apk_dir), "--out", str(apks.out_dir),
                "--resume-timeout", "3", "--poll-interval", "1", "--settle", "2"]
        for app in apps:
            args += ["--app", app]
        return args

    def test_replayed_pass_exits_zero_and_writes_evidence(self) -> None:
        with ApkDir() as apks:
            done = self.cli(*self.run_args(apks, HOST_SERIAL, [P + "ok"]),
                            "--replay", str(FIXTURES / "pass.json"))
            self.assertEqual(done.returncode, 0, done.stderr)
            report = json.loads((apks.out_dir / "report.json").read_text())
            self.assertEqual(report["summary"], {"pass": 1})
            png = (apks.out_dir / f"{P}ok.png").read_bytes()
            self.assertEqual(smoke.png_dimensions(png), (4, 8))

    def test_replayed_crash_exits_one(self) -> None:
        with ApkDir() as apks:
            done = self.cli(*self.run_args(apks, USB_SERIAL, CASES["crash"][1]),
                            "--replay", str(FIXTURES / "crash.json"))
            self.assertEqual(done.returncode, 1, done.stderr)
            self.assertIn("summary: crashed=2", done.stdout)

    def test_divergence_exits_three(self) -> None:
        with ApkDir() as apks:
            done = self.cli(*self.run_args(apks, HOST_SERIAL, [P + "slow"]),
                            "--replay", str(FIXTURES / "pass.json"))
            self.assertEqual(done.returncode, 3)
            self.assertIn("replay diverged", done.stderr)

    def test_record_then_replay_round_trips_through_a_real_subprocess(self) -> None:
        """Record a run against a stand-in adb executable, then replay it.

        The stand-in answers from ``anr.json``, so this exercises the real
        subprocess transport, the recorder's placeholder substitution of the
        serial and the APK directory, and the replay of what was recorded.
        """
        with ApkDir() as apks:
            fake = apks.root / "adb"
            cursor = apks.root / "cursor"
            fake.write_text(
                "#!" + sys.executable + "\n"
                "import json, sys, base64\n"
                f"t = json.load(open({str(FIXTURES / 'anr.json')!r}))\n"
                f"cur = {str(cursor)!r}\n"
                "try: i = int(open(cur).read())\n"
                "except FileNotFoundError: i = 0\n"
                "open(cur, 'w').write(str(i + 1))\n"
                "e = t['exchanges'][i]\n"
                "def enc(v):\n"
                "    if v is None: return b''\n"
                "    if isinstance(v, list): return ''.join(l + '\\n' for l in v).encode()\n"
                "    if 'base64' in v: return base64.b64decode(v['base64'])\n"
                "    return v['text'].encode()\n"
                "sys.stdout.buffer.write(enc(e.get('stdout')))\n"
                "sys.stderr.buffer.write(enc(e.get('stderr')))\n"
                "sys.exit(e['exit'])\n")
            fake.chmod(0o755)
            recorded = apks.root / "recorded.json"
            done = self.cli(*self.run_args(apks, HOST_SERIAL, [P + "slow"]),
                            "--adb", str(fake), "--record", str(recorded))
            self.assertEqual(done.returncode, 1, done.stderr)
            self.assertIn("anr ", done.stdout)
            doc = json.loads(recorded.read_text())
            self.assertEqual(doc["provenance"], "recorded")
            source = load_transcript("anr")["exchanges"]
            self.assertEqual([e["argv"] for e in doc["exchanges"]], [e["argv"] for e in source])
            self.assertTrue(all(str(apks.apk_dir) not in " ".join(e["argv"])
                                for e in doc["exchanges"]))
            first = json.loads((apks.out_dir / "report.json").read_text())
            again = replay(doc, HOST_SERIAL, [P + "slow"])
            self.assertEqual(again["results"][0]["verdict"], "anr")
            self.assertEqual(again["results"], [
                {k: v for k, v in r.items()} for r in first["results"]])


class CorpusChoice(unittest.TestCase):
    def setUp(self) -> None:
        self.corpus = smoke.load_corpus(TEST_CORPUS)
        self.by_id = {a.id: a for a in self.corpus.apps}

    def test_the_first_device_abi_an_apk_carries_wins(self) -> None:
        app = self.by_id[P + "crashy"]  # x86_64 + arm64-v8a in one APK
        self.assertEqual(smoke.choose_variant(app, ["arm64-v8a"]).file, "crashy.apk")
        self.assertIsNone(smoke.choose_variant(self.by_id[P + "armonly"], ["x86_64", "x86"]))
        self.assertEqual(smoke.choose_variant(self.by_id[P + "legacy"], ["x86_64", "x86"]).abis,
                         ("x86",))

    def test_no_native_code_runs_anywhere_and_unknown_is_left_to_the_installer(self) -> None:
        self.assertEqual(smoke.choose_variant(self.by_id[P + "slow"], ["riscv64"]).abis, ())
        self.assertIsNone(smoke.choose_variant(self.by_id[P + "unknownabi"], ["x86_64"]).abis)

    def test_per_abi_variants_pick_the_preferred_abi(self) -> None:
        real = {a.id: a for a in smoke.load_corpus(REAL_CORPUS).apps}
        fennec = real["org.mozilla.fennec_fdroid"]
        self.assertEqual(smoke.choose_variant(fennec, ["x86_64", "x86"]).abis, ("x86_64",))
        self.assertEqual(smoke.choose_variant(fennec, ["arm64-v8a", "armeabi-v7a"]).abis,
                         ("arm64-v8a",))

    def test_malformed_corpora_are_refused(self) -> None:
        good = TEST_CORPUS.read_text()
        bad = {
            "unknown key": good.replace('name = "Smoke ok"', 'name = "Smoke ok"\nabi = "x86_64"', 1),
            "verified without ABIs": good.replace('  abis = ["x86_64"]\n', "", 1),
            "duplicate id": good + '\n[[app]]\nid = "org.example.smoke.ok"\n',
            "bad digest": good.replace('sha256 = "', 'sha256 = "Z', 1),
            "unknown verification": good.replace("upstream-published-digest", "trust-me", 1),
            "unknown ABI": good.replace('abis = ["x86_64"]', 'abis = ["amd64"]', 1),
        }
        for label, text in bad.items():
            with self.subTest(label), self.assertRaises(smoke.CorpusError):
                smoke.parse_corpus(text)


class RealCorpus(unittest.TestCase):
    """``tools/android-app-corpus.toml`` is well-formed data."""

    @classmethod
    def setUpClass(cls) -> None:
        cls.corpus = smoke.load_corpus(REAL_CORPUS)

    def test_size_and_sources(self) -> None:
        fdroid = [a for a in self.corpus.apps if a.source == "fdroid"]
        upstream = [a for a in self.corpus.apps if a.source == "upstream"]
        self.assertGreaterEqual(len(fdroid), 25)
        self.assertGreaterEqual(len(upstream), 10)

    def test_fdroid_entries_come_from_the_signed_index(self) -> None:
        index = self.corpus.provenance["fdroid_index"]
        self.assertRegex(index["sha256"], smoke.HEX64.pattern)
        for app in self.corpus.apps:
            if app.source != "fdroid":
                continue
            with self.subTest(app.id):
                self.assertEqual(app.verification, "fdroid-index")
                self.assertIsNotNone(app.signer_sha256)
                self.assertIsNotNone(app.min_sdk)
                for apk in app.apks:
                    self.assertTrue(apk.url.startswith("https://f-droid.org/repo/"))
                    self.assertEqual(apk.url.rsplit("/", 1)[1], apk.file)

    def test_popular_upstream_entries_have_an_x86_64_build(self) -> None:
        for app in self.corpus.apps:
            if app.source != "upstream" or app.verification == "unverified":
                continue
            with self.subTest(app.id):
                self.assertTrue(any(v.abis and "x86_64" in v.abis for v in app.apks))
                self.assertIsNotNone(app.min_sdk)

    def test_digests_are_pinned_wherever_the_url_is_versioned(self) -> None:
        for app in self.corpus.apps:
            for apk in app.apks:
                with self.subTest(app.id, file=apk.file):
                    if app.verification in ("upstream-abis-only", "unverified"):
                        self.assertIsNone(apk.sha256)
                    else:
                        self.assertIsNotNone(apk.sha256)

    def test_unverified_entries_claim_nothing(self) -> None:
        for app in self.corpus.apps:
            if app.verification == "unverified":
                with self.subTest(app.id):
                    self.assertTrue(all(v.abis is None and v.sha256 is None for v in app.apks))
                    self.assertIsNotNone(app.note)

    def test_no_apk_is_committed(self) -> None:
        skip = {".git", ".repro", "build", "node_modules", "nimcache"}
        found = []
        for dirpath, dirnames, filenames in os.walk(ROOT):
            dirnames[:] = [d for d in dirnames if d not in skip]
            found += [os.path.join(dirpath, f) for f in filenames
                      if f.lower().endswith((".apk", ".apks", ".xapk", ".aab"))]
        self.assertEqual(found, [])


class LogcatScanning(unittest.TestCase):
    def test_secondary_process_of_the_app_counts(self) -> None:
        log = ("12-10 01:02:03.456  4400  4400 E AndroidRuntime: FATAL EXCEPTION: main\n"
               "12-10 01:02:03.456  4400  4400 E AndroidRuntime: Process: org.a.b:remote, PID: 4400\n")
        self.assertEqual([e.kind for e in smoke.scan_logcat(log, "org.a.b")], ["crash"])
        # A package whose name merely starts with the app's is someone else.
        self.assertEqual(smoke.scan_logcat(log.replace("org.a.b:remote", "org.a.bc"), "org.a.b"), [])

    def test_png_check_rejects_truncation(self) -> None:
        transcript = load_transcript("pass")
        shot = next(e for e in transcript["exchanges"] if "screencap" in e["argv"])
        png = smoke._decode_stream(shot["stdout"])
        self.assertEqual(smoke.png_dimensions(png), (4, 8))
        self.assertIsNone(smoke.png_dimensions(png[:-12]))
        self.assertIsNone(smoke.png_dimensions(b"Error: failed to take screenshot\n"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
