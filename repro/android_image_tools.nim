## The filesystem tools the Android image inspector's gate runs.
##
## `tests/test_android_image.py` makes small ext4 and EROFS images from
## directory trees, the way an Android build does, and reads them back
## with `tools/reproos_android_image.py`. Those images are test inputs,
## never part of ReproOS, so -- like the SquashFS fixtures of
## `image_metadata_tools` -- they must not bootstrap the source toolchain:
## both builders come from the pinned nixpkgs channel.
import repro_project_dsl
import repro_dsl_stdlib/nixpkgs_pin

package mke2fs:
  provisioning:
    nixPackage "nixpkgs#e2fsprogs", executablePath = "bin/mke2fs",
      nixpkgsRev = CanonicalNixpkgsRev,
      nixpkgsNarHash = CanonicalNixpkgsNarHash

package `mkfs.erofs`:
  provisioning:
    nixPackage "nixpkgs#erofs-utils", executablePath = "bin/mkfs.erofs",
      nixpkgsRev = CanonicalNixpkgsRev,
      nixpkgsNarHash = CanonicalNixpkgsNarHash

# `e2fsck -fD` rebuilds every directory as a hashed (htree) one, which
# `mke2fs -d` never writes, so the gate can prove the reader handles them.
package e2fsck:
  provisioning:
    nixPackage "nixpkgs#e2fsprogs", executablePath = "bin/e2fsck",
      nixpkgsRev = CanonicalNixpkgsRev,
      nixpkgsNarHash = CanonicalNixpkgsNarHash
