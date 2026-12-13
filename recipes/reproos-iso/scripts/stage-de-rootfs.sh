#!/usr/bin/env bash
# M9.R.25.2 — stage the DE-rootfs union for the reproos-iso payload.
#
# Architectural model (revised M9.R.25): the staging mirror is
# Nix-style — every from-source install-mirror is preserved on the
# live ISO at the SAME absolute path the recipe baked into its
# binaries' DT_RUNPATH at install time.  No path rewriting, no RPATH
# stripping, no apt-installed Debian DE fallback.
#
# This is the same trick Nix uses: `/nix/store/<hash>-pkg/lib` exists
# verbatim on every machine that consumes the package, so the
# dynamic loader finds every dep at the embedded absolute path.
# Reprobuild's equivalent path is
# `/opt/repro/reprobuild-packages/packages/source/<pkg>/.repro/output/
#   install/usr/{lib,lib64,bin,...}` — already the on-disk layout the
# M9.R.14f `m9r14fEmitRpathPatchScript` embedded into every ELF.
#
# Sources mirrored onto the ISO:
#
#   1. Every `recipes/packages/source/<pkg>/.repro/output/install/`
#      tree that holds at least one regular file.  Currently 114 of
#      154 source recipes meet this bar (M9.R.25.1 inventory).
#
#   2. The nix-store closure referenced by from-source RPATHs.
#      The `m9r14fEmitRpathPatchScript` keeps nix-stub deps (glibc,
#      gcc-lib, qt6-* in the reproos-installer chain, etc) on rpath
#      via the `LD_LIBRARY_PATH` reflection mechanism.  Those
#      `/nix/store/<hash>-<pkg>/lib` paths must exist on the ISO for
#      the loader to resolve them.  The script walks every ELF's
#      rpath, collects unique `/nix/store/<hash>-*` prefixes, and
#      mirrors each one verbatim onto the staged tree.
#
#   3. The PT_INTERP nix-store dir(s).  Every from-source ELF's
#      kernel-loader interpreter is a nix-store path; the kernel
#      needs that path to exist or `execve(2)` fails with ENOENT
#      before ld.so even runs.
#
# Output layout (squashfs root):
#
#   /opt/repro/reprobuild-packages/packages/source/<pkg>/.repro/output/
#     install/usr/{bin,lib,lib64,share,...}        # from-source mirror
#   /nix/store/<hash>-<pkg>/{lib,bin,...}          # nix-store closure
#   /usr/bin/sway -> /opt/.../sway/.../usr/bin/sway
#   /usr/bin/kwin_wayland -> /opt/.../kwin/.../usr/bin/kwin_wayland
#   /usr/bin/mutter -> /opt/.../mutter/.../usr/bin/mutter
#   /usr/bin/plasmashell -> /opt/.../plasma-workspace/.../usr/bin/plasmashell
#   /usr/bin/startplasma-wayland -> ...
#   /usr/bin/gnome-session -> /opt/.../gdm/.../usr/bin/gnome-session
#   /usr/bin/sddm -> /opt/.../sddm/.../usr/bin/sddm
#   /usr/share/wayland-sessions/*.desktop          # session definitions
#   /etc/systemd/system/default.target -> ...      # autologin wiring
#
# The `build-base-rootfs.sh` companion ships only deterministic FHS
# directories and machine-independent configuration. The kernel, modules,
# shell, core utilities, and desktop stack are supplied by source mirrors.
#
# Invocation (from the reproos-iso recipe directory — engine cwd):
#   bash scripts/stage-de-rootfs.sh <stage-dir>

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "usage: $0 <stage-dir>" >&2
  exit 64
fi
STAGE_DIR="$1"

