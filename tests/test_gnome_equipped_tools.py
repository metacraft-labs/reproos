#!/usr/bin/env python3
"""Unit tests for ReproOS GNOME 47 default-equipped agent & developer tooling."""

from __future__ import annotations

import pathlib
import re
import unittest

REPO_ROOT = pathlib.Path(__file__).resolve().parent.parent


class TestGnomeEquippedTools(unittest.TestCase):
    def test_package_sets_declares_equipped_tools(self) -> None:
        text = (REPO_ROOT / "repro/package_sets.nim").read_text()
        m = re.search(r"ReproosGnomeEquippedTools\* = @\[(.*?)\]", text, re.S)
        self.assertIsNotNone(m, "ReproosGnomeEquippedTools* missing from package_sets.nim")
        tools = set(re.findall(r"\"([^\"]+)\"", m.group(1)))
        for required in ("ah", "agent-harbor-gui", "ct", "repro", "git", "rg", "jq", "gcc", "python3", "curl"):
            self.assertIn(required, tools)

    def test_stage_de_rootfs_stages_tools_bundle_before_normalization(self) -> None:
        text = (REPO_ROOT / "recipes/reproos-iso/scripts/stage-de-rootfs.sh").read_text()
        idx_stage = text.find("REPROOS_TOOLS_BUNDLE_DIR")
        idx_norm = text.find('bash "$SCRIPT_DIR_SELF/normalize-source-runtime.sh"')
        self.assertGreater(idx_stage, 0, "REPROOS_TOOLS_BUNDLE_DIR staging missing")
        self.assertGreater(idx_norm, idx_stage, "tools bundle must stage before normalize-source-runtime.sh")

    def test_configure_installed_root_pins_real_agent_harbor_and_codetracer(self) -> None:
        text = (REPO_ROOT / "recipes/reproos-image/scripts/configure-installed-root.sh").read_text()
        self.assertIn("agent-harbor-gui.desktop", text)
        self.assertIn("codetracer.desktop", text)
        self.assertIn("reproos-settings.desktop", text)
        self.assertIn("reproos-remix.desktop", text)

    def test_health_check_verifies_equipped_tools(self) -> None:
        text = (REPO_ROOT / "recipes/reproos-image/scripts/reproos-health-check").read_text()
        self.assertIn("for tool_bin in ah ct repro git jq rg make ld gcc curl python3; do", text)
        self.assertIn("desktop-entry:agent-harbor-gui", text)
        self.assertIn("desktop-entry:codetracer", text)

    def test_normalize_source_runtime_handles_bundled_providers(self) -> None:
        text = (REPO_ROOT / "recipes/reproos-iso/scripts/normalize-source-runtime.sh").read_text()
        self.assertIn("resolve_bundled_provider()", text)
        self.assertIn("/usr/lib/reproos-electron-compat", text)
        self.assertIn("/usr/lib/codetracer/lib", text)


if __name__ == "__main__":
    unittest.main()
