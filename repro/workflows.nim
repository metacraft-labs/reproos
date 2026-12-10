## Automated checks and interactive ReproOS development workflows.

import std/strutils
import repro_project_dsl
import repro_dsl_stdlib/packages/sh
import repro_dsl_stdlib/packages/nix
# The Nim-based gates below compile and run a Nim test through
# tests/nim-gate.sh. Their provisioning metadata has to be REGISTERED, not
# merely named: `toInterfaceToolUse` copies the provisioning block off the
# package whose name matches the `uses:` selector, and it only sees packages
# whose module was imported before `package reproosWorkflows:` fires. Without
# these imports the selectors below resolve to nothing and the plan dies with
# "no stdlib provisioning channel declared on the tool use".
#
# None of `nim`, `clang`, `git` or `mkdir` has a sibling from-source recipe in
# reprobuild-packages, so under this project's `defaultToolProvisioning
# "from-source"` each falls through to the pinned-nixpkgs channel these modules
# declare. That is the whole reason `clang` is the declared C/C++ compiler
# rather than `gcc`: reprobuild-packages DOES carry a from-source `gcc`, and
# naming it would make every always-on gate bootstrap a GCC before it could
# run.
import repro_dsl_stdlib/packages/nim
import repro_dsl_stdlib/packages/clang
import repro_dsl_stdlib/packages/git
# `mkdir` (and the rest of the coreutils command names) live here, and so
# do `mkfs.vfat` and `xz`.
import repro_dsl_stdlib/packages/host_system_tools
# `install-file` is coreutils' `install`, which the first-boot enrollment
# script runs; it lives in its own module.
import repro_dsl_stdlib/packages/coreutils_install
# The system emulator, the software TPM and the two FAT applets the opt-in
# measured-boot edge runs. Registered for the same reason as the modules
# above: `toInterfaceToolUse` only sees packages whose module was imported
# before `package reproosWorkflows:` fires.
import ./measured_boot_tools
import ./cloud_image_tools
import repro_resources/run_edge
import ./image_metadata_tools
import ./android_image_tools

import "../apps/reproos-installer/package" as installerPackage
import "../recipes/reproos-iso/package" as isoPackage
import "../recipes/reproos-image/package" as imagePackage
import "../recipes/reproos-container/package" as containerPackage

const enrollmentScriptTools = [
  # Every gate that runs the shipped `reproos-first-boot-enroll` script
  # names these identities: its interpreter (`bash`, as the tests invoke
  # it) and every command it runs on a root-prefixed tree in test mode. A
  # build action's PATH holds only the identities it declares, so a gate
  # that names `python3` alone dies on the script's first `mkdir` with
  # exit 127. `umount` detaches systemd's transient read-only
  # /etc/machine-id; `mount` and `ssh-keygen` are absent because test mode
  # supplies the enrollment directory and host-key fingerprint.
  "python3", "bash", "awk", "grep", "tr", "cat", "mkdir", "chmod", "touch",
  "mv", "install-file", "umount"]

proc withToolIdentities(action: BuildActionDef;
                        tools: openArray[string]): BuildActionDef =
  appendRegisteredActionToolIdentityRefs(action.id, tools)
  action

proc optInLayers(runnable: openArray[(string, string)] = [];
                 unreachable: openArray[string] = []):
    seq[(string, string)] =
  ## The environment a gate action declares about its OPT-IN LAYERS.
  ##
  ## Several gates below are built in layers: an always-on layer that needs
  ## nothing but the Nim gate toolchain, and one or more expensive layers
  ## asked for with an environment variable. Until those variables were
  ## declared here they were merely INHERITED — the engine layers an
  ## action's environment over the one it was launched with, so the
  ## variable reached the script either way, but it contributed nothing to
  ## the action's cache key. A build could therefore replay a result
  ## computed under a different setting of it and report success.
  ##
  ## Declaring the variable fixes both halves at once. The declared value
  ## REPLACES the inherited one, so an ambient export can no longer change
  ## what a build action does; and the (name, value) pair is mixed into the
  ## action's weak fingerprint, so two settings are two cache entries.
  ##
  ## ``unreachable`` names the layers this action CANNOT run whatever the
  ## caller asks for. That is not pessimism, it is the shape of these
  ## layers: an action's PATH carries exactly the tools its recipe
  ## declares, and these layers need ``veritysetup``, ``mkfs.ext4``,
  ## ``mkfs.vfat``, ``sgdisk``, ``mmd`` and friends — every one of them a
  ## from-source package here, so declaring one would make the gate
  ## bootstrap a source package before it could run — plus, for most of
  ## them, ``sudo``, a loopback block device or a kernel module. A
  ## hermetic action has none of that.
  ##
  ## ``tests/gate_layers.nim`` reads what is declared here and turns it
  ## into the gate's behaviour: a layer asked for but unreachable FAILS
  ## naming the ambient command that would run it, and a layer that was not
  ## asked for is reported as "unreachable here" rather than as "not
  ## requested", because those two are not the same statement and the
  ## summary line used to spell them the same way.
  ##
  ## THE TWO CLASSES ARE DECLARED DIFFERENTLY, AND THE DIFFERENCE IS THE
  ## WHOLE DESIGN.
  ##
  ##   * A ``runnable`` layer gets its own variable declared with the value
  ##     this action chose — spelled as a ``(name, value)`` pair, because
  ##     the value is the whole point and a bare name would have to default
  ##     to one of the two settings. That closes the inheritance channel
  ##     AND puts the setting in the key, which is what stops the engine
  ##     replaying one setting's result under another. The two settings are
  ##     two actions, because a value read from the host at graph time
  ##     would be snapshotted by the provider-graph and lowered-graph
  ##     caches.
  ##
  ##   * An ``unreachable`` layer gets its NAME listed and NOTHING ELSE.
  ##     Declaring its variable would be actively worse than leaving it
  ##     alone: the declared value replaces the inherited one, so an
  ##     operator who exported ``REPROOS_UKI_BOOT_GATE=1`` and ran
  ##     ``repro build`` would have the request silently overwritten and
  ##     get a green skip — the exact silent-green shape this whole
  ##     mechanism exists to remove. Left undeclared, the request is
  ##     inherited, the gate SEES that it was asked for, and it fails.
  ##
  ## An unkeyed inherited request is only safe because every gate action
  ## here is ``cacheable = false``, so no result of one setting can ever be
  ## replayed under another. ``tests/test_optin_layers.nim`` holds that
  ## pairing structurally rather than leaving it to this comment: an action
  ## that names an unreachable layer and is cacheable turns it red.
  var declared: seq[string] = @[]
  for (name, value) in runnable:
    declared.add(name)
    result.add((name, value))
  for name in unreachable:
    declared.add(name)
  result.add(("REPRO_GATE_DECLARED_LAYERS", declared.join(",")))
  result.add(("REPRO_GATE_UNREACHABLE_LAYERS", @unreachable.join(",")))

proc withHostVmRuntime(command: string): string =
  ## Prefer an available unprivileged libvirt session when no system daemon is
  ## running. Start that session after a host reboot when the provisioned
  ## libvirt package is available. This keeps local VM workflows usable on
  ## NixOS and WSL hosts while preserving explicit operator configuration and
  ## system-libvirt defaults.
  ## Host VM tools must resolve libraries from the host ABI, not the source
  ## package closure used by ReproOS build actions.
  ## These no-op references declare overrides consumed by nested scripts as
  ## reprobuild environment passthroughs.
  "unset LD_LIBRARY_PATH DYLD_LIBRARY_PATH; " &
    ": \"${REPROOS_VM_STATE_DIR:-}\" \"${REPROOS_VM_BACKEND:-}\" " &
    "\"${REPROOS_VM_ACCELERATION:-}\" \"${REPROOS_UNATTENDED_ISO:-}\" " &
    "\"${REPROOS_VM_HARNESS_BIN:-}\" \"${VM_HARNESS_BIN:-}\" " &
    "\"${GUI_ASSERT_ROOT:-}\" \"${SSH_KEYGEN_BIN:-}\" " &
    "\"${XORRISO_BIN:-}\"; " &
    "if [ \"$(uname -s 2>/dev/null || true)\" = Linux ] && " &
    "[ -z \"${LIBVIRT_DEFAULT_URI:-}\" ] && " &
    "[ ! -S /run/libvirt/libvirt-sock ] && " &
    "[ ! -S /run/libvirt/virtqemud-sock ]; then " &
    "runtime_dir=${XDG_RUNTIME_DIR:-/run/user/$UID}; " &
    "session_sock=$runtime_dir/libvirt/libvirt-sock; " &
    "if [ ! -S \"$session_sock\" ]; then " &
    "command -v libvirtd >/dev/null 2>&1 || { " &
    "echo 'ReproOS VM workflow: libvirtd is unavailable' >&2; exit 69; }; " &
    "mkdir -p \"$runtime_dir/libvirt\" \"$HOME/.config/libvirt\" " &
    "\"$HOME/.cache/libvirt\" \"$HOME/.local/share/libvirt\"; " &
    "libvirtd -d; i=0; while [ ! -S \"$session_sock\" ] && " &
    "[ $i -lt 100 ]; do sleep 0.1; i=$((i + 1)); done; fi; " &
    "[ -S \"$session_sock\" ] || { " &
    "echo 'ReproOS VM workflow: libvirt session did not start' >&2; " &
    "exit 69; }; export XDG_RUNTIME_DIR=\"$runtime_dir\"; " &
    "export LIBVIRT_DEFAULT_URI=qemu:///session; fi; " & command