# ---------------------------------------------------------------------------
# stage_gnome_runtime_assets <stage-dir> <src-mirror-root>
#
# Stages from-source GNOME 47 runtime binaries, libexec daemons, GI typelibs
# (girepository-1.0, mutter-15, gnome-shell), compiled GSettings schemas, GDM
# greeter assets, gnome-shell JS/gresource bundles, backgrounds, and ReproOS
# desktop app binaries/entries/icons into <stage-dir>.
#
# Safe on Sway-only closures: skips cleanly when no GNOME source mirrors are
# present in <src-mirror-root>.
# ---------------------------------------------------------------------------
stage_gnome_runtime_assets() {
  local stage_dir="$1"
  local mirror_root="$2"
  local apps_dir="${REPROOS_DESKTOP_APPS_DIR:-}"

  local gnome_recipes=(
    mutter
    gdm
    gnome-shell
    gnome-session
    gnome-settings-daemon
    gnome-desktop
    gtk4
    libadwaita
    gjs
    mozjs128
    dconf
    gsettings-desktop-schemas
    adwaita-icon-theme
    gnome-backgrounds
    vte
    gnome-console
    nautilus
    accountsservice
    polkit
    gcr
    graphene
    colord
    at-spi2-core
    evolution-data-server
    pipewire
    wireplumber
    dbus-broker
    xwayland
    upower
    geoclue
    libnotify
    tinysparql
    appstream
    gdk-pixbuf
    glib2
    fontconfig
  )

  local found_gnome=0
  local r
  for r in mutter gdm gnome-shell gnome-session gnome-settings-daemon gsettings-desktop-schemas dconf; do
    if [ -d "$mirror_root/$r/.repro/output/install" ]; then
      found_gnome=1
      break
    fi
  done
  if [ "$found_gnome" -eq 0 ] && [ -z "$apps_dir" ]; then
    return 0
  fi

  mkdir -p \
    "$stage_dir/usr/bin" \
    "$stage_dir/usr/sbin" \
    "$stage_dir/usr/libexec" \
    "$stage_dir/usr/lib/girepository-1.0" \
    "$stage_dir/usr/lib/gio/modules" \
    "$stage_dir/usr/lib/gdk-pixbuf-2.0/2.10.0/loaders" \
    "$stage_dir/usr/lib/security" \
    "$stage_dir/usr/lib64/security" \
    "$stage_dir/usr/lib/systemd/system" \
    "$stage_dir/usr/lib/systemd/user" \
    "$stage_dir/usr/share/glib-2.0/schemas" \
    "$stage_dir/usr/share/applications" \
    "$stage_dir/usr/share/icons/hicolor" \
    "$stage_dir/usr/share/wayland-sessions" \
    "$stage_dir/usr/share/dbus-1/system.d" \
    "$stage_dir/usr/share/dbus-1/services" \
    "$stage_dir/usr/share/dbus-1/system-services" \
    "$stage_dir/usr/share/polkit-1/actions" \
    "$stage_dir/usr/share/polkit-1/rules.d" \
    "$stage_dir/etc/xdg/autostart" \
    "$stage_dir/etc/gdm"

  local link_target
  for r in "${gnome_recipes[@]}"; do
    local inst="$mirror_root/$r/.repro/output/install"
    [ -d "$inst" ] || continue

    # Binaries under usr/bin, usr/sbin, usr/libexec
    local sub f name
    for sub in bin sbin libexec; do
      if [ -d "$inst/usr/$sub" ]; then
        for f in "$inst/usr/$sub"/*; do
          [ -e "$f" ] || continue
          name="$(basename "$f")"
          link_target="${f#$stage_dir}"
          ln -sfn "$link_target" "$stage_dir/usr/$sub/$name"
        done
      fi
    done

    # Also expose gdm in /usr/bin/gdm if upstream installed it only under /usr/sbin/gdm
    if [ "$r" = "gdm" ] && [ -e "$inst/usr/sbin/gdm" ] && [ ! -e "$stage_dir/usr/bin/gdm" ]; then
      ln -sfn "${inst#$stage_dir}/usr/sbin/gdm" "$stage_dir/usr/bin/gdm"
    fi

    # Private mutter-15 and gnome-shell typelib/lib directories + direct /usr/lib
    # symlinks so GI typelibs referencing /usr/lib/libmutter-15.so.0 resolve cleanly.
    if [ "$r" = "mutter" ] && [ -d "$inst/usr/lib/mutter-15" ]; then
      ln -sfn "${inst#$stage_dir}/usr/lib/mutter-15" "$stage_dir/usr/lib/mutter-15"
      for f in "$inst/usr/lib"/libmutter-*.so* "$inst/usr/lib/mutter-15"/*.so*; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        ln -sfn "${f#$stage_dir}" "$stage_dir/usr/lib/$(basename "$f")"
      done
    fi
    if [ "$r" = "gnome-shell" ] && [ -d "$inst/usr/lib/gnome-shell" ]; then
      ln -sfn "${inst#$stage_dir}/usr/lib/gnome-shell" "$stage_dir/usr/lib/gnome-shell"
      for f in "$inst/usr/lib/gnome-shell"/*.so*; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        ln -sfn "${f#$stage_dir}" "$stage_dir/usr/lib/$(basename "$f")"
      done
    fi

    # GDM greeter assets, PAM module, /etc/gdm scripts, systemd unit, and D-Bus policies
    if [ "$r" = "gdm" ]; then
      if [ -d "$inst/usr/share/gdm" ]; then
        rm -rf "$stage_dir/usr/share/gdm"
        ln -sfn "${inst#$stage_dir}/usr/share/gdm" "$stage_dir/usr/share/gdm"
      fi
      if [ -d "$inst/etc/gdm" ]; then
        cp -a "$inst/etc/gdm/." "$stage_dir/etc/gdm/"
      fi
      if [ -e "$inst/usr/lib/security/pam_gdm.so" ]; then
        ln -sfn "${inst#$stage_dir}/usr/lib/security/pam_gdm.so" "$stage_dir/usr/lib/security/pam_gdm.so"
        ln -sfn "${inst#$stage_dir}/usr/lib/security/pam_gdm.so" "$stage_dir/usr/lib64/security/pam_gdm.so"
      fi
      if [ -f "$inst/usr/lib/systemd/system/gdm.service" ]; then
        cp -f "$inst/usr/lib/systemd/system/gdm.service" \
          "$stage_dir/usr/lib/systemd/system/gdm.service"
      fi
      if [ -f "$inst/usr/share/dbus-1/system.d/gdm.conf" ]; then
        cp -f "$inst/usr/share/dbus-1/system.d/gdm.conf" \
          "$stage_dir/usr/share/dbus-1/system.d/gdm.conf"
      elif [ -f "$inst/etc/dbus-1/system.d/gdm.conf" ]; then
        cp -f "$inst/etc/dbus-1/system.d/gdm.conf" \
          "$stage_dir/usr/share/dbus-1/system.d/gdm.conf"
      fi
    fi

    # GNOME systemd system units (accounts-daemon, upower, colord, polkit, dbus-broker, etc.)
    if [ "$r" != "gdm" ] && [ -d "$inst/usr/lib/systemd/system" ]; then
      cp -an "$inst/usr/lib/systemd/system/." "$stage_dir/usr/lib/systemd/system/"
    fi

    # GNOME systemd user units (gnome-session, gnome-shell, gsd, pipewire, wireplumber, dconf, at-spi, eds)
    if [ -d "$inst/usr/lib/systemd/user" ]; then
      cp -a "$inst/usr/lib/systemd/user/." "$stage_dir/usr/lib/systemd/user/"
    fi

    # Desktop runtime data directories
    local share_sub
    for share_sub in \
      gnome-shell gnome-session gnome-background-properties backgrounds \
      xdg-desktop-portal pipewire wireplumber accountsservice iso-codes \
      gtk-4.0 nautilus localsearch3 metainfo; do
      if [ -d "$inst/usr/share/$share_sub" ]; then
        mkdir -p "$stage_dir/usr/share/$share_sub"
        cp -a "$inst/usr/share/$share_sub/." "$stage_dir/usr/share/$share_sub/"
      fi
    done
    if [ -d "$inst/etc/xdg/autostart" ]; then
      cp -a "$inst/etc/xdg/autostart/." "$stage_dir/etc/xdg/autostart/"
    fi

    # Desktop entries
    if [ -d "$inst/usr/share/applications" ]; then
      for f in "$inst/usr/share/applications"/*.desktop; do
        [ -e "$f" ] || continue
        cp -f "$f" "$stage_dir/usr/share/applications/$(basename "$f")"
      done
    fi

    # Merge hicolor icons (apps, status, etc.)
    if [ -d "$inst/usr/share/icons/hicolor" ]; then
      cp -a "$inst/usr/share/icons/hicolor/." "$stage_dir/usr/share/icons/hicolor/"
    fi
  done

  # Collect GI typelibs, GSettings schemas, GIO modules, GDK-Pixbuf loaders,
  # D-Bus policies/services, polkit policies, and dbus user units across ALL
  # staged source mirrors so transitive runtime providers (glib2-introspection,
  # gobject-introspection, pango, harfbuzz, gdk-pixbuf, libgweather, dbus, etc.)
  # are never missed.
  local pkg_dir inst libdir f name share_sub
  for pkg_dir in "$mirror_root"/*; do
    inst="$pkg_dir/.repro/output/install"
    [ -d "$inst" ] || continue

    for libdir in "$inst/usr/lib" "$inst/usr/lib64"; do
      if [ -d "$libdir" ]; then
        # Collect both top-level girepository-1.0 and nested */girepository-1.0
        # (e.g. gjs/girepository-1.0/GjsPrivate-1.0.typelib, gnome-shell/girepository-1.0/Shew-0.typelib).
        for tl_dir in "$libdir/girepository-1.0" "$libdir"/*/girepository-1.0; do
          [ -d "$tl_dir" ] || continue
          for f in "$tl_dir"/*.typelib; do
            [ -e "$f" ] || continue
            name="$(basename "$f")"
            ln -sfn "${f#$stage_dir}" "$stage_dir/usr/lib/girepository-1.0/$name"
          done
        done
      fi
      if [ -d "$libdir/gio/modules" ]; then
        for f in "$libdir/gio/modules"/*.so; do
          [ -e "$f" ] || continue
          name="$(basename "$f")"
          ln -sfn "${f#$stage_dir}" "$stage_dir/usr/lib/gio/modules/$name"
        done
      fi
      if [ -d "$libdir/gdk-pixbuf-2.0/2.10.0/loaders" ]; then
        for f in "$libdir/gdk-pixbuf-2.0/2.10.0/loaders"/*.so; do
          [ -e "$f" ] || continue
          name="$(basename "$f")"
          ln -sfn "${f#$stage_dir}" "$stage_dir/usr/lib/gdk-pixbuf-2.0/2.10.0/loaders/$name"
        done
      fi
    done

    if [ -d "$inst/usr/share/glib-2.0/schemas" ]; then
      for f in "$inst/usr/share/glib-2.0/schemas"/*.enums.xml \
               "$inst/usr/share/glib-2.0/schemas"/*.gschema.xml \
               "$inst/usr/share/glib-2.0/schemas"/*.gschema.override; do
        [ -e "$f" ] || continue
        cp -f "$f" "$stage_dir/usr/share/glib-2.0/schemas/$(basename "$f")"
      done
    fi

    for share_sub in dbus-1/system.d dbus-1/services dbus-1/system-services polkit-1/actions polkit-1/rules.d; do
      if [ -d "$inst/usr/share/$share_sub" ]; then
        cp -a "$inst/usr/share/$share_sub/." "$stage_dir/usr/share/$share_sub/"
      fi
    done
    if [ -d "$inst/etc/dbus-1/system.d" ]; then
      cp -a "$inst/etc/dbus-1/system.d/." "$stage_dir/usr/share/dbus-1/system.d/"
    fi

    # Stage freedesktop shared-mime-info database if mirrored (needed by gdk-pixbuf/GTK4/Nautilus)
    if [ -d "$inst/usr/share/mime" ]; then
      mkdir -p "$stage_dir/usr/share/mime"
      cp -a "$inst/usr/share/mime/." "$stage_dir/usr/share/mime/"
    fi

    # Expose non-conflicting package plugin/data subdirs under /usr/lib, /usr/libexec, /usr/share
    # (e.g. polkit-1, tinysparql-3.0, libgweather-4, gjs, pipewire-0.3, spa-0.2, wireplumber-0.5,
    # gnome-settings-daemon-*, evolution-data-server, gtk-4.0, libinput, etc.).
    if [ -d "$inst/usr/lib" ]; then
      for sub_d in "$inst/usr/lib"/*; do
        [ -d "$sub_d" ] || continue
        name="$(basename "$sub_d")"
        case "$name" in
          pkgconfig|cmake|python*|systemd|udev|gio|girepository-1.0|gdk-pixbuf-2.0|dri|vdpau|gconv|audit|bfd-plugins|ldscripts|tmpfiles.d|sysusers.d|environment.d|sysctl.d|modules-load.d|binfmt.d|security|locale|mutter-15|gnome-shell|pam.d|modules|firmware|os-release|xorg|grub|perl5|x86_64-linux-gnu)
            continue ;;
        esac
        if [ ! -e "$stage_dir/usr/lib/$name" ]; then
          ln -sfn "${sub_d#$stage_dir}" "$stage_dir/usr/lib/$name"
        fi
      done
    fi
    if [ -d "$inst/usr/libexec" ]; then
      for f in "$inst/usr/libexec"/*; do
        [ -e "$f" ] || continue
        name="$(basename "$f")"
        if [ ! -e "$stage_dir/usr/libexec/$name" ]; then
          ln -sfn "${f#$stage_dir}" "$stage_dir/usr/libexec/$name"
        fi
      done
    fi
    if [ -d "$inst/usr/share" ]; then
      for sub_d in "$inst/usr/share"/*; do
        [ -d "$sub_d" ] || continue
        name="$(basename "$sub_d")"
        case "$name" in
          man|doc|info|locale|gir-1.0|gtk-doc|aclocal|pkgconfig|cmake|bash-completion|zsh|fish|applications|icons|dbus-1|glib-2.0|polkit-1|wayland-sessions|xsessions|gnome-session|xdg-desktop-portal|backgrounds|fonts|fontconfig|metainfo|appdata|mime|pixmaps|sounds|themes|thumbnailers|GConf|gdm|X11|reproos|zoneinfo|sddm|grub|keymaps|factory)
            continue ;;
        esac
        if [ ! -e "$stage_dir/usr/share/$name" ]; then
          ln -sfn "${sub_d#$stage_dir}" "$stage_dir/usr/share/$name"
        fi
      done
    fi
  done

  # If mesa ships non-glvnd libEGL.so.1 directly (no glvnd/egl_vendor.d), remove
  # libglvnd's stub libEGL/libGLESv2 dispatchers from the staged mirror so mesa
  # is resolved cleanly by ldconfig and gnome-shell/mutter GBM EGL init succeeds.
  if [ -e "$mirror_root/mesa/.repro/output/install/usr/lib/libEGL.so.1" ] &&      [ ! -d "$mirror_root/mesa/.repro/output/install/usr/share/glvnd/egl_vendor.d" ] &&      [ -d "$mirror_root/libglvnd/.repro/output/install/usr/lib" ]; then
    rm -f "$mirror_root/libglvnd/.repro/output/install/usr/lib"/libEGL.so*           "$mirror_root/libglvnd/.repro/output/install/usr/lib"/libGLESv2.so*
  fi

  # Also stage dbus user units if dbus is mirrored (required for systemd --user session bus)
  if [ -d "$mirror_root/dbus/.repro/output/install/usr/lib/systemd/user" ]; then
    cp -a "$mirror_root/dbus/.repro/output/install/usr/lib/systemd/user/." "$stage_dir/usr/lib/systemd/user/"
  fi

  # Ensure hicolor icon theme has a valid index.theme so GTK4/GNOME Shell discover icons
  if [ ! -f "$stage_dir/usr/share/icons/hicolor/index.theme" ]; then
    cat > "$stage_dir/usr/share/icons/hicolor/index.theme" <<'HICOLOR_EOF'
[Icon Theme]
Name=Hicolor
Comment=Fallback icon theme
Directories=16x16/apps,16x16@2/apps,24x24/apps,32x32/apps,32x32@2/apps,48x48/apps,64x64/apps,128x128/apps,128x128@2/apps,256x256/apps,256x256@2/apps,512x512/apps,512x512@2/apps,1024x1024/apps,scalable/apps,symbolic/apps,16x16/status,48x48/status,scalable/status

[16x16/apps]
Size=16
Context=Applications
Type=Threshold

[24x24/apps]
Size=24
Context=Applications
Type=Threshold

[32x32/apps]
Size=32
Context=Applications
Type=Threshold

[48x48/apps]
Size=48
Context=Applications
Type=Threshold

[64x64/apps]
Size=64
Context=Applications
Type=Threshold

[128x128/apps]
Size=128
Context=Applications
Type=Threshold

[256x256/apps]
Size=256
Context=Applications
Type=Threshold

[512x512/apps]
Size=512
Context=Applications
Type=Threshold

[1024x1024/apps]
Size=1024
Context=Applications
Type=Threshold

[16x16@2/apps]
Size=16
Scale=2
Context=Applications
Type=Threshold

[32x32@2/apps]
Size=32
Scale=2
Context=Applications
Type=Threshold

[128x128@2/apps]
Size=128
Scale=2
Context=Applications
Type=Threshold

[256x256@2/apps]
Size=256
Scale=2
Context=Applications
Type=Threshold

[512x512@2/apps]
Size=512
Scale=2
Context=Applications
Type=Threshold

[scalable/apps]
MinSize=1
Size=128
MaxSize=256
Context=Applications
Type=Scalable

[symbolic/apps]
MinSize=8
Size=16
MaxSize=512
Context=Applications
Type=Scalable

[16x16/status]
Size=16
Context=Status
Type=Threshold

[48x48/status]
Size=48
Context=Status
Type=Threshold

[scalable/status]
MinSize=1
Size=48
MaxSize=256
Context=Status
Type=Scalable
HICOLOR_EOF
  fi

  # Compile merged GSettings schemas into gschemas.compiled
  local schema_compiler=""
  local schema_ldpath=""
  if command -v glib-compile-schemas >/dev/null 2>&1; then
    schema_compiler="$(command -v glib-compile-schemas)"
  elif [ -x "$mirror_root/glib2/.repro/output/install/usr/bin/glib-compile-schemas" ]; then
    schema_compiler="$mirror_root/glib2/.repro/output/install/usr/bin/glib-compile-schemas"
    schema_ldpath="$mirror_root/glib2/.repro/output/install/usr/lib:$mirror_root/pcre2/.repro/output/install/usr/lib:$mirror_root/libffi/.repro/output/install/usr/lib:$mirror_root/zlib/.repro/output/install/usr/lib"
  fi
  if [ -n "$schema_compiler" ] && ls "$stage_dir/usr/share/glib-2.0/schemas"/*.gschema.xml >/dev/null 2>&1; then
    if [ -n "$schema_ldpath" ]; then
      LD_LIBRARY_PATH="$schema_ldpath${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
        "$schema_compiler" "$stage_dir/usr/share/glib-2.0/schemas" || true
    else
      "$schema_compiler" "$stage_dir/usr/share/glib-2.0/schemas"
    fi
  fi

  # Stage ReproOS custom desktop app binaries/entries/icons/fonts if provided
  local app_name
  for app_name in reproos-settings reproos-remix reproos-agent; do
    if [ -d "$mirror_root/$app_name/.repro/output/install" ]; then
      local ainst="$mirror_root/$app_name/.repro/output/install"
      if [ -e "$ainst/usr/bin/$app_name" ]; then
        ln -sfn "${ainst#$stage_dir}/usr/bin/$app_name" "$stage_dir/usr/bin/$app_name"
      fi
      if [ -f "$ainst/usr/share/applications/${app_name}.desktop" ]; then
        cp -f "$ainst/usr/share/applications/${app_name}.desktop" \
          "$stage_dir/usr/share/applications/${app_name}.desktop"
      fi
      if [ -d "$ainst/usr/share/icons/hicolor" ]; then
        cp -a "$ainst/usr/share/icons/hicolor/." "$stage_dir/usr/share/icons/hicolor/"
      fi
    elif [ -n "$apps_dir" ] && [ -x "$apps_dir/bin/$app_name" ]; then
      install -m 0755 "$apps_dir/bin/$app_name" "$stage_dir/usr/bin/$app_name"
      if [ -f "$apps_dir/share/applications/${app_name}.desktop" ]; then
        install -m 0644 "$apps_dir/share/applications/${app_name}.desktop" \
          "$stage_dir/usr/share/applications/${app_name}.desktop"
      fi
      if [ -d "$apps_dir/share/icons/hicolor" ]; then
        cp -a "$apps_dir/share/icons/hicolor/." "$stage_dir/usr/share/icons/hicolor/"
      fi
    elif [ -n "$apps_dir" ] && [ -x "$apps_dir/$app_name" ]; then
      install -m 0755 "$apps_dir/$app_name" "$stage_dir/usr/bin/$app_name"
      if [ -f "$apps_dir/${app_name}.desktop" ]; then
        install -m 0644 "$apps_dir/${app_name}.desktop" \
          "$stage_dir/usr/share/applications/${app_name}.desktop"
      fi
    fi
  done
  if [ -n "$apps_dir" ] && [ -d "$apps_dir/share/fonts" ]; then
    mkdir -p "$stage_dir/usr/share/fonts/reproos"
    cp -a "$apps_dir/share/fonts/." "$stage_dir/usr/share/fonts/reproos/"
  fi
  if [ -n "$apps_dir" ] && [ -d "$apps_dir/share/backgrounds" ]; then
    mkdir -p "$stage_dir/usr/share/backgrounds"
    cp -a "$apps_dir/share/backgrounds/." "$stage_dir/usr/share/backgrounds/"
  fi

  # Rewrite any build-host absolute paths baked into staged systemd units,
  # D-Bus service files, and XDG desktop/autostart files so exec paths point to /usr.
  python3 - "$stage_dir" <<'REWRITE_PATHS_PY'
import pathlib, re, sys
root = pathlib.Path(sys.argv[1])
patterns = [
    re.compile(r"/[^\s\"'=]+/packages/source/[^/\s\"'=]+/\.repro/output/install/usr"),
    re.compile(r"/[^\s\"'=]+/packages/source/[^/\s\"'=]+/build/out/usr"),
    re.compile(r"/build/out/usr"),
]
for rel in [
    "usr/lib/systemd/user",
    "usr/lib/systemd/system",
    "usr/share/dbus-1/services",
    "usr/share/dbus-1/system-services",
    "etc/xdg/autostart",
    "usr/share/applications",
]:
    d = root / rel
    if not d.is_dir():
        continue
    for f in d.iterdir():
        if not f.is_file() or f.is_symlink():
            continue
        try:
            text = f.read_text()
        except Exception:
            continue
        updated = text
        for pat in patterns:
            updated = pat.sub("/usr", updated)
        if updated != text:
            f.write_text(updated)
REWRITE_PATHS_PY

  echo "[stage-de-rootfs] staged GNOME 47 runtime assets into $stage_dir"
}

if [ "${REPROOS_STAGE_GNOME_ONLY:-0}" = "1" ]; then
  _gnome_mirror_root="${REPROOS_GNOME_MIRROR_ROOT:-$STAGE_DIR/opt/repro/reprobuild-packages/packages/source}"
  stage_gnome_runtime_assets "$STAGE_DIR" "$_gnome_mirror_root"
  exit 0
fi

# A Linux rootfs can contain paths that differ only by case. Ncurses terminfo,
# for example, has both `a/` and `A/` buckets. Detect an incompatible host
# filesystem before spending minutes copying the source package closure.
case_probe_dir="$STAGE_DIR/.repro-case-sensitivity-probe"
rm -rf "$case_probe_dir"
mkdir -p "$case_probe_dir"
: >"$case_probe_dir/lower"
: >"$case_probe_dir/LOWER"
case_probe_lower_inode="$(stat -c %i "$case_probe_dir/lower")"
case_probe_upper_inode="$(stat -c %i "$case_probe_dir/LOWER")"
rm -rf "$case_probe_dir"
if [ "$case_probe_lower_inode" = "$case_probe_upper_inode" ]; then
  echo "[stage-de-rootfs] stage filesystem is case-insensitive: $STAGE_DIR" >&2
  echo "[stage-de-rootfs] use a Linux filesystem or enable per-directory case sensitivity before building" >&2
  exit 73
fi

# The engine sets cwd to the recipe dir; the repo root is two levels up.
REPO_ROOT="$(cd ../.. && pwd)"
REPROBUILD_PACKAGES_ROOT="${REPROBUILD_PACKAGES_ROOT:-$REPO_ROOT/../reprobuild-packages}"

mkdir -p "$STAGE_DIR/usr"

SCRIPT_DIR_SELF="$(cd "$(dirname "$0")" && pwd)"
REPRO_BASE_ROOTFS_DISABLE="${REPRO_BASE_ROOTFS_DISABLE:-0}"
if [ "$REPRO_BASE_ROOTFS_DISABLE" != "1" ]; then
  base_tar="$STAGE_DIR/../base-rootfs.tar.xz"
  echo "[stage-de-rootfs] building base userspace"
  SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-1735689600}" \
    bash "$SCRIPT_DIR_SELF/build-base-rootfs.sh" "$base_tar"
  echo "[stage-de-rootfs] extracting base userspace into $STAGE_DIR"
  xz_install_root="${REPRO_XZ_INSTALL_ROOT:-$REPRO_FROM_SOURCE_ROOT/xz/.repro/output/install}"
  xz_bin="$xz_install_root/usr/bin/xz"
  xz_lib_dir="$xz_install_root/usr/lib"
  if [ ! -x "$xz_bin" ] || [ ! -e "$xz_lib_dir/liblzma.so.5" ]; then
    echo "[stage-de-rootfs] source xz artifact is incomplete: $xz_install_root" >&2
    exit 66
  fi
  LD_LIBRARY_PATH="$xz_lib_dir${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
    "$xz_bin" -dc "$base_tar" | tar --same-permissions -C "$STAGE_DIR" -xf -
  rm -f "$base_tar"
fi

# ---------------------------------------------------------------------------
# Phase 1: mirror every built from-source install-mirror onto the ISO at a
# stable runtime path. The build may run below a private home directory, which
# system services cannot traverse and systemd sandboxing may hide entirely.
# normalize-source-runtime.sh rewrites every ELF to this image-owned path.
# ---------------------------------------------------------------------------

SRC_RECIPES_ROOT="${REPRO_FROM_SOURCE_ROOT:-$REPROBUILD_PACKAGES_ROOT/packages/source}"
if [ ! -d "$SRC_RECIPES_ROOT" ]; then
  echo "[stage-de-rootfs] source package catalog missing: $SRC_RECIPES_ROOT" >&2
  exit 65
fi
REPROOS_SOURCE_RECIPES="${REPROOS_SOURCE_RECIPES:-}"

source_recipe_selected() {
  recipe_name="$1"
  [ -z "$REPROOS_SOURCE_RECIPES" ] && return 0
  case " $REPROOS_SOURCE_RECIPES " in
    *" $recipe_name "*) return 0 ;;
    *) return 1 ;;
  esac
}

# Keep the source catalog location independent from the image runtime path.
# This makes images built from /root, /home, or a CI checkout identical and
# keeps the closure visible to DynamicUser/User= services and ProtectHome=
# sandboxes.
RUNTIME_SRC_RECIPES_ROOT="${REPRO_RUNTIME_SOURCE_ROOT:-/opt/repro/reprobuild-packages/packages/source}"
case "$RUNTIME_SRC_RECIPES_ROOT" in
  /*) ;;
  *)
    echo "[stage-de-rootfs] runtime source root must be absolute: $RUNTIME_SRC_RECIPES_ROOT" >&2
    exit 64
    ;;
esac
ISO_SRC_MIRROR_ROOT="$STAGE_DIR$RUNTIME_SRC_RECIPES_ROOT"
mkdir -p "$ISO_SRC_MIRROR_ROOT"

staged_recipes=0
staged_bytes=0
echo "[stage-de-rootfs] staging from-source install-mirrors at $SRC_RECIPES_ROOT"
for recipe_dir in "$SRC_RECIPES_ROOT"/*; do
  [ -d "$recipe_dir" ] || continue
  recipe_name="$(basename "$recipe_dir")"
  source_recipe_selected "$recipe_name" || continue
  install_dir="$recipe_dir/.repro/output/install"
  [ -d "$install_dir" ] || continue
  # Skip recipes whose install dir is empty (recipe is registered but
  # not yet built).  These contribute nothing and the warning is
  # already emitted by the source-tree inventory.
  if [ -z "$(find "$install_dir" -maxdepth 4 -type f -print -quit 2>/dev/null)" ]; then
    continue
  fi
  dst_dir="$ISO_SRC_MIRROR_ROOT/$recipe_name/.repro/output/install"
  mkdir -p "$(dirname "$dst_dir")"
  # cp -a preserves symlinks + permissions + timestamps.  We do NOT
  # dereference symlinks (no -L) so internal soname chains stay
  # symlinks rather than balloon into duplicate files.
  cp -a "$install_dir" "$dst_dir"
  staged_recipes=$((staged_recipes + 1))
done
echo "[stage-de-rootfs] staged $staged_recipes from-source install-mirrors"

# Source install trees occasionally contain absolute sibling links. Translate
# links rooted in the build catalog so they remain inside the stable image
# catalog after the copy. Other absolute links are audited after normalization.
rewritten_source_links=0
while IFS= read -r source_link; do
  source_target="$(readlink "$source_link")"
  case "$source_target" in
    "$SRC_RECIPES_ROOT"/*)
      runtime_target="$RUNTIME_SRC_RECIPES_ROOT${source_target#$SRC_RECIPES_ROOT}"
      ln -sfn "$runtime_target" "$source_link"
      rewritten_source_links=$((rewritten_source_links + 1))
      ;;
  esac
done < <(find "$ISO_SRC_MIRROR_ROOT" -type l -print 2>/dev/null | sort)
echo "[stage-de-rootfs] rewrote $rewritten_source_links build-root source links"

# Source-built packages use the ABI supplied by the glibc source
# recipe. Record its final rootfs path before computing the bootstrap closure:
# compatible Nix PT_INTERP entries are replaced with this loader during final
# staging and therefore must not pull a duplicate Nix glibc into the image.
SOURCE_GLIBC_INSTALL_ROOT="$ISO_SRC_MIRROR_ROOT/glibc/.repro/output/install"
SOURCE_GLIBC_LOADER_STAGED="$(find "$SOURCE_GLIBC_INSTALL_ROOT" -type f \
  -name 'ld-linux-x86-64.so.2' -print -quit 2>/dev/null)"
if [ -z "$SOURCE_GLIBC_LOADER_STAGED" ]; then
  echo "[stage-de-rootfs] required source glibc loader missing" >&2
  exit 67
fi
SOURCE_GLIBC_RUNTIME_DIR_STAGED="$(dirname "$SOURCE_GLIBC_LOADER_STAGED")"
if [ ! -e "$SOURCE_GLIBC_RUNTIME_DIR_STAGED/libc.so.6" ]; then
  echo "[stage-de-rootfs] source glibc loader has no matching libc.so.6" >&2
  exit 67
fi
SOURCE_GLIBC_LOADER_RUNNER="$(realpath -m "$SOURCE_GLIBC_LOADER_STAGED")"
SOURCE_GLIBC_RUNTIME_DIR_RUNNER="$(realpath -m "$SOURCE_GLIBC_RUNTIME_DIR_STAGED")"
SOURCE_GLIBC_LOADER="${SOURCE_GLIBC_LOADER_STAGED#$STAGE_DIR}"
SOURCE_GLIBC_RUNTIME_DIR="${SOURCE_GLIBC_RUNTIME_DIR_STAGED#$STAGE_DIR}"
# Cache substitutions intentionally materialize only the declared install
# artifact, not a producer's unpacked source tree. The GNU libc release string
# is embedded in libc.so.6, so derive the loader ABI version without executing
# an image-owned binary or reaching outside the package interface.
SOURCE_GLIBC_VERSION="$(grep -aoE 'release version [0-9]+\.[0-9]+' \
  "$SOURCE_GLIBC_RUNTIME_DIR_STAGED/libc.so.6" | \
  sed -nE 's/^release version ([0-9]+\.[0-9]+)$/\1/p' | head -n1)"
if [ -z "$SOURCE_GLIBC_VERSION" ]; then
  echo "[stage-de-rootfs] could not determine source glibc version" >&2
  exit 67
fi

patchelf_bin="$(command -v patchelf || true)"
if [ -z "$patchelf_bin" ]; then
  echo "[stage-de-rootfs] patchelf not in PATH; cannot stage source ELFs" >&2
  exit 70
fi

# Install the source glibc runtime at the conventional loader path as well as
# its mirrored recipe path. Some runtime helpers, notably systemd-executor,
# are copied into the FHS tree and retain /lib64 as their interpreter until
# the final normalization pass.
mkdir -p "$STAGE_DIR/usr/lib64"
_glibc_runtime_mirror="${SOURCE_GLIBC_RUNTIME_DIR_STAGED#$STAGE_DIR}"
for _glibc_entry in "$SOURCE_GLIBC_RUNTIME_DIR_STAGED"/*; do
  [ -e "$_glibc_entry" ] || [ -L "$_glibc_entry" ] || continue
  ln -sfn "../..${_glibc_runtime_mirror}/$(basename "$_glibc_entry")" "$STAGE_DIR/usr/lib64/$(basename "$_glibc_entry")"
done
SOURCE_GLIBC_LOADER="/lib64/$(basename "$SOURCE_GLIBC_LOADER_STAGED")"
SOURCE_GLIBC_RUNTIME_DIR="/lib64"
if [ ! -x "$STAGE_DIR$SOURCE_GLIBC_LOADER" ] || \
   [ ! -e "$STAGE_DIR$SOURCE_GLIBC_RUNTIME_DIR/libc.so.6" ]; then
  echo "[stage-de-rootfs] canonical source glibc runtime is incomplete" >&2
  exit 67
fi

# Qt and the display manager require a real UTF-8 locale, not merely a LANG
# value naming one. Generate it with the source-built glibc and upstream
# locale data so the image does not inherit the build host's locale archive.
SOURCE_GLIBC_LOCALEDEF="$SOURCE_GLIBC_INSTALL_ROOT/usr/bin/localedef"
SOURCE_GLIBC_LOCALEDATA="$SOURCE_GLIBC_INSTALL_ROOT/usr/share/i18n"
if [ ! -x "$SOURCE_GLIBC_LOCALEDEF" ] || \
   [ ! -f "$SOURCE_GLIBC_LOCALEDATA/locales/C" ] || \
   [ ! -f "$SOURCE_GLIBC_LOCALEDATA/charmaps/UTF-8.gz" ]; then
  echo "[stage-de-rootfs] required source glibc locale inputs missing" >&2
  exit 67
fi
mkdir -p "$STAGE_DIR/usr/lib/locale"
localedef_runner="$(realpath -m "$STAGE_DIR/tmp/reproos-localedef")"
mkdir -p "$(dirname "$localedef_runner")"
cp -a "$SOURCE_GLIBC_LOCALEDEF" "$localedef_runner"
"$patchelf_bin" --set-interpreter "$SOURCE_GLIBC_LOADER_RUNNER" \
  "$localedef_runner"
"$patchelf_bin" --force-rpath \
  --set-rpath "$SOURCE_GLIBC_RUNTIME_DIR_RUNNER" \
  "$localedef_runner"
I18NPATH="$SOURCE_GLIBC_LOCALEDATA" \
  "$localedef_runner" \
  --no-archive \
  --prefix="$STAGE_DIR" \
  -i C \
  -f UTF-8 \
  C.UTF-8
rm -f "$localedef_runner"
if [ ! -s "$STAGE_DIR/usr/lib/locale/C.utf8/LC_CTYPE" ] || \
   [ ! -s "$STAGE_DIR/usr/lib/locale/C.utf8/LC_MESSAGES/SYS_LC_MESSAGES" ]; then
  echo "[stage-de-rootfs] source glibc C.UTF-8 locale generation failed" >&2
  exit 67
fi

export SOURCE_GLIBC_VERSION
echo "[stage-de-rootfs] source glibc runtime: $SOURCE_GLIBC_RUNTIME_DIR"

# GCC's stage-one host compiler carries a pinned bootstrap sysroot so it can
# build the source glibc without depending on the target runtime. Repoint those
# bootstrap links inside the image mirror to the completed source glibc. The
# host package remains unchanged, while the bootable closure contains no Nix
# glibc payload and the staged compiler remains usable.
STAGED_GCC_PREFIX="$ISO_SRC_MIRROR_ROOT/gcc/.repro/output/install/usr"
gcc_bootstrap_links_rewritten=0
if [ -d "$STAGED_GCC_PREFIX" ]; then
  while IFS= read -r bootstrap_link; do
    bootstrap_target="$(readlink "$bootstrap_link")"
    case "$bootstrap_link" in
      */include/bootstrap-libc)
        source_replacement="$SOURCE_GLIBC_INSTALL_ROOT/usr/include"
        ;;
      *)
        bootstrap_name="$(basename "$bootstrap_target")"
        source_replacement="$(find "$SOURCE_GLIBC_INSTALL_ROOT" \
          \( -type f -o -type l \) -name "$bootstrap_name" \
          -print -quit 2>/dev/null)"
        # glibc 2.34 folded these libraries into libc and no longer installs
        # every unversioned development linker script. Preserve the bootstrap
        # compiler's -l aliases by pointing them at the source compatibility
        # SONAMEs.
        if [ -z "$source_replacement" ]; then
          case "$bootstrap_name" in
            libdl.so) bootstrap_compat_name=libdl.so.2 ;;
            libpthread.so) bootstrap_compat_name=libpthread.so.0 ;;
            librt.so) bootstrap_compat_name=librt.so.1 ;;
            libutil.so) bootstrap_compat_name=libutil.so.1 ;;
            *) bootstrap_compat_name= ;;
          esac
          if [ -n "$bootstrap_compat_name" ]; then
            source_replacement="$(find "$SOURCE_GLIBC_INSTALL_ROOT" \
              \( -type f -o -type l \) -name "$bootstrap_compat_name" \
              -print -quit 2>/dev/null)"
          fi
        fi
        ;;
    esac
    if [ -z "$source_replacement" ] || \
       { [ ! -e "$source_replacement" ] && [ ! -L "$source_replacement" ]; }; then
      echo "[stage-de-rootfs] source glibc replacement missing for GCC bootstrap link: $bootstrap_link -> $bootstrap_target" >&2
      exit 75
    fi
    ln -sfn "${source_replacement#$STAGE_DIR}" "$bootstrap_link"
    gcc_bootstrap_links_rewritten=$((gcc_bootstrap_links_rewritten + 1))
  done < <(
    find "$STAGED_GCC_PREFIX" -type l -lname '/nix/store/*glibc*' \
      -print 2>/dev/null | sort
  )
