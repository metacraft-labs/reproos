#!/usr/bin/env python3
"""Device-neutral adb smoke harness for an Android app corpus.

Given an adb endpoint, the harness installs each app of a corpus, launches
it, waits for its activity to be resumed, takes a screenshot, scans logcat
for crashes and ANRs, and gives every app one verdict from the closed list in
``VERDICTS``. It speaks only adb: the same run works against a runtime
instance on a ReproOS desktop, an emulator or a phone on USB, so nothing here
names a particular runtime.

Every adb call goes through a *transport*. ``SubprocessTransport`` runs the
real ``adb``; ``RecordingTransport`` wraps it and writes every exchange to a
transcript; ``ReplayTransport`` answers from a transcript instead of a device
and fails when the harness issues a command the transcript does not hold
next. The replay clock is virtual, so a replay that polls for thirty seconds
takes no time. See ``docs/android-app-smoke.md``.

Subcommands:

``run``           run the corpus (or ``--app`` entries of it) against a device
``plan``          for a device's ABIs and API level, list which APK each app
                  needs and where the run expects to find it -- offline
``check-corpus``  validate a corpus file
``verdicts``      print the closed verdict list
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import re
import struct
import subprocess
import sys
import time
import tomllib
import zlib
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Protocol


REPORT_SCHEMA = "reproos.android-app-smoke.v1"
CORPUS_SCHEMA = "reproos.android-app-corpus.v1"
TRANSCRIPT_SCHEMA = "reproos.adb-transcript.v1"

# The closed verdict list. A report never carries a verdict outside it, and a
# new verdict is a new report schema version, not an addition to v1.
VERDICTS: dict[str, str] = {
    "pass": "installed, launched, resumed, screenshot taken, no crash or ANR",
    "crashed": "a Java or native crash of the app's process is in logcat",
    "anr": "the system recorded an ANR (application not responding) for the app",
    "exited": "the app's process was gone after launch, with no crash or ANR record",
    "not-resumed": "an activity of the app was not resumed within the timeout",
    "launch-failed": "no launcher activity, or the activity manager refused the start",
    "install-failed": "the package installer refused the APK (its failure code is the detail)",
    "abi-unsupported": "no APK of the app carries native code for an ABI the device runs",
    "api-unsupported": "the app's minimum API level is above the device's",
    "apk-missing": "the APK the device needs is not in the APK directory",
    "digest-mismatch": "the APK's SHA-256 differs from the digest the corpus pins",
    "screenshot-failed": "screencap did not return a well-formed PNG",
    "device-unreachable": "the adb endpoint did not answer, or went away during the run",
}

# How an entry's facts were established. Closed, like the verdicts.
VERIFICATIONS: dict[str, str] = {
    "fdroid-index": "read from the signed F-Droid index (name, version, ABIs, "
    "minimum API level, APK digest, signer)",
    "upstream-published-digest": "ABIs read from the APK at its versioned URL; "
    "a streamed download matched the digest the upstream publishes",
    "upstream-observed-digest": "ABIs read from the APK at its versioned URL; "
    "the digest is the one a streamed download produced (upstream publishes none)",
    "upstream-abis-only": "ABIs read from the APK; the URL is not versioned, so "
    "no digest is pinned",
    "unverified": "nothing was checked; the entry is a placeholder",
}

SOURCES = ("fdroid", "upstream")

# adb's own words for an endpoint that has gone away. Any of them, or a
# timed-out call, ends the run: every remaining app is device-unreachable.
DEVICE_LOST_MARKERS = (
    "device offline",
    "device not found",
    "no devices/emulators found",
    "device unauthorized",
    "device still authorizing",
    "error: closed",
)

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"


class CorpusError(Exception):
    """The corpus file is malformed."""


class ReplayMismatch(Exception):
    """The harness diverged from the transcript it replays."""


class DeviceLost(Exception):
    """The adb endpoint stopped answering."""


# ---------------------------------------------------------------------------
# Corpus


@dataclass(frozen=True)
class ApkVariant:
    url: str
    file: str
    abis: tuple[str, ...] | None  # None: not known; (): no native code
    sha256: str | None
    version_code: int | None
    size: int | None


@dataclass(frozen=True)
class App:
    id: str
    name: str
    source: str
    source_url: str
    version: str | None
    min_sdk: int | None
    signer_sha256: str | None
    verification: str
    apks: tuple[ApkVariant, ...]
    activity: str | None
    note: str | None


@dataclass(frozen=True)
class Corpus:
    apps: tuple[App, ...]
    provenance: dict

    def select(self, ids: list[str]) -> list[App]:
        if not ids:
            return list(self.apps)
        known = {app.id: app for app in self.apps}
        missing = [i for i in ids if i not in known]
        if missing:
            raise CorpusError(f"not in the corpus: {', '.join(missing)}")
        return [known[i] for i in ids]


HEX64 = re.compile(r"^[0-9a-f]{64}$")
PACKAGE = re.compile(r"^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$")
APP_KEYS = {"id", "name", "source", "source_url", "upstream_source", "version",
            "min_sdk", "signer_sha256", "verification", "note", "anti_features",
            "activity", "apk"}
APK_KEYS = {"url", "file", "version_code", "abis", "sha256", "size"}
ABI_NAMES = {"arm64-v8a", "armeabi-v7a", "armeabi", "x86", "x86_64",
             "riscv64", "mips", "mips64"}


def _opt(table: dict, key: str, kind: type, where: str):
    value = table.get(key)
    if value is not None and not isinstance(value, kind):
        raise CorpusError(f"{where}: {key} must be {kind.__name__}")
    return value


def parse_corpus(text: str, origin: str = "<corpus>") -> Corpus:
    try:
        doc = tomllib.loads(text)
    except tomllib.TOMLDecodeError as error:
        raise CorpusError(f"{origin}: {error}") from error
    if doc.get("schema") != CORPUS_SCHEMA:
        raise CorpusError(f"{origin}: schema must be {CORPUS_SCHEMA!r}")
    apps: list[App] = []
    seen: set[str] = set()
    for index, entry in enumerate(doc.get("app", [])):
        where = f"{origin}: app[{index}]"
        app_id = entry.get("id")
        if not isinstance(app_id, str) or not PACKAGE.match(app_id):
            raise CorpusError(f"{where}: id must be an Android package name")
        where = f"{origin}: {app_id}"
        unknown = sorted(set(entry) - APP_KEYS)
        if unknown:
            raise CorpusError(f"{where}: unknown key(s) {', '.join(unknown)}")
        if app_id in seen:
            raise CorpusError(f"{where}: listed twice")
        seen.add(app_id)
        for key in ("name", "source", "source_url", "verification"):
            if not isinstance(entry.get(key), str) or not entry[key]:
                raise CorpusError(f"{where}: {key} is required")
        if entry["source"] not in SOURCES:
            raise CorpusError(f"{where}: source must be one of {', '.join(SOURCES)}")
        verification = entry["verification"]
        if verification not in VERIFICATIONS:
            raise CorpusError(f"{where}: verification {verification!r} is not one of "
                              f"{', '.join(VERIFICATIONS)}")
        if entry["source"] == "fdroid" and verification not in ("fdroid-index", "unverified"):
            raise CorpusError(f"{where}: an F-Droid entry is verified from the index or not at all")
        if entry["source"] == "upstream" and verification == "fdroid-index":
            raise CorpusError(f"{where}: an upstream entry cannot be verified from the F-Droid index")
        signer = _opt(entry, "signer_sha256", str, where)
        if signer is not None and not HEX64.match(signer):
            raise CorpusError(f"{where}: signer_sha256 must be 64 lowercase hex digits")
        min_sdk = _opt(entry, "min_sdk", int, where)
        variants: list[ApkVariant] = []
        for vindex, apk in enumerate(entry.get("apk", [])):
            vwhere = f"{where}: apk[{vindex}]"
            unknown = sorted(set(apk) - APK_KEYS)
            if unknown:
                raise CorpusError(f"{vwhere}: unknown key(s) {', '.join(unknown)}")
            url = apk.get("url")
            file = apk.get("file")
            if not isinstance(url, str) or not url.startswith("https://"):
                raise CorpusError(f"{vwhere}: url must be an https URL")
            if not isinstance(file, str) or "/" in file or not file.endswith(".apk"):
                raise CorpusError(f"{vwhere}: file must be a bare *.apk name")
            abis = apk.get("abis")
            if abis is not None:
                if not isinstance(abis, list) or any(a not in ABI_NAMES for a in abis):
                    raise CorpusError(f"{vwhere}: abis must list Android ABI names")
                abis = tuple(abis)
            elif verification != "unverified":
                raise CorpusError(f"{vwhere}: a verified entry records its ABIs "
                                  "([] for an APK with no native code)")
            sha = _opt(apk, "sha256", str, vwhere)
            if sha is not None and not HEX64.match(sha):
                raise CorpusError(f"{vwhere}: sha256 must be 64 lowercase hex digits")
            if verification in ("fdroid-index", "upstream-published-digest",
                                "upstream-observed-digest") and sha is None:
                raise CorpusError(f"{vwhere}: verification {verification} pins a digest")
            variants.append(ApkVariant(
                url=url, file=file, abis=abis, sha256=sha,
                version_code=_opt(apk, "version_code", int, vwhere),
                size=_opt(apk, "size", int, vwhere)))
        if not variants:
            raise CorpusError(f"{where}: lists no apk")
        if len({v.file for v in variants}) != len(variants):
            raise CorpusError(f"{where}: two APKs share a file name")
        activity = _opt(entry, "activity", str, where)
        apps.append(App(
            id=app_id, name=entry["name"], source=entry["source"],
            source_url=entry["source_url"], version=_opt(entry, "version", str, where),
            min_sdk=min_sdk, signer_sha256=signer, verification=verification,
            apks=tuple(variants), activity=activity, note=_opt(entry, "note", str, where)))
    if not apps:
        raise CorpusError(f"{origin}: lists no app")
    provenance = {k: v for k, v in doc.items() if k not in ("schema", "app")}
    return Corpus(apps=tuple(apps), provenance=provenance)


def load_corpus(path: Path) -> Corpus:
    return parse_corpus(path.read_text(encoding="utf-8"), str(path))


def choose_variant(app: App, device_abis: list[str]) -> ApkVariant | None:
    """The APK this device should get, or None when no APK can run on it.

    The device's ABI list is in preference order (``ro.product.cpu.abilist``),
    so the first device ABI an APK carries code for wins. An APK with no
    native code runs on any ABI; one whose ABIs are not known is tried last
    and left to the package installer to judge.
    """
    for abi in device_abis:
        for variant in app.apks:
            if variant.abis is not None and abi in variant.abis:
                return variant
    for variant in app.apks:
        if variant.abis == ():
            return variant
    for variant in app.apks:
        if variant.abis is None:
            return variant
    return None


def apk_path(apk_dir: Path, app: App, variant: ApkVariant) -> Path:
    return apk_dir / app.id / variant.file


# ---------------------------------------------------------------------------
# Transports and clocks


@dataclass
class Result:
    exit: int
    stdout: bytes
    stderr: bytes

    @property
    def text(self) -> str:
        return self.stdout.decode("utf-8", errors="replace")

    @property
    def error_text(self) -> str:
        return self.stderr.decode("utf-8", errors="replace")


class Transport(Protocol):
    def run(self, argv: list[str], timeout: float) -> Result: ...
    def finish(self) -> None: ...


class SubprocessTransport:
    """Runs the real adb binary."""

    def __init__(self, adb: str = "adb") -> None:
        self.adb = adb

    def run(self, argv: list[str], timeout: float) -> Result:
        try:
            done = subprocess.run([self.adb, *argv], capture_output=True,
                                  timeout=timeout, check=False)
        except subprocess.TimeoutExpired as expired:
            return Result(124, expired.stdout or b"",
                          (expired.stderr or b"") + b"\nadb call timed out\n")
        except FileNotFoundError:
            return Result(127, b"", f"adb not found: {self.adb}\n".encode())
        return Result(done.returncode, done.stdout, done.stderr)

    def finish(self) -> None:
        return None


class Substitutions:
    """Host-specific words a transcript stores as placeholders."""

    def __init__(self, serial: str, apk_dir: Path) -> None:
        self.pairs = [(str(apk_dir.resolve()), "$APK_DIR"), (serial, "$SERIAL")]

    def to_transcript(self, argv: list[str]) -> list[str]:
        out = []
        for arg in argv:
            for real, placeholder in self.pairs:
                if arg == real or arg.startswith(real + "/"):
                    arg = placeholder + arg[len(real):]
                    break
            out.append(arg)
        return out


def _encode_stream(data: bytes) -> dict:
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        return {"base64": base64.b64encode(data).decode("ascii")}
    if "\r" in text or (text and not text.endswith("\n")):
        return {"text": text}
    return {"lines": text.splitlines()}


def _decode_stream(value) -> bytes:
    if value is None:
        return b""
    if isinstance(value, str):
        return value.encode("utf-8")
    if isinstance(value, list):
        return "".join(line + "\n" for line in value).encode("utf-8")
    if isinstance(value, dict):
        if "base64" in value:
            return base64.b64decode(value["base64"])
        if "lines" in value:
            return _decode_stream(value["lines"])
        if "text" in value:
            return value["text"].encode("utf-8")
    raise ReplayMismatch(f"unreadable stream in transcript: {value!r}")


class RecordingTransport:
    """Wraps a transport and writes every exchange to a transcript."""

    def __init__(self, inner: Transport, path: Path, subs: Substitutions,
                 description: str = "") -> None:
        self.inner = inner
        self.path = path
        self.subs = subs
        self.exchanges: list[dict] = []
        self.description = description

    def run(self, argv: list[str], timeout: float) -> Result:
        result = self.inner.run(argv, timeout)
        self.exchanges.append({
            "argv": self.subs.to_transcript(argv),
            "exit": result.exit,
            "stdout": _encode_stream(result.stdout),
            "stderr": _encode_stream(result.stderr),
        })
        return result

    def finish(self) -> None:
        self.inner.finish()
        doc = {
            "schema": TRANSCRIPT_SCHEMA,
            "provenance": "recorded",
            "description": self.description,
            "exchanges": self.exchanges,
        }
        self.path.parent.mkdir(parents=True, exist_ok=True)
        self.path.write_text(json.dumps(doc, indent=1) + "\n", encoding="utf-8")


class ReplayTransport:
    """Answers adb calls from a transcript, in order, and nothing else."""

    def __init__(self, transcript: dict, subs: Substitutions, origin: str = "<transcript>") -> None:
        if transcript.get("schema") != TRANSCRIPT_SCHEMA:
            raise ReplayMismatch(f"{origin}: schema must be {TRANSCRIPT_SCHEMA!r}")
        if transcript.get("provenance") not in ("recorded", "synthetic"):
            raise ReplayMismatch(f"{origin}: provenance must be 'recorded' or 'synthetic'")
        self.exchanges = list(transcript.get("exchanges", []))
        self.subs = subs
        self.origin = origin
        self.cursor = 0

    def run(self, argv: list[str], timeout: float) -> Result:
        issued = self.subs.to_transcript(argv)
        if self.cursor >= len(self.exchanges):
            raise ReplayMismatch(
                f"{self.origin}: the harness issued `adb {' '.join(issued)}` after the "
                f"transcript's last exchange (#{len(self.exchanges)})")
        expected = self.exchanges[self.cursor]
        if expected.get("argv") != issued:
            raise ReplayMismatch(
                f"{self.origin}: exchange #{self.cursor + 1} expected "
                f"`adb {' '.join(expected.get('argv', []))}`, the harness issued "
                f"`adb {' '.join(issued)}`")
        self.cursor += 1
        return Result(int(expected.get("exit", 0)), _decode_stream(expected.get("stdout")),
                      _decode_stream(expected.get("stderr")))

    def finish(self) -> None:
        left = len(self.exchanges) - self.cursor
        if left:
            nxt = self.exchanges[self.cursor].get("argv", [])
            raise ReplayMismatch(
                f"{self.origin}: the run ended with {left} exchange(s) unreplayed; "
                f"next was `adb {' '.join(nxt)}`")


class RealClock:
    def now(self) -> float:
        return time.monotonic()

    def sleep(self, seconds: float) -> None:
        time.sleep(seconds)


class VirtualClock:
    """Replay time: sleeping advances the clock and takes no wall time."""

    def __init__(self) -> None:
        self.t = 0.0

    def now(self) -> float:
        return self.t

    def sleep(self, seconds: float) -> None:
        self.t += seconds


# ---------------------------------------------------------------------------
# Device output parsing


LOGCAT_LINE = re.compile(
    r"^\d\d-\d\d\s+\d\d:\d\d:\d\d\.\d+\s+(?P<pid>\d+)\s+(?P<tid>\d+)\s+"
    r"(?P<level>[VDIWEFAS])\s+(?P<tag>.*?)\s*:\s(?P<msg>.*)$")
RESUMED = re.compile(
    r"(?:mResumedActivity|topResumedActivity|ResumedActivity)\s*[:=]\s*"
    r"ActivityRecord\{[^}]*?\s(?P<component>[\w.]+/[\w.$]+)")
INSTALL_FAILURE = re.compile(r"Failure \[(?P<code>[A-Z0-9_]+)(?::\s*(?P<msg>[^\]]*))?\]")


@dataclass
class LogEvent:
    kind: str  # "crash" | "anr"
    lines: list[str]


def _process_matches(name: str, package: str) -> bool:
    # An app's secondary processes are named "<package>:<suffix>".
    return name == package or name.startswith(package + ":")


def scan_logcat(text: str, package: str) -> list[LogEvent]:
    """Crashes and ANRs logcat attributes to ``package``'s processes.

    Recognised records (threadtime format):

    * ``AndroidRuntime: FATAL EXCEPTION: <thread>`` followed by
      ``AndroidRuntime: Process: <name>, PID: <pid>`` -- an uncaught Java
      exception;
    * ``DEBUG: pid: <pid>, tid: <tid>, name: <thread>  >>> <name> <<<`` --
      a native crash dump from debuggerd;
    * ``ActivityManager: ANR in <name>`` -- the system declared an ANR.

    A record that names another package is not this app's and is ignored.
    """
    lines = text.splitlines()
    parsed = [LOGCAT_LINE.match(line) for line in lines]
    events: list[LogEvent] = []

    def follow(start: int, pid: str, tag: str, limit: int) -> list[str]:
        out = [lines[start]]
        for j in range(start + 1, len(lines)):
            m = parsed[j]
            if m and m["pid"] == pid and m["tag"] == tag:
                out.append(lines[j])
                if len(out) >= limit:
                    break
        return out

    for i, m in enumerate(parsed):
        if not m:
            continue
        tag, msg = m["tag"], m["msg"]
        if tag == "AndroidRuntime" and msg.startswith("FATAL EXCEPTION"):
            for j in range(i + 1, min(i + 4, len(lines))):
                n = parsed[j]
                if not n or n["pid"] != m["pid"] or n["tag"] != "AndroidRuntime":
                    continue
                p = re.match(r"Process: (?P<name>[^,]+), PID: \d+", n["msg"])
                if p and _process_matches(p["name"].strip(), package):
                    events.append(LogEvent("crash", follow(i, m["pid"], tag, 24)))
                break
        elif tag == "DEBUG":
            p = re.search(r">>> (?P<name>\S+) <<<", msg)
            if p and _process_matches(p["name"], package):
                events.append(LogEvent("crash", follow(i, m["pid"], tag, 24)))
        elif tag == "ActivityManager":
            p = re.match(r"ANR in (?P<name>\S+)", msg)
            if p and _process_matches(p["name"], package):
                events.append(LogEvent("anr", follow(i, m["pid"], tag, 12)))
    return events


def resumed_component(dumpsys: str) -> str | None:
    for m in RESUMED.finditer(dumpsys):
        return m["component"]
    return None


def png_dimensions(data: bytes) -> tuple[int, int] | None:
    """Width and height of a well-formed PNG, else None.

    Checks the signature, that the first chunk is a 13-byte IHDR with
    non-zero dimensions and a valid CRC, and that the file holds image data
    and ends with IEND.
    """
    if not data.startswith(PNG_SIGNATURE) or len(data) < 8 + 25:
        return None
    length, kind = struct.unpack(">I4s", data[8:16])
    if kind != b"IHDR" or length != 13:
        return None
    body = data[16:29]
    crc = struct.unpack(">I", data[29:33])[0]
    if zlib.crc32(kind + body) & 0xFFFFFFFF != crc:
        return None
    width, height = struct.unpack(">II", body[:8])
    if width == 0 or height == 0:
        return None
    if b"IDAT" not in data or not data.rstrip(b"\x00").endswith(b"IEND\xaeB`\x82"):
        return None
    return width, height


# ---------------------------------------------------------------------------
# The run


@dataclass
class Options:
    serial: str
    apk_dir: Path
    out_dir: Path
    resume_timeout: float = 30.0
    poll_interval: float = 1.0
    settle: float = 3.0
    keep_installed: bool = False
    command_timeout: float = 60.0
    install_timeout: float = 600.0


@dataclass
class AppResult:
    id: str
    name: str
    source: str
    verdict: str
    detail: str
    apk: dict | None = None
    activity: str | None = None
    screenshot: str | None = None
    screenshot_size: list[int] | None = None
    evidence: list[str] = field(default_factory=list)

    def to_json(self) -> dict:
        return {k: v for k, v in self.__dict__.items() if v is not None and v != []}


class Device:
    """adb calls against one endpoint, with loss of the endpoint detected."""

    def __init__(self, transport: Transport, options: Options) -> None:
        self.t = transport
        self.o = options

    def adb(self, *args: str, timeout: float | None = None, host: bool = False) -> Result:
        argv = list(args) if host else ["-s", self.o.serial, *args]
        result = self.t.run(argv, timeout or self.o.command_timeout)
        lowered = result.error_text.lower()
        if result.exit == 124 or (result.exit != 0 and any(
                marker in lowered for marker in DEVICE_LOST_MARKERS)):
            raise DeviceLost(result.error_text.strip() or f"adb exited {result.exit}")
        return result

    def shell(self, *args: str, timeout: float | None = None) -> Result:
        return self.adb("shell", *args, timeout=timeout)

    def getprop(self, name: str) -> str:
        return self.shell("getprop", name).text.strip()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def connect(device: Device) -> tuple[bool, str]:
    """Reach the endpoint. A ``host:port`` serial is connected first."""
    serial = device.o.serial
    if re.match(r"^[^/\s]+:\d+$", serial):
        done = device.t.run(["connect", serial], device.o.command_timeout)
        said = (done.text + done.error_text).strip()
        if done.exit != 0 or not re.search(r"\b(already )?connected to\b", said):
            return False, said or f"adb connect exited {done.exit}"
    try:
        state = device.adb("get-state")
    except DeviceLost as lost:
        return False, str(lost)
    if state.exit != 0 or state.text.strip() != "device":
        return False, (state.text + state.error_text).strip() or "get-state failed"
    return True, "device"


def smoke_app(device: Device, app: App, device_abis: list[str], sdk: int,
              clock) -> AppResult:
    o = device.o
    result = AppResult(id=app.id, name=app.name, source=app.source,
                       verdict="pass", detail="")

    def done(verdict: str, detail: str) -> AppResult:
        result.verdict, result.detail = verdict, detail
        return result

    if app.min_sdk is not None and app.min_sdk > sdk:
        return done("api-unsupported", f"needs API {app.min_sdk}, device runs {sdk}")
    variant = choose_variant(app, device_abis)
    if variant is None:
        carried = sorted({a for v in app.apks for a in (v.abis or ())})
        return done("abi-unsupported",
                    f"APKs carry {', '.join(carried)}; device runs {', '.join(device_abis)}")
    result.apk = {"file": variant.file,
                  "abis": list(variant.abis) if variant.abis is not None else None,
                  "sha256": variant.sha256}
    path = apk_path(o.apk_dir, app, variant)
    if not path.is_file():
        return done("apk-missing", f"{app.id}/{variant.file} not in the APK directory "
                                   f"(fetch {variant.url})")
    if variant.sha256 is not None:
        observed = sha256_file(path)
        if observed != variant.sha256:
            return done("digest-mismatch",
                        f"expected {variant.sha256}, observed {observed}")

    device.adb("logcat", "-c")
    install = device.adb("install", "-r", "-g", str(path.resolve()), timeout=o.install_timeout)
    said = install.text + install.error_text
    if install.exit != 0 or "Success" not in said:
        failure = INSTALL_FAILURE.search(said)
        code = failure["code"] if failure else "unknown"
        if code == "INSTALL_FAILED_NO_MATCHING_ABIS":
            return done("abi-unsupported", f"package installer: {code}")
        if code == "INSTALL_FAILED_OLDER_SDK":
            return done("api-unsupported", f"package installer: {code}")
        return done("install-failed", said.strip().splitlines()[-1] if said.strip() else code)

    lost = False
    try:
        component = app.activity
        if component is None:
            resolved = device.shell(
                "cmd", "package", "resolve-activity", "--brief",
                "-a", "android.intent.action.MAIN",
                "-c", "android.intent.category.LAUNCHER", app.id)
            candidates = [line.strip() for line in resolved.text.splitlines()
                          if line.strip().startswith(app.id + "/")]
            if resolved.exit != 0 or not candidates:
                return done("launch-failed", "no launcher activity: " +
                            (resolved.text.strip().splitlines() or ["(no output)"])[-1])
            component = candidates[-1]
        result.activity = component

        start = device.shell("am", "start", "-W", "-n", component)
        errors = [line.strip() for line in (start.text + start.error_text).splitlines()
                  if line.strip().startswith(("Error", "Exception"))]
        if start.exit != 0 or errors:
            # "Error type 3" says little; prefer the line that says why.
            errors.sort(key=lambda line: not line.startswith("Error:"))
            return done("launch-failed", errors[0] if errors else f"am start exited {start.exit}")

        resumed = None
        deadline = clock.now() + o.resume_timeout
        while True:
            seen = resumed_component(device.shell("dumpsys", "activity", "activities").text)
            if seen and seen.split("/", 1)[0] == app.id:
                resumed = seen
                break
            if clock.now() + o.poll_interval > deadline:
                break
            clock.sleep(o.poll_interval)
        if resumed:
            result.activity = resumed
            clock.sleep(o.settle)

        shot = device.adb("exec-out", "screencap", "-p")
        dims = png_dimensions(shot.stdout) if shot.exit == 0 else None
        if dims:
            o.out_dir.mkdir(parents=True, exist_ok=True)
            (o.out_dir / f"{app.id}.png").write_bytes(shot.stdout)
            result.screenshot = f"{app.id}.png"
            result.screenshot_size = list(dims)

        alive = device.shell("pidof", app.id)
        running = alive.exit == 0 and bool(alive.text.strip())
        log = device.adb("logcat", "-d", "-v", "threadtime", "-b", "main,system,crash")
        events = scan_logcat(log.text, app.id)

        crashes = [e for e in events if e.kind == "crash"]
        anrs = [e for e in events if e.kind == "anr"]
        if crashes:
            result.evidence = crashes[0].lines
            return done("crashed", _evidence_summary(crashes[0].lines))
        if anrs:
            result.evidence = anrs[0].lines
            return done("anr", _evidence_summary(anrs[0].lines))
        if not resumed:
            return done("not-resumed", f"no activity of {app.id} resumed within "
                                       f"{o.resume_timeout:g}s (last: {seen or 'none'})")
        if not running:
            return done("exited", "process not running after launch; no crash or ANR recorded")
        if not dims:
            return done("screenshot-failed",
                        (shot.error_text.strip() or "screencap output is not a PNG"))
        return done("pass", f"resumed {resumed}; screenshot {dims[0]}x{dims[1]}")
    except DeviceLost:
        lost = True
        raise
    finally:
        # Leave the device as the run found it -- unless it is gone, when
        # every further command would only time out.
        if not lost:
            device.shell("am", "force-stop", app.id)
            if not o.keep_installed:
                device.adb("uninstall", app.id)


def _evidence_summary(lines: list[str]) -> str:
    messages = []
    for line in lines[:4]:
        m = LOGCAT_LINE.match(line)
        messages.append(m["msg"] if m else line)
    return " | ".join(messages)


def run_corpus(apps: list[App], transport: Transport, options: Options,
               clock=None) -> dict:
    clock = clock or RealClock()
    device = Device(transport, options)
    results: list[AppResult] = []
    info: dict = {"serial": options.serial}
    reachable, why = connect(device)
    lost: str | None = None if reachable else why
    if reachable:
        try:
            info["abilist"] = [a for a in device.getprop("ro.product.cpu.abilist").split(",") if a]
            sdk_text = device.getprop("ro.build.version.sdk")
            info["sdk"] = int(sdk_text) if sdk_text.isdigit() else None
            info["fingerprint"] = device.getprop("ro.build.fingerprint")
        except DeviceLost as gone:
            lost = str(gone)
        if lost is None and (not info["abilist"] or info["sdk"] is None):
            lost = "device did not report its ABI list and API level"
    for app in apps:
        if lost is not None:
            results.append(AppResult(id=app.id, name=app.name, source=app.source,
                                     verdict="device-unreachable", detail=lost))
            continue
        try:
            results.append(smoke_app(device, app, info["abilist"], info["sdk"], clock))
        except DeviceLost as gone:
            lost = str(gone)
            results.append(AppResult(id=app.id, name=app.name, source=app.source,
                                     verdict="device-unreachable", detail=lost))
    transport.finish()
    summary: dict[str, int] = {}
    for r in results:
        assert r.verdict in VERDICTS, r.verdict
        summary[r.verdict] = summary.get(r.verdict, 0) + 1
    return {
        "schema": REPORT_SCHEMA,
        "device": info,
        "results": [r.to_json() for r in results],
        "summary": dict(sorted(summary.items())),
    }


# ---------------------------------------------------------------------------
# CLI


def _cmd_run(args) -> int:
    corpus = load_corpus(Path(args.corpus))
    apps = corpus.select(args.app or [])
    apk_dir = Path(args.apk_dir)
    out_dir = Path(args.out)
    options = Options(serial=args.serial, apk_dir=apk_dir, out_dir=out_dir,
                      resume_timeout=args.resume_timeout, poll_interval=args.poll_interval,
                      settle=args.settle, keep_installed=args.keep_installed)
    subs = Substitutions(args.serial, apk_dir)
    clock: RealClock | VirtualClock
    if args.replay:
        transcript_path = Path(args.replay)
        transport: Transport = ReplayTransport(
            json.loads(transcript_path.read_text(encoding="utf-8")), subs, str(transcript_path))
        clock = VirtualClock()
    else:
        transport = SubprocessTransport(args.adb)
        clock = RealClock()
    if args.record:
        transport = RecordingTransport(transport, Path(args.record), subs,
                                       description=args.record_description or "")
    try:
        report = run_corpus(apps, transport, options, clock)
    except ReplayMismatch as mismatch:
        print(f"replay diverged: {mismatch}", file=sys.stderr)
        return 3
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "report.json").write_text(json.dumps(report, indent=1) + "\n", encoding="utf-8")
    for r in report["results"]:
        print(f"{r['verdict']:<18} {r['id']:<40} {r['detail']}")
    print("summary: " + ", ".join(f"{k}={v}" for k, v in report["summary"].items()))
    return 0 if set(report["summary"]) == {"pass"} else 1


def _cmd_plan(args) -> int:
    corpus = load_corpus(Path(args.corpus))
    abis = [a for a in args.abilist.split(",") if a]
    for app in corpus.select(args.app or []):
        if app.min_sdk is not None and app.min_sdk > args.sdk:
            print(f"api-unsupported  {app.id}  needs API {app.min_sdk}")
            continue
        variant = choose_variant(app, abis)
        if variant is None:
            print(f"abi-unsupported  {app.id}")
            continue
        print(f"need  {app.id}/{variant.file}  {variant.sha256 or 'no-digest'}  {variant.url}")
    return 0


def _cmd_check(args) -> int:
    corpus = load_corpus(Path(args.corpus))
    by_source: dict[str, int] = {}
    for app in corpus.apps:
        by_source[app.source] = by_source.get(app.source, 0) + 1
    unverified = [a.id for a in corpus.apps if a.verification == "unverified"]
    print(f"{len(corpus.apps)} apps: " + ", ".join(f"{k}={v}" for k, v in sorted(by_source.items())))
    if unverified:
        print("unverified: " + ", ".join(unverified))
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="command", required=True)
    default_corpus = str(Path(__file__).resolve().parent / "android-app-corpus.toml")

    run = sub.add_parser("run", help="smoke-test the corpus on one adb endpoint")
    run.add_argument("--serial", required=True, help="adb serial, or host:port to connect")
    run.add_argument("--corpus", default=default_corpus)
    run.add_argument("--apk-dir", required=True, help="holds <package>/<file>.apk")
    run.add_argument("--out", required=True, help="report.json and screenshots go here")
    run.add_argument("--app", action="append", help="limit the run to this package (repeatable)")
    run.add_argument("--adb", default="adb")
    run.add_argument("--resume-timeout", type=float, default=30.0)
    run.add_argument("--poll-interval", type=float, default=1.0)
    run.add_argument("--settle", type=float, default=3.0,
                     help="seconds to let a resumed app run before the screenshot and log scan")
    run.add_argument("--keep-installed", action="store_true")
    mode = run.add_mutually_exclusive_group()
    mode.add_argument("--replay", help="answer adb from this transcript instead of a device")
    run.add_argument("--record", help="write every adb exchange of this run to a transcript")
    run.add_argument("--record-description", help="free text stored in the recorded transcript")
    run.set_defaults(func=_cmd_run)

    plan = sub.add_parser("plan", help="which APK each app needs on a device")
    plan.add_argument("--corpus", default=default_corpus)
    plan.add_argument("--abilist", required=True, help="e.g. x86_64,x86,arm64-v8a")
    plan.add_argument("--sdk", type=int, required=True)
    plan.add_argument("--app", action="append")
    plan.set_defaults(func=_cmd_plan)

    check = sub.add_parser("check-corpus", help="validate a corpus file")
    check.add_argument("--corpus", default=default_corpus)
    check.set_defaults(func=_cmd_check)

    verdicts = sub.add_parser("verdicts", help="print the closed verdict list")
    verdicts.set_defaults(func=lambda _a: print(
        "\n".join(f"{k:<18} {v}" for k, v in VERDICTS.items())) or 0)

    args = parser.parse_args(argv)
    try:
        return args.func(args)
    except CorpusError as error:
        print(f"corpus: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