package reproosWorkflows:
  defaultToolProvisioning "from-source"

  uses:
    "sh"
    "bash"
    "cpio"
    "find"
    "gzip"
    "sed"
    "python3"
    "patchelf"
    "sort"
    "mktemp"
    "rm"
    "readlink"
    "dirname"
    "wc"
    "cut"
    "tail"
    "chmod"
    "touch"
    "mv"
    "head"
    "mksquashfs"
    "unsquashfs"
    # The Android image inspector's gate builds small ext4 and EROFS images
    # to read back; see repro/android_image_tools.nim.
    "mke2fs"
    "e2fsck"
    "mkfs.erofs"
    "nix"
    "vm-harness"
    "ssh"
    "ssh-keygen"
    "xorriso"
    # The rest of the first-boot enrollment script's tool set; see
    # `enrollmentScriptTools`.
    "awk"
    "grep"
    "tr"
    "cat"
    "install-file"
    "umount"
    # The Nim-gate tool set. `nim` compiles every tests/test_*.nim gate and
    # `mkdir` creates its build directory. `clang` is the compiler those
    # gates compile WITH -- `nim c` lowers Nim to C and shells out to a C
    # compiler, and the installer parity gate additionally compiles the
    # shipped disk_layouts.cpp as `c++`; both come out of the same clang
    # bin directory. `git` lets the disk-layout gate re-derive its golden
    # from an earlier revision of the driver instead of skipping that
    # case. A `uses:` entry is necessary but NOT sufficient -- the
    # action has to name it too,
    # which is what the .withToolIdentities([...]) calls below do.
    "nim"
    "mkdir"
    "clang"
    "git"
    # The opt-in measured-boot edge's own tool set, and nothing else uses
    # it. `qemu-system-x86_64` emulates the machine, `swtpm` is the TPM 2.0
    # behind its `tpm-tis` device, and `mkfs.vfat`/`mmd`/`mcopy` build the
    # EFI system partition the firmware loads the measured image from.
    # `xz` decompresses the guest kernel's TPM drivers when they are
    # modular. Declared here as a `uses:` entry so the resolver has
    # something to resolve; the ONE action that names them is the opt-in
    # edge, and the always-on measurement gate deliberately names none of
    # them.
    #
    # `xz` is the only one of these with a sibling from-source recipe in
    # this project's corpus, so it is the only one `from-source` routes
    # there rather than to a pinned channel. Every other recipe here that
    # touches a compressed archive already names it, so the opt-in edge
    # adds no build that the image and ISO paths do not already carry.
    # It is also the only one of the six the boot layer can do without:
    # it is needed when, and only when, the guest kernel's TPM drivers
    # are compressed modules rather than built in.
    "qemu-system-x86_64"
    # ReproOS Anywhere's VM gates also create and inspect qcow2 overlays,
    # fetch digest-pinned distribution images, and boot one emulated arm64
    # source to prove it is refused.
    "qemu-img"
    "qemu-system-aarch64"
    "curl"
    "swtpm"
    "mkfs.vfat"
    "mmd"
    "mcopy"
    "xz"

  devEnv:
    useTool("python3")
    useTool("vm-harness")
    useTool("ssh")
    task("vm-ssh",
      command = withHostVmRuntime("python3 tools/reproos-vm.py ssh --"),
      description = "Open an interactive shell in the retained installed VM")
    task("vm-exec",
      command = withHostVmRuntime("python3 tools/reproos-vm.py exec --"),
      description = "Execute a command in the retained installed VM")
    task("vm-status",
      command = withHostVmRuntime("python3 tools/reproos-vm.py status"),
      description = "Inspect installed VM identity and runtime state")
    task("vm-logs",
      command = withHostVmRuntime("python3 tools/reproos-vm.py logs"),
      description = "Read retained installed VM serial output")
    task("vm-stop",
      command = withHostVmRuntime("python3 tools/reproos-vm.py stop"),
      description = "Stop the installed VM and preserve its writable disk")
    task("vm-destroy",
      command = withHostVmRuntime("python3 tools/reproos-vm.py destroy"),
      description = "Remove installed VM runtime and preserve persistent state")

  build:
    let sourceComposition = shell(
      command = "python3 tests/check_source_composition.py",
      actionId = "reproos.check-source-composition",
      extraInputs = @[
        "tests/check_source_composition.py",
        "tools/reproos_image_metadata.py",
        "AGENTS.md",
        "README.md",
        "repro.nim",
        "apps/reproos-installer/package.nim",
        "recipes/reproos-iso/package.nim",
        "recipes/reproos-image/package.nim",
        "repro/workflows.nim",
        "repro/package_sets.nim",
        "recipes/reproos-iso/scripts/stage-de-rootfs.sh",
        "recipes/reproos-iso/scripts/build-initramfs.sh",
        "recipes/reproos-iso/scripts/normalize-source-runtime.sh",
        "recipes/reproos-iso/scripts/source-runtime-providers.py",
        "recipes/reproos-iso/scripts/build-base-rootfs.sh",
        "recipes/reproos-iso/scripts/build-iso.sh",
        "recipes/reproos-image/scripts/build-reproos-image.sh",
        "recipes/reproos-image/scripts/configure-installed-root.sh",
        "recipes/reproos-image/scripts/stage-installed-root.sh",
        "recipes/reproos-image/scripts/build-verity-root.sh",
        "recipes/reproos-image/scripts/image-config.sh",
        "apps/reproos-installer/qml/main.qml",
        "apps/reproos-installer/qml/screens/DeSelect.qml",
        "apps/reproos-installer/qml/screens/Activities.qml",
      ],
      cacheable = false).withToolIdentities(["python3"])

    let installerScreenshots = shell(
      command = "bash tools/capture-installer-screens.sh --no-build \"$@\"",
      args = @["reproos-installer-screenshots"],
      actionId = "reproos.capture-installer-screens",
      deps = @[installerPackage.ReproosInstallerReadyActionId],
      extraInputs = @[
        "tools/capture-installer-screens.sh",
        "tools/installer-dev-runtime.sh",
      ],
      cacheable = false).withToolIdentities(["bash"])
    run("installer-screenshots", build = installerScreenshots.id,
      owningPackage = "reproosWorkflows")

    let previewInstaller = shell(
      command = "bash tools/run-installer-preview.sh --no-build \"$@\"",
      args = @["reproos-installer-preview"],
      actionId = "reproos.preview-installer",
      deps = @[installerPackage.ReproosInstallerReadyActionId],
      extraInputs = @[
        "tools/run-installer-preview.sh",
        "tools/installer-dev-runtime.sh",
      ],
      cacheable = false).withToolIdentities(["bash"])
    run("installer", build = previewInstaller.id,
      owningPackage = "reproosWorkflows")

    let testInstallerPreview = shell(
      command = "bash tests/test-installer-preview.sh",
      actionId = "reproos.test-installer-preview",
      deps = @[installerPackage.ReproosInstallerReadyActionId],
      extraInputs = @[
        "tests/test-installer-preview.sh",
        "tools/installer-dev-runtime.sh",
        "tests/fixtures/auto-config-minimal.toml",
        "tests/golden/installer-artifacts/auto-config.toml",
      ],
      cacheable = false).withToolIdentities(["bash"])
    discard target("test-installer-preview", testInstallerPreview)

    let testInstallerVisuals = shell(
      command = "bash tests/test-installer-visuals.sh \"$@\"",
      args = @["reproos-installer-visuals"],
      actionId = "reproos.test-installer-visuals",
      deps = @[installerPackage.ReproosInstallerReadyActionId],
      extraInputs = @[
        "tests/test-installer-visuals.sh",
        "tests/test_installer_visuals.nim",
        "tools/capture-installer-screens.sh",
        "tools/installer-dev-runtime.sh",
        "tests/golden/installer-screens",
      ],
      cacheable = false).withToolIdentities(["bash", "nix"])
    discard target("test-installer-visuals", testInstallerVisuals)
    run("installer-accept-goldens", build = testInstallerVisuals.id,
      args = @["--update-goldens"], owningPackage = "reproosWorkflows")

    let inspectInstallerVmFrame = shell(
      command = "bash tests/test-installer-vm-frame.sh \"$@\"",
      args = @["reproos-installer-vm-frame"],
      actionId = "reproos.inspect-installer-vm-frame",
      extraInputs = @[
        "tests/test-installer-vm-frame.sh",
        "tests/test_installer_vm_frame.nim",
      ],
      cacheable = false).withToolIdentities(["bash", "nix"])
    run("installer-vm-frame", build = inspectInstallerVmFrame.id,
      owningPackage = "reproosWorkflows")

    let captureInstallerVmScreenshot = shell(
      command = withHostVmRuntime(
        "bash tests/test-installer-vm-screenshot.sh \"$@\""),
      args = @["reproos-installer-vm-screenshot"],
      actionId = "reproos.capture-installer-vm-screenshot",
      deps = @[isoPackage.ReproosIsoBuildActionId],
      extraInputs = @[
        "tests/test-installer-vm-screenshot.sh",
        "tests/test-installer-vm-frame.sh",
        "tests/test_installer_vm_frame.nim",
      ],
      cacheable = false).withToolIdentities(["bash", "nix", "vm-harness"])
    run("installer-vm-screenshot", build = captureInstallerVmScreenshot.id,
      owningPackage = "reproosWorkflows")

    let testInstallerArtifacts = shell(
      command = "bash tests/test-installer-artifacts.sh",
      actionId = "reproos.test-installer-artifacts",
      deps = @[installerPackage.ReproosInstallerReadyActionId],
      extraInputs = @[
        "tests/test-installer-artifacts.sh",
        "tests/fixtures/auto-config-minimal.toml",
        "tests/golden/installer-artifacts",
      ],
      cacheable = false).withToolIdentities(["bash"])
    discard target("test-installer-artifacts", testInstallerArtifacts)

    let testRemoteAccessConfiguration = shell(
      command = "python3 tests/test_machine_config.py " &
        "MachineConfigurationTests." &
        "test_remote_access_configuration_validation",
      actionId = "reproos.test-remote-access-configuration",
      extraInputs = @[
        "tests/test_machine_config.py",
        "tools/reproos-machine-config.py",
        "tests/fixtures/auto-config-minimal.toml",
        "recipes/reproos-image/scripts/reproos-first-boot-enroll",
      ],
      cacheable = false).withToolIdentities(enrollmentScriptTools)
    discard target("test_remote_access_configuration_validation",
      testRemoteAccessConfiguration)

    # First-boot enrollment under systemd's transient read-only
    # /etc/machine-id: runs the shipped script inside an unprivileged user +
    # mount namespace with that mount reproduced, and checks that every
    # copy of the enrollment unit is ordered after the machine-id commit.
    let testEnrollmentTransientMachineId = shell(
      command = "python3 tests/test_machine_config.py " &
        "MachineConfigurationTests." &
        "test_enrollment_commits_machine_id_under_transient_mount " &
        "MachineConfigurationTests." &
        "test_enrollment_units_order_after_machine_id_commit",
      actionId = "reproos.test-enrollment-transient-machine-id",
      extraInputs = @[
        "tests/test_machine_config.py",
        "tools/reproos-machine-config.py",
        "tests/fixtures/auto-config-minimal.toml",
        "recipes/reproos-image/scripts/reproos-first-boot-enroll",
        "recipes/reproos-image/scripts/configure-installed-root.sh",
        "recipes/reproos-iso/scripts/stage-de-rootfs.sh",
        "tests/anywhere/fixture/payload.nix",
      ],
      cacheable = false).withToolIdentities(enrollmentScriptTools)
    discard target("test_enrollment_commits_machine_id_under_transient_mount",
      testEnrollmentTransientMachineId)

    let testInstanceSecretsCacheKey = shell(
      command = "python3 tests/test_machine_config.py " &
        "MachineConfigurationTests." &
        "test_instance_secrets_do_not_affect_public_image_cache_key",
      actionId = "reproos.test-instance-secrets-cache-key",
      extraInputs = @[
        "tests/test_machine_config.py",
        "tools/reproos-machine-config.py",
        "tests/fixtures/auto-config-minimal.toml",
        "tests/fixtures/instance-enrollment.toml",
      ],
      cacheable = false).withToolIdentities(["python3"])
    discard target("test_instance_secrets_do_not_affect_public_image_cache_key",
      testInstanceSecretsCacheKey)

    # Cloud Images M1: every provider metadata adapter produces the one
    # first-boot enrollment contract, and spoofed or changed instance identity
    # enrolls nothing.
    let cloudMetadataInputs = @[
      "tests/test_cloud_metadata.py",
      "tools/reproos-cloud-metadata.py",
      "tests/fixtures/auto-config-minimal.toml",
      "tests/fixtures/cloud-metadata",
      "recipes/reproos-image/scripts/reproos-first-boot-enroll",
    ]
    let testCloudFirstBootContract = shell(
      command = "python3 tests/test_cloud_metadata.py CloudFirstBootContract",
      actionId = "reproos.test-cloud-first-boot-contract",
      extraInputs = cloudMetadataInputs,
      cacheable = false).withToolIdentities(enrollmentScriptTools)
    discard target("test_cloud_first_boot_contract_across_metadata_adapters",
      testCloudFirstBootContract)

    let testCloudMetadataSpoofing = shell(
      command = "python3 tests/test_cloud_metadata.py CloudMetadataSpoofing",
      actionId = "reproos.test-cloud-metadata-spoofing",
      extraInputs = cloudMetadataInputs,
      cacheable = false).withToolIdentities(enrollmentScriptTools)
    discard target("test_cloud_metadata_spoofing_fails_identity_checks",
      testCloudMetadataSpoofing)

    # Cloud Images M2: two conversions of one disk into every provider
    # format are byte-identical, and each format is what its provider asks for.
    let testCloudImageFormats = shell(
      command = "python3 tests/test_cloud_image_formats.py",
      actionId = "reproos.test-cloud-image-formats",
      extraInputs = @[
        "tests/test_cloud_image_formats.py",
        "tools/reproos-cloud-image.py",
      ],
      cacheable = false).withToolIdentities(["python3", "qemu-img"])
    discard target("verify_cloud_image_formats_are_reproducible",
      testCloudImageFormats)

    let testReproosVmWorkflow = shell(
      command = "python3 tests/test_reproos_vm.py",
      actionId = "reproos.test-vm-install-workflow",
      extraInputs = @[
        "tests/test_reproos_vm.py",
        "tools/reproos-vm.py",
        "recipes/reproos-image/scripts/reproos-installed-boot-evidence",
        "apps/reproos-installer/src/installer_state.cpp",
        "recipes/reproos-iso/scripts/stage-de-rootfs.sh",
      ],
      cacheable = false).withToolIdentities(["python3"])
    discard target("test_unattended_vm_rejects_live_media_false_positive",
      testReproosVmWorkflow)

    let cacheBackfill = shell(
      command = "python3 tools/cache_reproos_packages.py \"$@\"",
      args = @["reproos-cache-backfill"],
      actionId = "reproos.cache-source-packages",
      deps = @[sourceComposition.id],
      extraInputs = @[
        "tools/cache_reproos_packages.py",
        "tests/check_source_composition.py",
        "repro/package_sets.nim",
      ],
      cacheable = false).withToolIdentities(["python3"])
    run("cache-backfill", build = cacheBackfill.id,
      owningPackage = "reproosWorkflows")

    let testCacheBackfill = shell(
      command = "python3 tests/test_cache_reproos_packages.py",
      actionId = "reproos.test-cache-backfill",
      extraInputs = @[
        "tests/test_cache_reproos_packages.py",
        "tools/cache_reproos_packages.py",
      ],
      cacheable = false).withToolIdentities(["python3"])
    discard target("test-cache-backfill", testCacheBackfill)

    let testIncusProjection = shell(
      command = "python3 tests/test_incus_projection.py",
      actionId = "reproos.test-incus-projection",
      extraInputs = @[
        "tests/test_incus_projection.py",
        "tests/fixtures/auto-config-minimal.toml",
        "tests/golden/installer-artifacts",
        "recipes/reproos-container/scripts/project-incus-config.py",
      ],
      cacheable = false).withToolIdentities(["python3"])
    discard target("test-incus-projection", testIncusProjection)

    let testIncusHelper = shell(
      command = "python3 tests/test_reproos_incus_helper.py",
      actionId = "reproos.test-incus-helper",
      extraInputs = @[
        "tests/test_reproos_incus_helper.py",
        "tools/reproos-incus.sh",
      ],
      cacheable = false).withToolIdentities(["python3", "bash"])
    discard target("test-incus-helper", testIncusHelper)

    let testIncusPublication = shell(
      command = "python3 tests/test_incus_publication.py",
      actionId = "reproos.test-incus-publication",
      extraInputs = @[
        "tests/test_incus_publication.py",
        "tools/reproos-incus-publication.py",
      ],
      cacheable = false).withToolIdentities(["python3", "ssh", "ssh-keygen"])
    discard target("test-incus-publication", testIncusPublication)

    let testIncusPublicationRollback = shell(
      command = "python3 tests/test_incus_publication_rollback.py",
      actionId = "reproos.test-incus-publication-rollback",
      extraInputs = @[
        "tests/test_incus_publication_rollback.py",
        "tests/test_incus_publication.py",
        "tools/reproos-incus-publication.py",
      ],
      cacheable = false).withToolIdentities(["python3", "ssh", "ssh-keygen"])
    discard target("test-incus-publication-rollback",
      testIncusPublicationRollback)

    let testIncusSecondHost = shell(
      command = "bash tests/test-incus-second-host.sh",
      actionId = "reproos.test-incus-second-host",
      extraInputs = @[
        "tests/test-incus-second-host.sh",
        "tests/remote-incus-acceptance.sh",
        "tools/reproos-incus-publication.py",
      ],
      cacheable = false).withToolIdentities(["bash", "ssh", "ssh-keygen"])
    discard target("test-incus-second-host", testIncusSecondHost)

    let testVmIncusParityChecker = shell(
      command = "python3 tests/test_vm_incus_parity_checker.py",
      actionId = "reproos.test-vm-incus-parity-checker",
      extraInputs = @[
        "tests/test_vm_incus_parity_checker.py",
        "tests/check_vm_incus_parity.py",
        "tests/fixtures/auto-config-minimal.toml",
        "tests/golden/installer-artifacts",
      ],
      cacheable = false).withToolIdentities(["python3"])
    discard target("test-vm-incus-parity-checker", testVmIncusParityChecker)

    let importIncus = shell(
      command = "bash tools/reproos-incus.sh import",
      actionId = "reproos.incus-import",
      deps = @[containerPackage.ReproosIncusImageActionId],
      extraInputs = @["tools/reproos-incus.sh"],
      cacheable = false).withToolIdentities(["bash", "vm-harness"])
    run("incus-import", build = importIncus.id,
      owningPackage = "reproosWorkflows")

    let launchIncus = shell(
      command = "bash tools/reproos-incus.sh launch",
      actionId = "reproos.incus-launch",
      deps = @[containerPackage.ReproosIncusImageActionId],
      extraInputs = @["tools/reproos-incus.sh"],
      cacheable = false).withToolIdentities(["bash", "vm-harness"])
    run("incus-launch", build = launchIncus.id,
      owningPackage = "reproosWorkflows")

    let shellIncus = shell(
      command = "bash tools/reproos-incus.sh shell",
      actionId = "reproos.incus-shell",
      extraInputs = @["tools/reproos-incus.sh"],
      cacheable = false).withToolIdentities(["bash", "vm-harness"])
    run("incus-shell", build = shellIncus.id,
      owningPackage = "reproosWorkflows")

    let logsIncus = shell(
      command = "bash tools/reproos-incus.sh logs",
      actionId = "reproos.incus-logs",
      extraInputs = @["tools/reproos-incus.sh"],
      cacheable = false).withToolIdentities(["bash", "vm-harness"])
    run("incus-logs", build = logsIncus.id,
      owningPackage = "reproosWorkflows")

    let destroyIncus = shell(
      command = "bash tools/reproos-incus.sh destroy",
      actionId = "reproos.incus-destroy",
      extraInputs = @["tools/reproos-incus.sh"],
      cacheable = false).withToolIdentities(["bash", "vm-harness"])
    run("incus-destroy", build = destroyIncus.id,
      owningPackage = "reproosWorkflows")

    let publishIncus = shell(
      command = "python3 tools/reproos-incus-publication.py publish \"$@\"",
      args = @["reproos-incus-publish"],
      actionId = "reproos.incus-publish",
      deps = @[containerPackage.ReproosIncusImageActionId],
      extraInputs = @["tools/reproos-incus-publication.py"],
      cacheable = false).withToolIdentities(["python3", "ssh", "ssh-keygen"])
    run("incus-publish", build = publishIncus.id,
      owningPackage = "reproosWorkflows")

    let pullIncus = shell(
      command = "python3 tools/reproos-incus-publication.py pull \"$@\"",
      args = @["reproos-incus-pull"],
      actionId = "reproos.incus-pull",
      extraInputs = @["tools/reproos-incus-publication.py"],
      cacheable = false).withToolIdentities(["python3", "ssh", "ssh-keygen"])
    run("incus-pull", build = pullIncus.id,
      owningPackage = "reproosWorkflows")

    let testIncusLifecycle = shell(
      command = "bash tests/test-incus-lifecycle.sh",
      actionId = "reproos.test-incus-lifecycle",
      deps = @[containerPackage.ReproosIncusImageActionId],
      extraInputs = @[
        "tests/test-incus-lifecycle.sh",
        "tools/reproos-incus.sh",
      ],
      cacheable = false).withToolIdentities([
        "bash", "python3", "vm-harness", "ssh", "ssh-keygen",
      ])
    discard target("test-incus-lifecycle", testIncusLifecycle)

    let testIncusParallelIsolation = shell(
      command = "bash tests/test-incus-parallel-isolation.sh",
      actionId = "reproos.test-incus-parallel-isolation",
      deps = @[containerPackage.ReproosIncusImageActionId],
      extraInputs = @[
        "tests/test-incus-parallel-isolation.sh",
        "tools/reproos-incus.sh",
      ],
      cacheable = false).withToolIdentities(["bash", "vm-harness"])
    discard target("test-incus-parallel-isolation", testIncusParallelIsolation)

    let testIncusReproducibility = shell(
      command = "bash tests/test-incus-image-reproducibility.sh",
      actionId = "reproos.test-incus-reproducibility",
      deps = @[containerPackage.ReproosIncusImageActionId],
      extraInputs = @[
        "tests/test-incus-image-reproducibility.sh",
        "recipes/reproos-container/scripts/build-incus-image.sh",
        containerPackage.ReproosIncusProjectionOutput,
        isoPackage.ReproosIsoRootfsOutput,
      ],
      cacheable = false).withToolIdentities([
        "bash", "python3", "tar", "xz",
      ])
    discard target("test-incus-reproducibility", testIncusReproducibility)

    let testVmIncusParity = shell(
      command = withHostVmRuntime(
        "bash tests/test-vm-incus-parity.sh"),
      actionId = "reproos.test-vm-incus-parity",
      deps = @[
        imagePackage.ReproosImageBuildActionId,
        containerPackage.ReproosIncusImageActionId,
      ],
      extraInputs = @[
        "tests/test-vm-incus-parity.sh",
        "tests/check_vm_incus_parity.py",
        "tests/test-installed-ssh.sh",
        "tools/reproos-incus.sh",
        "tests/fixtures/auto-config-minimal.toml",
        "tests/golden/installer-artifacts",
        containerPackage.ReproosIncusProjectionOutput,
      ],
      cacheable = false).withToolIdentities([
        "bash", "python3", "vm-harness", "ssh", "ssh-keygen",
      ])
    discard target("test-vm-incus-parity", testVmIncusParity)

    let bootIso = shell(
      command = withHostVmRuntime(
        "vm-harness boot --backend auto --source-image \"" &
        isoPackage.ReproosIsoOutput &
        "\" --kind iso --generation 2 --graphics vnc --video virtio " &
        "--viewer \"$@\""),
      args = @["reproos-boot-iso"],
      actionId = "reproos.boot-iso",
      deps = @[isoPackage.ReproosIsoBuildActionId],
      cacheable = false).withToolIdentities(["vm-harness"])
    run("boot-iso", build = bootIso.id,
      owningPackage = "reproosWorkflows")

    let installVm = shell(
      command = withHostVmRuntime(
        "python3 tools/reproos-vm.py install \"$@\""),
      args = @["reproos-vm-install"],
      actionId = "reproos.vm-install",
      deps = @[isoPackage.ReproosUnattendedIsoBuildActionId],
      extraInputs = @[
        "tools/reproos-vm.py",
        "tests/fixtures/auto-config-minimal.toml",
      ],
      cacheable = false).withToolIdentities([
        "python3", "vm-harness", "ssh", "ssh-keygen", "xorriso",
      ])
    run("vm-install", build = installVm.id,
      owningPackage = "reproosWorkflows")

    let installedVm = shell(
      command = withHostVmRuntime(
        "python3 tools/reproos-vm.py installed \"$@\""),
      args = @["reproos-vm-installed"],
      actionId = "reproos.vm-installed",
      deps = @[isoPackage.ReproosUnattendedIsoBuildActionId],
      extraInputs = @[
        "tools/reproos-vm.py",
        "tests/fixtures/auto-config-minimal.toml",
      ],
      cacheable = false).withToolIdentities([
        "python3", "vm-harness", "ssh", "ssh-keygen", "xorriso",
      ])
    run("vm-installed", build = installedVm.id,
      owningPackage = "reproosWorkflows")

    let verifyInstalledVmBoot = shell(
      command = withHostVmRuntime(
        "python3 tools/reproos-vm.py verify-installed-boot \"$@\""),
      args = @["reproos-vm-verify-installed-boot"],
      actionId = "reproos.vm-verify-installed-boot",
      extraInputs = @["tools/reproos-vm.py"],
      cacheable = false).withToolIdentities([
        "python3", "vm-harness", "ssh", "ssh-keygen",
      ])
    run("vm-verify-installed-boot", build = verifyInstalledVmBoot.id,
      owningPackage = "reproosWorkflows")

    let e2eUnattendedVmInstall = shell(
      command = withHostVmRuntime(
        "bash tests/e2e-unattended-vm-installs.sh"),
      actionId = "reproos.e2e-unattended-vm-install",
      deps = @[isoPackage.ReproosUnattendedIsoBuildActionId],
      extraInputs = @[
        "tests/e2e-unattended-vm-installs.sh",
        "tests/test-installed-desktop-frame.sh",
        "tests/test_installed_desktop_frame.nim",
        "tools/reproos-vm.py",
        "tests/fixtures/auto-config-minimal.toml",
      ],
      cacheable = false).withToolIdentities([
        "bash", "python3", "nix", "vm-harness", "ssh", "ssh-keygen", "xorriso",
      ])
    discard target("e2e_unattended_vm_installs_and_boots_target_disk",
      e2eUnattendedVmInstall)

    let e2eVmPersistentLifecycle = shell(
      command = withHostVmRuntime(
        "python3 tests/test-vm-persistent-lifecycle.py"),
      actionId = "reproos.e2e-vm-persistent-lifecycle",
      deps = @[e2eUnattendedVmInstall.id],
      extraInputs = @[
        "tests/test-vm-persistent-lifecycle.py", "tools/reproos-vm.py",
      ],
      cacheable = false).withToolIdentities([
        "python3", "vm-harness", "ssh", "ssh-keygen",
      ])
    discard target("e2e_vm_persistent_lifecycle", e2eVmPersistentLifecycle)

    let testVmSshHostKeyMismatch = shell(
      command = withHostVmRuntime(
        "bash tests/test-vm-ssh-host-key-mismatch.sh"),
      actionId = "reproos.test-vm-ssh-host-key-mismatch",
      deps = @[e2eVmPersistentLifecycle.id],
      extraInputs = @[
        "tests/test-vm-ssh-host-key-mismatch.sh",
        "tools/reproos-vm.py",
      ],
      cacheable = false).withToolIdentities([
        "bash", "python3", "vm-harness", "ssh", "ssh-keygen",
      ])
    discard target("test_vm_ssh_host_key_mismatch_fails_closed",
      testVmSshHostKeyMismatch)

    let testIso = shell(
      command = withHostVmRuntime(
        "vm-harness boot --backend auto --source-image \"" &
        isoPackage.ReproosIsoOutput &
        "\" --kind iso --expect \"Linux version\" --timeout-sec 300"),
      actionId = "reproos.test-iso",
      deps = @[isoPackage.ReproosIsoBuildActionId],
      cacheable = false).withToolIdentities(["vm-harness"])
    discard target("test-iso", testIso)

    let testIsoReproducibility = shell(
      command = "bash tests/test-iso-reproducibility.sh",
      actionId = "reproos.test-iso-reproducibility",
      deps = @[isoPackage.ReproosIsoBuildActionId],
      extraInputs = @[
        "tests/test-iso-reproducibility.sh",
        isoPackage.ReproosIsoRootfsOutput,
        isoPackage.ReproosIsoOutput,
        "recipes/reproos-iso/scripts/build-iso.sh",
        "recipes/reproos-iso/scripts/build-initramfs.sh",
        "recipes/reproos-iso/initramfs/init",
      ],
      cacheable = false).withToolIdentities([
        "bash",
        "busybox",
        "coreutils",
        "cpio",
        "dosfstools",
        "find",
        "gawk",
        "gzip",
        "grub",
        "kernel",
        "kmod",
        "mtools",
        "sed",
        "squashfs-tools",
        "xz",
        "xorriso",
        "zstd",
      ])
    discard target("test-iso-reproducibility", testIsoReproducibility)

    let bootImage = shell(
      command = withHostVmRuntime(
        "vm-harness boot --backend auto --source-image \"" &
        imagePackage.ReproosImageOutput &
        "\" --kind qcow2 --generation 2 --graphics vnc --video virtio " &
        "--viewer \"$@\""),
      args = @["reproos-boot-image"],
      actionId = "reproos.boot-image",
      deps = @[imagePackage.ReproosImageBuildActionId],
      cacheable = false).withToolIdentities(["vm-harness"])
    run("boot-image", build = bootImage.id,
      owningPackage = "reproosWorkflows")

    let testImageHealth = shell(
      command = withHostVmRuntime(
        "bash tests/test-installed-image-health.sh"),
      actionId = "reproos.test-image-health",
      deps = @[imagePackage.ReproosImageBuildActionId],
      extraInputs = @["tests/test-installed-image-health.sh"],
      cacheable = false).withToolIdentities(["bash", "vm-harness"])
    discard target("test-image-health", testImageHealth)

    let testInstalledDesktop = shell(
      command = withHostVmRuntime(
        "bash tests/test-installed-desktop-screenshot.sh"),
      actionId = "reproos.test-installed-desktop",
      deps = @[imagePackage.ReproosImageBuildActionId],
      extraInputs = @[
        "tests/test-installed-desktop-screenshot.sh",
        "tests/test-installed-desktop-frame.sh",
        "tests/test_installed_desktop_frame.nim",
      ],
      cacheable = false).withToolIdentities(["bash", "nix", "vm-harness"])
    discard target("test-installed-desktop", testInstalledDesktop)

    let sshImage = shell(
      command = withHostVmRuntime(
        "bash tests/test-installed-ssh.sh \"$@\""),
      args = @["reproos-image-ssh"],
      actionId = "reproos.image-ssh",
      deps = @[imagePackage.ReproosImageBuildActionId],
      extraInputs = @["tests/test-installed-ssh.sh"],
      cacheable = false).withToolIdentities(["bash", "vm-harness"])
    run("image-ssh", build = sshImage.id,
      owningPackage = "reproosWorkflows")

    let testInstalledSsh = shell(
      command = withHostVmRuntime(
        "bash tests/test-installed-ssh.sh"),
      actionId = "reproos.test-installed-ssh",
      deps = @[imagePackage.ReproosImageBuildActionId],
      extraInputs = @["tests/test-installed-ssh.sh"],
      cacheable = false).withToolIdentities(["bash", "vm-harness"])
    discard target("test-installed-ssh", testInstalledSsh)

    let testUnattendedInstall = shell(
      command = "bash tests/test-unattended-install.sh",
      actionId = "reproos.test-unattended-install",
      deps = @[
        installerPackage.ReproosInstallerReadyActionId,
        imagePackage.ReproosImageBuildActionId,
        testInstalledSsh.id,
      ],
      extraInputs = @[
        "tests/test-unattended-install.sh",
        "tests/fixtures/auto-config-minimal.toml",
      ],
      cacheable = false).withToolIdentities(["bash"])
    discard target("test-unattended-install", testUnattendedInstall)

    # Serial boot-smoke gate for the installed image.
    #
    # It does NOT declare the `vm-harness` tool identity, and that is a
    # declaration, not an omission: the gate links the sibling's Nim
    # LIBRARY (`boot_smoke.nim`, put on the Nim path by config.nims) and
    # drives qemu through it; it never runs the `vm-harness` CLI. Naming
    # the identity would make the engine build that CLI through the
    # cross-repo producer edge before a gate that never invokes it could
    # start -- measured here: `repro build test-guest-verity-tpm` failed in
    # `vm_harness.cli.build`, having never reached the gate at all.
    #
    # Deliberately NOT dependent on ReproosImageBuildActionId: its first case replays the
    # recorded boot transcript through vm-harness's matching engine and
    # must run everywhere in under a second, while its second case boots a
    # real image only when one is already present and otherwise reports a
    # visible skip. Making the image a dependency would turn a cheap,
    # always-on regression check into a multi-hour build.
    let testImageBootSmoke = shell(
      command = "bash tests/test-reproos-image-boot-smoke.sh",
      actionId = "reproos.test-image-boot-smoke",
      extraInputs = @[
        "tests/test-reproos-image-boot-smoke.sh",
        "tests/nim-gate.sh",
        "tests/test_reproos_image_boot_smoke.nim",
        "tests/fixtures/reproos-boot-serial-m9r71-v4.log",
      ],
      cacheable = false).withToolIdentities([
        "bash", "nim", "mkdir", "clang",
      ])
    discard target("test-image-boot-smoke", testImageBootSmoke)

    # dm-verity / TPM enablement in the initramfs. Its first case reads
    # the shipped builder and init scripts and asserts the module
    # selection list and the loader lists agree; it needs nothing built
    # and runs in under a second. Its second case builds a real
    # initramfs against a source-built kernel module tree when one is
    # present, and otherwise reports a visible skip. Not dependent on
    # the kernel package, for the same reason the boot smoke is not
    # dependent on the image: an always-on check must not turn into a
    # multi-hour build.
    let testInitramfsVerityTpm = shell(
      command = "bash tests/test-initramfs-verity-tpm-modules.sh",
      actionId = "reproos.test-initramfs-verity-tpm",
      extraInputs = @[
        "tests/test-initramfs-verity-tpm-modules.sh",
        "tests/nim-gate.sh",
        "tests/test_initramfs_verity_and_tpm_modules.nim",
        "recipes/reproos-iso/scripts/build-initramfs.sh",
        "recipes/reproos-iso/initramfs/init",
        "recipes/reproos-iso/initramfs/init-disk",
      ],
      cacheable = false).withToolIdentities([
        "bash", "nim", "mkdir", "clang",
      ])
    discard target("test-initramfs-verity-tpm", testInitramfsVerityTpm)

    # The typed disk-layout preset registry. Pure declaration checking:
    # it renders every registered preset, decodes the result through
    # Reprobuild's own parser, and compares the uefi-ext4 rendering
    # against the bytes the retired heredoc emitted. Nothing is built,
    # so this runs in under a second and is not dependent on the image
    # action -- which is the point, since it is the regression check
    # that guards what the image action feeds to `repro disk apply`.
    let testDiskLayoutPresets = shell(
      command = "bash tests/test-disk-layout-presets.sh",
      actionId = "reproos.test-disk-layout-presets",
      extraInputs = @[
        "tests/test-disk-layout-presets.sh",
        "tests/gate_layers.nim",
        "tests/nim-gate.sh",
        "tests/test_disk_layout_presets.nim",
        "tests/golden/disko-uefi-ext4.json",
        "tests/fixtures/auto-config-minimal.toml",
        "repro/disk_layouts.nim",
        "recipes/reproos-image/package.nim",
        "recipes/reproos-image/scripts/build-reproos-image.sh",
        "recipes/reproos-image/scripts/image-config.sh",
      ],
      extraEnv = optInLayers(unreachable = ["REPROOS_DISK_LAYOUT_PLAN_GATE"]),
      cacheable = false).withToolIdentities([
        "bash", "nim", "mkdir", "clang", "git",
      ])
    discard target("test-disk-layout-presets", testDiskLayoutPresets)

    # One renderer for the disko document. The registry is compiled into
    # the installer's C++ table and the config validator's JSON by
    # tools/gen_disk_layouts.nim; this gate re-derives both and requires
    # the checked-in bytes to match, compiles the installer's SHIPPED
    # disk_layouts.cpp with g++ and diffs its documents and refusals
    # against the registry's, and checks that the image driver refuses
    # when /etc/repro/disko.json is not the document it applies. Runs
    # without the Qt toolchain on purpose, so it stays a fast always-on
    # check; it additionally compares against a built installer binary
    # when one is present (REPROOS_INSTALLER_BIN, or the recipe's
    # output path) and reports a visible skip when it is not.
    let testInstallerDiskLayoutParity = shell(
      command = "bash tests/test-installer-disk-layout-parity.sh",
      actionId = "reproos.test-installer-disk-layout-parity",
      extraInputs = @[
        "tests/test-installer-disk-layout-parity.sh",
        "tests/nim-gate.sh",
        "tests/test_installer_disk_layout_parity.nim",
        "tests/fixtures/auto-config-minimal.toml",
        "tests/golden/installer-artifacts",
        "repro/disk_layouts.nim",
        "tools/gen_disk_layouts.nim",
        "tools/disk_layouts_generated.json",
        "apps/reproos-installer/src/disk_layouts.h",
        "apps/reproos-installer/src/disk_layouts.cpp",
        "apps/reproos-installer/src/disk_layouts_generated.h",
        "apps/reproos-installer/src/installer_state.cpp",
        "tools/reproos-machine-config.py",
        "recipes/reproos-image/scripts/build-reproos-image.sh",
      ],
      cacheable = false).withToolIdentities([
        "bash", "nim", "mkdir", "clang", "python3",
      ])
    discard target("test-installer-disk-layout-parity",
      testInstallerDiskLayoutParity)

    # The same claim, observed from inside a running guest: the ReproOS
    # kernel direct-kernel-booted with the product's own initramfs and a
    # vTPM attached, reporting dm-verity and a TPM 2.0 on the serial
    # console. Artifact-conditional on the source-built kernel and
    # BusyBox; a visible skip naming the remedy when they are absent.
    #
    # As with the boot-smoke gate above, `vm-harness` is deliberately NOT
    # a declared tool identity here: this gate consumes the sibling's Nim
    # library, not its CLI.
    let testGuestVerityTpm = shell(
      command = "bash tests/test-guest-verity-and-tpm.sh",
      actionId = "reproos.test-guest-verity-tpm",
      extraInputs = @[
        "tests/test-guest-verity-and-tpm.sh",
        "tests/nim-gate.sh",
        "tests/test_guest_verity_and_tpm_available.nim",
        "recipes/reproos-iso/scripts/build-initramfs.sh",
        "recipes/reproos-iso/initramfs/init-attest-probe",
      ],
      cacheable = false).withToolIdentities([
        "bash", "nim", "mkdir", "clang",
      ])
    discard target("test-guest-verity-tpm", testGuestVerityTpm)

    # Image reproducibility, in layers. The always-on layers re-derive
    # every input the image is built from -- twice, into two clean trees,
    # the second under a different caller environment and the opposite
    # directory enumeration order -- and check that every authored
    # artifact on the image's path pins its timestamps, its entry order
    # and its otherwise-random identifiers. They need nothing built and
    # run in under a second. The build-twice byte comparison is opt-in
    # (REPROOS_IMAGE_REPRODUCIBILITY_GATE=1) because an image build takes
    # hours and needs sudo; it reports a visible skip naming the remedy
    # when it is not asked for, never a silent pass.
    #
    # Deliberately NOT dependent on the image build action, for the same
    # reason the boot-smoke gate is not: an always-on regression check
    # must not turn into a multi-hour build.
    let testImageReproducibility = shell(
      command = "bash tests/test-image-reproducibility.sh",
      actionId = "reproos.test-image-reproducibility",
      extraInputs = @[
        "tests/test-image-reproducibility.sh",
        "tests/gate_layers.nim",
        "tests/nim-gate.sh",
        "tests/test_reproos_image_reproducibility.nim",
        "tools/reproos_image_metadata.py",
        "recipes/reproos-container/package.nim",
        "recipes/reproos-container/scripts/build-incus-image.sh",
        "tests/test-iso-reproducibility.sh",
        "tests/fixtures/auto-config-minimal.toml",
        "repro/disk_layouts.nim",
        "repro/package_sets.nim",
        "repro/workflows.nim",
        "recipes/reproos-image/package.nim",
        "recipes/reproos-iso/package.nim",
        "apps/reproos-installer/package.nim",
        "recipes/reproos-image/scripts/build-reproos-image.sh",
        "recipes/reproos-iso/scripts/build-initramfs.sh",
        "recipes/reproos-iso/scripts/build-iso.sh",
      ],
      extraEnv = optInLayers(unreachable = [
        "REPROOS_IMAGE_REPRODUCIBILITY_GATE"]),
      cacheable = false).withToolIdentities([
        "bash", "nim", "mkdir", "clang",
      ])
    discard target("test-image-reproducibility", testImageReproducibility)

    # The image's filesystem and partition-table identifiers.
    #
    # Not folded into the reproducibility gate above: that one is about
    # the image's INPUTS being a function of the tree, this one is about
    # what `repro disk apply` writes onto the disk. Keeping them apart
    # means a failure says which of the two it is.
    let testDiskIdentityPinning = shell(
      command = "bash tests/test-disk-identity-pinning.sh",
      actionId = "reproos.test-disk-identity-pinning",
      extraInputs = @[
        "tests/test-disk-identity-pinning.sh",
        "tests/gate_layers.nim",
        "tests/nim-gate.sh",
        "tests/test_disk_identity_pinning.nim",
        "tests/fixtures/auto-config-minimal.toml",
        "repro/disk_layouts.nim",
        "repro/package_sets.nim",
        "recipes/reproos-image/package.nim",
        "recipes/reproos-image/scripts/build-reproos-image.sh",
      ],
      extraEnv = optInLayers(unreachable = [
        "REPROOS_DISK_IDENTITY_FILESYSTEM_GATE"]),
      cacheable = false).withToolIdentities([
        "nim", "mkdir", "clang",
      ])
    discard target("test-disk-identity-pinning", testDiskIdentityPinning)

    # The integrity-checked read-only root.
    #
    # Its always-on layer builds real dm-verity Merkle trees in Nim and
    # checks them against a known answer a real `veritysetup` produced,
    # so it needs no tool beyond the Nim gate set and runs in about a
    # second. Two heavier layers are opt-in and report a visible skip
    # naming the remedy: REPROOS_VERITY_TOOL_GATE=1 runs the shipped
    # build-verity-root.sh against real mkfs.ext4 and veritysetup, and
    # REPROOS_VERITY_GUEST_GATE=1 boots a real guest on the product's own
    # init-disk initramfs and reads the result off its serial console, and
    # REPROOS_ATTESTED_HARDENING_GATE=1 boots one with the attested command
    # line and attacks it as root: planted binaries and device nodes on
    # the state volumes, /dev/mem, module loading, kexec.
    #
    # `cryptsetup`, `e2fsprogs` and qemu are deliberately NOT declared as
    # identities: the first two are from-source packages here, so naming
    # them would make an always-on gate bootstrap them.
    let testVerityRoot = shell(
      command = "bash tests/test-verity-root.sh",
      actionId = "reproos.test-verity-root",
      extraInputs = @[
        "tests/test-verity-root.sh",
        "tests/gate_layers.nim",
        "tests/nim-gate.sh",
        "tests/test_verity_root.nim",
        "tests/root_policy_fixture.nim",
        "repro/verity.nim",
        "repro/disk_layouts.nim",
        "recipes/reproos-image/scripts/build-verity-root.sh",
        "recipes/reproos-iso/scripts/build-initramfs.sh",
        "recipes/reproos-iso/initramfs/init-disk",
        "repro/uki.nim",
      ],
      extraEnv = optInLayers(unreachable = [
        "REPROOS_VERITY_TOOL_GATE", "REPROOS_VERITY_GUEST_GATE",
        "REPROOS_ATTESTED_HARDENING_GATE"]),
      cacheable = false).withToolIdentities([
        "bash", "nim", "mkdir", "clang",
      ])
    discard target("test-verity-root", testVerityRoot)

    # The measured boot artifact.
    #
    # A unified kernel image puts the kernel, the initrd and the KERNEL
    # COMMAND LINE into one PE binary, so the dm-verity root hash the
    # command line pins is inside the thing firmware measures. On a GRUB
    # boot it would not be: grub.cfg is an editable file on the ESP and
    # firmware measures the loader, not the string the loader passes on.
    #
    # The always-on layer assembles real unified kernel images against a
    # synthetic PE stub it builds from the specification, so it needs no
    # artifact and no tool beyond the Nim gate set and runs in about a
    # second. A second layer runs automatically whenever a copy of the
    # PINNED EFI stub is present -- it assembles against the real stub
    # and requires the SHIPPED tools/reproos_uki.nim to produce the same
    # bytes -- and reports a visible skip naming the remedy when it is
    # not. A third is opt-in (REPROOS_UKI_BOOT_GATE=1) and boots a real
    # image off a FAT ESP through OVMF, reading /proc/cmdline out of the
    # running guest.
    #
    # qemu, `dosfstools` and `mtools` are deliberately NOT declared as
    # identities: the last two are from-source packages here, so naming
    # them would make an always-on gate bootstrap them.
    let testUki = shell(
      command = "bash tests/test-uki.sh",
      actionId = "reproos.test-uki",
      extraInputs = @[
        "tests/test-uki.sh",
        "tests/gate_layers.nim",
        "tests/nim-gate.sh",
        "tests/test_uki.nim",
        "repro/uki.nim",
        "repro/verity.nim",
        "repro/disk_layouts.nim",
        "tools/reproos_uki.nim",
        "recipes/reproos-image/package.nim",
        "recipes/reproos-image/scripts/build-reproos-image.sh",
        "recipes/reproos-iso/initramfs/init-disk",
      ],
      extraEnv = optInLayers(unreachable = ["REPROOS_UKI_BOOT_GATE"]),
      cacheable = false).withToolIdentities([
        "bash", "nim", "mkdir", "clang",
      ])
    discard target("test-uki", testUki)

    let testImageMetadata = shell(
      command = "python3 tests/test_image_metadata.py",
      actionId = "reproos.test-image-metadata",
      extraInputs = @[
        "tests/test_image_metadata.py",
        "tools/reproos_image_metadata.py",
        "repro/image_metadata_tools.nim",
        "recipes/reproos-iso/config/sudoers",
        "recipes/reproos-iso/config/pam-sudo",
        "recipes/reproos-iso/scripts/build-iso.sh",
        "recipes/reproos-iso/scripts/stage-de-rootfs.sh",
        "recipes/reproos-image/scripts/build-reproos-image.sh",
        "recipes/reproos-image/scripts/reproos-health-check",
        "recipes/reproos-container/scripts/build-incus-image.sh",
      ],
      cacheable = false).withToolIdentities(["python3"])
    # Other hosts report an explicit skip before POSIX fixture setup, like the
    # Linux guest gates; they must not provision Linux-only archive tools.
    when defined(linux):
      appendRegisteredActionToolIdentityRefs(testImageMetadata.id,
        @["bash", "mksquashfs", "unsquashfs"])
    discard target("test-image-metadata", testImageMetadata)

    # The Android image inspector: reads an Android system or vendor image
    # (ext4 or EROFS, raw or sparse) without mounting it and emits a typed
    # manifest -- API level, ABIs, native bridge, security patch level and
    # fingerprint. The always-on layer builds small images with the real
    # `mke2fs -d` and `mkfs.erofs` and requires every file of each tree to
    # read back byte for byte, plus the manifest and every refusal, the
    # pinned-digest refusal first. The opt-in layer downloads the pinned
    # Waydroid FIXTURE images (tests/android/fixture/), which needs the
    # network, so a build action cannot run it: asked for here it FAILS
    # and names the shell command that runs it.
    let testAndroidImageInspector = shell(
      command = "python3 tests/test_android_image.py",
      actionId = "reproos.test-android-image-inspector",
      extraInputs = @[
        "tests/test_android_image.py",
        "tests/android/fixture/waydroid-lineage-20-x86_64.toml",
        "tools/reproos_android_image.py",
        "repro/android_image_tools.nim",
      ],
      extraEnv = optInLayers(unreachable = ["REPROOS_ANDROID_FIXTURE_GATE"]),
      cacheable = false).withToolIdentities(["python3"])
    # Like test-image-metadata, other hosts report an explicit platform
    # skip of the image-building layer rather than provisioning Linux tools.
    when defined(linux):
      appendRegisteredActionToolIdentityRefs(testAndroidImageInspector.id,
        @["mke2fs", "e2fsck", "mkfs.erofs"])
    discard target("test-android-image-inspector", testAndroidImageInspector)

    let testIsoSourceBootloader = shell(
      command = "python3 tests/test_iso_source_bootloader.py",
      actionId = "reproos.test-iso-source-bootloader",
      extraInputs = @[
        "tests/test_iso_source_bootloader.py",
        "recipes/reproos-iso/scripts/build-iso.sh",
      ],
      cacheable = false).withToolIdentities(["python3"])
    when defined(linux):
      appendRegisteredActionToolIdentityRefs(testIsoSourceBootloader.id,
        @["bash", "dirname", "readlink"])
    discard target("test-iso-source-bootloader", testIsoSourceBootloader)

    let testSourceRuntime = shell(
      command = "python3 tests/test_source_runtime.py",
      actionId = "reproos.test-source-runtime",
      extraInputs = @[
        "tests/test_source_runtime.py",
        "recipes/reproos-iso/scripts/normalize-source-runtime.sh",
        "recipes/reproos-iso/scripts/source-runtime-providers.py",
      ],
      cacheable = false).withToolIdentities(["python3"])
    when defined(linux):
      appendRegisteredActionToolIdentityRefs(testSourceRuntime.id, @[
        "bash", "clang", "patchelf", "find", "sort", "mktemp", "rm",
        "readlink", "wc", "cut", "sed", "tail", "chmod", "touch", "mv", "head",
      ])
    discard target("test-source-runtime", testSourceRuntime)

    # One generation per boot, and a reboot to change it.
    #
    # The launch measurement is taken once, at boot, over the unified
    # kernel image the firmware loaded, and nothing extends it. So an
    # attested instance runs one generation for the lifetime of a boot: an
    # apply STAGES the new one into the slot the machine is not running
    # from, reports reboot-required, and leaves the running generation's
    # artifacts untouched; a rollback re-selects the previous pair, which
    # has been sitting in its slot since it was staged. Asking for the
    # switch to take effect on the running system is refused, and the
    # refusal is keyed on there being a measurement to contradict rather
    # than being a blanket no.
    #
    # The always-on layer stages real unified kernel images -- assembled
    # against a synthetic PE stub it builds from the specification -- into
    # a real store on a real directory, so it needs no artifact and no
    # tool beyond the Nim gate set. A second layer runs automatically
    # whenever a copy of the pinned EFI stub is present and requires the
    # SHIPPED tools/reproos_generation.nim to produce the same store bytes
    # as the module. A third is opt-in
    # (REPROOS_GENERATION_BOOT_GATE=1) and boots one real FAT32 ESP four
    # times through OVMF, reading /proc/cmdline out of each guest.
    #
    # qemu, `dosfstools` and `mtools` are deliberately NOT declared as
    # identities: the last two are from-source packages here, so naming
    # them would make an always-on gate bootstrap them.
    let testGenerations = shell(
      command = "bash tests/test-generations.sh",
      actionId = "reproos.test-generations",
      extraInputs = @[
        "tests/test-generations.sh",
        "tests/gate_layers.nim",
        "tests/nim-gate.sh",
        "tests/test_generations.nim",
        "repro/generations.nim",
        "repro/uki.nim",
        "repro/verity.nim",
        "repro/disk_layouts.nim",
        "tools/reproos_generation.nim",
        "recipes/reproos-image/package.nim",
        "recipes/reproos-image/scripts/build-reproos-image.sh",
        "recipes/reproos-image/scripts/stage-installed-root.sh",
        "recipes/reproos-iso/initramfs/init-disk",
      ],
      extraEnv = optInLayers(unreachable = ["REPROOS_GENERATION_BOOT_GATE"]),
      cacheable = false).withToolIdentities([
        "bash", "nim", "mkdir", "clang",
      ])
    discard target("test-generations", testGenerations)

    # The step that makes a measured command line true of a disk.
    #
    # An attested boot resolves a dm-verity root hash and two volume
    # specifiers out of a command line that sits inside the binary
    # firmware measures. All three were produced and pinned long before
    # anything put a byte on a partition, and an image built that way
    # boots, resolves both specifiers to volumes that really exist, and
    # finds them empty. This gate covers the copy that closes that gap,
    # and the checks it makes on the result.
    #
    # The always-on layer reads the shipped image driver, the shipped
    # carrier writer and the shipped recipe: the writer is called on the
    # attested arm and nowhere else, before anything is mounted; carriers
    # are addressed by PARTUUID read back off the partition table rather
    # than by a partition number or a filesystem label a Merkle tree
    # cannot have; the bytes are read back and compared with no opt-out;
    # and every tool the writer runs is a declared identity. The opt-in
    # layer (REPROOS_ATTESTED_CARRIER_GATE=1) applies the real layout to
    # a transient qcow2 over a loopback NBD node, writes a real pair
    # through the shipped writer, and verifies it on the partitions --
    # with a flipped byte as the negative half.
    #
    # `sudo`, qemu, `sgdisk`, `cryptsetup` and `e2fsprogs` are
    # deliberately NOT declared as identities: the last two are
    # from-source packages here, so naming them would make an always-on
    # gate bootstrap them.
    let testAttestedCarriers = shell(
      command = "bash tests/test-attested-carriers.sh",
      actionId = "reproos.test-attested-carriers",
      extraInputs = @[
        "tests/test-attested-carriers.sh",
        "tests/gate_layers.nim",
        "tests/nim-gate.sh",
        "tests/test_attested_carriers.nim",
        "tests/root_policy_fixture.nim",
        "tests/fixtures/auto-config-minimal.toml",
        "repro/generations.nim",
        "repro/verity.nim",
        "repro/disk_layouts.nim",
        "repro/package_sets.nim",
        "recipes/reproos-image/package.nim",
        "recipes/reproos-image/scripts/build-reproos-image.sh",
        "recipes/reproos-image/scripts/write-verity-carriers.sh",
        "recipes/reproos-image/scripts/build-verity-root.sh",
      ],
      extraEnv = optInLayers(unreachable = ["REPROOS_ATTESTED_CARRIER_GATE"]),
      cacheable = false).withToolIdentities([
        "bash", "nim", "mkdir", "clang",
      ])
    discard target("test-attested-carriers", testAttestedCarriers)

    # The ORDER the attested image is built in.
    #
    # The root of an attested image is a finished dm-verity image whose
    # bytes a measured command line names, so every step that configures
    # it has to run BEFORE the hash is taken -- and the arm that installs
    # it must be unable to mount a carrier writably, because a read-write
    # mount that writes nothing already breaks the pair. The always-on
    # layer reads the shipped driver, stager, configuration script, mount
    # guard and recipe; the opt-in layer configures a real root, images
    # it, applies the real layout to a real disk, verifies the pair
    # against the hash the command line pins, and falsifies that with a
    # zero-write mount.
    #
    # `sudo`, qemu, `sgdisk`, `cryptsetup` and `e2fsprogs` are
    # deliberately NOT declared as identities, for the same reason as the
    # carrier gate above.
    let testAttestedRootOrder = shell(
      command = "bash tests/test-attested-root-order.sh",
      actionId = "reproos.test-attested-root-order",
      extraInputs = @[
        "tests/test-attested-root-order.sh",
        "tests/gate_layers.nim",
        "tests/nim-gate.sh",
        "tests/test_attested_root_order.nim",
        "tests/root_policy_fixture.nim",
        "tests/fixtures/auto-config-minimal.toml",
        "repro/generations.nim",
        "repro/uki.nim",
        "repro/verity.nim",
        "repro/disk_layouts.nim",
        "repro/package_sets.nim",
        "recipes/reproos-image/package.nim",
        "recipes/reproos-image/scripts/build-reproos-image.sh",
        "recipes/reproos-image/scripts/stage-installed-root.sh",
        "recipes/reproos-image/scripts/configure-installed-root.sh",
        "recipes/reproos-image/scripts/image-config.sh",
        "recipes/reproos-image/scripts/mount-guard.sh",
        "recipes/reproos-image/scripts/write-verity-carriers.sh",
        "recipes/reproos-image/scripts/build-verity-root.sh",
        "recipes/reproos-image/scripts/reproos-health-check",
        "recipes/reproos-image/scripts/reproos-first-boot-enroll",
        "recipes/reproos-image/scripts/reproos-network",
        "recipes/reproos-image/scripts/reproos-network-wait",
        "recipes/reproos-image/scripts/reproos-network.service",
        "recipes/reproos-image/scripts/reproos-udhcpc-hook",
        "recipes/reproos-image/scripts/reproos-sway.conf",
        "recipes/reproos-image/scripts/reproos-desktop.qml",
        "recipes/reproos-image/scripts/repro-sway-diag",
      ],
      extraEnv = optInLayers(unreachable = [
        "REPROOS_ATTESTED_ROOT_ORDER_GATE"]),
      cacheable = false).withToolIdentities([
        "bash", "nim", "mkdir", "clang",
      ])
    discard target("test-attested-root-order", testAttestedRootOrder)

    # The guest inode policy INSIDE the integrity-checked root image.
    #
    # `mkfs.ext4 -d` copies the staging tree's ownership and modes, and the
    # staging runs unprivileged, so the root image used to carry
    # /etc/shadow owned by the building user and /usr/bin/sudo with no
    # setuid bit -- an image that boots, verifies against its own root
    # hash, and offers no privilege escalation at all. The ISO has never
    # had the problem, because `mksquashfs -pf` takes ownership and modes
    # as a document; `mke2fs` has no pseudo-file, so the SAME document is
    # applied to the finished image with `debugfs` instead. The always-on
    # layer reads the shipped builder, the shipped ISO script and the
    # shipped recipe and drives the shipped SquashFS renderer; the opt-in
    # layer images a purpose-built root with the shipped builder and reads
    # every owner and mode back out THROUGH THE KERNEL.
    #
    # `sudo`, `mkfs.ext4`, `debugfs` and `mount` are deliberately NOT
    # declared as identities, for the same reason as the two gates above.
    let testAttestedRootMetadata = shell(
      command = "bash tests/test-attested-root-metadata.sh",
      actionId = "reproos.test-attested-root-metadata",
      extraInputs = @[
        "tests/test-attested-root-metadata.sh",
        "tests/gate_layers.nim",
        "tests/nim-gate.sh",
        "tests/test_attested_root_metadata.nim",
        "tools/reproos_image_metadata.py",
        "recipes/reproos-image/package.nim",
        "recipes/reproos-image/scripts/build-verity-root.sh",
        "recipes/reproos-iso/scripts/build-iso.sh",
      ],
      extraEnv = optInLayers(unreachable = [
        "REPROOS_ATTESTED_ROOT_METADATA_GATE"]),
      cacheable = false).withToolIdentities([
        "bash", "nim", "mkdir", "clang", "python3",
      ])
    discard target("test-attested-root-metadata", testAttestedRootMetadata)

    # The first-boot state seed.
    #
    # On the attested layout /var and /home are separate volumes, the
    # apply creates them EMPTY, and the initramfs mounts them over the
    # measured root -- so the account's home and everything the
    # configuration put under /var were shadowed the instant the machine
    # started, and nothing seeded them. The image booted, verified
    # against its own root hash, and offered no usable session.
    #
    # The answer is systemd's own: a factory copy inside the measured
    # root and tmpfiles.d `C` lines, which copy only when the destination
    # is absent or empty -- so the seed source is covered by the root
    # hash and a reboot cannot revert what the machine wrote, with no
    # stamp file to lose. The always-on layer reads the shipped scripts
    # for invocations and drives the shipped tool through every refusal;
    # the opt-in layer applies the real layout to a real disk and
    # ACTIVATES it twice through dm-verity, running the real
    # systemd-tmpfiles over the real state partitions each time with the
    # state modified in between.
    #
    # `sudo`, qemu, `sgdisk`, `cryptsetup` and `e2fsprogs` are
    # deliberately NOT declared as identities, for the same reason as the
    # three gates above.
    let testAttestedStateSeed = shell(
      command = "bash tests/test-attested-state-seed.sh",
      actionId = "reproos.test-attested-state-seed",
      extraInputs = @[
        "tests/test-attested-state-seed.sh",
        "tests/gate_layers.nim",
        "tests/nim-gate.sh",
        "tests/test_attested_state_seed.nim",
        "tests/root_policy_fixture.nim",
        "tests/fixtures/auto-config-minimal.toml",
        "tools/reproos_state_seed.py",
        "tools/reproos_image_metadata.py",
        "repro/generations.nim",
        "repro/uki.nim",
        "repro/verity.nim",
        "repro/disk_layouts.nim",
        "repro/package_sets.nim",
        "recipes/reproos-image/package.nim",
        "recipes/reproos-image/scripts/stage-installed-root.sh",
        "recipes/reproos-image/scripts/configure-installed-root.sh",
        "recipes/reproos-image/scripts/image-config.sh",
        "recipes/reproos-image/scripts/build-verity-root.sh",
        "recipes/reproos-image/scripts/write-verity-carriers.sh",
        "recipes/reproos-image/scripts/reproos-health-check",
        "recipes/reproos-image/scripts/reproos-first-boot-enroll",
        "recipes/reproos-image/scripts/reproos-network",
        "recipes/reproos-image/scripts/reproos-network-wait",
        "recipes/reproos-image/scripts/reproos-network.service",
        "recipes/reproos-image/scripts/reproos-udhcpc-hook",
        "recipes/reproos-image/scripts/reproos-sway.conf",
        "recipes/reproos-image/scripts/reproos-desktop.qml",
        "recipes/reproos-image/scripts/repro-sway-diag",
        "recipes/reproos-iso/initramfs/init-disk",
      ],
      extraEnv = optInLayers(unreachable = ["REPROOS_STATE_SEED_GATE"]),
      cacheable = false).withToolIdentities([
        "bash", "nim", "mkdir", "clang", "python3",
      ])
    discard target("test-attested-state-seed", testAttestedStateSeed)

    # What the image will measure, said before it boots.
    #
    # A stub extends PCR 11 with the unified kernel image's own sections
    # before it starts the kernel, so the register is a pure function of
    # the image and the build can write it down. The always-on layer is
    # the schema and the calculator; the artifact-conditional layer runs
    # the SHIPPED `repro attest expect`; the opt-in layer boots the image
    # with a software TPM attached and reads the register back out.
    #
    # `qemu-system-x86_64`, `swtpm`, `dosfstools`, `mtools` and `xz` are
    # deliberately NOT declared: the boot layer is opt-in and ambient, and
    # naming from-source packages would make an always-on gate bootstrap
    # them.
    #
    # WHERE THE MEASURED BOOT'S EVIDENCE LANDS, and why the name is
    # declared on BOTH edges. The opt-in edge below preserves what it
    # measured under this directory; this one declares the SAME name with
    # an EMPTY value. A declared value replaces the inherited one, so an
    # operator who exported the variable cannot make the always-on edge
    # claim to have preserved evidence, and the directory's existence is
    # therefore an answer to "which edge ran" rather than to "what did the
    # caller export". The gate reads it, finds it empty, and preserves
    # nothing -- which is correct, because here the boot layer is out of
    # reach and there is nothing to preserve.
    let measuredBootEvidenceEnv = "REPROOS_PCR_EVIDENCE_DIR"
    let measuredBootEvidenceDir = "build/test-evidence/attestation-local-vm"
    #
    # Each edge spells its own input list out, rather than sharing one
    # hoisted `let`. `tests/test_optin_layers.nim` locates the action that
    # runs a gate by looking for the gate source in an `extraInputs` list
    # and then reading that action's own layer declaration; a shared list
    # above both actions would put the first mention of the source outside
    # either of them, and the structural check would report an action that
    # declares its layer as declaring nothing.
    let testMeasurementManifest = shell(
      command = "bash tests/test-measurement-manifest.sh",
      actionId = "reproos.test-measurement-manifest",
      extraInputs = @[
        "tests/test-measurement-manifest.sh",
        "tests/gate_layers.nim",
        "tests/nim-gate.sh",
        "tests/test_measurement_manifest.nim",
        "repro/attest.nim",
        "repro/uki.nim",
        "repro/verity.nim",
        "repro/generations.nim",
        "recipes/reproos-image/package.nim",
      ],
      extraEnv = optInLayers(unreachable = ["REPROOS_PCR_BOOT_GATE"]) &
        @[(measuredBootEvidenceEnv, "")],
      cacheable = false).withToolIdentities([
        "bash", "nim", "mkdir", "clang",
      ])
    discard target("test-measurement-manifest", testMeasurementManifest)

    # THE SAME MEASUREMENT, ASKED FOR BY NAME: a real machine, a real
    # register, and the evidence kept.
    #
    # The edge above is always on and its boot layer is UNREACHABLE there
    # -- its tool set is deliberately the Nim gate toolchain and nothing
    # else, so no always-on gate can be made to bootstrap an emulator. That
    # decision stands, and it leaves a gap: nothing a developer could
    # invoke by name actually read a register off a machine. Exporting the
    # layer variable and running the always-on edge does not close it; the
    # request is inherited, the gate sees that the layer is out of reach
    # for that action, and it refuses.
    #
    # So the ON setting of that one layer is a SECOND, SEPARATELY NAMED
    # edge, which is the shape a sibling repository already uses for its
    # own live-TPM layer. Two declarations, two environments, two weak
    # fingerprints -- so asking for the boot cannot be answered out of the
    # other setting's cache entry, and the variable's setting is part of
    # what identifies each action rather than something the caller's shell
    # decides. One edge reading the host instead would not work: the
    # provider-graph and lowered-graph snapshots are reused across
    # invocations that differ only in the ambient environment, so the first
    # run's reading would be baked into every later one.
    #
    # THIS EDGE DECLARES WHAT IT NEEDS FOR ITSELF, and five of the six
    # names cost nothing. `repro/measured_boot_tools.nim` pins the
    # emulator, the software TPM and the two FAT applets to the same
    # nixpkgs channel `nim` and `clang` come from, and `mkfs.vfat` is
    # already pinned in the stdlib tool set; none of those five is
    # mirrored by a source recipe's `executable` declaration, so none of
    # them can start a source build. The sixth is `xz`, which IS mirrored
    # and so does come from source -- see the `uses:` note above, and note
    # that two older actions in this recipe already declare it, so the
    # mirror was in this closure before this edge existed. That is what
    # makes a second edge possible at all, and it is why the first edge
    # does not have to change.
    #
    # IT IS REACHABLE BY ITS NAME ONLY. It is in no collection: `repro
    # build` and the `test` collection must not schedule two emulated boots
    # and a four-minute wait, and its result is not a function of its
    # declared inputs -- it launches transient emulators seeded from the
    # system random source -- so it is `cacheable = false` and must never
    # be replayed.
    #
    # It does NOT skip. The layer variable is declared ON, so the gate
    # cannot report it as "not requested"; a missing tool, a missing
    # firmware pair, a missing kernel or a guest that does not power off is
    # a FAILURE naming what was absent. And because this edge names the
    # evidence directory, the gate additionally refuses to exit 0 unless it
    # really read a register off a machine -- a run that preserved no
    # evidence measured nothing, whatever else it printed.
    let attestationLocalVm = shell(
      command = "bash tests/test-measurement-manifest.sh",
      actionId = "reproos.attestation-local-vm",
      extraInputs = @[
        "tests/test-measurement-manifest.sh",
        "tests/gate_layers.nim",
        "tests/nim-gate.sh",
        "tests/test_measurement_manifest.nim",
        "repro/attest.nim",
        "repro/uki.nim",
        "repro/verity.nim",
        "repro/generations.nim",
        "recipes/reproos-image/package.nim",
      ],
      extraEnv = optInLayers(runnable = [("REPROOS_PCR_BOOT_GATE", "1")]) &
        @[(measuredBootEvidenceEnv, measuredBootEvidenceDir)],
      cacheable = false).withToolIdentities([
        "bash", "nim", "mkdir", "clang",
        "qemu-system-x86_64", "swtpm", "mkfs.vfat", "mmd", "mcopy", "xz",
      ])
    discard target("attestation-local-vm", attestationLocalVm)

    # The layout a profile NAMES is the layout its image was BUILT with.
    #
    # The rule that refuses a non-mock attestation tier on a writable
    # root decided it against a string the profile wrote, so both its
    # sides came from one source and the one thing it could not catch
    # was the profile and the image disagreeing. The image build now
    # publishes which layout it resolved, bound to the digest of the
    # partition table that layout renders, and the activity reads the
    # layout out of that record. This gate drives both halves: a record
    # that does not describe the table the build applies is refused, and
    # a profile naming a layout its image was not built with does not
    # plan.
    #
    # No opt-in layer and no switch: nothing here boots or partitions,
    # so `optInLayers` is given an empty reachable set the same way the
    # other always-on gates are given theirs.
    let testImageLayoutRecord = shell(
      command = "bash tests/test-image-layout-record.sh",
      actionId = "reproos.test-image-layout-record",
      extraInputs = @[
        "tests/test-image-layout-record.sh",
        "tests/gate_layers.nim",
        "tests/nim-gate.sh",
        "tests/test_image_layout_record.nim",
        "tests/fixtures/auto-config-minimal.toml",
        "repro/disk_layouts.nim",
        "repro/image_layout_record.nim",
        "recipes/reproos-image/package.nim",
      ],
      cacheable = false).withToolIdentities([
        "bash", "nim", "mkdir", "clang",
      ])
    discard target("test-image-layout-record", testImageLayoutRecord)

    # The gates' own opt-in switches.
    #
    # Every gate above has an expensive layer behind an environment
    # variable, and for a long time none of those variables was declared
    # on the action that runs the gate. The variable still ARRIVED — an
    # action's environment is layered over the one the build was launched
    # with — but the graph had no opinion about it, so a requested layer
    # that could not possibly run here reported the same "skipped" as one
    # nobody had asked for. This gate holds both halves shut: no gate may
    # read a switch its action has not declared, and a switch this action
    # cannot honour is refused out loud.
    #
    # It declares NO opt-in layer of its own, on purpose. A gate whose
    # subject is opt-in layers must not have one, or its own summary line
    # becomes part of what it is testing.
    let testOptInLayers = shell(
      command = "bash tests/test-optin-layers.sh",
      actionId = "reproos.test-optin-layers",
      extraInputs = @[
        "tests/test-optin-layers.sh",
        "tests/nim-gate.sh",
        "tests/test_optin_layers.nim",
        "tests/gate_layers.nim",
        "tests/test_verity_root.nim",
        "tests/root_policy_fixture.nim",
        "repro/verity.nim",
        "repro/disk_layouts.nim",
        "repro/workflows.nim",
      ],
      cacheable = false).withToolIdentities([
        "bash", "nim", "mkdir", "clang",
      ])
    discard target("test-optin-layers", testOptInLayers)

    # ---------------------------------------------------------------
    # ReproOS Anywhere: convert an existing Linux machine over SSH.
    # docs/anywhere.md; plan and evidence in reprobuild-pm
    # milestones/ReproOS-Anywhere.milestones.org.
    # ---------------------------------------------------------------
    let anywhereSources = @[
      "tools/anywhere/reproos-anywhere",
      "tools/anywhere/reproos-anywhere-sink",
      "tools/anywhere/installer-gate.sh",
      "tools/anywhere/probe.sh",
      "tools/anywhere/reproos_anywhere",
      "tools/reproos-machine-config.py",
    ]
    let testAnywhereUnit = shell(
      command = "python3 tests/anywhere/test_anywhere_unit.py",
      actionId = "reproos.test-anywhere-unit",
      extraInputs = anywhereSources & @[
        "tests/anywhere/test_anywhere_unit.py",
        "tests/anywhere/fixtures",
      ],
      cacheable = false).withToolIdentities(["python3", "ssh-keygen", "cpio", "sh"])
    discard target("test-anywhere-unit", testAnywhereUnit)

    let anywhereVmTools = @[
      "bash", "python3", "nix", "ssh", "ssh-keygen", "xorriso", "cpio",
      "qemu-system-x86_64", "qemu-system-aarch64", "qemu-img", "curl",
    ]
    let anywhereVmInputs = anywhereSources & @[
      "tools/anywhere/anywhere_disk.nim",
      "tools/anywhere/anywhere_layout.nim",
      "repro/disk_layouts.nim",
      "recipes/reproos-image/scripts",
      "tests/fixtures/auto-config-minimal.toml",
      "tests/anywhere",
    ]
    let testAnywhereE2e = shell(
      command = "bash tests/anywhere/run-vm-gates.sh e2e",
      actionId = "reproos.e2e-anywhere-converts-linux-vm",
      extraInputs = anywhereVmInputs,
      cacheable = false).withToolIdentities(anywhereVmTools)
    discard target("e2e_reproos_anywhere_converts_linux_vm", testAnywhereE2e)

    let testAnywhereDiskIdentity = shell(
      command = "bash tests/anywhere/run-vm-gates.sh diskid",
      actionId = "reproos.test-anywhere-disk-identity-mismatch",
      extraInputs = anywhereVmInputs,
      cacheable = false).withToolIdentities(anywhereVmTools)
    discard target("test_reproos_anywhere_disk_identity_mismatch",
      testAnywhereDiskIdentity)

    let testAnywhereNegatives = shell(
      command = "bash tests/anywhere/run-vm-gates.sh negatives",
      actionId = "reproos.test-anywhere-negatives",
      extraInputs = anywhereVmInputs,
      cacheable = false).withToolIdentities(anywhereVmTools)
    discard target("test-anywhere-negatives", testAnywhereNegatives)

    let testAnywhereResume = shell(
      command = "bash tests/anywhere/run-vm-gates.sh resume",
      actionId = "reproos.e2e-anywhere-apply-resumes-after-disconnect",
      extraInputs = anywhereVmInputs,
      cacheable = false).withToolIdentities(anywhereVmTools)
    discard target("e2e_reproos_anywhere_apply_resumes_after_disconnect",
      testAnywhereResume)

    let testAnywhereDetection = shell(
      command = "bash tests/anywhere/run-vm-gates.sh detection",
      actionId = "reproos.test-anywhere-detection-and-capture",
      extraInputs = anywhereVmInputs,
      cacheable = false).withToolIdentities(anywhereVmTools)
    discard target("test_reproos_anywhere_detection_and_append_only_capture",
      testAnywhereDetection)

    let testAnywhereConfinement = shell(
      command = "bash tests/anywhere/run-vm-gates.sh confinement",
      actionId = "reproos.test-anywhere-installer-confinement",
      extraInputs = anywhereVmInputs,
      cacheable = false).withToolIdentities(anywhereVmTools)
    discard target("test_reproos_anywhere_installer_confinement_and_isolation",
      testAnywhereConfinement)

    let testAnywhereRecovery = shell(
      command = "bash tests/anywhere/run-vm-gates.sh recovery",
      actionId = "reproos.e2e-anywhere-failure-recovery-matrix",
      extraInputs = anywhereVmInputs,
      cacheable = false).withToolIdentities(anywhereVmTools)
    discard target("e2e_reproos_anywhere_failure_recovery_matrix", testAnywhereRecovery)

    let testAnywhereRefusals = shell(
      command = "bash tests/anywhere/run-vm-gates.sh refusals",
      actionId = "reproos.e2e-anywhere-preflight-refusals",
      extraInputs = anywhereVmInputs,
      cacheable = false).withToolIdentities(anywhereVmTools)
    discard target("e2e_reproos_anywhere_preflight_refusals", testAnywhereRefusals)

    let testAnywhereDrill = shell(
      command = "bash tests/anywhere/run-vm-gates.sh drill",
      actionId = "reproos.e2e-anywhere-compromise-drill",
      extraInputs = anywhereVmInputs,
      cacheable = false).withToolIdentities(anywhereVmTools)
    discard target("e2e_reproos_anywhere_compromise_drill", testAnywhereDrill)

    let testAnywhereControllers = shell(
      command = "bash tests/anywhere/run-vm-gates.sh controllers",
      actionId = "reproos.e2e-anywhere-storage-controllers",
      extraInputs = anywhereVmInputs,
      cacheable = false).withToolIdentities(anywhereVmTools)
    discard target("e2e_reproos_anywhere_storage_controllers", testAnywhereControllers)

    let testAnywhereConvert = shell(
      command = "bash tests/anywhere/run-vm-gates.sh convert",
      actionId = "reproos.e2e-anywhere-convert-invocation",
      extraInputs = anywhereVmInputs,
      cacheable = false).withToolIdentities(anywhereVmTools)
    discard target("e2e_reproos_anywhere_convert_invocation", testAnywhereConvert)

    # Operator commands. Each forwards its arguments; nothing here chooses
    # a machine or a plan on the operator's behalf.
    let anywhereConvertTask = shell(
      command = "python3 tools/anywhere/reproos-anywhere \"$@\"",
      args = @["reproos-anywhere-convert", "convert"],
      actionId = "reproos.anywhere-convert",
      extraInputs = anywhereSources,
      cacheable = false).withToolIdentities(["python3", "ssh", "ssh-keygen"])
    run("anywhere-convert", build = anywhereConvertTask.id, owningPackage = "reproosWorkflows")

    let anywherePreflightTask = shell(
      command = "python3 tools/anywhere/reproos-anywhere \"$@\"",
      args = @["reproos-anywhere-preflight", "preflight"],
      actionId = "reproos.anywhere-preflight",
      extraInputs = anywhereSources,
      cacheable = false).withToolIdentities(["python3", "ssh", "ssh-keygen"])
    run("anywhere-preflight", build = anywherePreflightTask.id, owningPackage = "reproosWorkflows")

    let anywherePlanTask = shell(
      command = "python3 tools/anywhere/reproos-anywhere \"$@\"",
      args = @["reproos-anywhere-plan", "plan"],
      actionId = "reproos.anywhere-plan",
      extraInputs = anywhereSources,
      cacheable = false).withToolIdentities(["python3", "ssh", "ssh-keygen"])
    run("anywhere-plan", build = anywherePlanTask.id, owningPackage = "reproosWorkflows")

    let anywhereApplyTask = shell(
      command = "python3 tools/anywhere/reproos-anywhere \"$@\"",
      args = @["reproos-anywhere-apply", "apply"],
      actionId = "reproos.anywhere-apply",
      extraInputs = anywhereSources,
      cacheable = false).withToolIdentities(["python3", "ssh", "ssh-keygen"])
    run("anywhere-apply", build = anywhereApplyTask.id, owningPackage = "reproosWorkflows")

    let anywhereResumeTask = shell(
      command = "python3 tools/anywhere/reproos-anywhere \"$@\"",
      args = @["reproos-anywhere-resume", "resume"],
      actionId = "reproos.anywhere-resume",
      extraInputs = anywhereSources,
      cacheable = false).withToolIdentities(["python3", "ssh", "ssh-keygen"])
    run("anywhere-resume", build = anywhereResumeTask.id, owningPackage = "reproosWorkflows")

    let anywhereStatusTask = shell(
      command = "python3 tools/anywhere/reproos-anywhere \"$@\"",
      args = @["reproos-anywhere-status", "status"],
      actionId = "reproos.anywhere-status",
      extraInputs = anywhereSources,
      cacheable = false).withToolIdentities(["python3", "ssh", "ssh-keygen"])
    run("anywhere-status", build = anywhereStatusTask.id, owningPackage = "reproosWorkflows")

    let anywhereLogsTask = shell(
      command = "python3 tools/anywhere/reproos-anywhere \"$@\"",
      args = @["reproos-anywhere-logs", "logs"],
      actionId = "reproos.anywhere-logs",
      extraInputs = anywhereSources,
      cacheable = false).withToolIdentities(["python3", "ssh", "ssh-keygen"])
    run("anywhere-logs", build = anywhereLogsTask.id, owningPackage = "reproosWorkflows")

    let anywhereSshTask = shell(
      command = "python3 tools/anywhere/reproos-anywhere \"$@\"",
      args = @["reproos-anywhere-ssh", "ssh"],
      actionId = "reproos.anywhere-ssh",
      extraInputs = anywhereSources,
      cacheable = false).withToolIdentities(["python3", "ssh", "ssh-keygen"])
    run("anywhere-ssh", build = anywhereSshTask.id, owningPackage = "reproosWorkflows")
    let anywhereRecoverTask = shell(
      command = "python3 tools/anywhere/reproos-anywhere \"$@\"",
      args = @["reproos-anywhere-recover", "recover"],
      actionId = "reproos.anywhere-recover",
      extraInputs = anywhereSources,
      cacheable = false).withToolIdentities(["python3", "ssh", "ssh-keygen"])
    run("anywhere-recover", build = anywhereRecoverTask.id, owningPackage = "reproosWorkflows")
    let anywhereAbortTask = shell(
      command = "python3 tools/anywhere/reproos-anywhere \"$@\"",
      args = @["reproos-anywhere-abort", "abort"],
      actionId = "reproos.anywhere-abort",
      extraInputs = anywhereSources,
      cacheable = false).withToolIdentities(["python3", "ssh", "ssh-keygen"])
    run("anywhere-abort", build = anywhereAbortTask.id, owningPackage = "reproosWorkflows")
    let anywhereBundleTask = shell(
      command = "python3 tools/anywhere/reproos-anywhere \"$@\"",
      args = @["reproos-anywhere-bundle", "bundle"],
      actionId = "reproos.anywhere-bundle",
      extraInputs = anywhereSources,
      cacheable = false).withToolIdentities(["python3", "ssh", "ssh-keygen"])
    run("anywhere-bundle", build = anywhereBundleTask.id, owningPackage = "reproosWorkflows")

    discard target("test-source-composition", sourceComposition)
    discard collect("lint", actions = @[sourceComposition])

    discard collect("test", actions = @[
      sourceComposition,
      testOptInLayers,
      testInstallerPreview,
      testInstallerVisuals,
      testInstallerArtifacts,
      testRemoteAccessConfiguration,
      testEnrollmentTransientMachineId,
      testInstanceSecretsCacheKey,
      testCloudFirstBootContract,
      testCloudMetadataSpoofing,
      testCloudImageFormats,
      testReproosVmWorkflow,
      testCacheBackfill,
      testIncusProjection,
      testIncusHelper,
      testIncusPublication,
      testIncusPublicationRollback,
      testIsoReproducibility,
      testImageReproducibility,
      testImageMetadata,
      testAndroidImageInspector,
      testIsoSourceBootloader,
      testSourceRuntime,
      testDiskIdentityPinning,
      testVerityRoot,
      testUki,
      testGenerations,
      testAttestedCarriers,
      testAttestedRootOrder,
      testAttestedRootMetadata,
      testAttestedStateSeed,
      testMeasurementManifest,
      testIso,
      testImageBootSmoke,
      testInitramfsVerityTpm,
      testGuestVerityTpm,
      testDiskLayoutPresets,
      testInstallerDiskLayoutParity,
      testImageHealth,
      testInstalledDesktop,
      testInstalledSsh,
      testUnattendedInstall,
      testAnywhereUnit,
      testAnywhereE2e,
      testAnywhereDiskIdentity,
      testAnywhereNegatives,
      testAnywhereResume,
      testAnywhereDetection,
      testAnywhereConfinement,
      testAnywhereRecovery,
      testAnywhereRefusals,
      testAnywhereDrill,
      testAnywhereControllers,
      testAnywhereConvert,
    ])

    discard collect("incus-acceptance", actions = @[
      testIncusProjection,
      testIncusHelper,
      testIncusPublication,
      testIncusPublicationRollback,
      testVmIncusParityChecker,
      testIncusReproducibility,
      testIncusLifecycle,
      testIncusParallelIsolation,
      testVmIncusParity,
    ])

    discard collect("incus-remote-acceptance", actions = @[
      testIncusPublication,
      testIncusSecondHost,
    ])