fi
echo "[stage-de-rootfs] repointed $gcc_bootstrap_links_rewritten GCC bootstrap links to source glibc"

# ---------------------------------------------------------------------------
# Phase 1b (M9.R.56.6): overlay every from-source recipe's ``etc/`` subtree
# onto the stage's ``/etc/``.  Every from-source recipe was built with
# ``--sysconfdir=/etc`` (default), so its binaries read runtime config
# from ``/etc/<pkg>/*.conf`` at boot.  But the install-mirror pattern
# writes those files to ``<install_dir>/etc/`` (i.e.
# /opt/repro/reprobuild/.../.repro/output/install/etc/), which is NOT
# ``/etc/`` on the installed rootfs.  Phase 1 mirrors the install-dir
# at its same-absolute-path location; Phase 1b overlays the ``etc/``
# subtree onto the FHS ``/etc/`` so from-source daemons find their
# config where their compile-time-baked path expects.
#
# Concrete example that blocked M9.R.56: dbus.service failed to start
# because ``/etc/dbus-1/system.conf`` was absent (from-source dbus
# installed it to ``/opt/repro/reprobuild/.../dbus/.repro/output/
# install/etc/dbus-1/system.conf`` but nothing copied that to
# ``/etc/dbus-1/`` on the installed rootfs).  Without dbus, SDDM
# cannot render its greeter.
#
# Overlay rule: cp -an (archive + no-clobber) so existing ``/etc/``
# files (rootfs skeleton config, live-ISO overlays we write later in
# this script) win over from-source defaults.  This makes the
# overlay additive-only, matching the ``pkg-config --variable=sysconfdir``
# discipline every mainstream distro follows.
# ---------------------------------------------------------------------------

etc_overlay_count=0
for recipe_dir in "$SRC_RECIPES_ROOT"/*; do
  [ -d "$recipe_dir" ] || continue
  recipe_name="$(basename "$recipe_dir")"
  source_recipe_selected "$recipe_name" || continue
  install_etc="$recipe_dir/.repro/output/install/etc"
  [ -d "$install_etc" ] || continue
  # Skip empty etc dirs.
  if [ -z "$(find "$install_etc" -mindepth 1 -maxdepth 4 -print -quit 2>/dev/null)" ]; then
    continue
  fi
  # cp -an: archive (preserve mode/ownership/symlinks/timestamps) + no-clobber
  # (don't overwrite files already present under $STAGE_DIR/etc).
  # -R is implicit in -a; -n makes it additive.  We copy directory-by-directory
  # rather than the whole install_etc/* to avoid clobbering the stage's own
  # /etc/systemd/system defaults we write later in this script.
  cp -an "$install_etc"/. "$STAGE_DIR/etc/" 2>/dev/null || \
    echo "[stage-de-rootfs] warning: $recipe_name etc/ overlay had errors (continuing)"
  etc_overlay_count=$((etc_overlay_count + 1))
done
echo "[stage-de-rootfs] overlaid etc/ subtrees from $etc_overlay_count from-source install-mirrors onto \$STAGE/etc"

# ---------------------------------------------------------------------------
# Phase 2: walk every staged ELF's RPATH + PT_INTERP, collect unique
# /nix/store/<hash>-<pkg>/ prefixes, and mirror each one onto the ISO
# verbatim.  This is the closure of nix-stub deps the from-source
# recipes reference via $LD_LIBRARY_PATH-reflected RPATH entries +
# the nix-shell glibc interpreter every nix-built ELF inherits.
# ---------------------------------------------------------------------------

# Discover candidate ELFs (from the staged mirror + the reproos-
# installer + repro CLI binaries we overlay later in this script).
# Collect nix-store prefixes from every ELF's RPATH + PT_INTERP.
# Using a temporary file as a poor-man's set; sort -u dedup at end.
nix_prefixes_file="$(mktemp -t reproos-iso-nix-prefixes-XXXXXX)"
trap 'rm -f "$nix_prefixes_file"' EXIT

is_compatible_bootstrap_glibc_interpreter() {
  local interp="$1"
  local bootstrap_version oldest_version
  if [[ "$interp" =~ ^/nix/store/[^/]+-glibc-([0-9]+\.[0-9]+)(-[^/]*)?/lib[^/]*/ld-linux[^/]*\.so ]]; then
    bootstrap_version="${BASH_REMATCH[1]}"
  else
    return 1
  fi
  oldest_version="$(printf '%s\n%s\n' \
    "$bootstrap_version" "$SOURCE_GLIBC_VERSION" | sort -V | head -n1)"
  [ "$oldest_version" = "$bootstrap_version" ]
}
export -f is_compatible_bootstrap_glibc_interpreter

