#!/usr/bin/env python3
"""Unit tests for the ReproOS GNOME 47 image, config, and rootfs pipeline."""

from __future__ import annotations

import os
import re
import shutil
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
PACKAGE_SETS = ROOT / "repro/package_sets.nim"
IMAGE_CONFIG_SH = ROOT / "recipes/reproos-image/scripts/image-config.sh"
CONFIGURE_ROOT_SH = ROOT / "recipes/reproos-image/scripts/configure-installed-root.sh"
STAGE_DE_ROOTFS_SH = ROOT / "recipes/reproos-iso/scripts/stage-de-rootfs.sh"
GNOME_FIXTURE = ROOT / "tests/fixtures/auto-config-gnome.toml"
SWAY_FIXTURE = ROOT / "tests/fixtures/auto-config-minimal.toml"
MACHINE_CONFIG_TOOL = ROOT / "tools/reproos-machine-config.py"


REQUIRED_GNOME_PACKAGES = [
    "mutter",
    "gdm",
    "gnome-shell",
    "gnome-session",
    "gnome-settings-daemon",
    "gnome-desktop",
    "gtk4",
    "libadwaita",
    "gjs",
    "mozjs128",
    "dconf",
    "gsettings-desktop-schemas",
    "adwaita-icon-theme",
    "gnome-backgrounds",
    "vte",
    "gnome-console",
    "nautilus",
    "accountsservice",
    "polkit",
    "gcr",
    "graphene",
    "colord",
    "at-spi2-core",
    "evolution-data-server",
    "pipewire",
    "wireplumber",
    "dbus-broker",
    "xwayland",
    "mesa",
    "dejavu-fonts",
]


def _make_executable(path: Path, content: str = "#!/bin/sh\nexit 0\n") -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")
    path.chmod(0o755)


def _create_minimal_root_tree(root_tree: Path) -> None:
    """Create the minimal installed-root layout configure-installed-root.sh expects."""
    for rel in [
        "etc/dbus-1/system.d",
        "etc/environment.d",
        "etc/pam.d",
        "etc/systemd/system",
        "etc/tmpfiles.d",
        "usr/lib/systemd/system",
        "usr/bin",
        "usr/sbin",
        "usr/libexec",
        "usr/share/wayland-sessions",
        "var/lib/reproos",
        "var/log",
        "home",
    ]:
        (root_tree / rel).mkdir(parents=True, exist_ok=True)

    (root_tree / "etc/passwd").write_text(
        "root:x:0:0:root:/root:/bin/bash\n", encoding="utf-8"
    )
    (root_tree / "etc/shadow").write_text(
        "root:*:19000:0:99999:7:::\n", encoding="utf-8"
    )
    (root_tree / "etc/group").write_text(
        "root:x:0:\nwheel:x:10:\naudio:x:29:\nvideo:x:44:\n", encoding="utf-8"
    )
    (root_tree / "etc/gshadow").write_text(
        "root:*::\nwheel:!::\naudio:!::\nvideo:!::\n", encoding="utf-8"
    )
    (root_tree / "usr/lib/systemd/system/graphical.target").write_text(
        "[Unit]\nDescription=Graphical Interface\n", encoding="utf-8"
    )
    (root_tree / "usr/lib/systemd/system/sddm.service").write_text(
        "[Unit]\nDescription=SDDM\n", encoding="utf-8"
    )
    # Seed a Debian-style gdm.conf to verify GNOME keeps it and Sway removes it.
    (root_tree / "etc/dbus-1/system.d/gdm.conf").write_text(
        '<busconfig><policy user="gdm"/></busconfig>\n', encoding="utf-8"
    )


