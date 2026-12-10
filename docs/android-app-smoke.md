# Android app smoke harness

Status: draft. ReproOS has no Android runtime yet. The harness, the app corpus
and the replay gate are ready for one, and they are not wired into any image.

`tools/reproos-android-smoke.py` takes an adb endpoint and checks each app of a
corpus on it. For each app it:

1. picks the APK the device can run. Each APK in the corpus lists the ABIs it
   carries native code for. The harness reads `ro.product.cpu.abilist` and
   `ro.build.version.sdk` from the device, so it never installs an APK the
   device cannot run;
2. checks the APK against the digest the corpus pins;
3. clears logcat, then runs `adb install -r -g`. `-g` grants runtime
   permissions, so a permission dialog does not cover the app;
4. resolves the launcher activity, starts it with `am start -W`, and polls
   `dumpsys activity activities` until an activity of the app is resumed;
5. lets the app run for a settle period, then takes a screenshot with
   `exec-out screencap -p`. It checks that the screenshot is a well-formed PNG
   and keeps it;
6. checks that the process is still alive (`pidof`). It scans
   `logcat -d -v threadtime -b main,system,crash` for crash and ANR records
   that name the app's own processes;
7. force-stops the app and uninstalls it, unless `--keep-installed` is given.

The harness uses adb and nothing else. The same run works against an Android
runtime on a ReproOS desktop, an emulator, or a phone. A `host:port` serial is
connected with `adb connect` first, and a USB serial is used as it is.

## Verdicts

Each app gets one verdict from a closed list. `verdicts` prints the list.
Adding a verdict means a new report schema (`reproos.android-app-smoke.v2`),
not a change to v1.

| Verdict | Meaning |
|---|---|
| `pass` | installed, launched, resumed, screenshot taken, no crash or ANR |
| `crashed` | a Java (`FATAL EXCEPTION` … `Process: <app>`) or native (debuggerd `>>> <app> <<<`) crash of the app is in logcat |
| `anr` | `ActivityManager: ANR in <app>` |
| `exited` | the process was gone after launch, and logcat has no crash or ANR record |
| `not-resumed` | no activity of the app was resumed within `--resume-timeout` |
| `launch-failed` | no launcher activity, or `am start` reported an error |
| `install-failed` | the package installer refused the APK; the detail is its `Failure [...]` line |
| `abi-unsupported` | no APK of the app carries code for an ABI the device runs (decided before install, or reported by the installer) |
| `api-unsupported` | the app's minimum API level is above the device's |
| `apk-missing` | the APK is not in the APK directory |
| `digest-mismatch` | the APK's SHA-256 is not the digest the corpus pins |
| `screenshot-failed` | screencap did not return a well-formed PNG |
| `device-unreachable` | the endpoint did not answer, or went away. Once it goes away, no further command is sent, and every remaining app gets this verdict |

When an app has more than one finding, the verdict is the first that applies,
in this order: crash, ANR, not resumed, exited, screenshot. A crash during
start-up is reported as `crashed`, not as `not-resumed`. A record that names
another package is not counted against the app.

`run` writes `report.json` (`reproos.android-app-smoke.v1`) and one PNG per
app to `--out`. It exits 0 only when every app passed, 1 when any app did not,
2 when the corpus is malformed, and 3 when a replay diverged.

## The corpus

`tools/android-app-corpus.toml` holds data only: package ids, names, sources,
versions, minimum API levels, ABIs, URLs and digests. No APK is committed. A
run looks for each APK at `<apk-dir>/<package>/<file>`. Use
`plan --abilist x86_64,x86 --sdk 34` to list which file each app needs on such
a device, with its URL and digest.

An APK with no native code lists `abis = []` and runs on any ABI. An app that
ships one APK per ABI lists each APK, and the harness picks the first ABI in
the device's own preference order that an APK carries. The `verification`
field records how an entry was checked:

- `fdroid-index`: the entry was read from the F-Droid index, whose signature
  was checked against F-Droid's published repository key. The index provides
  the APK digest and the signer;
- `upstream-published-digest`: the ABIs were read from the APK at its
  versioned URL, and a download matched the digest the upstream publishes;
- `upstream-observed-digest`: as above, but the upstream publishes no digest,
  so the pinned digest is the one a download produced;
- `upstream-abis-only`: the URL always serves the newest release, so no digest
  is pinned;
- `unverified`: nothing could be checked. The entry claims no ABIs and no
  digest, and the package installer decides.

The ABIs of upstream APKs, their package ids, versions and minimum API levels
were read from the APKs themselves, using HTTP range requests for the zip
central directory and `AndroidManifest.xml`. They do not come from release
notes.

## Replay tests

`repro build test-android-app-smoke` runs `tests/test_android_app_smoke.py`.
The test needs no device. Like the replay case of `test-image-boot-smoke`, it
feeds the harness adb exchanges from transcripts in
`tests/fixtures/android-app-smoke/`, and the harness runs the same code a live
run does. Replay is strict. A command that differs from the next recorded
exchange fails the test, and so does a command after the transcript ends, or
exchanges left at the end. Each transcript therefore checks the command
sequence as well as the verdict. Replay time is virtual, so polling costs no
wall-clock time.

The current transcripts are **synthetic** (`"provenance": "synthetic"`). They
were written from adb's and Android's documented output formats, not captured
from a device. To replace one with a recording, run the harness against a
device with `--record FILE`. The recorder writes `$SERIAL` and `$APK_DIR` in
place of the host-specific serial and path, so the recording replays on any
host. The test checks this round trip against a stand-in `adb` executable.

Transcript format (`reproos.adb-transcript.v1`): `exchanges` is an ordered
list of `{argv, exit, stdout, stderr}`. `argv` is the adb command line without
`adb` itself. A stream is a list of lines, `{"text": …}`, or
`{"base64": …}` for binary output such as a screenshot.