extract_nix_prefixes_from_elf() {
  local elf="$1"
  local rp interp source_runtime_elf=0
  rp="$($patchelf_bin --print-rpath "$elf" 2>/dev/null || true)"
  interp="$($patchelf_bin --print-interpreter "$elf" 2>/dev/null || true)"
  case "$elf" in
    "$ISO_SRC_MIRROR_ROOT"/*/.repro/output/install/*|"$SOURCE_RUNTIME_INSTALLER_BIN")
      source_runtime_elf=1
      ;;
  esac
  # Split rp on ':' and emit each /nix/store/<hash>-<pkg>/ prefix.
  printf '%s\n' "$rp" | tr ':' '\n' | \
    sed -nE 's|^(/nix/store/[^/]+)(/.*)?$|\1|p'
  # Compatible bootstrap interpreters are normalized to SOURCE_GLIBC_LOADER
  # below, so retaining a duplicate glibc solely for PT_INTERP would be a
  # runtime fallback.
  if [ "$source_runtime_elf" = 1 ] && \
     is_compatible_bootstrap_glibc_interpreter "$interp"; then
    return
  fi
  printf '%s\n' "$interp" | sed -nE 's|^(/nix/store/[^/]+)(/.*)?$|\1|p'
}
SOURCE_RUNTIME_INSTALLER_BIN="${REPROOS_INSTALLER_BIN:-$REPO_ROOT/.repro/output/install/usr/bin/reproos-installer}"
SOURCE_RUNTIME_REPRO_BIN="${REPRO_CLI_BIN:-${REPROBUILD_SRC:-$REPO_ROOT/../reprobuild}/build/bin/repro}"
export ISO_SRC_MIRROR_ROOT SOURCE_RUNTIME_INSTALLER_BIN SOURCE_RUNTIME_REPRO_BIN
export -f extract_nix_prefixes_from_elf

# Walk the staged source mirror + the reproos-installer + repro CLI.
# The latter two get overlayed later in this script but we need their
# nix-store closure included BEFORE the overlay so the loader resolves
# correctly.
{
  find "$ISO_SRC_MIRROR_ROOT" -type f \
    \( -name '*.so' -o -name '*.so.*' -o -perm -u+x \) 2>/dev/null
  if [ -x "$SOURCE_RUNTIME_INSTALLER_BIN" ]; then
    echo "$SOURCE_RUNTIME_INSTALLER_BIN"
  fi
  if [ -x "$SOURCE_RUNTIME_REPRO_BIN" ]; then
    echo "$SOURCE_RUNTIME_REPRO_BIN"
  fi
} | while IFS= read -r elf; do
  # Cheap ELF-magic check before patchelf invocation.
  magic=""
  IFS= read -r -N 4 magic 2>/dev/null < "$elf" || true
  case "$magic" in
    $'\177ELF') extract_nix_prefixes_from_elf "$elf" ;;
  esac
done | sort -u > "$nix_prefixes_file"

# Expand split-output runtime propagation before copying any store
# prefixes. Reading the host prefixes here avoids depending on a later
# staged-tree iteration and ensures dev-only RPATH entries still bring
# along the output that owns the shared library.
propagation_iter=0
while :; do
  propagation_iter=$((propagation_iter + 1))
  propagated_prefixes_file="$(mktemp -t reproos-iso-nix-propagated-XXXXXX)"
  while IFS= read -r prefix; do
    [ -z "$prefix" ] && continue
    propagated="$prefix/nix-support/propagated-build-inputs"
    [ -f "$propagated" ] || continue
    tr '[:space:]' '\n' < "$propagated" | \
      sed -nE 's|^(/nix/store/[^/]+)(/.*)?$|\1|p'
  done < "$nix_prefixes_file" | sort -u > "$propagated_prefixes_file"
  to_add=$(comm -23 "$propagated_prefixes_file" "$nix_prefixes_file" 2>/dev/null || true)
  if [ -z "$to_add" ]; then
    rm -f "$propagated_prefixes_file"
    break
  fi
  cat "$nix_prefixes_file" "$propagated_prefixes_file" | sort -u > "$nix_prefixes_file.next"
  mv "$nix_prefixes_file.next" "$nix_prefixes_file"
  rm -f "$propagated_prefixes_file"
  if [ "$propagation_iter" -ge 10 ]; then
    echo "[stage-de-rootfs] propagated nix-store closure didn't converge" >&2
    exit 75
  fi
done

nix_closure_count=$(wc -l < "$nix_prefixes_file")
echo "[stage-de-rootfs] discovered $nix_closure_count unique /nix/store/ prefixes"

# Mirror each prefix verbatim.  We dereference symlinks AT the leaf
# level only via cp -a; nix-store contents are themselves symlink-
# heavy so cp -a preserves the topology.  Any single prefix is
# self-contained: nix-store sub-dirs don't link to outside the
# prefix.
mirrored_prefixes=0
while IFS= read -r prefix; do
  [ -z "$prefix" ] && continue
  [ -d "$prefix" ] || continue
  dst="$STAGE_DIR$prefix"
  if [ -e "$dst" ]; then
    # Idempotent: re-running the script should not re-copy.
    continue
  fi
  mkdir -p "$(dirname "$dst")"
  cp -a "$prefix" "$dst"
  mirrored_prefixes=$((mirrored_prefixes + 1))
done < "$nix_prefixes_file"
echo "[stage-de-rootfs] mirrored $mirrored_prefixes nix-store prefixes onto ISO"

# ---------------------------------------------------------------------------
# Phase 3: nix-store closure is one level deep — the prefixes we
# mirrored above themselves have RPATHs that reach OTHER nix-store
# prefixes.  Iterate to fixed point.
# ---------------------------------------------------------------------------

iter=0
while :; do
  iter=$((iter + 1))
  new_prefixes_file="$(mktemp -t reproos-iso-nix-prefixes-it-XXXXXX)"
  # Walk every ELF inside the freshly-mirrored nix-store dirs and
  # collect their RPATH/INTERP references.
  while IFS= read -r prefix; do
    [ -z "$prefix" ] && continue
    staged_prefix="$STAGE_DIR$prefix"
    [ -d "$staged_prefix" ] || continue
    find "$staged_prefix" -type f \
      \( -name '*.so' -o -name '*.so.*' -o -perm -u+x \) 2>/dev/null | \
      while IFS= read -r elf; do
        magic=""
        IFS= read -r -N 4 magic 2>/dev/null < "$elf" || true
        case "$magic" in
          $'\177ELF') extract_nix_prefixes_from_elf "$elf" ;;
        esac
      done
    # M9.R.29.19 — also walk symlink targets that point into
    # /nix/store. nix's multi-output gcc-lib library ships
    # libgcc_s.so.1 as a symlink into a SEPARATE store path
    # (gcc-X.Y.Z-libgcc), and the loader follows the symlink at
    # dlopen() time. Without this walk the closure missed every
    # gcc-libgcc output and plasmashell + kwin_wayland + sway
    # crashed at startup with 'cannot open shared object file:
    # libgcc_s.so.1'.
    # M9.R.29.19b — use find's -lname predicate to match symlinks
    # whose target is under /nix/store in ONE pass + -printf '%l'
    # to emit the target string directly, avoiding a per-symlink
    # shell fork (breeze-icons alone has 24k+ symlinks).
    find "$staged_prefix" -type l -lname '/nix/store/*' -printf '%l\n' 2>/dev/null | \
      sed -nE 's|^(/nix/store/[^/]+)(/.*)?$|\1|p'
    # Split Nix development outputs declare their runtime library
    # outputs through nix-support propagation manifests. Those paths
    # may not appear in an ELF RPATH when pkg-config points at the dev
    # output, but they are still part of the runtime closure.
    for propagated in "$staged_prefix/nix-support/propagated-build-inputs"; do
      [ -f "$propagated" ] || continue
      tr '[:space:]' '\n' < "$propagated" | \
        sed -nE 's|^(/nix/store/[^/]+)(/.*)?$|\1|p'
    done
  done < "$nix_prefixes_file" | sort -u > "$new_prefixes_file"

  # Filter out prefixes we already mirrored.
  to_mirror=$(comm -23 "$new_prefixes_file" "$nix_prefixes_file" 2>/dev/null || true)
  if [ -z "$to_mirror" ]; then
    rm -f "$new_prefixes_file"
    break
  fi
  added=0
  while IFS= read -r prefix; do
    [ -z "$prefix" ] && continue
    [ -d "$prefix" ] || continue
    dst="$STAGE_DIR$prefix"
    if [ -e "$dst" ]; then
      continue
    fi
    mkdir -p "$(dirname "$dst")"
    cp -a "$prefix" "$dst"
    added=$((added + 1))
  done <<< "$to_mirror"
  echo "[stage-de-rootfs] iteration $iter: mirrored $added new nix-store prefixes"
  # Union the new prefixes into the working set so the next iteration
  # walks them in turn.
  cat "$nix_prefixes_file" "$new_prefixes_file" | sort -u > "$nix_prefixes_file.next"
  mv "$nix_prefixes_file.next" "$nix_prefixes_file"
  rm -f "$new_prefixes_file"
  if [ "$iter" -ge 10 ]; then
    echo "[stage-de-rootfs] nix-store closure didn't converge in 10 iterations" >&2
    break
  fi
done

# ---------------------------------------------------------------------------
# Phase 4: user-facing entry-point symlinks under /usr/bin and
# /usr/share for the live ISO.  Sessions enumerate them at standard
# paths; SDDM/GDM/sway exec them directly.
# ---------------------------------------------------------------------------

mkdir -p "$STAGE_DIR/usr/bin"
mkdir -p "$STAGE_DIR/usr/share/wayland-sessions"

# Helper to symlink a DE entry-point.  The symlink target is the
# absolute mirrored install-mirror path (which IS the build-host path
# preserved via Phase 1) so it stays valid inside the squashfs root.
link_entry() {
  local recipe="$1"
  local binname="$2"
  local src="$ISO_SRC_MIRROR_ROOT/$recipe/.repro/output/install/usr/bin/$binname"
  # Strip $STAGE_DIR for the link target so the link is absolute
  # WITHIN the rootfs (i.e. resolves correctly after pivot_root).
  local link_target="${src#$STAGE_DIR}"
  if [ ! -e "$src" ]; then
    echo "[stage-de-rootfs] entry-point missing: $recipe/$binname (recipe not built; symlink skipped)" >&2
    return 0
  fi
  ln -sf "$link_target" "$STAGE_DIR/usr/bin/$binname"
}

# DE entry-points.  Each maps to one Wayland-session .desktop file
# below.
link_entry sway sway
link_entry sway swaymsg
link_entry sway swaybar
link_entry sway swaynag
link_entry qt6-declarative qml
link_entry kwin kwin_wayland
link_entry kwin kwin_wayland_wrapper
link_entry mutter mutter
link_entry sddm sddm
link_entry sddm sddm-greeter-qt6

# The live installer switches SDDM to the installed Sway session during first
# boot enrollment. Stage the same visible readiness surface as the direct image
# so the copied target root does not fall back to Sway's packaging example.
mkdir -p "$STAGE_DIR/etc/sway"
install -m 0644 \
  "$REPO_ROOT/recipes/reproos-image/scripts/reproos-sway.conf" \
  "$STAGE_DIR/etc/sway/config"
mkdir -p "$STAGE_DIR/usr/share/reproos"
install -m 0644 \
  "$REPO_ROOT/recipes/reproos-image/scripts/reproos-desktop.qml" \
  "$STAGE_DIR/usr/share/reproos/reproos-desktop.qml"
ln -sfn \
  /opt/repro/reprobuild-packages/packages/source/qt6-declarative/.repro/output/install/usr/qml \
  "$STAGE_DIR/usr/qml"

SDDM_INSTALL_ROOT="$ISO_SRC_MIRROR_ROOT/sddm/.repro/output/install"
if [ -z "${REPROOS_DE:-}" ] && [ -d "$ISO_SRC_MIRROR_ROOT/gdm/.repro/output/install" ] && [ ! -d "$SDDM_INSTALL_ROOT" ]; then
  REPROOS_DE=gnome
fi
if [ "${REPROOS_DE:-sway}" != "gnome" ] || [ -d "$SDDM_INSTALL_ROOT" ]; then
if [ ! -f "$SDDM_INSTALL_ROOT/usr/lib/systemd/system/sddm.service" ] || \
   [ ! -f "$SDDM_INSTALL_ROOT/usr/lib/sysusers.d/sddm.conf" ] || \
   [ ! -f "$SDDM_INSTALL_ROOT/usr/lib/tmpfiles.d/sddm.conf" ] || \
   [ ! -f "$SDDM_INSTALL_ROOT/usr/share/dbus-1/system.d/org.freedesktop.DisplayManager.conf" ] || \
   [ ! -x "$SDDM_INSTALL_ROOT/usr/libexec/sddm-helper" ] || \
   [ ! -x "$SDDM_INSTALL_ROOT/usr/libexec/sddm-helper-start-wayland" ] || \
   [ ! -x "$SDDM_INSTALL_ROOT/usr/libexec/sddm-helper-start-x11user" ] || \
   [ ! -x "$SDDM_INSTALL_ROOT/usr/share/sddm/scripts/wayland-session" ] || \
   [ ! -f "$SDDM_INSTALL_ROOT/etc/pam.d/sddm" ] || \
   [ ! -f "$SDDM_INSTALL_ROOT/etc/pam.d/sddm-autologin" ]; then
  echo "[stage-de-rootfs] required source SDDM runtime files missing" >&2
  exit 1
fi
mkdir -p "$STAGE_DIR/usr/lib/systemd/system" \
  "$STAGE_DIR/usr/libexec" \
  "$STAGE_DIR/usr/lib/sysusers.d" \
  "$STAGE_DIR/usr/lib/tmpfiles.d" \
  "$STAGE_DIR/usr/share/dbus-1/system.d" \
  "$STAGE_DIR/usr/share/sddm" \
  "$STAGE_DIR/etc/pam.d"
cp "$SDDM_INSTALL_ROOT/usr/lib/systemd/system/sddm.service" \
  "$STAGE_DIR/usr/lib/systemd/system/sddm.service"
cp "$SDDM_INSTALL_ROOT/usr/lib/sysusers.d/sddm.conf" \
  "$STAGE_DIR/usr/lib/sysusers.d/sddm.conf"
cp "$SDDM_INSTALL_ROOT/usr/lib/tmpfiles.d/sddm.conf" \
  "$STAGE_DIR/usr/lib/tmpfiles.d/sddm.conf"
cp "$SDDM_INSTALL_ROOT/usr/share/dbus-1/system.d/org.freedesktop.DisplayManager.conf" \
  "$STAGE_DIR/usr/share/dbus-1/system.d/org.freedesktop.DisplayManager.conf"
for sddm_helper in sddm-helper sddm-helper-start-wayland \
  sddm-helper-start-x11user; do
  ln -sfn "${SDDM_INSTALL_ROOT#$STAGE_DIR}/usr/libexec/$sddm_helper" \
    "$STAGE_DIR/usr/libexec/$sddm_helper"
done
cp -a "$SDDM_INSTALL_ROOT/usr/share/sddm/scripts" \
  "$STAGE_DIR/usr/share/sddm/scripts"
cp "$SDDM_INSTALL_ROOT/etc/pam.d/sddm" "$STAGE_DIR/etc/pam.d/sddm"
cp "$SDDM_INSTALL_ROOT/etc/pam.d/sddm-autologin" \
  "$STAGE_DIR/etc/pam.d/sddm-autologin"
cp "$SDDM_INSTALL_ROOT/etc/pam.d/sddm-greeter" \
  "$STAGE_DIR/etc/pam.d/sddm-greeter"
# Upstream Linux-PAM does not implement Debian's @include extension used by
# the packaged SDDM policy files. Keep the product policies explicit and use
# PAM's portable `include` control syntax for the shared source-built stack.
cat > "$STAGE_DIR/etc/pam.d/sddm" <<'EOF'
#%PAM-1.0
auth include common-auth
account include common-account
password include common-password
session include common-session
session optional pam_env.so
EOF
cat > "$STAGE_DIR/etc/pam.d/sddm-autologin" <<'EOF'
#%PAM-1.0
auth required pam_permit.so
account required pam_permit.so
password required pam_deny.so
session include common-session
session optional pam_env.so
EOF
cat > "$STAGE_DIR/etc/pam.d/sddm-greeter" <<'EOF'
#%PAM-1.0
auth required pam_permit.so
account required pam_permit.so
password required pam_deny.so
session include common-session
session optional pam_env.so
EOF
mkdir -p "$STAGE_DIR/etc/systemd/system/sddm.service.d"
cat > "$STAGE_DIR/etc/systemd/system/sddm.service.d/reproos.conf" <<'EOF'
[Unit]
After=seatd.service
StartLimitIntervalSec=0

[Service]
Environment=LANG=C.UTF-8
RestartSec=1s
EOF
link_entry plasma-workspace plasmashell
link_entry plasma-workspace startplasma-wayland
link_entry plasma-workspace startplasma-x11
fi
link_entry gdm gdm-session-worker
link_entry gdm gdm
stage_gnome_runtime_assets "$STAGE_DIR" "$ISO_SRC_MIRROR_ROOT"

# ---------------------------------------------------------------------------
# Phase 4b (M9.R.33.3): base-userspace from-source mirror loop.
#
# The per-recipe Phase 1 mirror already copies every from-source
# install-mirror into the squashfs at the absolute path the build host
# uses (e.g. /opt/repro/reprobuild-packages/packages/source/systemd/
# .repro/output/install/usr/bin/systemctl).  What's missing is the
# /usr/{bin,sbin}/<name> shadow link so PID 1, login shells, and agetty
# find these binaries through the standard FHS PATH.
#
# This loop walks every recipe in BASE_USERSPACE_RECIPES and emits an
# absolute /usr/bin or /usr/sbin symlink for every regular file under
# the install-mirror's bin/ + sbin/ subtrees (matching the link_entry
# helper above's pattern).
#
# The list is the boot and installer userspace required at conventional FHS
# paths. Every entry must have a populated source install mirror.
# iproute2 supplies network utilities; iana-tzdata supplies /usr/share/zoneinfo.
# popt, libgpg-error, libgcrypt, and json-c are library-only; the remaining
# recipes expose binaries and their runtime libraries from source install
# mirrors.

BASE_USERSPACE_RECIPES=(
  systemd
  util-linux
  kmod
  dbus
  pam
  sudo
  e2fsprogs
  btrfs-progs
  shadow-utils
  iana-tzdata
  parted
  dosfstools
  lvm2
  popt
  gdisk
  libgpg-error
  libgcrypt
  json-c
  cryptsetup
  less
  procps
  rsync
  strace
  iputils
  nano
  iproute2
  openssh
  kbd
  xkeyboard-config
  libxkbfile
  xkbcomp
  adwaita-icon-theme
  dejavu-fonts
  xorg-server
  libseat
  xz
  tar
  bash
  gawk
  grep
  perl
  python3
  curl
  gcc
  glibc
  coreutils
  grub
  kernel
  musl
  busybox
)

link_base_recipe_binaries() {
  local recipe="$1"
  local install_root="$ISO_SRC_MIRROR_ROOT/$recipe/.repro/output/install"
  local install_usr="$install_root/usr"
  if [ ! -d "$install_usr" ] && [ ! -d "$install_root/bin" ] && \
     [ ! -d "$install_root/sbin" ]; then
    echo "[stage-de-rootfs] required source mirror missing: $recipe" >&2
    return 1
  fi
  local sub
  local linked=0
  local skipped=0
  # M9.R.40.3 — walk BOTH usr/{bin,sbin} AND bare {bin,sbin}.  util-linux's
  # autotools detects the legacy non-merged-usr layout and ships its
  # essential filesystem CLIs (lsblk / mount / umount / findmnt /
  # dmesg / kill / lsfd / mountpoint / pipesz / wdctl) under
  # ``<install>/bin/`` rather than ``<install>/usr/bin/``.  The mirror
  # writer (M9.R.40.3 in emitInstallTreeMirror) preserves both
  # locations; this shadow-link walk also covers both, so the live ISO
  # gets shadow symlinks at ``/usr/bin/lsblk`` -> the from-source path
  # even when the binary is at ``install/bin/lsblk``.
  for src_root in "$install_usr" "$install_root"; do
    for sub in bin sbin; do
      local src_dir="$src_root/$sub"
      [ -d "$src_dir" ] || continue
      mkdir -p "$STAGE_DIR/usr/$sub"
      local file
      # Walk regular files + symlinks (some recipes ship multi-call
      # binaries as symlinks under bin/; we want the link target's path
      # but the original name).
      for file in "$src_dir"/*; do
        [ -e "$file" ] || continue
        local name
        name="$(basename "$file")"
        # M9.R.33.3 — strip the $STAGE_DIR prefix so the symlink target is
        # absolute WITHIN the rootfs (resolves correctly after pivot_root).
        local link_target="${file#$STAGE_DIR}"
        local dst="$STAGE_DIR/usr/$sub/$name"
        # If the apt-installed binary is already at this path and is NOT
        # the from-source link, the apt entry shadows from-source.  We
        # ALWAYS prefer from-source per the M9.R.33 task brief; force
        # replace the apt-installed copy with the from-source symlink.
        # (The M9.R.33.4..12 follow-up commits remove the matching apt
        # PKG_LIST entries; until then the force-link gives from-source
        # precedence.)
        ln -sf "$link_target" "$dst"
        linked=$((linked + 1))
      done
    done
  done
  # systemd's module loader units use the historical /sbin/modprobe path.
  # ReproOS uses merged /usr, so expose the source kmod dispatcher in
  # /usr/sbin as well as the upstream /usr/bin installation.
  if [ "$recipe" = "kmod" ]; then
    local modprobe_src="$install_usr/bin/modprobe"
    if [ ! -e "$modprobe_src" ]; then
      echo "[stage-de-rootfs] required source modprobe binary missing" >&2
      return 1
    fi
    local modprobe_target="${modprobe_src#$STAGE_DIR}"
    mkdir -p "$STAGE_DIR/usr/sbin"
    ln -sfn "$modprobe_target" "$STAGE_DIR/usr/sbin/modprobe"
  fi
  # BusyBox installs one multicall binary. Expose the hostname applet that
  # the live environment and acceptance tooling expect as a normal command.
  if [ "$recipe" = "busybox" ]; then
    local busybox_src="$install_usr/bin/busybox"
    local busybox_hostname="$install_usr/bin/hostname"
    if [ ! -x "$busybox_src" ] || [ ! -L "$busybox_hostname" ] || \
       [ "$(readlink "$busybox_hostname")" != "busybox" ]; then
      echo "[stage-de-rootfs] required source BusyBox hostname applet missing" >&2
      return 1
    fi
    local busybox_target="${busybox_src#$STAGE_DIR}"
    ln -sfn "$busybox_target" "$STAGE_DIR/usr/bin/hostname"
    local bb_applet
    for bb_applet in sed find gzip gunzip diff patch which xargs unzip vi; do
      if [ ! -e "$STAGE_DIR/usr/bin/$bb_applet" ] && [ ! -L "$STAGE_DIR/usr/bin/$bb_applet" ]; then
        ln -sfn "$busybox_target" "$STAGE_DIR/usr/bin/$bb_applet"
      fi
    done
  fi
  # PAM resolves bare module names through fixed security directories, not
  # through the dynamic linker's search path. Shadow each source-built module
  # into the common upstream and Debian multiarch locations. pam_systemd is
  # supplied separately by the systemd recipe and is intentionally preserved.
  if [ "$recipe" = "pam" ]; then
    local pam_modules="$install_usr/lib/security"
    if [ ! -f "$pam_modules/pam_unix.so" ] || \
       [ ! -f "$pam_modules/pam_nologin.so" ]; then
      echo "[stage-de-rootfs] required source PAM modules missing" >&2
      return 1
    fi
    local pam_security_dir
    for pam_security_dir in usr/lib/security usr/lib64/security \
      usr/lib/x86_64-linux-gnu/security; do
      mkdir -p "$STAGE_DIR/$pam_security_dir"
      local pam_module
      for pam_module in "$pam_modules"/*; do
        [ -e "$pam_module" ] || continue
        local pam_module_name
        pam_module_name="$(basename "$pam_module")"
        ln -sfn "${pam_module#$STAGE_DIR}" \
          "$STAGE_DIR/$pam_security_dir/$pam_module_name"
      done
    done
  fi
  # OpenSSH installs configuration and privileged helpers outside bin/sbin.
  # Stage those source-built files at the FHS locations compiled into sshd.
  if [ "$recipe" = "openssh" ]; then
    local openssh_config="$install_root/etc/ssh"
    local openssh_libexec="$install_usr/libexec"
    if [ ! -x "$install_usr/sbin/sshd" ] || \
       [ ! -x "$install_usr/bin/ssh-keygen" ] || \
       [ ! -f "$openssh_config/moduli" ] || \
       [ ! -x "$openssh_libexec/sshd-session" ] || \
       [ ! -x "$openssh_libexec/sshd-auth" ] || \
       [ ! -x "$openssh_libexec/sftp-server" ]; then
      echo "[stage-de-rootfs] required source OpenSSH runtime missing" >&2
      return 1
    fi
    rm -rf "$STAGE_DIR/etc/ssh"
    mkdir -p "$STAGE_DIR/etc/ssh" "$STAGE_DIR/usr/libexec"
    cp -a "$openssh_config/." "$STAGE_DIR/etc/ssh/"
    local openssh_helper
    for openssh_helper in "$openssh_libexec"/*; do
      [ -e "$openssh_helper" ] || continue
      local helper_name
      helper_name="$(basename "$openssh_helper")"
      local helper_target="${openssh_helper#$STAGE_DIR}"
      ln -sfn "$helper_target" "$STAGE_DIR/usr/libexec/$helper_name"
    done
  fi
  # sudo loads plugins from its compiled libexec directory, not the linker
  # search path. Keep the complete source plugin directory at that guest path.
  if [ "$recipe" = "sudo" ]; then
    if [ ! -f "$install_usr/libexec/sudo/sudoers.so" ]; then
      echo "[stage-de-rootfs] required source sudo policy plugin missing" >&2
      return 1
    fi
    if [ -e "$STAGE_DIR/usr/libexec/sudo" ] && \
       [ ! -L "$STAGE_DIR/usr/libexec/sudo" ]; then
      echo "[stage-de-rootfs] sudo libexec destination must be a source link" >&2
      return 1
    fi
    mkdir -p "$STAGE_DIR/usr/libexec"
    ln -sfn "${install_usr#$STAGE_DIR}/libexec/sudo" \
      "$STAGE_DIR/usr/libexec/sudo"
  fi
  # D-Bus 1.16 installs its daemon configuration below datadir. The daemon's
  # compiled default is /usr/share/dbus-1/system.conf, so expose the source
  # files at that FHS path alongside service policy fragments.
  if [ "$recipe" = "dbus" ]; then
    local dbus_data="$install_usr/share/dbus-1"
    if [ ! -f "$dbus_data/system.conf" ] || \
       [ ! -f "$dbus_data/session.conf" ]; then
      echo "[stage-de-rootfs] required source D-Bus configuration missing" >&2
      return 1
    fi
    mkdir -p "$STAGE_DIR/usr/share/dbus-1"
    cp -an "$dbus_data"/. "$STAGE_DIR/usr/share/dbus-1/"
  fi
  # Upstream installs the whole suite under SBINDIR, while Debian exposes
  # the unprivileged socket-inspection command as /usr/bin/ss.
  if [ "$recipe" = "iproute2" ]; then
    local ss_src="$install_usr/sbin/ss"
    if [ ! -x "$ss_src" ]; then
      echo "[stage-de-rootfs] required iproute2 ss binary missing" >&2
      return 1
    fi
    local ss_link_target="${ss_src#$STAGE_DIR}"
    mkdir -p "$STAGE_DIR/usr/bin"
    ln -sf "$ss_link_target" "$STAGE_DIR/usr/bin/ss"
  fi
  # loadkeys needs the source-built keymap database at its conventional path.
  if [ "$recipe" = "kbd" ]; then
    local loadkeys_src="$install_usr/bin/loadkeys"
    local keymaps_src="$install_usr/share/keymaps"
    if [ ! -x "$loadkeys_src" ]; then
      echo "[stage-de-rootfs] required source loadkeys binary missing" >&2
      return 1
    fi
    if [ ! -f "$keymaps_src/i386/qwerty/us.map" ]; then
      echo "[stage-de-rootfs] required source console keymap data missing" >&2
      return 1
    fi
    local keymaps_link_target="${keymaps_src#$STAGE_DIR}"
    mkdir -p "$STAGE_DIR/usr/share"
    rm -rf "$STAGE_DIR/usr/share/keymaps"
    ln -sf "$keymaps_link_target" "$STAGE_DIR/usr/share/keymaps"
  fi
  if [ "$recipe" = "xkbcomp" ]; then
    local xkbcomp_src="$install_usr/bin/xkbcomp"
    if [ ! -x "$xkbcomp_src" ]; then
      echo "[stage-de-rootfs] required source xkbcomp binary missing" >&2
      return 1
    fi
  fi
  # xkeyboard-config is data-only. Replace Debian's XKB tree with the
  # source mirror consumed by libxkbcommon, Xwayland, and compositors.
  if [ "$recipe" = "xkeyboard-config" ]; then
    local xkb_src="$install_usr/share/X11/xkb"
    if [ ! -d "$xkb_src" ]; then
      echo "[stage-de-rootfs] required xkeyboard-config data missing" >&2
      return 1
    fi
    local xkb_link_target="${xkb_src#$STAGE_DIR}"
    mkdir -p "$STAGE_DIR/usr/share/X11"
    rm -rf "$STAGE_DIR/usr/share/X11/xkb"
    ln -sf "$xkb_link_target" "$STAGE_DIR/usr/share/X11/xkb"
  fi
  # Adwaita is data-only. Expose the source-built icon tree at GTK's
  # standard fallback-theme path instead of leaving it under the mirror.
  if [ "$recipe" = "adwaita-icon-theme" ]; then
    local adwaita_src="$install_usr/share/icons/Adwaita"
    if [ ! -f "$adwaita_src/index.theme" ]; then
      echo "[stage-de-rootfs] required Adwaita icon data missing" >&2
      return 1
    fi
    local adwaita_link_target="${adwaita_src#$STAGE_DIR}"
    mkdir -p "$STAGE_DIR/usr/share/icons"
    rm -rf "$STAGE_DIR/usr/share/icons/Adwaita"
    ln -sf "$adwaita_link_target" "$STAGE_DIR/usr/share/icons/Adwaita"
  fi
  # DejaVu is data-only. Expose the FontForge-generated TTFs at the
  # standard fontconfig search path.
  if [ "$recipe" = "dejavu-fonts" ]; then
    local dejavu_src="$install_usr/share/fonts/truetype/dejavu"
    if [ ! -f "$dejavu_src/DejaVuSans.ttf" ]; then
      echo "[stage-de-rootfs] required source DejaVu fonts missing" >&2
      return 1
    fi
    local dejavu_link_target="${dejavu_src#$STAGE_DIR}"
    mkdir -p "$STAGE_DIR/usr/share/fonts/truetype"
    rm -rf "$STAGE_DIR/usr/share/fonts/truetype/dejavu"
    ln -sf "$dejavu_link_target" \
      "$STAGE_DIR/usr/share/fonts/truetype/dejavu"
  fi
  # Xorg loads video/input modules through its compiled FHS module path rather
  # than through the dynamic linker. Point that path at the source install
  # mirror so the built-in modesetting driver is available to SDDM.
  if [ "$recipe" = "xorg-server" ]; then
    local xorg_modules=""
    local xorg_libdir=""
    for candidate_libdir in lib lib64; do
      if [ -f "$install_usr/$candidate_libdir/xorg/modules/drivers/modesetting_drv.so" ]; then
        xorg_modules="$install_usr/$candidate_libdir/xorg/modules"
        xorg_libdir="$candidate_libdir"
        break
      fi
    done
    if [ -z "$xorg_modules" ]; then
      echo "[stage-de-rootfs] required source Xorg modesetting module missing" >&2
      return 1
    fi
    local xorg_modules_target="${xorg_modules#$STAGE_DIR}"
    mkdir -p "$STAGE_DIR/usr/$xorg_libdir/xorg"
    rm -rf "$STAGE_DIR/usr/$xorg_libdir/xorg/modules"
    ln -sf "$xorg_modules_target" "$STAGE_DIR/usr/$xorg_libdir/xorg/modules"
  fi
  if [ "$recipe" = "xz" ]; then
    if [ ! -x "$install_usr/bin/xz" ]; then
      echo "[stage-de-rootfs] required source xz binary missing" >&2
      return 1
    fi
    if [ ! -e "$install_usr/lib/liblzma.so.5" ]; then
      echo "[stage-de-rootfs] required source liblzma SONAME missing" >&2
      return 1
    fi
    local xz_source_lib="${install_usr/lib#$STAGE_DIR}"
    local xz_rpath
    xz_rpath="$($patchelf_bin --print-rpath "$install_usr/bin/xz" 2>/dev/null || true)"
    case ":$xz_rpath:" in
      *":$xz_source_lib:"*) ;;
      *)
        local xz_new_rpath="$xz_source_lib"
        [ -z "$xz_rpath" ] || xz_new_rpath="$xz_new_rpath:$xz_rpath"
        if ! $patchelf_bin --set-rpath "$xz_new_rpath" "$install_usr/bin/xz"; then
          echo "[stage-de-rootfs] failed to set source liblzma RPATH" >&2
          return 1
        fi
        ;;
    esac
  fi
  if [ "$recipe" = "tar" ] && [ ! -x "$install_usr/bin/tar" ]; then
    echo "[stage-de-rootfs] required source tar binary missing" >&2
    return 1
  fi
  if [ "$recipe" = "bash" ]; then
    if [ ! -x "$install_usr/bin/bash" ]; then
      echo "[stage-de-rootfs] required source bash binary missing" >&2
      return 1
    fi
    ln -sfn bash "$STAGE_DIR/usr/bin/sh"
    ln -sfn bash "$STAGE_DIR/usr/bin/rbash"
  fi
  if [ "$recipe" = "gawk" ] && [ ! -x "$install_usr/bin/gawk" ]; then
    echo "[stage-de-rootfs] required source gawk binary missing" >&2
    return 1
  fi
  if [ "$recipe" = "perl" ]; then
    local perl_core
    perl_core="$(find "$install_usr/lib/perl5" -path '*/CORE/libperl.so' \
      -type f -print -quit 2>/dev/null)"
    if [ ! -x "$install_usr/bin/perl" ] || [ -z "$perl_core" ]; then
      echo "[stage-de-rootfs] required source Perl runtime missing" >&2
      return 1
    fi
    mkdir -p "$STAGE_DIR/usr/lib"
    rm -rf "$STAGE_DIR/usr/lib/perl5"
    ln -s "${install_usr#"$STAGE_DIR"}/lib/perl5" \
      "$STAGE_DIR/usr/lib/perl5"
  fi
  if [ "$recipe" = "python3" ]; then
    local python_stdlib="$install_usr/lib/python3.13"
    if [ ! -x "$install_usr/bin/python3" ] || \
       [ ! -f "$install_usr/lib/libpython3.13.so.1.0" ] || \
       [ ! -f "$python_stdlib/os.py" ]; then
      echo "[stage-de-rootfs] required source Python runtime missing" >&2
      return 1
    fi
    mkdir -p "$STAGE_DIR/usr/lib"
    rm -rf "$STAGE_DIR/usr/lib/python3.13"
    ln -s "${python_stdlib#"$STAGE_DIR"}" "$STAGE_DIR/usr/lib/python3.13"
    ln -sfn python3 "$STAGE_DIR/usr/bin/python"
  fi
  if [ "$recipe" = "glibc" ]; then
    local glibc_ldconfig=""
    local candidate
    for candidate in "$install_usr/sbin/ldconfig" \
                     "$install_root/sbin/ldconfig"; do
      if [ -x "$candidate" ]; then
        glibc_ldconfig="$candidate"
        break
      fi
    done
    if [ -z "$glibc_ldconfig" ]; then
      echo "[stage-de-rootfs] required source glibc ldconfig missing" >&2
      return 1
    fi
    if [ -z "$(find "$install_root" -type f -name 'libc.so.6' -print -quit)" ] || \
       [ -z "$(find "$install_root" -type f -name 'ld-linux-*.so.*' -print -quit)" ]; then
      echo "[stage-de-rootfs] required source glibc runtime missing" >&2
      return 1
    fi
  fi
  if [ "$recipe" = "coreutils" ]; then
    local coreutils_bin
    for coreutils_bin in ls cp mv rm cat; do
      if [ ! -x "$install_usr/bin/$coreutils_bin" ]; then
        echo "[stage-de-rootfs] required source coreutils binary missing: $coreutils_bin" >&2
        return 1
      fi
    done
  fi
  if [ "$recipe" = "grub" ]; then
    local grub_modules="$install_usr/lib/grub/x86_64-efi"
    if [ ! -x "$install_usr/sbin/grub-install" ] || \
       [ ! -x "$install_usr/sbin/grub-mkconfig" ] || \
       [ ! -f "$grub_modules/kernel.img" ]; then
      echo "[stage-de-rootfs] required source GRUB UEFI surface missing" >&2
      return 1
    fi

    mkdir -p "$STAGE_DIR/usr/lib" "$STAGE_DIR/usr/share" "$STAGE_DIR/etc"
    rm -rf "$STAGE_DIR/usr/lib/grub"
    ln -s "${install_usr#$STAGE_DIR}/lib/grub" "$STAGE_DIR/usr/lib/grub"
    if [ -d "$install_usr/share/grub" ]; then
      rm -rf "$STAGE_DIR/usr/share/grub"
      ln -s "${install_usr#$STAGE_DIR}/share/grub" "$STAGE_DIR/usr/share/grub"
    fi
    if [ -d "$install_usr/etc/grub.d" ]; then
      rm -rf "$STAGE_DIR/etc/grub.d"
      ln -s "${install_usr#$STAGE_DIR}/etc/grub.d" "$STAGE_DIR/etc/grub.d"
    fi
  fi
  if [ "$recipe" = "kernel" ]; then
    local kernel_payload="$install_usr/lib/reproos-kernel"
    local kernel_release
    kernel_release="$(cat "$kernel_payload/kernel.release")"
    local kernel_modules="$install_usr/lib/modules/$kernel_release"
    if [ ! -s "$kernel_payload/vmlinuz" ] || [ ! -d "$kernel_modules" ]; then
      echo "[stage-de-rootfs] required source kernel payload missing" >&2
      return 1
    fi
    if [ -e "$install_usr/lib/modules/modules" ] || \
       [ -L "$install_usr/lib/modules/modules" ]; then
      echo "[stage-de-rootfs] source kernel module tree is contaminated" >&2
      return 1
    fi
    mkdir -p "$STAGE_DIR/usr/lib"
    rm -rf "$STAGE_DIR/usr/lib/modules"
    ln -s "${install_usr#$STAGE_DIR}/lib/modules" "$STAGE_DIR/usr/lib/modules"
    # On merged-/usr roots, /lib already resolves to /usr/lib. Creating a
    # second /lib/modules link would follow /usr/lib/modules into the source
    # module directory and try to create a nested "modules" entry there.
    if [ -L "$STAGE_DIR/lib" ]; then
      case "$(readlink "$STAGE_DIR/lib")" in
        usr/lib|/usr/lib) ;;
        *)
          echo "[stage-de-rootfs] unsupported /lib symlink target" >&2
          return 1
          ;;
      esac
    else
      mkdir -p "$STAGE_DIR/lib"
      rm -rf "$STAGE_DIR/lib/modules"
      ln -s /usr/lib/modules "$STAGE_DIR/lib/modules"
    fi
  fi
  if [ "$recipe" = "dbus" ]; then
    local dbus_system_units="$install_usr/lib/systemd/system"
    local dbus_user_units="$install_usr/lib/systemd/user"
    local dbus_sysusers="$install_usr/lib/sysusers.d/dbus.conf"
    if [ ! -f "$dbus_system_units/dbus.service" ] || \
       [ ! -f "$dbus_system_units/dbus.socket" ] || \
       [ ! -f "$dbus_user_units/dbus.service" ] || \
       [ ! -f "$dbus_user_units/dbus.socket" ] || [ ! -f "$dbus_sysusers" ]; then
      echo "[stage-de-rootfs] required source D-Bus systemd units missing" >&2
      return 1
    fi

    mkdir -p "$STAGE_DIR/usr/lib/systemd/system/multi-user.target.wants" \
      "$STAGE_DIR/usr/lib/systemd/system/sockets.target.wants" \
      "$STAGE_DIR/usr/lib/systemd/user/sockets.target.wants" \
      "$STAGE_DIR/usr/lib/sysusers.d" "$STAGE_DIR/var/lib/dbus"
    ln -sfn "${dbus_system_units#$STAGE_DIR}/dbus.service" \
      "$STAGE_DIR/usr/lib/systemd/system/dbus.service"
    ln -sfn "${dbus_system_units#$STAGE_DIR}/dbus.socket" \
      "$STAGE_DIR/usr/lib/systemd/system/dbus.socket"
    ln -sfn "${dbus_user_units#$STAGE_DIR}/dbus.service" \
      "$STAGE_DIR/usr/lib/systemd/user/dbus.service"
    ln -sfn "${dbus_user_units#$STAGE_DIR}/dbus.socket" \
      "$STAGE_DIR/usr/lib/systemd/user/dbus.socket"
    ln -sfn ../dbus.service \
      "$STAGE_DIR/usr/lib/systemd/system/multi-user.target.wants/dbus.service"
    ln -sfn ../dbus.socket \
      "$STAGE_DIR/usr/lib/systemd/system/sockets.target.wants/dbus.socket"
    ln -sfn ../dbus.socket \
      "$STAGE_DIR/usr/lib/systemd/user/sockets.target.wants/dbus.socket"
    ln -sfn "${dbus_sysusers#$STAGE_DIR}" \
      "$STAGE_DIR/usr/lib/sysusers.d/dbus.conf"
    if [ ! -e "$STAGE_DIR/etc/machine-id" ]; then
      : > "$STAGE_DIR/etc/machine-id"
    fi
    ln -sfn /etc/machine-id "$STAGE_DIR/var/lib/dbus/machine-id"
  fi
  if [ "$recipe" = "systemd" ]; then
    local systemd_lib="$install_usr/lib/systemd"
    local systemd_dbus="$install_usr/share/dbus-1"
    local systemd_pam="$install_usr/lib/pam.d"
    local systemd_sysusers="$install_usr/lib/sysusers.d"
    local systemd_tmpfiles="$install_usr/lib/tmpfiles.d"
    local udev_lib="$install_usr/lib/udev"
    local pam_systemd_src=""
    for pam_systemd_src in "$install_usr/lib64/security/pam_systemd.so" \
      "$install_usr/lib/security/pam_systemd.so"; do
      [ -f "$pam_systemd_src" ] && break
    done
    if [ ! -x "$install_usr/bin/udevadm" ] || \
       [ ! -e "$systemd_lib/systemd-udevd" ] || [ ! -d "$udev_lib/rules.d" ] || \
       [ ! -f "$systemd_dbus/system-services/org.freedesktop.login1.service" ] || \
       [ ! -f "$systemd_dbus/system.d/org.freedesktop.login1.conf" ] || \
       [ ! -f "$systemd_pam/systemd-user" ] || \
       [ ! -f "$systemd_sysusers/basic.conf" ] || \
       [ ! -f "$systemd_tmpfiles/systemd.conf" ] || \
       [ ! -f "$pam_systemd_src" ]; then
      echo "[stage-de-rootfs] required source systemd udev surface missing" >&2
      return 1
    fi

    mkdir -p "$STAGE_DIR/usr/lib/systemd" "$STAGE_DIR/usr/lib/systemd/system" \
      "$STAGE_DIR/usr/lib/systemd/system/sysinit.target.wants" \
      "$STAGE_DIR/usr/lib/systemd/system/sockets.target.wants" "$STAGE_DIR/usr/lib" \
      "$STAGE_DIR/usr/share/dbus-1" "$STAGE_DIR/usr/lib/pam.d" \
      "$STAGE_DIR/usr/lib/sysusers.d" "$STAGE_DIR/usr/lib/tmpfiles.d" \
      "$STAGE_DIR/etc/pam.d"
    cp -a "$systemd_lib"/. "$STAGE_DIR/usr/lib/systemd/"
    cp -an "$systemd_dbus"/. "$STAGE_DIR/usr/share/dbus-1/"
    cp -a "$systemd_pam"/. "$STAGE_DIR/usr/lib/pam.d/"
    cp -a "$systemd_sysusers"/. "$STAGE_DIR/usr/lib/sysusers.d/"
    cp -a "$systemd_tmpfiles"/. "$STAGE_DIR/usr/lib/tmpfiles.d/"
    cp "$systemd_pam/systemd-user" "$STAGE_DIR/etc/pam.d/systemd-user"
    ln -sfn "${systemd_lib#$STAGE_DIR}/systemd-udevd" \
      "$STAGE_DIR/usr/lib/systemd/systemd-udevd"
    rm -rf "$STAGE_DIR/usr/lib/udev"
    ln -s "${udev_lib#$STAGE_DIR}" "$STAGE_DIR/usr/lib/udev"

    local udev_unit
    for udev_unit in systemd-udevd.service systemd-udev-trigger.service \
      systemd-udev-settle.service systemd-udevd-control.socket \
      systemd-udevd-kernel.socket; do
      if [ -e "$systemd_lib/system/$udev_unit" ]; then
        ln -sfn "${systemd_lib#$STAGE_DIR}/system/$udev_unit" \
          "$STAGE_DIR/usr/lib/systemd/system/$udev_unit"
      fi
    done
    ln -sfn ../systemd-udevd.service \
      "$STAGE_DIR/usr/lib/systemd/system/sysinit.target.wants/systemd-udevd.service"
    ln -sfn ../systemd-udev-trigger.service \
      "$STAGE_DIR/usr/lib/systemd/system/sysinit.target.wants/systemd-udev-trigger.service"
    ln -sfn ../systemd-udevd-control.socket \
      "$STAGE_DIR/usr/lib/systemd/system/sockets.target.wants/systemd-udevd-control.socket"
    ln -sfn ../systemd-udevd-kernel.socket \
      "$STAGE_DIR/usr/lib/systemd/system/sockets.target.wants/systemd-udevd-kernel.socket"

    local pam_systemd_target="${pam_systemd_src#$STAGE_DIR}"
    mkdir -p "$STAGE_DIR/usr/lib/security" "$STAGE_DIR/usr/lib64/security" \
      "$STAGE_DIR/usr/lib/x86_64-linux-gnu/security"
    ln -sfn "$pam_systemd_target" "$STAGE_DIR/usr/lib/security/pam_systemd.so"
    ln -sfn "$pam_systemd_target" "$STAGE_DIR/usr/lib64/security/pam_systemd.so"
    ln -sfn "$pam_systemd_target" \
      "$STAGE_DIR/usr/lib/x86_64-linux-gnu/security/pam_systemd.so"

    local pam_policy
    for pam_policy in common-session common-session-noninteractive; do
      local pam_policy_path="$STAGE_DIR/etc/pam.d/$pam_policy"
      if ! grep -q '^[[:space:]]*session[[:space:]].*pam_systemd\.so' \
          "$pam_policy_path"; then
        printf '%s\n' 'session optional pam_systemd.so' >> "$pam_policy_path"
      fi
    done
  fi
  # iana-tzdata: also stage /usr/share/zoneinfo from the recipe's
  # install-mirror.  Other base-userspace recipes ship usr/share/
  # files (man pages, locale, ...) that the apt-installed equivalents
  # cover; we don't shadow those at v1 (the data-only files don't
  # affect runtime correctness for the v1 DE smoke surface).  The
  # /usr/share/zoneinfo case is special-cased because date(1) +
  # systemd-timesyncd both probe it at process start.
  if [ "$recipe" = "iana-tzdata" ]; then
    local zoneinfo_src="$install_usr/share/zoneinfo"
    if [ -d "$zoneinfo_src" ]; then
      local zoneinfo_link_target="${zoneinfo_src#$STAGE_DIR}"
      mkdir -p "$STAGE_DIR/usr/share"
      # /usr/share/zoneinfo is a directory in apt-debian; we shadow it
      # with a symlink to the from-source dir.  Replace if present.
      rm -rf "$STAGE_DIR/usr/share/zoneinfo"
      ln -sf "$zoneinfo_link_target" "$STAGE_DIR/usr/share/zoneinfo"
    fi
  fi
  echo "[stage-de-rootfs] base-userspace: $recipe -> $linked /usr/{bin,sbin} shadow links"
}

