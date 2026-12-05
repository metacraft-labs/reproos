#!/usr/bin/env python3
"""A pull of the current Incus generation refuses a replayed, older signed index.

Property (recipes/reproos-container/README.md, "Signed Publication"): every
publication that changes `index.json` raises its `sequence`, and `incus-pull`
refuses an index whose sequence is lower than the highest one the host has
accepted under the same key ID. A stale mirror or a hostile server that serves
an older, correctly signed index therefore cannot move "current" backward.

`test_a_replayed_older_index_is_refused` is a strict expected failure until the
pull keeps that mark: the decorator reports an unexpected success as a failure,
so the fix must remove the marker. The setup and the control (re-pulling the
same index) are asserted in `setUpClass`, where a failure is an error and not
the expected failure.
"""

from __future__ import annotations

import functools
from http.server import ThreadingHTTPServer
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from threading import Thread
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_incus_publication import (  # noqa: E402
    GENERATION_A,
    GENERATION_B,
    QuietHandler,
    make_bundle,
    run_tool,
)

KEY_ID = "test-release"


class ReplayedIndexTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._temp = tempfile.TemporaryDirectory(prefix="reproos-incus-rollback-")
        temp = Path(cls._temp.name)
        cls.temp = temp
        key = temp / "release-key"
        subprocess.run(
            ["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(key)],
            check=True,
        )
        cls.public_key = str(key) + ".pub"
        cls.publication = temp / "published"

        def publish(bundle: Path) -> None:
            run_tool(
                "publish",
                "--bundle-dir",
                str(bundle),
                "--destination",
                str(cls.publication),
                "--signing-key",
                str(key),
                "--key-id",
                KEY_ID,
            )

        publish(make_bundle(temp / "bundle-a", GENERATION_A, "first"))
        cls.old_index = (cls.publication / "index.json").read_bytes()
        cls.old_signature = (cls.publication / "index.json.sig").read_bytes()
        publish(make_bundle(temp / "bundle-b", GENERATION_B, "second"))
        cls.new_index = (cls.publication / "index.json").read_bytes()
        cls.new_signature = (cls.publication / "index.json.sig").read_bytes()

        handler = functools.partial(QuietHandler, directory=str(cls.publication))
        cls.server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
        cls.thread = Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()
        cls.base_url = f"http://127.0.0.1:{cls.server.server_port}"
        cls.state_dir = temp / "pull-state"

        first = cls.pull("fresh-1")
        assert first.returncode == 0, first.stderr
        assert json.loads(first.stdout)["generation"] == GENERATION_B
        # Control: the same index pulled again is accepted.
        again = cls.pull("fresh-2")
        assert again.returncode == 0, again.stderr
        assert json.loads(again.stdout)["generation"] == GENERATION_B

    @classmethod
    def tearDownClass(cls) -> None:
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join(timeout=5)
        cls._temp.cleanup()

    @classmethod
    def pull(cls, name: str):
        output = cls.temp / "out" / name
        return run_tool(
            "pull",
            "--base-url",
            cls.base_url,
            "--trusted-key",
            cls.public_key,
            "--key-id",
            KEY_ID,
            "--no-import",
            "--output-dir",
            str(output),
            check=False,
            env={"REPROOS_INCUS_PULL_STATE_DIR": str(cls.state_dir)},
        )

    def serve(self, index: bytes, signature: bytes) -> None:
        (self.publication / "index.json").write_bytes(index)
        (self.publication / "index.json.sig").write_bytes(signature)

    def test_repulling_the_same_index_is_accepted(self) -> None:
        self.serve(self.new_index, self.new_signature)
        pulled = self.pull("control")
        self.assertEqual(pulled.returncode, 0, pulled.stderr)
        self.assertEqual(json.loads(pulled.stdout)["generation"], GENERATION_B)

    @unittest.expectedFailure
    def test_a_replayed_older_index_is_refused(self) -> None:
        self.serve(self.old_index, self.old_signature)
        try:
            output = self.temp / "out" / "replayed"
            pulled = self.pull("replayed")
            print(
                f"  replayed: exit={pulled.returncode} {pulled.stdout.strip()}",
                file=sys.stderr,
            )
            self.assertNotEqual(pulled.returncode, 0, pulled.stdout)
            self.assertFalse(
                any(output.rglob("*.tar.xz")) if output.exists() else False,
                "an archive of the superseded generation was written",
            )
        finally:
            self.serve(self.new_index, self.new_signature)
            shutil.rmtree(self.temp / "out" / "replayed", ignore_errors=True)


if __name__ == "__main__":
    unittest.main(verbosity=2)