def _create_config_bundle(bundle_dir: Path, fixture: Path) -> None:
    bundle_dir.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(fixture, bundle_dir / "auto-config.toml")
    (bundle_dir / "system.nim").write_text("# test system.nim\n", encoding="utf-8")
    (bundle_dir / "hardware.nim").write_text("# test hardware.nim\n", encoding="utf-8")
    (bundle_dir / "disko.json").write_text("{}\n", encoding="utf-8")
    (bundle_dir / "home.nim").write_text("# test home.nim\n", encoding="utf-8")


class GnomeImagePipelineTests(unittest.TestCase):
    def test_package_sets_defines_unique_gnome_closure_and_preserves_sway(self) -> None:
        text = PACKAGE_SETS.read_text(encoding="utf-8")

        gnome_match = re.search(
            r"ReproosGnomeRootfsPackages\*\s*=\s*@\[(?P<body>.*?)^\]",
            text,
            flags=re.MULTILINE | re.DOTALL,
        )
        self.assertIsNotNone(gnome_match, "ReproosGnomeRootfsPackages missing")
        gnome_pkgs = re.findall(r'"([^"]+)"', gnome_match.group("body"))

        duplicates = sorted({p for p in gnome_pkgs if gnome_pkgs.count(p) > 1})
        self.assertEqual(duplicates, [], f"Duplicate packages in GNOME set: {duplicates}")

        for pkg in REQUIRED_GNOME_PACKAGES:
            self.assertIn(pkg, gnome_pkgs, f"Missing required GNOME package: {pkg}")
        for core_pkg in ["systemd", "glibc", "kernel", "grub", "openssh", "pam", "wayland"]:
            self.assertIn(core_pkg, gnome_pkgs, f"Missing core OS package: {core_pkg}")

        sway_match = re.search(
            r"ReproosGraphicalRootfsPackages\*\s*=\s*@\[(?P<body>.*?)^\]",
            text,
            flags=re.MULTILINE | re.DOTALL,
        )
        self.assertIsNotNone(sway_match)
        sway_pkgs = re.findall(r'"([^"]+)"', sway_match.group("body"))
        self.assertIn("sway", sway_pkgs)
        self.assertIn("sddm", sway_pkgs)

    def test_gnome_fixture_passes_machine_config_validation(self) -> None:
        self.assertTrue(GNOME_FIXTURE.is_file())
        with tempfile.TemporaryDirectory() as td:
            out_json = Path(td) / "validated.json"
            proc = subprocess.run(
                [
                    "python3",
                    str(MACHINE_CONFIG_TOOL),
                    "validate",
                    "--config",
                    str(GNOME_FIXTURE),
                    "--output",
                    str(out_json),
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(
                proc.returncode,
                0,
                f"auto-config-gnome.toml failed validation:\nstdout={proc.stdout}\nstderr={proc.stderr}",
            )
            self.assertTrue(out_json.is_file())

    def test_image_config_accepts_gnome_and_sway_and_rejects_unknown(self) -> None:
        for fixture, expected_de in [
            (GNOME_FIXTURE, "gnome"),
            (SWAY_FIXTURE, "sway"),
        ]:
            proc = subprocess.run(
                [
                    "bash",
                    "-c",
                    f'. "{IMAGE_CONFIG_SH}" && reproos_load_image_config "{fixture}" && printf "%s|%s|%s" "$DE_DEFAULT" "$HOSTNAME_VAL" "$USER_NAME"',
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr)
            de_val, host_val, user_val = proc.stdout.split("|")
            self.assertEqual(de_val, expected_de)
            self.assertEqual(user_val, "repro")
            self.assertTrue(host_val)

        with tempfile.TemporaryDirectory() as td:
            bad = Path(td) / "bad.toml"
            bad.write_text(
                GNOME_FIXTURE.read_text(encoding="utf-8").replace(
                    'default = "gnome"', 'default = "not-a-de"'
                ),
                encoding="utf-8",
            )
            proc = subprocess.run(
                [
                    "bash",
                    "-c",
                    f'. "{IMAGE_CONFIG_SH}" && reproos_load_image_config "{bad}"',
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn("unsupported [de].default: not-a-de", proc.stderr)

    def test_configure_installed_root_gnome_wires_gdm_dconf_pam_and_apps(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            td_path = Path(td)
            root_tree = td_path / "root"
            bundle_dir = td_path / "bundle"
            work_dir = td_path / "work"
            src_root = td_path / "src"
            work_dir.mkdir()
            src_root.mkdir()
            _create_minimal_root_tree(root_tree)
            _create_config_bundle(bundle_dir, GNOME_FIXTURE)

            env = os.environ.copy()
            env.update(
                {
                    "SUDO": "/usr/bin/env",
                    "REPROOS_CONFIG_BUNDLE_DIR": str(bundle_dir),
                    "REPROOS_WORK_DIR": str(work_dir),
                    "REPROOS_SOURCE_RECIPES_ROOT": str(src_root),
                    "REPROOS_TARGET_SOURCE_RECIPES_ROOT": "/opt/repro/reprobuild-packages/packages/source",
                }
            )
            proc = subprocess.run(
                ["bash", str(CONFIGURE_ROOT_SH), str(root_tree)],
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(
                proc.returncode,
                0,
                f"configure-installed-root.sh (gnome) failed:\nstdout={proc.stdout}\nstderr={proc.stderr}",
            )

            # 1. gdm user & group created
            self.assertIn("gdm:x:120:120:", (root_tree / "etc/passwd").read_text())
            self.assertIn("gdm:x:120:", (root_tree / "etc/group").read_text())
            self.assertIn("gdm:!:", (root_tree / "etc/shadow").read_text())
            self.assertIn("gdm:!::", (root_tree / "etc/gshadow").read_text())
            self.assertTrue((root_tree / "var/lib/gdm").is_dir())

            # 2. /etc/dbus-1/system.d/gdm.conf MUST NOT be deleted
            self.assertTrue(
                (root_tree / "etc/dbus-1/system.d/gdm.conf").is_file(),
                "gdm.conf was deleted in DE=gnome mode",
            )

            # 3. /etc/gdm/custom.conf
            gdm_conf = (root_tree / "etc/gdm/custom.conf").read_text()
            self.assertIn("WaylandEnable=true", gdm_conf)
            self.assertIn("AutomaticLoginEnable=false", gdm_conf)
            self.assertIn("InitialSetupEnable=false", gdm_conf)

            # 4. PAM configs
            for pam_name in ["gdm-password", "gdm-autologin", "gdm-launch-environment"]:
                pam_file = root_tree / "etc/pam.d" / pam_name
                self.assertTrue(pam_file.is_file(), f"Missing {pam_name}")
                pam_text = pam_file.read_text()
                self.assertIn("#%PAM-1.0", pam_text)
                self.assertNotIn("@include", pam_text)

            # 5. dconf profiles and defaults
            self.assertIn("system-db:local", (root_tree / "etc/dconf/profile/user").read_text())
            self.assertIn("system-db:gdm", (root_tree / "etc/dconf/profile/gdm").read_text())
            dconf_local = (root_tree / "etc/dconf/db/local.d/00-reproos-gnome").read_text()
            for app_id in [
                "reproos-settings.desktop",
                "reproos-remix.desktop",
                "reproos-agent.desktop",
                "org.gnome.Console.desktop",
                "org.gnome.Nautilus.desktop",
            ]:
                self.assertIn(f"'{app_id}'", dconf_local)
            self.assertIn("disable-user-list=false", dconf_local)

            # 6. Wayland session & systemd units
            gnome_desktop = (root_tree / "usr/share/wayland-sessions/gnome.desktop").read_text()
            self.assertIn("Exec=/usr/bin/gnome-session", gnome_desktop)
            self.assertIn("DesktopNames=GNOME", gnome_desktop)

            gdm_svc = (root_tree / "usr/lib/systemd/system/gdm.service").read_text()
            self.assertIn("After=dbus.service systemd-user-sessions.service", gdm_svc)
            self.assertIn("Alias=display-manager.service", gdm_svc)
            self.assertEqual(
                os.readlink(root_tree / "etc/systemd/system/display-manager.service"),
                "/usr/lib/systemd/system/gdm.service",
            )
            self.assertEqual(
                os.readlink(
                    root_tree / "etc/systemd/system/graphical.target.wants/gdm.service"
                ),
                "/usr/lib/systemd/system/gdm.service",
            )
            self.assertFalse((root_tree / "etc/sddm.conf.d/00-autologin.conf").exists())

            # 7. ReproOS custom surface .desktop entries & icons
            for app in ["reproos-settings", "reproos-remix", "reproos-agent"]:
                self.assertTrue(
                    (root_tree / "usr/share/applications" / f"{app}.desktop").is_file()
                )
                self.assertTrue(
                    (
                        root_tree
                        / "usr/share/icons/hicolor/scalable/apps"
                        / f"{app}.svg"
                    ).is_file()
                )

    def test_configure_installed_root_preserves_sway_sddm_behavior(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            td_path = Path(td)
            root_tree = td_path / "root"
            bundle_dir = td_path / "bundle"
            work_dir = td_path / "work"
            src_root = td_path / "src"
            work_dir.mkdir()
            src_root.mkdir()
            _create_minimal_root_tree(root_tree)
            _create_config_bundle(bundle_dir, SWAY_FIXTURE)

            env = os.environ.copy()
            env.update(
                {
                    "SUDO": "/usr/bin/env",
                    "REPROOS_CONFIG_BUNDLE_DIR": str(bundle_dir),
                    "REPROOS_WORK_DIR": str(work_dir),
                    "REPROOS_SOURCE_RECIPES_ROOT": str(src_root),
                    "REPROOS_TARGET_SOURCE_RECIPES_ROOT": "/opt/repro/reprobuild-packages/packages/source",
                }
            )
            proc = subprocess.run(
                ["bash", str(CONFIGURE_ROOT_SH), str(root_tree)],
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(
                proc.returncode,
                0,
                f"configure-installed-root.sh (sway) failed:\nstdout={proc.stdout}\nstderr={proc.stderr}",
            )

            # Sway preserves SDDM wiring and removes Debian gdm.conf
            self.assertEqual(
                os.readlink(root_tree / "etc/systemd/system/display-manager.service"),
                "/usr/lib/systemd/system/sddm.service",
            )
            self.assertIn(
                "Session=sway",
                (root_tree / "etc/sddm.conf.d/00-autologin.conf").read_text(),
            )
            self.assertFalse((root_tree / "etc/dbus-1/system.d/gdm.conf").exists())
            self.assertNotIn("gdm:", (root_tree / "etc/passwd").read_text())

    def test_stage_de_rootfs_gnome_assets_staging(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            stage_dir = Path(td) / "stage"
            mirror_root = stage_dir / "opt/repro/reprobuild-packages/packages/source"
            apps_dir = Path(td) / "reproos-apps"
            apps_dir.mkdir(parents=True)

            # Synthetic from-source GNOME 47 install mirrors
            _make_executable(mirror_root / "gdm/.repro/output/install/usr/sbin/gdm")
            _make_executable(
                mirror_root / "gdm/.repro/output/install/usr/libexec/gdm-session-worker"
            )
            (
                mirror_root
                / "gdm/.repro/output/install/usr/lib/systemd/system"
            ).mkdir(parents=True)
            (
                mirror_root
                / "gdm/.repro/output/install/usr/lib/systemd/system/gdm.service"
            ).write_text("[Unit]\nDescription=GDM\n", encoding="utf-8")
            (mirror_root / "gdm/.repro/output/install/usr/share/gdm").mkdir(
                parents=True
            )
            (
                mirror_root
                / "gdm/.repro/output/install/usr/share/gdm/greeter-dconf-defaults"
            ).write_text("greeter", encoding="utf-8")
            (
                mirror_root / "gdm/.repro/output/install/usr/share/dbus-1/system.d"
            ).mkdir(parents=True)
            (
                mirror_root
                / "gdm/.repro/output/install/usr/share/dbus-1/system.d/gdm.conf"
            ).write_text("<busconfig/>", encoding="utf-8")

            _make_executable(
                mirror_root / "gnome-shell/.repro/output/install/usr/bin/gnome-shell"
            )
            (
                mirror_root / "gnome-shell/.repro/output/install/usr/share/gnome-shell"
            ).mkdir(parents=True)
            (
                mirror_root
                / "gnome-shell/.repro/output/install/usr/share/gnome-shell/gnome-shell-theme.gresource"
            ).write_bytes(b"GVariant")
            (
                mirror_root / "gnome-shell/.repro/output/install/usr/lib/gnome-shell"
            ).mkdir(parents=True)
            (
                mirror_root
                / "gnome-shell/.repro/output/install/usr/lib/gnome-shell/Shell-15.typelib"
            ).write_bytes(b"GOBJ")

            _make_executable(
                mirror_root / "gnome-session/.repro/output/install/usr/bin/gnome-session"
            )
            _make_executable(
                mirror_root / "mutter/.repro/output/install/usr/bin/mutter"
            )
            (
                mirror_root / "mutter/.repro/output/install/usr/lib/mutter-15"
            ).mkdir(parents=True)
            (
                mirror_root
                / "mutter/.repro/output/install/usr/lib/mutter-15/Meta-15.typelib"
            ).write_bytes(b"GOBJ")

            (
                mirror_root
                / "gtk4/.repro/output/install/usr/lib/girepository-1.0"
            ).mkdir(parents=True)
            (
                mirror_root
                / "gtk4/.repro/output/install/usr/lib/girepository-1.0/Gtk-4.0.typelib"
            ).write_bytes(b"GOBJ")

            (
                mirror_root
                / "gsettings-desktop-schemas/.repro/output/install/usr/share/glib-2.0/schemas"
            ).mkdir(parents=True)
            (
                mirror_root
                / "gsettings-desktop-schemas/.repro/output/install/usr/share/glib-2.0/schemas/org.gnome.desktop.interface.gschema.xml"
            ).write_text(
                '<?xml version="1.0" encoding="UTF-8"?>\n'
                '<schemalist>\n'
                '  <schema id="org.gnome.desktop.interface" path="/org/gnome/desktop/interface/">\n'
                '    <key name="color-scheme" type="s">\n'
                '      <default>\'default\'</default>\n'
                '    </key>\n'
                '  </schema>\n'
                '</schemalist>\n',
                encoding="utf-8",
            )

            _make_executable(
                mirror_root / "gnome-console/.repro/output/install/usr/bin/kgx"
            )
            _make_executable(
                mirror_root / "nautilus/.repro/output/install/usr/bin/nautilus"
            )
            _make_executable(
                mirror_root / "dconf/.repro/output/install/usr/bin/dconf"
            )
            _make_executable(
                mirror_root
                / "gnome-settings-daemon/.repro/output/install/usr/libexec/gsd-color"
            )

            # ReproOS desktop app binaries/entries
            for app in ["reproos-settings", "reproos-remix", "reproos-agent"]:
                _make_executable(apps_dir / app)
                (apps_dir / f"{app}.desktop").write_text(
                    f"[Desktop Entry]\nName={app}\nExec=/usr/bin/{app}\n",
                    encoding="utf-8",
                )

            env = os.environ.copy()
            env.update(
                {
                    "REPROOS_STAGE_GNOME_ONLY": "1",
                    "REPROOS_GNOME_MIRROR_ROOT": str(mirror_root),
                    "REPROOS_DESKTOP_APPS_DIR": str(apps_dir),
                }
            )
            proc = subprocess.run(
                ["bash", str(STAGE_DE_ROOTFS_SH), str(stage_dir)],
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(
                proc.returncode,
                0,
                f"stage-de-rootfs.sh GNOME staging failed:\nstdout={proc.stdout}\nstderr={proc.stderr}",
            )

            # Verify staged binaries, libexec, typelibs, schemas, greeter, shell bundles, and apps
            for bin_name in ["gdm", "gnome-shell", "gnome-session", "mutter", "kgx", "nautilus", "dconf"]:
                self.assertTrue(
                    (stage_dir / "usr/bin" / bin_name).is_symlink(),
                    f"Missing /usr/bin/{bin_name}",
                )
            self.assertTrue((stage_dir / "usr/libexec/gdm-session-worker").is_symlink())
            self.assertTrue((stage_dir / "usr/libexec/gsd-color").is_symlink())
            self.assertTrue(
                (stage_dir / "usr/lib/girepository-1.0/Gtk-4.0.typelib").is_symlink()
            )
            self.assertTrue((stage_dir / "usr/lib/mutter-15").is_symlink())
            self.assertTrue((stage_dir / "usr/lib/gnome-shell").is_symlink())
            self.assertTrue(
                (
                    stage_dir
                    / "usr/share/glib-2.0/schemas/org.gnome.desktop.interface.gschema.xml"
                ).is_file()
            )
            if shutil.which("glib-compile-schemas"):
                self.assertTrue(
                    (stage_dir / "usr/share/glib-2.0/schemas/gschemas.compiled").is_file()
                )
            self.assertTrue((stage_dir / "usr/share/gdm").is_symlink())
            self.assertTrue((stage_dir / "usr/lib/systemd/system/gdm.service").is_file())
            self.assertTrue((stage_dir / "usr/share/dbus-1/system.d/gdm.conf").is_file())
            self.assertTrue(
                (
                    stage_dir
                    / "usr/share/gnome-shell/gnome-shell-theme.gresource"
                ).is_file()
            )
            for app in ["reproos-settings", "reproos-remix", "reproos-agent"]:
                self.assertTrue((stage_dir / "usr/bin" / app).is_file())
                self.assertTrue(
                    (stage_dir / "usr/share/applications" / f"{app}.desktop").is_file()
                )


    def test_configure_installed_root_gnome_optional_autologin(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            td_path = Path(td)
            root_tree = td_path / "root"
            bundle_dir = td_path / "bundle"
            work_dir = td_path / "work"
            src_root = td_path / "src"
            work_dir.mkdir()
            src_root.mkdir()
            _create_minimal_root_tree(root_tree)
            _create_config_bundle(bundle_dir, GNOME_FIXTURE)

            env = os.environ.copy()
            env.update(
                {
                    "SUDO": "/usr/bin/env",
                    "REPROOS_CONFIG_BUNDLE_DIR": str(bundle_dir),
                    "REPROOS_WORK_DIR": str(work_dir),
                    "REPROOS_SOURCE_RECIPES_ROOT": str(src_root),
                    "REPROOS_TARGET_SOURCE_RECIPES_ROOT": "/opt/repro/reprobuild-packages/packages/source",
                    "REPROOS_GDM_AUTOLOGIN": "true",
                }
            )
            proc = subprocess.run(
                ["bash", str(CONFIGURE_ROOT_SH), str(root_tree)],
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(proc.returncode, 0, f"{proc.stdout}\n{proc.stderr}")
            gdm_conf = (root_tree / "etc/gdm/custom.conf").read_text()
            self.assertIn("WaylandEnable=true", gdm_conf)
            self.assertIn("AutomaticLoginEnable=true", gdm_conf)
            self.assertIn("AutomaticLogin=repro", gdm_conf)


if __name__ == "__main__":
    unittest.main()