echo "[stage-de-rootfs] staging base-userspace shadow links"
for base_recipe in "${BASE_USERSPACE_RECIPES[@]}"; do
  link_base_recipe_binaries "$base_recipe"
done

# Sway uses the source-built libseat stack. Expose its daemon at the normal FHS
# path and start it before SDDM so installed sessions do not depend on a
# distribution-provided logind fallback.
if grep -q '^seat:' "$STAGE_DIR/etc/group"; then
  echo "[stage-de-rootfs] duplicate seat group in base rootfs" >&2
  exit 67
fi
if awk -F: '$3 == 985 { found=1 } END { exit(found ? 0 : 1) }' \
    "$STAGE_DIR/etc/group"; then
  echo "[stage-de-rootfs] reserved seat GID 985 is already in use" >&2
  exit 67
fi
printf '%s\n' 'seat:x:985:live' >> "$STAGE_DIR/etc/group"

# OpenSSH refuses to start without its privilege-separation account. Keep the
# account IDs aligned with the direct-image and container compositions.
if grep -q '^sshd:' "$STAGE_DIR/etc/passwd" || \
   grep -q '^sshd:' "$STAGE_DIR/etc/group" || \
   awk -F: '$3 == 74 { found=1 } END { exit(found ? 0 : 1) }' \
     "$STAGE_DIR/etc/passwd" || \
   awk -F: '$3 == 74 { found=1 } END { exit(found ? 0 : 1) }' \
     "$STAGE_DIR/etc/group"; then
  echo "[stage-de-rootfs] OpenSSH account name or ID 74 is already in use" >&2
  exit 67
fi
printf '%s\n' \
  'sshd:x:74:74:OpenSSH privilege separation:/var/empty:/usr/bin/false' \
  >> "$STAGE_DIR/etc/passwd"
printf '%s\n' 'sshd:!:19000:0:99999:7:::' >> "$STAGE_DIR/etc/shadow"
printf '%s\n' 'sshd:x:74:' >> "$STAGE_DIR/etc/group"
printf '%s\n' 'sshd:!::' >> "$STAGE_DIR/etc/gshadow"
mkdir -p "$STAGE_DIR/var/empty"
chmod 0755 "$STAGE_DIR/var/empty"

cat > "$STAGE_DIR/etc/systemd/system/seatd.service" <<'EOF'
[Unit]
Description=Seat management daemon
Documentation=man:seatd(1)
DefaultDependencies=no
After=systemd-user-sessions.service
Before=sddm.service

[Service]
Type=simple
ExecStart=/usr/bin/seatd -g seat
Restart=always
RestartSec=1

[Install]
WantedBy=graphical.target
EOF
mkdir -p "$STAGE_DIR/etc/systemd/system/graphical.target.wants"
ln -sfn /etc/systemd/system/seatd.service \
  "$STAGE_DIR/etc/systemd/system/graphical.target.wants/seatd.service"

# Install the source-built Mozilla CA bundle at the conventional system paths.
CA_CERTIFICATES_ROOT="$ISO_SRC_MIRROR_ROOT/ca-certificates/.repro/output/install"
CA_CERTIFICATES_BUNDLE="$CA_CERTIFICATES_ROOT/etc/ssl/certs/ca-certificates.crt"
if [ ! -f "$CA_CERTIFICATES_BUNDLE" ]; then
  echo "[stage-de-rootfs] required source CA bundle missing: $CA_CERTIFICATES_BUNDLE" >&2
  exit 1
fi
mkdir -p "$STAGE_DIR/etc/ssl/certs" "$STAGE_DIR/etc/pki/tls"
cp "$CA_CERTIFICATES_BUNDLE" "$STAGE_DIR/etc/ssl/certs/ca-certificates.crt"
ln -sfn ../../ssl/certs/ca-certificates.crt "$STAGE_DIR/etc/pki/tls/cert.pem"

# Mesa and fontconfig load data/plugins from conventional paths rather than
# through ELF dependency resolution. Expose their source-built runtime trees.
MESA_INSTALL_ROOT="$ISO_SRC_MIRROR_ROOT/mesa/.repro/output/install"
FONTCONFIG_INSTALL_ROOT="$ISO_SRC_MIRROR_ROOT/fontconfig/.repro/output/install"
if [ ! -f "$MESA_INSTALL_ROOT/usr/lib/dri/kms_swrast_dri.so" ] || \
   [ ! -e "$MESA_INSTALL_ROOT/usr/lib/dri/virtio_gpu_dri.so" ] || \
   [ ! -f "$FONTCONFIG_INSTALL_ROOT/usr/etc/fonts/fonts.conf" ]; then
  echo "[stage-de-rootfs] required source graphics runtime data missing" >&2
  exit 1
fi
mkdir -p "$STAGE_DIR/usr/lib" "$STAGE_DIR/usr/etc"
ln -sfn "${MESA_INSTALL_ROOT#$STAGE_DIR}/usr/lib/dri" \
  "$STAGE_DIR/usr/lib/dri"
rm -rf "$STAGE_DIR/usr/etc/fonts"
ln -s "${FONTCONFIG_INSTALL_ROOT#$STAGE_DIR}/usr/etc/fonts" \
  "$STAGE_DIR/usr/etc/fonts"
rm -rf "$STAGE_DIR/etc/fonts"
ln -s /usr/etc/fonts "$STAGE_DIR/etc/fonts"

# Stage /etc/wayland-sessions/ session files for SDDM/GDM to enumerate.
cat > "$STAGE_DIR/usr/share/wayland-sessions/sway.desktop" <<EOF
[Desktop Entry]
Name=Sway
Comment=An i3-compatible Wayland compositor
Exec=/usr/bin/sway
Type=Application
DesktopNames=sway
EOF

if [ -x "$STAGE_DIR/usr/bin/startplasma-wayland" ]; then
  cat > "$STAGE_DIR/usr/share/wayland-sessions/plasma.desktop" <<EOF
[Desktop Entry]
Name=Plasma (Wayland)
Comment=Plasma by KDE
Exec=/usr/bin/startplasma-wayland
TryExec=/usr/bin/startplasma-wayland
Type=Application
DesktopNames=KDE
EOF
fi

if [ -x "$STAGE_DIR/usr/bin/gnome-session" ] || [ -L "$STAGE_DIR/usr/bin/gnome-session" ]; then
  cat > "$STAGE_DIR/usr/share/wayland-sessions/gnome.desktop" <<EOF
[Desktop Entry]
Name=GNOME
Comment=This session logs you into GNOME on Wayland
Exec=/usr/bin/gnome-session
TryExec=/usr/bin/gnome-shell
Type=Application
DesktopNames=GNOME
X-GDM-SessionRegisters=true
EOF
fi

# M9.R.18.14 -- ReproOS Installer session.
cat > "$STAGE_DIR/usr/share/wayland-sessions/reproos-installer.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=ReproOS Installer
Comment=First-boot ReproOS installer wizard (kiosk mode)
Exec=/usr/bin/reproos-installer-launcher
DesktopNames=reproos-installer
EOF

# Companion launcher script -- starts a Wayland compositor in kiosk
# mode and execs the installer binary full-screen.
cat > "$STAGE_DIR/usr/bin/reproos-installer-launcher" <<'EOF'
#!/bin/sh
# ReproOS Installer kiosk launcher.

set -eu

export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

INSTALLER_BIN=/usr/bin/reproos-installer
if [ ! -x "$INSTALLER_BIN" ]; then
  exec /usr/bin/startplasma-wayland
fi

# M9.R.36.1 — build a TARGETED LD_LIBRARY_PATH for the installer's
# QProcess children (libclingo / libsqlite3 dlopen via Nim
# {.dynlib: const-string.}). The ELF normalizer also records these paths
# in the consuming binaries' RPATHs, while this environment keeps the
# kiosk launcher's child-process behavior explicit.
_repro_source_dirs=""
if [ ! -e /opt/repro/reprobuild-packages/packages/source/clingo/.repro/output/install/usr/lib/libclingo.so ] || \
   [ ! -e /opt/repro/reprobuild-packages/packages/source/sqlite/.repro/output/install/usr/lib/libsqlite3.so ] || \
   [ ! -e /opt/repro/reprobuild-packages/packages/source/gcc/.repro/output/install/usr/lib64/libstdc++.so.6 ]; then
  echo "required source clingo/sqlite/GCC runtime libraries missing" >&2
  exit 127
