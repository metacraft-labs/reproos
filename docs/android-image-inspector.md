# Android Image Inspector

`tools/reproos_android_image.py` reads an Android `system.img` or `vendor.img`
without mounting it and prints a typed manifest. It is groundwork for running
Android applications on ReproOS desktops; no Android runtime ships yet, and
nothing here is staged into a ReproOS image.

```console
python3 tools/reproos_android_image.py inspect system.img
python3 tools/reproos_android_image.py inspect vendor.img --expect-sha256 <hex>
python3 tools/reproos_android_image.py fetch tests/android/fixture/waydroid-lineage-20-x86_64.toml build/fixture-cache/android-waydroid
```

## What it reads

- **Containers:** a raw filesystem image, or the Android sparse format
  (`RAW`, `FILL`, `DONT_CARE` and `CRC32` chunks), mapped without expanding it.
- **ext4:** extent trees of any depth (unwritten extents read as zeros), the
  ext2/ext3 indirect block map, 32- and 64-byte group descriptors, 1 KiB to
  64 KiB blocks, multi-block and hashed directories, fast and slow symlinks.
- **EROFS:** compact and extended inodes, inline xattr bodies (such as the
  SELinux labels every Android inode carries), the plain, inline-tail and
  chunk-based data layouts, and multi-block directories. Compressed files are
  decoded when the compression is **LZ4** (`lz4` and `lz4hc`), as Android
  builds use. Both index formats are read (full and compacted, with 2- and
  4-byte packs), and so are big pclusters, tail-packed pclusters
  (`-Eztailpacking`), zero-padded pclusters and uncompressed pclusters among
  compressed ones.

What it does not read, it refuses by name and prints no manifest:

- EROFS compressed with another algorithm (`deflate`, `lzma`, `zstd`), and
  EROFS fragments or interlaced pclusters: `erofs-compressed-unsupported`.
- EROFS data on extra devices.
- ext4 directories kept inline: `ext4-inline-data-unsupported`.
- Encrypted inodes.
- Any incompatible feature bit it does not know.

Symlinks are followed inside the image only.

## The manifest

`reproos.android-image-manifest.v1`, as JSON on stdout:

| Field | Source (first present wins) |
|---|---|
| `partition` | `system` when `/system/build.prop` exists (system-as-root); `vendor` when `/build.prop` carries only `ro.vendor.build.*`; `--partition` overrides |
| `propertyFiles` | the partition's property files, in load order |
| `apiLevel` | `ro.build.version.sdk` / `ro.vendor.build.version.sdk` |
| `release` | `ro.build.version.release` / `ro.vendor.build.version.release` |
| `abis` | `ro.product.cpu.abilist`, `ro.system.product.cpu.abilist`, `ro.vendor.product.cpu.abilist` |
| `nativeBridge` | `ro.dalvik.vm.native.bridge`; `null` when unset or `0` |
| `securityPatch` | `ro.build.version.security_patch` / `ro.vendor.build.security_patch`; `null` when the partition declares none |
| `fingerprint` | `ro.build.fingerprint` / `ro.system.build.fingerprint` / `ro.vendor.build.fingerprint` |
| `fingerprintSource` | `property`, or `derived` when the fingerprint was composed the way init composes it from the product and build properties |

Properties follow Android's file grammar: a later `key=value` wins, and
`key?=value` sets only a key that is still unset. A missing or malformed API
level, ABI list, patch date or fingerprint is a refusal, not a guess.

Refusals go to stderr as one JSON object and exit with status 1:
`{"refusal": "<code>", "detail": "...", ...}`. A `digest-mismatch` carries
`expected` and `observed`.

## The pinned FIXTURE images

`tests/android/fixture/waydroid-lineage-20-x86_64.toml` pins the upstream
Waydroid LineageOS 20 x86_64 VANILLA system image, and the vendor image built
on the same day, by URL and sha256. They are a **fixture**, labelled like
`tests/anywhere/fixture/` (`kind = "fixture"`, `staged = false`). The gate
refuses a pin that says otherwise, and fails if a recipe, image script or
`repro` module names the pin. The images are never committed. `fetch`
verifies each archive's digest before it enters the destination, and does the
same for the image extracted from it. A file that fails is deleted and
reported as `digest-mismatch`. A cached file is verified again every time it
is reused.

## The gate

`repro build test-android-image-inspector` builds small images with the real
`mke2fs -d`, `e2fsck -fD` and `mkfs.erofs` in every layout above, plus a
sparse wrapper. For
each image, every file and symlink of the source tree must read back byte for
byte, and the manifest must be the expected one. The gate then drives every
refusal. It needs no download and runs in under a minute, most of it spent
in `mkfs.erofs` compressing.

The labelled variants set `user.*` xattrs on the source tree, because the
pinned `mkfs.erofs` (erofs-utils 1.8.10 from nixpkgs) is built without SELinux
and rejects `--file-contexts`. The gate checks that the xattrs reached the
image. `mkfs.erofs` before 1.8 merges chunks across a hole, so with an older
ambient build the chunk-based variants leave out the file with a hole, and
the gate prints a note saying so. On a host that is
not Linux, the image-building layer reports an explicit platform skip.

The opt-in layer downloads about 1 GiB from SourceForge, so it runs from a
shell only. Asked for inside a build action, it fails rather than skipping:

```console
REPROOS_ANDROID_FIXTURE_GATE=1 python3 tests/test_android_image.py
```

It uses `build/fixture-cache/android-waydroid`, or the directory named by
`REPROOS_ANDROID_FIXTURE_DIR`.