fi
for d in \
  /opt/repro/reprobuild-packages/packages/source/clingo/.repro/output/install/usr/lib \
  /opt/repro/reprobuild-packages/packages/source/sqlite/.repro/output/install/usr/lib \
  /opt/repro/reprobuild-packages/packages/source/gcc/.repro/output/install/usr/lib64; do
  [ -d "$d" ] || continue
  if ! ( set -- "$d"/*.so*; [ -e "$1" ] ); then
    continue
  fi
  if [ -z "$_repro_source_dirs" ]; then
    _repro_source_dirs="$d"
  else
    _repro_source_dirs="$_repro_source_dirs:$d"
  fi
done
if [ -n "${LD_LIBRARY_PATH:-}" ]; then
  LD_LIBRARY_PATH="$_repro_source_dirs:$LD_LIBRARY_PATH"
else
  LD_LIBRARY_PATH="$_repro_source_dirs"
fi
export LD_LIBRARY_PATH

export QT_QPA_PLATFORM=wayland
export QT_QUICK_CONTROLS_STYLE=Material
export QT_QUICK_BACKEND=software
export WLR_RENDERER=pixman
export LANG=C.UTF-8
export FONTCONFIG_PATH=/usr/etc/fonts
export FONTCONFIG_FILE=fonts.conf
export LIBGL_DRIVERS_PATH=/usr/lib/dri
if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
  XDG_RUNTIME_DIR="/run/user/$(id -u)"
  export XDG_RUNTIME_DIR
  mkdir -p "$XDG_RUNTIME_DIR"
  chmod 700 "$XDG_RUNTIME_DIR"
fi

export REPROOS_INSTALLER_READY_FILE=/tmp/reproos-installer-frame-ready
rm -f "$REPROOS_INSTALLER_READY_FILE"

SWAY_INIT=$(mktemp -t reproos-installer-sway-init-XXXXXX.sh)
cat > "$SWAY_INIT" <<'INIT'
#!/bin/sh
/usr/bin/reproos-installer-launcher.sh "$@"
/usr/bin/swaymsg exit
INIT
chmod +x "$SWAY_INIT"

SWAY_CFG=$(mktemp -t reproos-installer-sway-XXXXXX.cfg)
cat > "$SWAY_CFG" <<SWAY
output * background #0a0a0a solid_color
exec $SWAY_INIT
default_border none
font pango:Sans 11
SWAY

exec /usr/bin/sway -c "$SWAY_CFG"
EOF
chmod +x "$STAGE_DIR/usr/bin/reproos-installer-launcher"

# ---------------------------------------------------------------------------
# Phase 5: systemd target wiring (console vs graphical default).
# Unchanged from pre-M9.R.25 behaviour.  REPRO_LIVE_TARGET=console is
# the safe default; graphical opt-in switches to SDDM autologin once
# the from-source DE recipes resolve cleanly on the ISO.
# ---------------------------------------------------------------------------

mkdir -p "$STAGE_DIR/etc/systemd/system"
REPRO_LIVE_TARGET="${REPRO_LIVE_TARGET:-console}"
case "$REPRO_LIVE_TARGET" in
  graphical)
    if [ "${REPROOS_DE:-sway}" = "gnome" ] && [ -e "$STAGE_DIR/usr/lib/systemd/system/gdm.service" ]; then
      ln -sf /usr/lib/systemd/system/gdm.service \
        "$STAGE_DIR/etc/systemd/system/display-manager.service"
    else
      ln -sf /usr/lib/systemd/system/sddm.service \
        "$STAGE_DIR/etc/systemd/system/display-manager.service"
    fi
    ln -sf /usr/lib/systemd/system/graphical.target \
      "$STAGE_DIR/etc/systemd/system/default.target"
    ;;
  console)
    ln -sf /usr/lib/systemd/system/multi-user.target \
      "$STAGE_DIR/etc/systemd/system/default.target"
    ;;
  *)
    echo "[stage-de-rootfs] unknown REPRO_LIVE_TARGET=$REPRO_LIVE_TARGET" >&2
    exit 64
    ;;
esac

# Console-mode autologin override.
mkdir -p "$STAGE_DIR/etc/systemd/system/getty@tty1.service.d"
cat > "$STAGE_DIR/etc/systemd/system/getty@tty1.service.d/autologin.conf" <<'EOF'
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin root --noclear --keep-baud %I 115200,38400,9600 $TERM
EOF

# M9.R.39.2 — installer auto-run unit, gated on the
# ``repro.installer.autorun=1`` kernel cmdline parameter.  Without this
# unit the live-ISO investigation chain depends on the FIFO + login +
# manual ``echo /usr/bin/reproos-installer-launcher.sh ...`` dance, which
# M9.R.39.1 found to wedge in QEMU -nographic mode (serial-getty's
# autologin chain hangs in a terminal-size probe loop on certain hosts).
# The unit runs the launcher BEFORE multi-user.target so it doesn't
# depend on getty / login / bash startup at all.  It boots straight from
# systemd, no FIFO required.
#
# Activation: the GRUB cmdline appends ``repro.installer.autorun=1`` and
# the unit's ``ConditionKernelCommandLine=`` predicate gates the run.
# The companion ``repro.installer.diag=1`` flag flips DIAG mode on so
# the M9.R.39.1 LD_DEBUG=libs + strace + /dev/vdb persistence fires.
#
# The unit's ExecStart includes the FULL pre-installer environment the
# launcher relied on:
#   * QT_QPA_PLATFORM=offscreen (the launcher checks this; without it
#     the binary tries to load the wayland QPA plugin and fails before
#     anything useful happens).
#   * REPRO_INSTALLER_DIAG=1 only when the explicit diagnostic kernel token is
#     present (DIAG mode -> LD_DEBUG + strace + persist).
#
# After the installer exits (success or SIGABRT), the unit runs
# ``poweroff`` so QEMU shuts down cleanly + the driver's wait completes
# without needing a timeout kill that could interrupt the diag-persist
# dd to /dev/vdb.
mkdir -p "$STAGE_DIR/etc/systemd/system"
# M9.R.39.4 — drop the M9.R.39.2 ConditionKernelCommandLine approach
# (the condition's match against /proc/cmdline silently no-op'd in the
# M9.R.39.3 boot — no "Starting" line ever appeared in the boot log).
# Replace with a self-gating ExecStart wrapper script that parses
# /proc/cmdline at run time and skips the install body when the
# ``repro.installer.autorun=1`` token is absent.  systemd doesn't need
# to evaluate the gate; the script handles it.
#
# The wrapper also re-exports a small env tail so the launcher's
# inner ``exec env LD_LIBRARY_PATH=...`` chain stays intact, and
# unconditionally poweroffs at the end so QEMU exits and the host
# driver's wait completes.
mkdir -p "$STAGE_DIR/usr/local/sbin"
cat > "$STAGE_DIR/usr/local/sbin/reproos-installer-autorun.sh" <<'EOF'
#!/bin/sh
# M9.R.39.4 — installer autorun wrapper invoked from the
# reproos-installer-autorun.service systemd unit at boot.
#
# Self-gates on /proc/cmdline -> only runs the installer if
# ``repro.installer.autorun=1`` is present.  Always poweroffs at the
# end so QEMU exits cleanly + the host driver's wait completes.
set -u

echo "=== REPROOS-INSTALLER-AUTORUN-BEGIN ===" 1>&2
echo "uptime: $(cat /proc/uptime 2>/dev/null)" 1>&2
echo "cmdline: $(cat /proc/cmdline 2>/dev/null)" 1>&2

autorun=false
diagnostics=false
for token in $(cat /proc/cmdline 2>/dev/null); do
  case "$token" in
    repro.installer.autorun=1) autorun=true ;;
    repro.installer.diag=1) diagnostics=true ;;
  esac
done
if [ "$autorun" != true ]; then
  echo "=== REPROOS-INSTALLER-AUTORUN-SKIP (cmdline lacks repro.installer.autorun=1) ===" 1>&2
  exit 0
fi

export QT_QPA_PLATFORM=offscreen
if [ "$diagnostics" = true ]; then
  export REPRO_INSTALLER_DIAG=1
else
  unset REPRO_INSTALLER_DIAG
fi

# Run the launcher synchronously.
/usr/bin/reproos-installer-launcher.sh --automated /etc/reproos/auto-config.toml
rc=$?

echo "=== REPROOS-INSTALLER-AUTORUN-END RC=$rc ===" 1>&2

# Poweroff so QEMU exits + driver wait completes.  We do it from the
# wrapper (not ExecStopPost) so the systemd unit's life-cycle is
# uncomplicated.
sync
sync
/sbin/poweroff -f
exit "$rc"
EOF
chmod 0755 "$STAGE_DIR/usr/local/sbin/reproos-installer-autorun.sh"

cat > "$STAGE_DIR/etc/systemd/system/reproos-installer-autorun.service" <<'EOF'
[Unit]
Description=ReproOS Installer unattended auto-run
After=local-fs.target sysinit.target multi-user.target
Wants=multi-user.target

[Service]
Type=oneshot
RemainAfterExit=yes
StandardOutput=journal+console
StandardError=journal+console
ExecStart=/usr/local/sbin/reproos-installer-autorun.sh

[Install]
WantedBy=multi-user.target
EOF

# Enable the unit via a symlink under multi-user.target.wants/ so
# systemd activates it during boot.  The script ExecStart self-gates
# on the kernel cmdline param, so the symlink is unconditional —
# a non-investigator boot just sees the script print SKIP and exit.
mkdir -p "$STAGE_DIR/etc/systemd/system/multi-user.target.wants"
ln -sf /etc/systemd/system/reproos-installer-autorun.service \
  "$STAGE_DIR/etc/systemd/system/multi-user.target.wants/reproos-installer-autorun.service"

# Relay the installer's first rendered frame to the serial console. VM tests
# can synchronize on presentation instead of a boot-time sleep.
cat > "$STAGE_DIR/etc/systemd/system/reproos-installer-frame-ready.service" <<'EOF'
[Unit]
Description=Publish ReproOS installer graphical readiness
After=sddm.service
Wants=sddm.service
ConditionKernelCommandLine=repro.de=sway

[Service]
Type=oneshot
TimeoutStartSec=180
ExecStart=/bin/sh -c 'while [ ! -s /tmp/reproos-installer-frame-ready ]; do sleep 0.1; done; cat /tmp/reproos-installer-frame-ready'
StandardOutput=journal+console
StandardError=journal+console

[Install]
WantedBy=graphical.target
EOF
mkdir -p "$STAGE_DIR/etc/systemd/system/graphical.target.wants"
ln -sf /etc/systemd/system/reproos-installer-frame-ready.service \
  "$STAGE_DIR/etc/systemd/system/graphical.target.wants/reproos-installer-frame-ready.service"

# M9.R.36.1 — ``reproos-installer`` wrapper that sets a TARGETED
# LD_LIBRARY_PATH for the installer's QProcess children.  Nim's
# ``{.dynlib: const-string.}`` pragma calls ``dlopen("libclingo.so")``
# with a BARE leaf name from the ``repro`` binary the installer
# spawns; the live ISO bundles libclingo at
# ``/nix/store/<hash>-clingo-*/lib/libclingo.so`` which no default
# ld.so search rule covers.
#
# A naive shell-level LD_LIBRARY_PATH that includes ALL
# ``/nix/store/*/lib`` dirs shadows Debian-installed glibc with a
# foreign nix-store glibc (different ``__nptl_change_stack_perm``
# private-symbol version), which then breaks every Debian binary
# (``cat`` / ``head`` / ``ls`` / ``tail`` all fail with
# ``symbol lookup error``).  So we surgically include ONLY the
# clingo + qt6 + sqlite + nimcrypto-style dirs the ``repro``
# binary's runtime dlopen needs — explicitly skipping any
# ``/nix/store/*-glibc-*/lib`` dir so the Debian binaries keep
# their compatible system glibc.
#
# The wrapper applies the LD_LIBRARY_PATH only inside its own
# ``exec env LD_LIBRARY_PATH=... reproos-installer`` invocation —
# it doesn't leak into the parent shell.
mkdir -p "$STAGE_DIR/usr/bin"
cat > "$STAGE_DIR/usr/bin/reproos-installer-launcher.sh" <<'EOF'
#!/bin/sh
# ReproOS installer wrapper. M9.R.36.1.
#
# Build TARGETED env vars (LD_LIBRARY_PATH + QT_PLUGIN_PATH +
# QML2_IMPORT_PATH + QT_QPA_PLATFORM_PLUGIN_PATH) so the installer
# + its QProcess children find every bundled lib + Qt plugin + QML
# module WITHOUT shadowing the system glibc with a foreign nix-store
# glibc.
#
# Channels:
#   * LD_LIBRARY_PATH       — dlopen("libclingo.so") / libsqlite3
#   * QT_PLUGIN_PATH        — Qt platform / image / sql / styles plugins
#   * QML2_IMPORT_PATH      — QtQuick.Controls + every QML module
#   * QT_QPA_PLATFORM_PLUGIN_PATH — QPA backend (offscreen / wayland /
#                              minimal) — explicit so the
#                              ``QT_QPA_PLATFORM=offscreen`` env var
#                              the installer respects resolves the
#                              ``libqoffscreen.so`` plugin.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

_repro_source_libs=""
_repro_qt_plugins=""
_repro_qml_imports=""
_repro_qpa_plugins=""
if [ ! -e /opt/repro/reprobuild-packages/packages/source/clingo/.repro/output/install/usr/lib/libclingo.so ] || \
   [ ! -e /opt/repro/reprobuild-packages/packages/source/sqlite/.repro/output/install/usr/lib/libsqlite3.so ]; then
  echo "required source clingo/sqlite runtime libraries missing" >&2
  exit 127
fi
# M9.R.37.2 — DO NOT use ``set -- "$d"/*.so*`` to test for the glob
# existence: ``set --`` overwrites the script's positional parameters
# ($@), which is what we ultimately pass to ``reproos-installer``.
# The previous M9.R.36.1 launcher (this script's prior shape) clobbered
# $@ on every loop iteration and ended up exec-ing the installer with
# the LAST nix-store dir's ``*.so*`` glob expansion as its argv —
# silently dropping ``--automated /etc/reproos/auto-config.toml``,
# so the installer fell into GUI mode + QML engine init + endless
# dlopen() churn through LD_LIBRARY_PATH (the M9.R.36 "silent wedge
# after Qt init").  Use a subshell's exit code instead: if the first
# entry of the expansion exists, the subshell succeeds; otherwise it
# fails.  $@ is untouched.
#
# M9.R.37.5 — be SURGICAL about which dirs go on LD_LIBRARY_PATH.  The
# previous wholesale ``/nix/store/*/lib`` walk added ~600 dirs to
# LD_LIBRARY_PATH; every dlopen() inside the installer's QProcess
# children then had to iterate all 600 before falling through to
# ld.so.cache.  The DT_NEEDED libs the ``repro`` binary uses at
# runtime (libclingo / libsqlite3) are well-known leaf names hit via
# Nim's ``{.dynlib: const-string.}`` pragma, so we only need their
# specific dirs on LD_LIBRARY_PATH.  Every OTHER library the binaries
# need is already resolvable via either embedded RPATH or ld.so.cache
# (M9.R.37.3 + M9.R.37.4 made the cache reachable from every PT_INTERP).
#
# This dramatically narrows LD_LIBRARY_PATH from ~600 entries to
# a handful, slashing each dlopen()'s syscall cost from ~600 ENOENT
# probes to ~5.
# Source clingo and sqlite provide the two bare-name dlopen targets. Source
# GCC provides libstdc++ and libgcc_s for clingo's transitive C++ runtime.
for d in \
  /opt/repro/reprobuild-packages/packages/source/clingo/.repro/output/install/usr/lib \
  /opt/repro/reprobuild-packages/packages/source/sqlite/.repro/output/install/usr/lib \
  /opt/repro/reprobuild-packages/packages/source/gcc/.repro/output/install/usr/lib64; do
  [ -d "$d" ] || continue
  # M9.R.37.5: include ONLY dirs that ship a library the ``repro``
  # binary's Nim {.dynlib: "..."} pragma resolves by bare leaf name:
  #   * libclingo.so      (libs/repro_solver/.../clingo_bindings.nim)
  #   * libsqlite3.so(.0) (libs/repro_local_store/.../sqlite3_binding.nim)
  # plus any sqlite3 successor name (the bindings tries _64 / _32
  # variants on Windows only; libsqlite3.so covers POSIX).
  if [ -e "$d/libclingo.so" ] || [ -e "$d/libsqlite3.so" ] || \
     [ -e "$d/libsqlite3.so.0" ] || [ -e "$d/libstdc++.so.6" ] || \
     [ -e "$d/libgcc_s.so.1" ]; then
    if [ -z "$_repro_source_libs" ]; then
      _repro_source_libs="$d"
    else
      _repro_source_libs="$_repro_source_libs:$d"
    fi
  fi
done
# M9.R.38.3 — the installer's RPATH points to /opt/repro/.../qt6-base
# /.repro/output/install/usr/lib/qt-6/plugins/ + qt6-declarative's
# qt-6/qml/.  Wire those EXPLICITLY since the loop above only walks
# /nix/store; without this Qt finds no plugins + falls back to system
# Debian Qt6 (which doesn't exist in the live DE rootfs) + crashes on
# QtQuick init.
for repro_qt_pkg in qt6-base qt6-declarative qt6-quickcontrols2 qt6-wayland qt6-tools; do
  qtpkg_prefix="/opt/repro/reprobuild-packages/packages/source/${repro_qt_pkg}/.repro/output/install/usr"
  qtpkg_dir="${qtpkg_prefix}/lib"
  if [ -d "${qtpkg_prefix}/plugins" ]; then
    _repro_qt_plugins="${qtpkg_prefix}/plugins${_repro_qt_plugins:+:$_repro_qt_plugins}"
    if [ -d "${qtpkg_prefix}/plugins/platforms" ]; then
      _repro_qpa_plugins="${qtpkg_prefix}/plugins/platforms${_repro_qpa_plugins:+:$_repro_qpa_plugins}"
    fi
  fi
  if [ -d "${qtpkg_prefix}/qml" ]; then
    _repro_qml_imports="${qtpkg_prefix}/qml${_repro_qml_imports:+:$_repro_qml_imports}"
  fi
  if [ -d "${qtpkg_dir}/qt-6/plugins" ]; then
    _repro_qt_plugins="${qtpkg_dir}/qt-6/plugins${_repro_qt_plugins:+:$_repro_qt_plugins}"
    if [ -d "${qtpkg_dir}/qt-6/plugins/platforms" ]; then
      _repro_qpa_plugins="${qtpkg_dir}/qt-6/plugins/platforms${_repro_qpa_plugins:+:$_repro_qpa_plugins}"
    fi
  fi
  if [ -d "${qtpkg_dir}/qt-6/qml" ]; then
    _repro_qml_imports="${qtpkg_dir}/qt-6/qml${_repro_qml_imports:+:$_repro_qml_imports}"
  fi
done
# M9.R.39.5 — PROPER glibc resolution: place the installer binary's
# PT_INTERP glibc dir at the FRONT of LD_LIBRARY_PATH.  Without this,
# the installer's nix-glibc PT_INTERP loads (e.g. ld-linux-x86-64
# .so.2 from glibc-2.40-66) but the dependent libraries libc.so.6 /
# libm.so.6 / libpthread.so.0 resolve via /etc/ld.so.cache to
# Debian's /lib/x86_64-linux-gnu/libc.so.6 (because the cache puts
# Debian first), while libdl.so.2 / libresolv.so.2 / librt.so.1
# resolve to nix glibc (the RPATH-reflected /nix/store path covers
# only a SUBSET of glibc subsystems).  Mixing two glibc instances'
# private heap + TLS data structures is what trips
# ``munmap_chunk(): invalid pointer`` on Qt static-init heap
# allocations.
#
# The stage-time normalizer gives the installer this same source-built
# glibc as PT_INTERP. Invoking it directly here preserves the diagnostic
# launcher's explicit --library-path behavior without a bootstrap store.
_repro_glibc_dir="@SOURCE_GLIBC_RUNTIME_DIR@"
if [ ! -x "$_repro_glibc_dir/ld-linux-x86-64.so.2" ]; then
  echo "source glibc loader missing: $_repro_glibc_dir" >&2
  exit 127
fi
# Keep every glibc subsystem on the same source-built runtime.
if [ -n "$_repro_source_libs" ]; then
  _repro_source_libs="$_repro_glibc_dir:$_repro_source_libs"
else
  _repro_source_libs="$_repro_glibc_dir"
fi

# Append caller-supplied paths last so any operator override wins.
if [ -n "${LD_LIBRARY_PATH:-}" ]; then
  _repro_ldpath="$_repro_source_libs:$LD_LIBRARY_PATH"
else
  _repro_ldpath="$_repro_source_libs"
fi

# M9.R.37.1 / M9.R.39.1 — diagnostic mode.  When ``REPRO_INSTALLER_DIAG=1``
# is set, the launcher:
#   (a) wraps the installer process in ``strace -f -ttt -o
#       /tmp/installer.strace`` so we capture every syscall on every
#       thread with microsecond timestamps;
#   (b) forces stderr line-buffering via ``stdbuf -oL -eL`` so the
#       installer's ``appendLog`` ``QTextStream(stderr)`` writes
#       reach the pipe BEFORE any wedge stalls subsequent buffer
#       flushes;
#   (c) starts a side-thread that snapshots the installer's
#       ``/proc/<pid>/status``, ``/proc/<pid>/stack``,
#       ``/proc/<pid>/wchan`` + every TID under
#       ``/proc/<pid>/task/`` every 5 seconds into
#       ``/tmp/installer.kernelstacks``;
#   (d) M9.R.39.1 — exports ``LD_DEBUG=libs`` so glibc's loader dumps
#       every shared-lib resolution decision (DT_NEEDED -> path, RPATH
#       walk, ld.so.cache fall-through, version-mismatch warnings) to
#       a file we can read post-crash.  This is the canonical channel
#       for identifying ABI / version mismatches between the installer
#       binary's expected libs and what the live ISO presents.
#   (e) M9.R.39.1 — on installer exit (success OR SIGABRT), persists
#       /tmp/installer.{strace,kernelstacks,log,lddebug} onto the
#       second virtio disk (/dev/vdb) which the driver attaches.
#       Without this, the M9.R.37/38 tmpfs logs vanish on poweroff.
#       We format /dev/vdb as ext4 if it's blank, mount it at /mnt/diag,
#       cp the logs in, sync, then return the installer's exit code.
#       The driver post-mortem extracts the logs from the qcow2.
#
# This diagnostic apparatus is the M9.R.37 wedge characterisation
# infrastructure the M9.R.36 closeout flagged as a follow-up, plus
# the M9.R.39 LD_DEBUG + log-persistence extension the M9.R.38
# closeout flagged as the next investigation step.
_repro_diag="${REPRO_INSTALLER_DIAG:-0}"
if [ "$_repro_diag" = "1" ]; then
  rm -f /tmp/installer.strace /tmp/installer.kernelstacks \
        /tmp/installer.lddebug /tmp/installer.log /tmp/installer.diag.pid \
        /tmp/installer.disk-diag.log
  # Launch the kernel-stack snapshotter as a background sub-shell.
  # The installer's PID becomes its parent shell's $$ once exec
  # replaces this script, so we sample $$ from the child's POV via
  # a marker file: write our own PID to /tmp/installer.diag.pid AFTER
  # we fork the installer.
  (
    n=0
    while [ ! -f /tmp/installer.diag.pid ] && [ $n -lt 20 ]; do
      sleep 0.5
      n=$((n+1))
    done
    [ -f /tmp/installer.diag.pid ] || exit 0
    INSTPID="$(cat /tmp/installer.diag.pid 2>/dev/null)"
    [ -n "$INSTPID" ] || exit 0
    while kill -0 "$INSTPID" 2>/dev/null; do
      ts="$(date -u '+%Y-%m-%d %H:%M:%S.%N')"
      {
        echo "=== $ts pid=$INSTPID ==="
        echo "--- /proc/$INSTPID/status ---"
        head -8 "/proc/$INSTPID/status" 2>/dev/null
        echo "--- /proc/$INSTPID/wchan ---"
        cat "/proc/$INSTPID/wchan" 2>/dev/null
        echo ""
        echo "--- /proc/$INSTPID/stack ---"
        cat "/proc/$INSTPID/stack" 2>/dev/null
        echo "--- per-tid wchan / stack ---"
        for t in /proc/$INSTPID/task/*; do
          [ -d "$t" ] || continue
          tid="${t##*/}"
          comm="$(cat $t/comm 2>/dev/null)"
          wch="$(cat $t/wchan 2>/dev/null)"
          echo "tid=$tid comm=$comm wchan=$wch"
          head -10 "$t/stack" 2>/dev/null | sed 's/^/  /'
        done
        echo ""
      } >> /tmp/installer.kernelstacks 2>/dev/null
      sleep 5
    done
  ) &
  # M9.R.39.1 — capture a snapshot of the installer binary's
  # DT_NEEDED + RPATH + INTERP so the post-mortem can correlate against
  # the LD_DEBUG=libs trace.
  {
    echo "=== installer binary inventory ==="
    /usr/bin/stat /usr/bin/reproos-installer 2>&1 || true
    /usr/bin/sha256sum /usr/bin/reproos-installer 2>&1 || true
    if command -v patchelf >/dev/null 2>&1; then
      echo "--- patchelf --print-interpreter ---"
      patchelf --print-interpreter /usr/bin/reproos-installer 2>&1
      echo "--- patchelf --print-rpath ---"
      patchelf --print-rpath /usr/bin/reproos-installer 2>&1
      echo "--- patchelf --print-needed ---"
      patchelf --print-needed /usr/bin/reproos-installer 2>&1
    elif command -v readelf >/dev/null 2>&1; then
      echo "--- readelf -d (dynamic section) ---"
      readelf -d /usr/bin/reproos-installer 2>&1 | \
        grep -E 'NEEDED|RUNPATH|RPATH|INTERP' || true
    else
      echo "patchelf + readelf both unavailable"
    fi
    echo "--- ldd (resolution view) ---"
    ldd /usr/bin/reproos-installer 2>&1 | head -60 || true
    echo "=== launcher env ==="
    echo "LD_LIBRARY_PATH=$_repro_ldpath"
    echo "QT_PLUGIN_PATH=$_repro_qt_plugins"
    echo "QML2_IMPORT_PATH=$_repro_qml_imports"
    echo "QT_QPA_PLATFORM_PLUGIN_PATH=$_repro_qpa_plugins"
    echo "=== /etc/ld.so.cache (head) ==="
    if command -v ldconfig >/dev/null 2>&1; then
      ldconfig -p 2>&1 | grep -E 'libstdc\+\+|libgcc_s|libc\.so|libQt6Core|libQt6Gui|libQt6Qml' | head -40
    fi
    echo ""
  } > /tmp/installer.binfo 2>&1
  # M9.R.39.6 — Run the installer SYNCHRONOUSLY (not via exec) so we can
  # persist the diagnostic logs to the scratch disk BEFORE poweroff
  # regardless of whether the binary exits cleanly, aborts, or wedges
  # (in which case the driver's timeout kills us and we still drop
  # logs first).
  #
  # ``LD_DEBUG=libs`` makes glibc's loader dump every library lookup
  # decision; we redirect that to /tmp/installer.lddebug via
  # ``LD_DEBUG_OUTPUT``.  glibc appends ``.<pid>`` to the file name.
  #
  # CRITICAL (M9.R.39.6): the env vars MUST NOT leak into the strace +
  # stdbuf wrapper chain.  Those are Debian binaries linked against
  # Debian's libc.so.6; with LD_LIBRARY_PATH set to a nix-glibc dir
  # they hit ``undefined symbol: __nptl_change_stack_perm,
  # version GLIBC_PRIVATE`` (M9.R.39.5 regression) and exit RC=127
  # before the installer ever runs.  Use strace's ``-E var=val`` flag
  # to set env on the TRACED process only -- strace itself sees a clean
  # env without LD_LIBRARY_PATH and stays on Debian libc.
  #
  # Also drop ``stdbuf -oL -eL`` from the chain: stdbuf is also a Debian
  # binary and would hit the same -- the installer's stderr buffering
  # isn't the load-bearing concern given the binary crashes within ~5
  # seconds of QGuiApplication ctor (M9.R.39.4 evidence).
  #
  # M9.R.40.1 — invoke ``ld.so --library-path`` AS the strace child rather
  # than putting LD_LIBRARY_PATH on the installer's env.  Otherwise the
  # installer's child processes (``execCmdEx`` -> /bin/sh -c -> lsblk
  # / findmnt / lspci) inherit LD_LIBRARY_PATH and Debian's /bin/sh
  # ends up loading nix's libc.so.6, which lacks the GLIBC_PRIVATE
  # symbol layout dash was linked against -> ``symbol lookup error:
  # __nptl_change_stack_perm, version GLIBC_PRIVATE`` -> RC=127 ->
  # ``execCmdEx`` returns the symbol-lookup-error text as the
  # "lsblk output", which then fails JSON parse with ``input(1, 1)
  # Error: { expected``.  Same shape as the non-DIAG branch below.
  # LD_DEBUG / LD_DEBUG_OUTPUT remain via ``-E`` because they're
  # harmless even when inherited (they just make children also log
  # their lib lookups to the same file; merging is acceptable for
  # diagnostics).
  (
    strace -f -ttt -y -s 256 -e signal='!SIGCHLD' \
      -o /tmp/installer.strace \
      -E LD_DEBUG=libs \
      -E LD_DEBUG_OUTPUT=/tmp/installer.lddebug \
      -E QT_PLUGIN_PATH="$_repro_qt_plugins" \
      -E QML2_IMPORT_PATH="$_repro_qml_imports" \
      -E QML_IMPORT_PATH="$_repro_qml_imports" \
      -E QT_QPA_PLATFORM_PLUGIN_PATH="$_repro_qpa_plugins" \
      -E REPRO_HARDWARE_PROBE_RAWLOG_DIR=/tmp/hw_probe_raw \
      -E REPRO_DISK_DIAG=/tmp/installer.disk-diag.log \
      "$_repro_glibc_dir/ld-linux-x86-64.so.2" \
        --library-path "$_repro_ldpath" \
        /usr/bin/reproos-installer "$@" \
        > /tmp/installer.log 2>&1
    echo $? > /tmp/installer.rc
  ) &
  _instpid=$!
  echo $_instpid > /tmp/installer.diag.pid
  wait $_instpid
  _rc="$(cat /tmp/installer.rc 2>/dev/null || echo 255)"
  # M9.R.39.1 — persist diag logs to /dev/vdb (the driver attaches a
  # scratch virtio disk for this purpose).  Raw layout for the host
  # extractor (host has gzip + tail, the live ISO has tar + dd):
  #   sector 0 (512 bytes): ASCII header 'M9R39DIAGv1 SIZE=<bytes>\n'
  #                          padded to 512 with spaces; nul-terminated
  #   sector 1+ (4096+):     gzipped tar of /tmp/installer.* files
  if [ -b /dev/vdb ]; then
    _diagtar=/tmp/installer.diag.tar.gz
    # Mirror the hardware-probe raw dump into the tarball if the probe
    # produced one (M9.R.40.1 lsblk.raw.txt characterisation).
    _hw_probe_files=""
    if [ -d /tmp/hw_probe_raw ]; then
      _hw_probe_files="hw_probe_raw"
    fi
    # M9.R.42.1 — include the disk-apply kernel-state diag if it
    # exists (REPRO_DISK_DIAG was set as an strace passthrough above).
    _disk_diag_file=""
    if [ -f /tmp/installer.disk-diag.log ]; then
      _disk_diag_file="installer.disk-diag.log"
    fi
    tar -czf "$_diagtar" -C /tmp \
      installer.strace installer.kernelstacks installer.lddebug \
      installer.log installer.binfo installer.rc installer.diag.pid \
      $_hw_probe_files $_disk_diag_file \
      2>/dev/null || true
    _diagsz="$(stat -c %s "$_diagtar" 2>/dev/null || echo 0)"
    # ASCII-only header for portability.  The host extractor parses
    # SIZE=<decimal> + skips one 512-byte sector + reads SIZE bytes.
    printf 'M9R39DIAGv1 SIZE=%d\n' "$_diagsz" \
      | dd of=/tmp/installer.diag.header bs=512 count=1 conv=sync 2>/dev/null
    dd if=/tmp/installer.diag.header of=/dev/vdb bs=512 count=1 \
      conv=notrunc 2>/dev/null || true
    dd if="$_diagtar" of=/dev/vdb bs=512 seek=1 conv=notrunc 2>/dev/null || true
    sync
    sync
  fi
  exit "$_rc"
fi

# M9.R.39.6 — non-DIAG exec path.  Same constraint as the DIAG branch
# above: ``env`` is a Debian binary that breaks if LD_LIBRARY_PATH
# points at a nix-glibc dir (``__nptl_change_stack_perm`` symbol gap).
# Set the env vars one level deeper by running the installer through
# its OWN PT_INTERP nix-glibc ld.so via ``--argv0`` so the kernel
# exec path doesn't consult LD_LIBRARY_PATH; ld.so itself processes
# ``--library-path`` and avoids any glibc-version drift between PT_INTERP
# and the resolved libraries.
QT_PLUGIN_PATH="${QT_PLUGIN_PATH:-}${QT_PLUGIN_PATH:+:}$_repro_qt_plugins" \
QML2_IMPORT_PATH="${QML2_IMPORT_PATH:-}${QML2_IMPORT_PATH:+:}$_repro_qml_imports" \
QML_IMPORT_PATH="${QML_IMPORT_PATH:-}${QML_IMPORT_PATH:+:}$_repro_qml_imports" \
QT_QPA_PLATFORM_PLUGIN_PATH="${QT_QPA_PLATFORM_PLUGIN_PATH:-}${QT_QPA_PLATFORM_PLUGIN_PATH:+:}$_repro_qpa_plugins" \
  exec "$_repro_glibc_dir/ld-linux-x86-64.so.2" \
    --library-path "$_repro_ldpath" \
    /usr/bin/reproos-installer "$@"
EOF
sed -i "s|@SOURCE_GLIBC_RUNTIME_DIR@|$SOURCE_GLIBC_RUNTIME_DIR|g" \
  "$STAGE_DIR/usr/bin/reproos-installer-launcher.sh"
chmod 0755 "$STAGE_DIR/usr/bin/reproos-installer-launcher.sh"

# Profile hook to auto-launch the installer on root login (tty1 only).
cat > "$STAGE_DIR/etc/profile.d/zz-reproos-installer-autostart.sh" <<'EOF'
# ReproOS live-ISO console-mode installer autostart.
if [ "$(id -u)" -eq 0 ] && [ "$(tty)" = "/dev/tty1" ] && \
   [ -z "${REPRO_INSTALLER_RAN:-}" ]; then
  export REPRO_INSTALLER_RAN=1
  AUTO_CFG=""
  for cand in /etc/reproos/auto-config.toml /run/reproos/auto-config.toml; do
    if [ -f "$cand" ]; then
      AUTO_CFG="$cand"
      break
    fi
  done
  if [ -x /usr/bin/reproos-installer ] && [ -n "$AUTO_CFG" ]; then
    echo ""
    echo "=== ReproOS Installer (automated) starting in 3 seconds; Ctrl+C aborts. ==="
    echo "Config: $AUTO_CFG"
    echo ""
    sleep 3
    # M9.R.36.1 — invoke through the launcher wrapper so the
    # installer's QProcess children get the LD_LIBRARY_PATH the
    # ``repro`` binary needs for libclingo / libsqlite3 dlopen.
    QT_QPA_PLATFORM=offscreen \
      /usr/bin/reproos-installer-launcher.sh --automated "$AUTO_CFG"
    rc=$?
    echo ""
    echo "=== Installer exited with rc=$rc ==="
    echo "Type \`poweroff\` to shut down or \`reboot\` to boot into the installed system."
    echo ""
  elif [ -x /usr/bin/reproos-installer ]; then
    echo ""
    echo "=== ReproOS Installer console ==="
    echo "No automated config found at /etc/reproos/auto-config.toml."
    echo "Run \`reproos-installer --help\` to see options, or drop a config"
    echo "TOML at /etc/reproos/auto-config.toml and re-login to run the"
    echo "automated path."
    echo ""
  fi
fi
EOF
chmod 0644 "$STAGE_DIR/etc/profile.d/zz-reproos-installer-autostart.sh"

# Bake the reviewed reusable profile. Instance keys are supplied separately at
# first boot and never become part of the cacheable live filesystem.
mkdir -p "$STAGE_DIR/etc/reproos"
install -m 0644 "$REPO_ROOT/tests/fixtures/auto-config-minimal.toml" \
  "$STAGE_DIR/etc/reproos/auto-config.toml"

# Instance identity is enrolled from a separate vm-harness secondary ISO. The
# live root carries the same service that is copied to the installed target;
# reusable media never contains a login password or an authorized key.
mkdir -p "$STAGE_DIR/usr/local/sbin" \
  "$STAGE_DIR/etc/systemd/system/multi-user.target.wants" \
  "$STAGE_DIR/var/lib/reproos"
install -m 0755 \
  "$REPO_ROOT/recipes/reproos-image/scripts/reproos-first-boot-enroll" \
  "$STAGE_DIR/usr/local/sbin/reproos-first-boot-enroll"
printf '%s\n' 'unattended-installer' \
  > "$STAGE_DIR/var/lib/reproos/install-source"

# The service is present on both live and installed roots, but the receipt is
# written only after install-root and durable configuration complete on the
# target disk. Validate its schema and configuration binding before any marker.
install -m 0755 \
  "$REPO_ROOT/recipes/reproos-image/scripts/reproos-installed-boot-evidence" \
  "$STAGE_DIR/usr/local/sbin/reproos-installed-boot-evidence"

cat > "$STAGE_DIR/etc/systemd/system/reproos-installed-boot-evidence.service" <<'EOF'
[Unit]
Description=Publish evidence that ReproOS booted from an installed disk
After=local-fs.target
Before=reproos-first-boot-enroll.service
ConditionPathExists=/var/lib/reproos/installation-receipt.json

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/reproos-installed-boot-evidence
StandardOutput=journal+console
StandardError=journal+console

[Install]
WantedBy=multi-user.target
EOF
ln -sfn /etc/systemd/system/reproos-installed-boot-evidence.service \
  "$STAGE_DIR/etc/systemd/system/multi-user.target.wants/reproos-installed-boot-evidence.service"

# Cloud instances have no REPROOS_ENROLL medium: this unit derives the same
# enrollment directory from a NoCloud / config-drive volume or the provider's
# metadata service (tools/reproos-cloud-metadata.py). It does nothing when an
# operator's enrollment medium is attached, and a failure leaves enrollment
# without input, so the instance fails closed rather than booting unkeyed.
install -m 0755 "$REPO_ROOT/tools/reproos-cloud-metadata.py" \
  "$STAGE_DIR/usr/local/sbin/reproos-cloud-metadata"
cat > "$STAGE_DIR/etc/systemd/system/reproos-cloud-enrollment.service" <<'EOF'
[Unit]
Description=Derive ReproOS enrollment from cloud instance metadata
After=local-fs.target reproos-network.service
Wants=reproos-network.service
Before=reproos-first-boot-enroll.service
ConditionPathExists=/var/lib/reproos/installation-receipt.json

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/reproos-cloud-metadata first-boot
TimeoutStartSec=120
RemainAfterExit=yes
StandardOutput=journal+console
StandardError=journal+console

[Install]
WantedBy=multi-user.target
EOF
ln -sfn /etc/systemd/system/reproos-cloud-enrollment.service \
  "$STAGE_DIR/etc/systemd/system/multi-user.target.wants/reproos-cloud-enrollment.service"

# A cloud provider usually attaches a disk larger than the image. Grow root
# into it on cloud-enrolled instances only (see the script for its limits).
install -m 0755 "$REPO_ROOT/recipes/reproos-image/scripts/reproos-grow-root" \
  "$STAGE_DIR/usr/local/sbin/reproos-grow-root"
cat > "$STAGE_DIR/etc/systemd/system/reproos-grow-root.service" <<'EOF'
[Unit]
Description=Grow the root filesystem into a larger cloud disk
After=local-fs.target reproos-cloud-enrollment.service
Before=reproos-first-boot-enroll.service reproos-health-check.service
ConditionPathExists=/var/lib/reproos/cloud-instance.json

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/reproos-grow-root
RemainAfterExit=yes
StandardOutput=journal+console

[Install]
WantedBy=multi-user.target
EOF
ln -sfn /etc/systemd/system/reproos-grow-root.service \
  "$STAGE_DIR/etc/systemd/system/multi-user.target.wants/reproos-grow-root.service"

# Azure keeps an agentless VM "provisioning" until the guest reports Ready to
# the WireServer; the unit reports only on an instance enrolled from Azure
# metadata and exits 0 everywhere else.
cat > "$STAGE_DIR/etc/systemd/system/reproos-azure-ready.service" <<'EOF'
[Unit]
Description=Report Ready to the Azure WireServer
After=reproos-first-boot-enroll.service sshd.service reproos-network.service
ConditionPathExists=/var/lib/reproos/cloud-instance.json

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/reproos-cloud-metadata report-ready
TimeoutStartSec=120
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
ln -sfn /etc/systemd/system/reproos-azure-ready.service \
  "$STAGE_DIR/etc/systemd/system/multi-user.target.wants/reproos-azure-ready.service"

# Order enrollment after systemd-machine-id-commit.service so the two never
# both try to detach systemd's transient read-only /etc/machine-id mount at
# once. After= does not pull the commit service in: when it is absent or
# skipped, reproos-first-boot-enroll detaches the mount itself before writing
# the enrolled id.
cat > "$STAGE_DIR/etc/systemd/system/reproos-first-boot-enroll.service" <<'EOF'
[Unit]
Description=Enroll ReproOS instance identity and SSH keys
After=local-fs.target reproos-cloud-enrollment.service systemd-machine-id-commit.service
Before=sddm.service sshd.service reproos-health-check.service
ConditionPathExists=/var/lib/reproos/installation-receipt.json
ConditionPathExists=!/var/lib/reproos/enrollment.complete

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/reproos-first-boot-enroll
TimeoutStartSec=120
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
ln -sfn /etc/systemd/system/reproos-first-boot-enroll.service \
  "$STAGE_DIR/etc/systemd/system/multi-user.target.wants/reproos-first-boot-enroll.service"

# Use the same source-built BusyBox DHCP client as the direct disk image. The
# shared service waits for a lease and default route before SSH is considered
# ready, keeping installed-image and installer-image networking identical.
install -m 0755 \
  "$REPO_ROOT/recipes/reproos-image/scripts/reproos-udhcpc-hook" \
  "$REPO_ROOT/recipes/reproos-image/scripts/reproos-network" \
  "$REPO_ROOT/recipes/reproos-image/scripts/reproos-network-wait" \
  "$STAGE_DIR/usr/local/sbin/"
install -m 0644 \
  "$REPO_ROOT/recipes/reproos-image/scripts/reproos-network.service" \
  "$STAGE_DIR/etc/systemd/system/reproos-network.service"
ln -sfn /etc/systemd/system/reproos-network.service \
  "$STAGE_DIR/etc/systemd/system/multi-user.target.wants/reproos-network.service"

# The installed-disk acceptance contract uses the same health checker as the
# directly assembled image. It runs only after enrollment and the graphical
# session have settled, and persists a detailed status file for SSH probes.
install -m 0755 \
  "$REPO_ROOT/recipes/reproos-image/scripts/reproos-health-check" \
  "$STAGE_DIR/usr/local/sbin/reproos-health-check"
cat > "$STAGE_DIR/etc/systemd/system/reproos-health-check.service" <<'EOF'
[Unit]
Description=ReproOS post-installation acceptance check
After=sddm.service seatd.service reproos-first-boot-enroll.service reproos-network.service
Requires=reproos-first-boot-enroll.service reproos-network.service
ConditionPathExists=/var/lib/reproos/installation-receipt.json

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/reproos-health-check
TimeoutStartSec=180
RemainAfterExit=yes

[Install]
WantedBy=graphical.target
EOF
mkdir -p "$STAGE_DIR/etc/systemd/system/graphical.target.wants"
ln -sfn /etc/systemd/system/reproos-health-check.service \
  "$STAGE_DIR/etc/systemd/system/graphical.target.wants/reproos-health-check.service"

cat > "$STAGE_DIR/etc/ssh/sshd_config" <<'EOF'
Port 22
ListenAddress 0.0.0.0
HostKey /etc/ssh/ssh_host_rsa_key
HostKey /etc/ssh/ssh_host_ecdsa_key
HostKey /etc/ssh/ssh_host_ed25519_key
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
PermitRootLogin no
AllowUsers repro
PrintMotd no
PidFile /run/sshd.pid
Subsystem sftp /usr/libexec/sftp-server
EOF
chmod 0600 "$STAGE_DIR/etc/ssh/sshd_config"
cat > "$STAGE_DIR/etc/systemd/system/sshd.service" <<'EOF'
[Unit]
Description=OpenSSH server
After=network.target reproos-network.service reproos-first-boot-enroll.service
Wants=reproos-network.service
Requires=reproos-first-boot-enroll.service

[Service]
Type=simple
RuntimeDirectory=sshd
RuntimeDirectoryMode=0755
ExecStartPre=/usr/bin/ssh-keygen -A
ExecStartPre=/usr/sbin/sshd -t
ExecStart=/usr/sbin/sshd -D -e
Restart=on-failure
RestartSec=2

[Install]
WantedBy=multi-user.target
EOF
ln -sfn /etc/systemd/system/sshd.service \
  "$STAGE_DIR/etc/systemd/system/multi-user.target.wants/sshd.service"

# M9.R.18.1 -- SDDM autologin config.
REPRO_AUTOLOGIN_SESSION="${REPRO_AUTOLOGIN_SESSION:-reproos-installer}"
mkdir -p "$STAGE_DIR/etc/sddm.conf.d"
cat > "$STAGE_DIR/etc/sddm.conf.d/00-autologin.conf" <<EOF
[Autologin]
User=live
Session=${REPRO_AUTOLOGIN_SESSION}
Relogin=true

[General]
HaltCommand=/usr/bin/systemctl poweroff
RebootCommand=/usr/bin/systemctl reboot
EOF

# M9.R.24.1 -- Live-ISO debug tap (env-gated).
REPRO_LIVE_DEBUG="${REPRO_LIVE_DEBUG:-0}"
if [ "$REPRO_LIVE_DEBUG" = "1" ]; then
  mkdir -p "$STAGE_DIR/etc/systemd/system"
  cat > "$STAGE_DIR/etc/systemd/system/repro-debug-tap.service" <<'EOF'
[Unit]
Description=ReproOS live-ISO debug journal tap to /dev/ttyS1
After=multi-user.target
Wants=multi-user.target

[Service]
Type=simple
ExecStart=/bin/sh -c '/usr/bin/journalctl -f -o short-monotonic --no-pager > /dev/ttyS1 2>&1'
Restart=always
RestartSec=1

[Install]
WantedBy=multi-user.target
EOF
  mkdir -p "$STAGE_DIR/etc/systemd/system/multi-user.target.wants"
  ln -sf /etc/systemd/system/repro-debug-tap.service \
    "$STAGE_DIR/etc/systemd/system/multi-user.target.wants/repro-debug-tap.service"
  echo "[stage-de-rootfs] REPRO_LIVE_DEBUG=1; tap enabled at ttyS1"
fi

# ---------------------------------------------------------------------------
# Phase 6: reproos-installer + repro CLI binary overlay.  The
# nix-store closure these depend on was already mirrored in Phases 2/3
# so the binaries' embedded RPATHs resolve unchanged.
# ---------------------------------------------------------------------------

REPROOS_INSTALLER_BIN="${REPROOS_INSTALLER_BIN:-}"
if [ -z "$REPROOS_INSTALLER_BIN" ]; then
  REPROOS_INSTALLER_BIN="$REPO_ROOT/.repro/output/install/usr/bin/reproos-installer"
fi
if [ ! -x "$REPROOS_INSTALLER_BIN" ]; then
  echo "[stage-de-rootfs] reproos-installer binary missing or not executable at $REPROOS_INSTALLER_BIN" >&2
  echo "[stage-de-rootfs] build the installer first: \`repro build installer --tool-provisioning=from-source\`" >&2
  exit 66
fi
mkdir -p "$STAGE_DIR/usr/bin"
cp "$REPROOS_INSTALLER_BIN" "$STAGE_DIR/usr/bin/reproos-installer"
chmod +x "$STAGE_DIR/usr/bin/reproos-installer"
echo "[stage-de-rootfs] overlayed reproos-installer binary (bytes=$(stat -c %s "$STAGE_DIR/usr/bin/reproos-installer"))"

REPRO_CLI_BIN="$SOURCE_RUNTIME_REPRO_BIN"
if [ -x "$REPRO_CLI_BIN" ]; then
  _repro_magic=""
  IFS= read -r -N 4 _repro_magic < "$REPRO_CLI_BIN" 2>/dev/null || true
  if [ "$_repro_magic" != $ELF ]; then
    _repro_real="$(readlink -f "$REPRO_CLI_BIN" 2>/dev/null || printf "%s" "$REPRO_CLI_BIN")"
    _repro_wrapped="$(dirname "$_repro_real")/.reprobuild-wrapped"
    if [ -x "$_repro_wrapped" ]; then
      REPRO_CLI_BIN="$_repro_wrapped"
    fi
  fi
fi
if [ ! -x "$REPRO_CLI_BIN" ]; then
  echo "[stage-de-rootfs] repro CLI binary missing or not executable at $REPRO_CLI_BIN" >&2
  echo "[stage-de-rootfs] build the sibling reprobuild repository first: \`repro build\`" >&2
  exit 67
fi
cp "$REPRO_CLI_BIN" "$STAGE_DIR/usr/bin/repro"
chmod +x "$STAGE_DIR/usr/bin/repro"
echo "[stage-de-rootfs] overlayed repro CLI (bytes=$(stat -c %s "$STAGE_DIR/usr/bin/repro"))"

# ---------------------------------------------------------------------------
# Phase 6b: replace bootstrap runtime paths with source recipe providers.
#
# The bootstrap closure mirrored above is temporary evidence used to
# translate legacy RPATH entries, including dlopen-only paths that do not
# appear in DT_NEEDED. normalize-source-runtime.sh first verifies that every
# direct ELF dependency has a staged source provider. It then rewrites
# RPATHs and PT_INTERP to those providers and the source glibc.
#
# Only after that audit succeeds do we delete both bootstrap store trees.
# The installed image therefore has no Nix-derived runtime fallback under
# either /nix/store or /repro/store.
# ---------------------------------------------------------------------------

# Final split-output audit over the staged store itself. A prefix can
# enter through a later ELF/symlink closure iteration after the initial
# host-side expansion, so walk every staged propagation manifest to a
# fixed point before relocation.
propagated_mirrored=0
for propagation_iter in 1 2 3 4 5 6 7 8 9 10; do
  added=0
  while IFS= read -r prefix; do
    [ -d "$prefix" ] || continue
    dst="$STAGE_DIR$prefix"
    [ -e "$dst" ] && continue
    mkdir -p "$(dirname "$dst")"
    cp -a "$prefix" "$dst"
    added=$((added + 1))
    propagated_mirrored=$((propagated_mirrored + 1))
  done < <(
    find "$STAGE_DIR/nix/store" -path '*/nix-support/propagated-build-inputs' \
      -type f -exec cat {} + 2>/dev/null | tr '[:space:]' '\n' | \
      sed -nE 's|^(/nix/store/[^/]+)(/.*)?$|\1|p' | sort -u
  )
  [ "$added" -gt 0 ] || break
  if [ "$propagation_iter" -eq 10 ]; then
    echo "[stage-de-rootfs] staged propagated closure didn't converge" >&2
    exit 75
  fi
done
echo "[stage-de-rootfs] mirrored $propagated_mirrored propagated runtime prefixes"

# Stage default ReproOS agent/developer tools bundle (Agent Harbor, CodeTracer,
# git, rg, jq, make, binutils, Reprobuild daemons, etc.) before normalization so
# every staged ELF is rewritten to the image's from-source glibc and audited for
# zero /nix/store or /repro/store runtime dependencies.
REPROOS_TOOLS_BUNDLE_DIR="${REPROOS_TOOLS_BUNDLE_DIR:-}"
if [ -n "$REPROOS_TOOLS_BUNDLE_DIR" ] && [ -d "$REPROOS_TOOLS_BUNDLE_DIR" ]; then
  echo "[stage-de-rootfs] staging supporting tools bundle from $REPROOS_TOOLS_BUNDLE_DIR"
  for _tdir in opt usr/bin usr/lib usr/libexec usr/share usr/x86_64-pc-linux-gnu; do
    if [ -d "$REPROOS_TOOLS_BUNDLE_DIR/$_tdir" ]; then
      mkdir -p "$STAGE_DIR/$_tdir"
      cp -a "$REPROOS_TOOLS_BUNDLE_DIR/$_tdir/." "$STAGE_DIR/$_tdir/"
    fi
  done
  if [ -d "$STAGE_DIR/usr/share/applications" ]; then
    chmod 0644 "$STAGE_DIR/usr/share/applications"/*.desktop 2>/dev/null || true
  fi
fi

echo "[stage-de-rootfs] normalizing source-only runtime closure"
_extra_norm_bins=("$STAGE_DIR/usr/bin/reproos-installer" "$STAGE_DIR/usr/bin/repro")
for _reproos_app in reproos-settings reproos-remix reproos-agent; do
  if [ -f "$STAGE_DIR/usr/bin/$_reproos_app" ] && [ ! -L "$STAGE_DIR/usr/bin/$_reproos_app" ]; then
    _extra_norm_bins+=("$STAGE_DIR/usr/bin/$_reproos_app")
  fi
done
bash "$SCRIPT_DIR_SELF/normalize-source-runtime.sh" \
  "$STAGE_DIR" "$ISO_SRC_MIRROR_ROOT" "$SOURCE_GLIBC_LOADER" \
  "$SOURCE_GLIBC_VERSION" \
  "${_extra_norm_bins[@]}"

# libclingo is loaded by name at runtime and therefore is not visible to the
# normalizer's DT_NEEDED walk. Keep these source providers on repro's RUNPATH
# so hardware probing also works when callers sanitize LD_LIBRARY_PATH.
repro_runtime_rpath="$($patchelf_bin --print-rpath "$STAGE_DIR/usr/bin/repro")"
for runtime_dir in \
  /opt/repro/reprobuild-packages/packages/source/clingo/.repro/output/install/usr/lib \
  /opt/repro/reprobuild-packages/packages/source/sqlite/.repro/output/install/usr/lib \
  /opt/repro/reprobuild-packages/packages/source/gcc/.repro/output/install/usr/lib64; do
  if [ ! -d "$STAGE_DIR$runtime_dir" ]; then
    echo "[stage-de-rootfs] required source repro runtime library directory missing: $runtime_dir" >&2
    exit 67
  fi
  case ":$repro_runtime_rpath:" in
    *":$runtime_dir:"*) ;;
    *) repro_runtime_rpath="${repro_runtime_rpath:+$repro_runtime_rpath:}$runtime_dir" ;;
  esac
done
$patchelf_bin --set-rpath "$repro_runtime_rpath" "$STAGE_DIR/usr/bin/repro"

# Use the same image-namespace resolver as the ELF and shebang preflight.
# Development-only links within source mirrors remain outside this audit.
python3 "$SCRIPT_DIR_SELF/source-runtime-providers.py" "$STAGE_DIR" \
  "$ISO_SRC_MIRROR_ROOT" --audit-source-links --build-source-root "$SRC_RECIPES_ROOT"

for bootstrap_store in "$STAGE_DIR/nix" "$STAGE_DIR/repro/store"; do
  [ -e "$bootstrap_store" ] || continue
  chmod -R u+w "$bootstrap_store" 2>/dev/null || true
  rm -rf "$bootstrap_store"
done

if { [ -d "$STAGE_DIR/nix" ] && \
     find "$STAGE_DIR/nix" -mindepth 1 -print -quit | grep -q .; } || \
   { [ -d "$STAGE_DIR/repro/store" ] && \
     find "$STAGE_DIR/repro/store" -mindepth 1 -print -quit | grep -q .; }; then
  echo "[stage-de-rootfs] bootstrap runtime store residue remains" >&2
  exit 75
fi
echo "[stage-de-rootfs] source-only runtime closure verified"

# ---------------------------------------------------------------------------
# Phase 7: rebuild ld.so.cache so dlopen(bare-name) calls inside DE
# binaries find shared libs that aren't reachable via embedded RPATH.
# We feed every from-source install-mirror /lib + /lib64 into
# /etc/ld.so.conf.d/ and let /sbin/ldconfig process the staged root.
# ---------------------------------------------------------------------------

mkdir -p "$STAGE_DIR/etc/ld.so.conf.d"
{
  # From-source install-mirror lib dirs.
  for d in "$ISO_SRC_MIRROR_ROOT"/*/.repro/output/install/usr/lib \
           "$ISO_SRC_MIRROR_ROOT"/*/.repro/output/install/usr/lib64; do
    if [ -d "$d" ]; then
      echo "${d#$STAGE_DIR}"
    fi
  done
  # M9.R.27.1 — REMOVED the from-source install-mirror INTERNAL subdir
  # scan (mutter-15/, qt6/plugins/, etc.).  The M9.R.26.5 DSL fix to
  # `m9r14fEmitRpathPatchScript` bakes every internal versioned subdir
  # into the per-recipe RPATH at install-mirror time, and the M9.R.27.1
  # mutter rebuild proved end-to-end that the rebuilt mutter's
  # libmutter-15.so.0 + the internal mutter-15/libmutter-*-15.so libs
  # all carry the right RPATH entry.  No more ld.so.conf fall-through
  # needed — pure embedded RPATH does the job.
  # Private GNOME Shell / Mutter shared-library subdirs for GJS typelib dlopen.
  for _gnome_priv in /usr/lib/mutter-15 /usr/lib/gnome-shell; do
    if [ -d "$STAGE_DIR$_gnome_priv" ] || [ -L "$STAGE_DIR$_gnome_priv" ]; then
      echo "$_gnome_priv"
    fi
  done
  # Standard fallbacks for the slim Debian base.
  echo "/usr/lib"
  echo "/usr/lib64"
} > "$STAGE_DIR/etc/ld.so.conf.d/zz-reproos-overlay.conf"

chroot_ldconfig="$STAGE_DIR/sbin/ldconfig"
source_ldconfig=""
for candidate in \
  "$ISO_SRC_MIRROR_ROOT/glibc/.repro/output/install/usr/sbin/ldconfig" \
  "$ISO_SRC_MIRROR_ROOT/glibc/.repro/output/install/sbin/ldconfig"; do
  if [ -x "$candidate" ]; then
    source_ldconfig="$candidate"
    break
  fi
done
if python3 "$SCRIPT_DIR_SELF/source-runtime-providers.py" "$STAGE_DIR" \
     "$ISO_SRC_MIRROR_ROOT" --check "/sbin/ldconfig" --executable >/dev/null && \
   [ -n "$source_ldconfig" ]; then
  # M9.R.37.3 — ``chroot $STAGE_DIR /sbin/ldconfig`` requires root
  # privilege (Linux's mount-namespace barrier).  The engine runs the
  # ISO build as the invoking user, NOT root, so the chroot syscall
  # returned EPERM, ldconfig never ran, and ld.so.cache was either
  # absent (causing every bare-name dlopen to fall through to the
  # Debian system cache) or left at the 16027-byte base-rootfs.tar.xz
  # fossil (which Knew NOTHING about the from-source install-mirrors).
  # Concretely: ``mkfs.ext4`` shipped via ``e2fsprogs/.repro/output/
  # install/usr/sbin/mkfs.ext4`` failed at runtime with exit 127
  # because its DT_NEEDED libs (libext2fs.so.2, libcom_err.so.2,
  # libe2p.so.2) were ABSENT from /etc/ld.so.cache, and the binary's
  # own DT_RUNPATH did NOT include its sister-lib dir.  ``repro disk
  # apply`` consequently failed at Phase 2 / step mkfs.ext4 with
  # ``mkfs.ext4 failed (exit 127)``, which surfaced to the M9.R.36
  # investigation as a "silent installer wedge after Qt init".
  #
  # ``ldconfig -r <root>`` does what chroot+ldconfig does but WITHOUT
  # requiring chroot privilege -- it pretends ``<root>`` is "/" for
  # all path resolution + writes the cache at ``<root>/etc/ld.so.cache``.
  # This is the canonical unprivileged-build replacement Debian's
  # debootstrap + Arch's pacstrap both use.
  ldconfig_log="$STAGE_DIR/tmp/reproos-ldconfig.log"
  mkdir -p "$(dirname "$ldconfig_log")"
  # Give the staging copy a host-resolvable source interpreter so the kernel
  # executes ldconfig as the main image. Invoking ld.so as a command hides the
  # target image from preload monitors and makes dependency evidence incomplete.
  ldconfig_runner="$(realpath -m "$STAGE_DIR/tmp/reproos-ldconfig")"
  source_ldconfig_interpreter="$($patchelf_bin --print-interpreter \
    "$source_ldconfig" 2>/dev/null || true)"
  if [ -z "$source_ldconfig_interpreter" ]; then
    echo "[stage-de-rootfs] source ldconfig must be dynamically linked for observable cache generation" >&2
    exit 67
  fi
  cp -a "$source_ldconfig" "$ldconfig_runner"
  "$patchelf_bin" --set-interpreter "$SOURCE_GLIBC_LOADER_RUNNER" \
    "$ldconfig_runner"
  "$patchelf_bin" --force-rpath \
    --set-rpath "$SOURCE_GLIBC_RUNTIME_DIR_RUNNER" \
    "$ldconfig_runner"
  if ! "$ldconfig_runner" -r "$STAGE_DIR" >"$ldconfig_log" 2>&1; then
    cat "$ldconfig_log" >&2
    rm -f "$ldconfig_runner"
    rm -f "$ldconfig_log"
    echo "[stage-de-rootfs] source ldconfig failed" >&2
    exit 1
  fi
  rm -f "$ldconfig_runner"
  grep -vE 'is not a symbolic link|file format not recognized' \
    "$ldconfig_log" || true
  rm -f "$ldconfig_log"
  if [ ! -s "$STAGE_DIR/etc/ld.so.cache" ]; then
    echo "[stage-de-rootfs] source ldconfig did not create ld.so.cache" >&2
    exit 1
  fi
  echo "[stage-de-rootfs] rebuilt ld.so.cache via /sbin/ldconfig -r $STAGE_DIR (size: $(stat -c %s "$STAGE_DIR/etc/ld.so.cache" 2>/dev/null || echo missing))"
else
  echo "[stage-de-rootfs] no source ldconfig at $chroot_ldconfig" >&2
  exit 1
fi

# Both supported profiles are passwordless: live uses sudo, installed config
# requires wheel membership. Replace the FHS entry, not its package-store target.
rm -f "$STAGE_DIR/etc/sudoers"
cp "$SCRIPT_DIR_SELF/../config/sudoers" "$STAGE_DIR/etc/sudoers"
chmod 0440 "$STAGE_DIR/etc/sudoers"
# Without a sudo PAM service the fail-closed 'other' service denies accounts
# even when sudoers authorizes a passwordless command.
rm -f "$STAGE_DIR/etc/pam.d/sudo"
cp "$SCRIPT_DIR_SELF/../config/pam-sudo" "$STAGE_DIR/etc/pam.d/sudo"
chmod 0644 "$STAGE_DIR/etc/pam.d/sudo"

echo "[stage-de-rootfs] stage-dir bytes=$(du -sb "$STAGE_DIR" | awk '{print $1}')"
