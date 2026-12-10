#!/usr/bin/env python3
"""Read an Android system or vendor image without mounting it.

    reproos_android_image.py inspect IMAGE [--partition system|vendor|auto]
                                           [--expect-sha256 HEX]
    reproos_android_image.py fetch PIN.toml DEST [--name NAME]

``inspect`` reads an ``ext4`` or ``EROFS`` filesystem image -- raw, or in
the Android sparse container -- straight out of the file, finds the
partition's build property files and prints a typed manifest
(``reproos.android-image-manifest.v1``) on stdout: the API level, the ABIs,
the native bridge, the security patch level and the build fingerprint.
Nothing is mounted, no loop device is attached and no tool beyond the
Python standard library runs, so it works unprivileged and on any host.

The readers implement what an Android partition uses -- including EROFS
files compressed with LZ4 in either index format, big pclusters and
tail-packed pclusters -- and refuse the rest by name rather than guessing:
another compression algorithm, EROFS fragments, ext4 inline-data
directories and an unknown incompatible feature each stop the read with a
typed refusal (exit status 1) instead of a partial manifest.

``fetch`` downloads every artifact a pin file names, verifies its sha256
BEFORE it enters DEST, and refuses a mismatch (``digest-mismatch``, with
the expected and the observed digest) leaving nothing behind.
"""

from __future__ import annotations

import argparse
import dataclasses
import hashlib
import json
import os
import re
import shutil
import struct
import sys
import tempfile
import tomllib
import urllib.request
import zipfile
from pathlib import Path
from typing import Callable, Iterator, Optional

MANIFEST_SCHEMA = "reproos.android-image-manifest.v1"
PIN_SCHEMA = "reproos.android-image-fixture-pin.v1"


class Refusal(Exception):
    """A typed refusal: ``code`` is stable, ``detail`` is for people."""

    def __init__(self, code: str, detail: str, **fields: object):
        super().__init__(f"{code}: {detail}")
        self.code = code
        self.detail = detail
        self.fields = fields

    def as_dict(self) -> dict:
        return {"refusal": self.code, "detail": self.detail, **self.fields}


# --------------------------------------------------------------------------
# Containers: raw bytes or the Android sparse format.

SPARSE_MAGIC = 0xED26FF3A
CHUNK_RAW, CHUNK_FILL, CHUNK_DONT_CARE, CHUNK_CRC32 = 0xCAC1, 0xCAC2, 0xCAC3, 0xCAC4


class RawSource:
    container = "raw"

    def __init__(self, handle):
        self.handle = handle
        handle.seek(0, os.SEEK_END)
        self.size = handle.tell()

    def read(self, offset: int, length: int) -> bytes:
        if offset < 0 or offset + length > self.size:
            raise Refusal("image-truncated",
                          f"read of {length} bytes at {offset} past the end "
                          f"of a {self.size}-byte image")
        self.handle.seek(offset)
        return self.handle.read(length)


class SparseSource:
    """The Android sparse image container, mapped without expanding it."""

    container = "android-sparse"

    def __init__(self, handle):
        self.handle = handle
        header = handle.read(28)
        (magic, major, _minor, file_hdr_sz, chunk_hdr_sz, blk_sz, total_blks,
         total_chunks, _checksum) = struct.unpack("<IHHHHIIII", header)
        if magic != SPARSE_MAGIC or major != 1:
            raise Refusal("sparse-invalid", "not a version 1 sparse image")
        if blk_sz == 0 or blk_sz % 4:
            raise Refusal("sparse-invalid", f"block size {blk_sz}")
        self.block_size = blk_sz
        self.size = total_blks * blk_sz
        # (first output block, block count, kind, file offset or fill word)
        self.chunks: list[tuple[int, int, int, object]] = []
        offset = file_hdr_sz
        block = 0
        for _ in range(total_chunks):
            handle.seek(offset)
            ctype, _reserved, blocks, total = struct.unpack(
                "<HHII", handle.read(12))
            data = offset + chunk_hdr_sz
            if ctype == CHUNK_RAW:
                if total - chunk_hdr_sz != blocks * blk_sz:
                    raise Refusal("sparse-invalid", "raw chunk size mismatch")
                self.chunks.append((block, blocks, ctype, data))
            elif ctype == CHUNK_FILL:
                handle.seek(data)
                self.chunks.append((block, blocks, ctype, handle.read(4)))
            elif ctype == CHUNK_DONT_CARE:
                self.chunks.append((block, blocks, ctype, None))
            elif ctype == CHUNK_CRC32:
                blocks = 0
            else:
                raise Refusal("sparse-invalid", f"chunk type {ctype:#x}")
            block += blocks
            offset += total
        if block != total_blks:
            raise Refusal("sparse-invalid",
                          f"chunks cover {block} of {total_blks} blocks")

    def _chunk(self, block: int):
        lo, hi = 0, len(self.chunks) - 1
        while lo <= hi:
            mid = (lo + hi) // 2
            first, count, _, _ = self.chunks[mid]
            if block < first:
                hi = mid - 1
            elif block >= first + count:
                lo = mid + 1
            else:
                return self.chunks[mid]
        raise Refusal("image-truncated", f"block {block} is in no chunk")

    def read(self, offset: int, length: int) -> bytes:
        if offset < 0 or offset + length > self.size:
            raise Refusal("image-truncated",
                          f"read of {length} bytes at {offset} past the end")
        out = bytearray()
        while length > 0:
            block, within = divmod(offset, self.block_size)
            first, count, ctype, value = self._chunk(block)
            chunk_end = (first + count) * self.block_size
            take = min(length, chunk_end - offset)
            if ctype == CHUNK_RAW:
                self.handle.seek(value + offset - first * self.block_size)
                out += self.handle.read(take)
            elif ctype == CHUNK_FILL:
                start = (offset - first * self.block_size) % 4
                out += (value * ((take + start) // 4 + 2))[start:start + take]
            else:
                out += bytes(take)
            offset += take
            length -= take
        return bytes(out)


def open_source(handle):
    handle.seek(0)
    head = handle.read(4)
    handle.seek(0)
    if len(head) == 4 and struct.unpack("<I", head)[0] == SPARSE_MAGIC:
        return SparseSource(handle)
    return RawSource(handle)


# --------------------------------------------------------------------------
# Filesystem-neutral inode view.

S_IFMT, S_IFDIR, S_IFREG, S_IFLNK = 0o170000, 0o040000, 0o100000, 0o120000


@dataclasses.dataclass
class Node:
    number: int
    mode: int
    size: int

    @property
    def kind(self) -> str:
        return {S_IFDIR: "directory", S_IFREG: "file",
                S_IFLNK: "symlink"}.get(self.mode & S_IFMT, "other")


class Filesystem:
    name = ""

    def root(self) -> Node:
        raise NotImplementedError

    def node(self, number: int) -> Node:
        raise NotImplementedError

    def entries(self, directory: Node) -> Iterator[tuple[str, int]]:
        raise NotImplementedError

    def contents(self, node: Node) -> bytes:
        raise NotImplementedError

    # Path resolution, with symlinks followed inside the image only.
    def lookup(self, path: str, *, follow: bool = True) -> Optional[Node]:
        return self._resolve(path, follow=follow, hops=0)

    def _resolve(self, path: str, *, follow: bool, hops: int) -> Optional[Node]:
        if hops > 32:
            raise Refusal("symlink-loop", f"too many symlinks resolving {path}")
        stack: list[Node] = [self.root()]
        parts = [p for p in path.split("/") if p not in ("", ".")]
        for index, part in enumerate(parts):
            current = stack[-1]
            if part == "..":
                if len(stack) > 1:
                    stack.pop()
                continue
            if current.kind != "directory":
                return None
            child = None
            for name, number in self.entries(current):
                if name == part:
                    child = self.node(number)
                    break
            if child is None:
                return None
            last = index == len(parts) - 1
            if child.kind == "symlink" and (follow or not last):
                target = self.contents(child).decode("utf-8", "surrogateescape")
                prefix = "/" if target.startswith("/") else \
                    "/" + "/".join(parts[:index])
                rest = "/".join(parts[index + 1:])
                return self._resolve(prefix + "/" + target + "/" + rest,
                                     follow=follow, hops=hops + 1)
            stack.append(child)
        return stack[-1]

    def read_file(self, path: str) -> Optional[bytes]:
        node = self.lookup(path)
        if node is None or node.kind != "file":
            return None
        return self.contents(node)

    def walk(self, directory: Optional[Node] = None,
             prefix: str = "") -> Iterator[tuple[str, Node]]:
        directory = directory or self.root()
        for name, number in sorted(self.entries(directory)):
            if name in (".", ".."):
                continue
            child = self.node(number)
            path = f"{prefix}/{name}"
            yield path, child
            if child.kind == "directory":
                yield from self.walk(child, path)


# --------------------------------------------------------------------------
# ext4.

EXT4_MAGIC = 0xEF53
EXT4_INCOMPAT_FILETYPE = 0x2
EXT4_INCOMPAT_RECOVER = 0x4
EXT4_INCOMPAT_META_BG = 0x10
EXT4_INCOMPAT_EXTENTS = 0x40
EXT4_INCOMPAT_64BIT = 0x80
EXT4_INCOMPAT_MMP = 0x100
EXT4_INCOMPAT_FLEX_BG = 0x200
EXT4_INCOMPAT_EA_INODE = 0x400
EXT4_INCOMPAT_DIRDATA = 0x1000
EXT4_INCOMPAT_CSUM_SEED = 0x2000
EXT4_INCOMPAT_LARGEDIR = 0x4000
EXT4_INCOMPAT_INLINE_DATA = 0x8000
EXT4_INCOMPAT_ENCRYPT = 0x10000
EXT4_INCOMPAT_CASEFOLD = 0x20000
EXT4_INCOMPAT_UNDERSTOOD = (
    EXT4_INCOMPAT_FILETYPE | EXT4_INCOMPAT_RECOVER | EXT4_INCOMPAT_META_BG
    | EXT4_INCOMPAT_EXTENTS | EXT4_INCOMPAT_64BIT | EXT4_INCOMPAT_MMP
    | EXT4_INCOMPAT_FLEX_BG | EXT4_INCOMPAT_EA_INODE | EXT4_INCOMPAT_CSUM_SEED
    | EXT4_INCOMPAT_LARGEDIR | EXT4_INCOMPAT_INLINE_DATA
    | EXT4_INCOMPAT_ENCRYPT | EXT4_INCOMPAT_CASEFOLD)
EXT4_EXTENTS_FL = 0x80000
EXT4_INLINE_DATA_FL = 0x10000000
EXT4_ENCRYPT_FL = 0x800
EXTENT_MAGIC = 0xF30A


class Ext4(Filesystem):
    name = "ext4"

    def __init__(self, source):
        self.source = source
        sb = source.read(1024, 1024)
        if struct.unpack_from("<H", sb, 0x38)[0] != EXT4_MAGIC:
            raise Refusal("not-ext4", "no ext4 superblock magic")
        self.inodes_count = struct.unpack_from("<I", sb, 0x0)[0]
        self.first_data_block = struct.unpack_from("<I", sb, 0x14)[0]
        self.block_size = 1024 << struct.unpack_from("<I", sb, 0x18)[0]
        self.inodes_per_group = struct.unpack_from("<I", sb, 0x28)[0]
        rev = struct.unpack_from("<I", sb, 0x4C)[0]
        self.inode_size = struct.unpack_from("<H", sb, 0x58)[0] if rev else 128
        self.incompat = struct.unpack_from("<I", sb, 0x60)[0]
        unknown = self.incompat & ~EXT4_INCOMPAT_UNDERSTOOD
        if unknown:
            raise Refusal("ext4-feature-unsupported",
                          f"incompatible feature bits {unknown:#x}")
        if self.incompat & EXT4_INCOMPAT_META_BG:
            raise Refusal("ext4-feature-unsupported", "meta_bg layout")
        self.desc_size = 32
        if self.incompat & EXT4_INCOMPAT_64BIT:
            self.desc_size = struct.unpack_from("<H", sb, 0xFE)[0] or 64
        if self.inodes_per_group == 0 or self.block_size > 65536:
            raise Refusal("ext4-invalid", "implausible superblock geometry")
        self._groups: dict[int, int] = {}

    def _inode_table(self, group: int) -> int:
        if group not in self._groups:
            table_block = self.first_data_block + 1
            raw = self.source.read(table_block * self.block_size
                                   + group * self.desc_size, self.desc_size)
            lo = struct.unpack_from("<I", raw, 0x8)[0]
            hi = struct.unpack_from("<I", raw, 0x28)[0] if self.desc_size >= 64 else 0
            self._groups[group] = lo | (hi << 32)
        return self._groups[group]

    def _raw_inode(self, number: int) -> bytes:
        if not 1 <= number <= self.inodes_count:
            raise Refusal("ext4-invalid", f"inode {number} out of range")
        group, index = divmod(number - 1, self.inodes_per_group)
        offset = (self._inode_table(group) * self.block_size
                  + index * self.inode_size)
        return self.source.read(offset, min(self.inode_size, 256))

    def node(self, number: int) -> Node:
        raw = self._raw_inode(number)
        mode = struct.unpack_from("<H", raw, 0x0)[0]
        size = struct.unpack_from("<I", raw, 0x4)[0] | \
            (struct.unpack_from("<I", raw, 0x6C)[0] << 32)
        return Node(number, mode, size)

    def root(self) -> Node:
        return self.node(2)

    def _block(self, number: int) -> bytes:
        return self.source.read(number * self.block_size, self.block_size)

    def _extent_runs(self, data: bytes, out: list) -> None:
        magic, entries, _max, depth = struct.unpack_from("<HHHH", data, 0)
        if magic != EXTENT_MAGIC:
            raise Refusal("ext4-invalid", "bad extent header")
        for i in range(entries):
            base = 12 + 12 * i
            if depth == 0:
                logical, length, hi, lo = struct.unpack_from("<IHHI", data, base)
                unwritten = length > 32768
                if unwritten:
                    length -= 32768
                out.append((logical, length, None if unwritten else lo | (hi << 32)))
            else:
                _logical, lo, hi = struct.unpack_from("<IIH", data, base)
                self._extent_runs(self._block(lo | (hi << 32)), out)

    def _indirect_runs(self, i_block: bytes, nblocks: int) -> list:
        per = self.block_size // 4
        pointers: list[int] = list(struct.unpack_from("<12I", i_block, 0))

        def expand(block: int, level: int) -> list[int]:
            if block == 0:
                return [0] * (per ** level)
            entries = struct.unpack(f"<{per}I", self._block(block))
            if level == 1:
                return list(entries)
            out: list[int] = []
            for entry in entries:
                out += expand(entry, level - 1)
                if len(out) >= nblocks:
                    break
            return out

        for level, slot in ((1, 12), (2, 13), (3, 14)):
            if len(pointers) >= nblocks:
                break
            pointers += expand(struct.unpack_from("<I", i_block, slot * 4)[0], level)
        return [(i, 1, b or None) for i, b in enumerate(pointers[:nblocks])]

    def contents(self, node: Node) -> bytes:
        raw = self._raw_inode(node.number)
        flags = struct.unpack_from("<I", raw, 0x20)[0]
        i_block = raw[0x28:0x28 + 60]
        size = node.size
        if flags & EXT4_ENCRYPT_FL:
            raise Refusal("ext4-encrypted", f"inode {node.number} is encrypted")
        if node.kind == "symlink" and size < 60 and \
                not flags & (EXT4_EXTENTS_FL | EXT4_INLINE_DATA_FL):
            return i_block[:size]  # a fast symlink keeps its target in i_block
        if flags & EXT4_INLINE_DATA_FL:
            if size <= 60 and node.kind != "directory":
                return i_block[:size]
            raise Refusal("ext4-inline-data-unsupported",
                          f"inode {node.number} keeps {size} bytes inline")
        nblocks = (size + self.block_size - 1) // self.block_size
        if flags & EXT4_EXTENTS_FL:
            runs: list = []
            self._extent_runs(i_block, runs)
        else:
            runs = self._indirect_runs(i_block, nblocks)
        out = bytearray(nblocks * self.block_size)
        for logical, length, physical in runs:
            length = min(length, nblocks - logical)
            if length <= 0 or physical is None:
                continue
            start = logical * self.block_size
            out[start:start + length * self.block_size] = self.source.read(
                physical * self.block_size, length * self.block_size)
        return bytes(out[:size])

    def entries(self, directory: Node) -> Iterator[tuple[str, int]]:
        data = self.contents(directory)
        bs = self.block_size
        for base in range(0, len(data), bs):
            offset = base
            end = min(base + bs, len(data))
            while offset + 8 <= end:
                inode, rec_len, name_len = struct.unpack_from("<IHB", data, offset)
                if rec_len < 8 or offset + rec_len > end:
                    raise Refusal("ext4-invalid",
                                  f"bad directory record in inode {directory.number}")
                if inode:
                    name = data[offset + 8:offset + 8 + name_len]
                    yield name.decode("utf-8", "surrogateescape"), inode
                offset += rec_len


# --------------------------------------------------------------------------
# EROFS.

EROFS_MAGIC = 0xE0F5E1E2
EROFS_INCOMPAT_ZERO_PADDING = 0x1
EROFS_INCOMPAT_COMPR_CFGS = 0x2
EROFS_INCOMPAT_BIG_PCLUSTER = 0x2
EROFS_INCOMPAT_CHUNKED_FILE = 0x4
EROFS_INCOMPAT_DEVICE_TABLE = 0x8
EROFS_INCOMPAT_ZTAILPACKING = 0x10
EROFS_INCOMPAT_FRAGMENTS = 0x20
EROFS_INCOMPAT_DEDUPE = 0x20
EROFS_INCOMPAT_XATTR_PREFIXES = 0x40
# Features that only change how COMPRESSED inodes are stored; an image
# that carries them is read as long as the files asked for are not.
EROFS_INCOMPAT_UNDERSTOOD = (
    EROFS_INCOMPAT_ZERO_PADDING | EROFS_INCOMPAT_COMPR_CFGS
    | EROFS_INCOMPAT_CHUNKED_FILE | EROFS_INCOMPAT_ZTAILPACKING
    | EROFS_INCOMPAT_FRAGMENTS | EROFS_INCOMPAT_XATTR_PREFIXES)
LAYOUT_FLAT_PLAIN, LAYOUT_COMPRESSED_FULL, LAYOUT_FLAT_INLINE, \
    LAYOUT_COMPRESSED_COMPACT, LAYOUT_CHUNK_BASED = range(5)
EROFS_CHUNK_FORMAT_INDEXES = 0x20
EROFS_NULL_ADDR = 0xFFFFFFFF
# Compressed files: the map header's advice bits and the lcluster types.
Z_ADVISE_COMPACTED_2B = 0x0001
Z_ADVISE_BIG_PCLUSTER_1 = 0x0002
Z_ADVISE_BIG_PCLUSTER_2 = 0x0004
Z_ADVISE_INLINE_PCLUSTER = 0x0008
Z_ADVISE_INTERLACED_PCLUSTER = 0x0010
Z_ADVISE_FRAGMENT_PCLUSTER = 0x0020
Z_TYPE_PLAIN, Z_TYPE_HEAD1, Z_TYPE_NONHEAD, Z_TYPE_HEAD2 = range(4)
Z_D0_CBLKCNT = 1 << 11
Z_ALGORITHMS = {0: "lz4", 1: "lzma", 2: "deflate", 3: "zstd"}


def lz4_block(src: bytes, limit: int) -> bytes:
    """Decode one LZ4 block (the format EROFS stores), stopping once
    ``limit`` bytes are out: EROFS may decode a pcluster partially."""
    out = bytearray()
    i, n = 0, len(src)
    try:
        while i < n and len(out) < limit:
            token = src[i]
            i += 1
            length = token >> 4
            if length == 15:
                while True:
                    byte = src[i]
                    i += 1
                    length += byte
                    if byte != 255:
                        break
            out += src[i:i + length]
            i += length
            if i >= n or len(out) >= limit:
                break
            offset = src[i] | (src[i + 1] << 8)
            i += 2
            length = token & 15
            if length == 15:
                while True:
                    byte = src[i]
                    i += 1
                    length += byte
                    if byte != 255:
                        break
            length += 4
            start = len(out) - offset
            if offset == 0 or start < 0:
                raise Refusal("erofs-invalid", "LZ4 match before the start of output")
            if offset >= length:
                out += out[start:start + length]
            else:
                pattern = bytes(out[start:])
                out += (pattern * (length // offset + 1))[:length]
    except IndexError:
        raise Refusal("erofs-invalid", "LZ4 block ends inside a sequence")
    return bytes(out[:limit])


class Erofs(Filesystem):
    name = "erofs"

    def __init__(self, source):
        self.source = source
        sb = source.read(1024, 128)
        if struct.unpack_from("<I", sb, 0)[0] != EROFS_MAGIC:
            raise Refusal("not-erofs", "no EROFS superblock magic")
        blkszbits = sb[12]
        if not 9 <= blkszbits <= 16:
            raise Refusal("erofs-invalid", f"block size 2^{blkszbits}")
        self.block_size = 1 << blkszbits
        self.blkszbits = blkszbits
        self.root_nid = struct.unpack_from("<H", sb, 14)[0]
        self.meta_blkaddr = struct.unpack_from("<I", sb, 40)[0]
        self.incompat = struct.unpack_from("<I", sb, 80)[0]
        unknown = self.incompat & ~EROFS_INCOMPAT_UNDERSTOOD
        if unknown & EROFS_INCOMPAT_DEVICE_TABLE:
            raise Refusal("erofs-feature-unsupported",
                          "the image keeps data on extra devices")
        if unknown:
            raise Refusal("erofs-feature-unsupported",
                          f"incompatible feature bits {unknown:#x}")
        self._cache: dict[int, tuple] = {}

    def _inode(self, nid: int) -> tuple:
        if nid in self._cache:
            return self._cache[nid]
        offset = self.meta_blkaddr * self.block_size + nid * 32
        head = self.source.read(offset, 32)
        fmt, xattr_icount, mode = struct.unpack_from("<HHH", head, 0)
        extended = fmt & 1
        layout = (fmt >> 1) & 0x7
        if extended:
            raw = self.source.read(offset, 64)
            size = struct.unpack_from("<Q", raw, 8)[0]
            isize = 64
        else:
            raw = head
            size = struct.unpack_from("<I", raw, 8)[0]
            isize = 32
        i_u = struct.unpack_from("<I", raw, 16)[0]
        xattr = 0 if xattr_icount == 0 else 12 + (xattr_icount - 1) * 4
        entry = (Node(nid, mode, size), layout, i_u, offset + isize + xattr)
        self._cache[nid] = entry
        return entry

    def node(self, number: int) -> Node:
        return self._inode(number)[0]

    def root(self) -> Node:
        return self.node(self.root_nid)

    def contents(self, node: Node) -> bytes:
        _, layout, i_u, tail = self._inode(node.number)
        size, bs = node.size, self.block_size
        if layout == LAYOUT_FLAT_PLAIN:
            return self.source.read(i_u * bs, size) if size else b""
        if layout == LAYOUT_FLAT_INLINE:
            head_blocks = size // bs if size % bs else max(size // bs - 1, 0)
            head = self.source.read(i_u * bs, head_blocks * bs) if head_blocks else b""
            return head + self.source.read(tail, size - head_blocks * bs)
        if layout == LAYOUT_CHUNK_BASED:
            chunk = bs << (i_u & 0x1F)
            count = (size + chunk - 1) // chunk
            out = bytearray()
            if i_u & EROFS_CHUNK_FORMAT_INDEXES:
                base = (tail + 7) & ~7
                table = self.source.read(base, 8 * count)
                addrs = []
                for i in range(count):
                    hi, device, lo = struct.unpack_from("<HHI", table, 8 * i)
                    if device:
                        raise Refusal("erofs-feature-unsupported",
                                      f"nid {node.number} keeps a chunk on device {device}")
                    addrs.append(EROFS_NULL_ADDR if lo == EROFS_NULL_ADDR and hi == 0
                                 else lo | (hi << 32))
            else:
                base = (tail + 3) & ~3
                addrs = list(struct.unpack(f"<{count}I", self.source.read(base, 4 * count)))
            for i, addr in enumerate(addrs):
                take = min(chunk, size - i * chunk)
                out += bytes(take) if addr == EROFS_NULL_ADDR else \
                    self.source.read(addr * bs, take)
            return bytes(out)
        if layout in (LAYOUT_COMPRESSED_FULL, LAYOUT_COMPRESSED_COMPACT):
            return self._decompress(node, layout, tail)
        raise Refusal("erofs-invalid", f"nid {node.number} has data layout {layout}")

    # -- compressed files -------------------------------------------------

    def _lclusters(self, node: Node, layout: int, tail: int):
        """Decode every logical cluster index of a compressed inode into
        (type, clusterofs, pblk, compressed blocks, delta0)."""
        hoff = (tail + 7) & ~7
        header = self.source.read(hoff, 8)
        idata_size = struct.unpack_from("<H", header, 2)[0]
        advise, algorithms, clusterbits = struct.unpack_from("<HBB", header, 4)
        unsupported = [(Z_ADVISE_FRAGMENT_PCLUSTER, "a fragment in the packed inode"),
                       (Z_ADVISE_INTERLACED_PCLUSTER, "an interlaced pcluster")]
        for bit, what in unsupported:
            if advise & bit:
                raise Refusal("erofs-compressed-unsupported",
                              f"nid {node.number} keeps {what}")
        if clusterbits & 0x80:
            raise Refusal("erofs-compressed-unsupported",
                          f"nid {node.number} lives wholly in the packed inode")
        lcbits = self.blkszbits + (clusterbits & 7)
        count = (node.size + (1 << lcbits) - 1) >> lcbits
        if layout == LAYOUT_COMPRESSED_FULL:
            raw = self.source.read(hoff + 16, 8 * count)
            entries = []
            for i in range(count):
                di_advise, clusterofs, union = struct.unpack_from("<HHI", raw, 8 * i)
                entries.append((di_advise & 3, clusterofs, union, union & 0xFFFF))
            index_end = hoff + 16 + 8 * count
        else:
            entries, index_end = self._compact(hoff + 8, count, lcbits, advise)
        # With tail packing the last pcluster is stored inline, right after
        # the index pack that holds the last lcluster.
        inline = (index_end, idata_size) if advise & Z_ADVISE_INLINE_PCLUSTER else None
        return advise, algorithms, lcbits, entries, inline

    def _compact(self, ebase: int, total: int, lcbits: int, advise: int) -> list:
        """The compacted index: packs of 2 (4-byte) or 16 (2-byte)
        entries, each ending in the pcluster address its heads count from."""
        initial = ((32 - ebase % 32) // 4) & 7
        two_byte = 0
        if advise & Z_ADVISE_COMPACTED_2B and initial < total:
            two_byte = (total - initial) // 16 * 16
        big = bool(advise & Z_ADVISE_BIG_PCLUSTER_1)
        lobits = max(lcbits, 12)
        out = []
        next_pack = ebase
        for lcn in range(total):
            pos, shift, index = ebase, 2, lcn
            if index >= initial:
                pos += initial * 4
                index -= initial
                if index < two_byte:
                    shift = 1
                else:
                    pos += two_byte * 2
                    index -= two_byte
            pos += index << shift
            vcnt = 2 if shift == 2 else 16
            if (shift == 2 and lcbits > 14) or (shift == 1 and lcbits > 12):
                raise Refusal("erofs-invalid", "compacted index for a large lcluster")
            pack = vcnt << shift
            base = pos - pos % pack
            next_pack = base + pack
            data = self.source.read(base, pack)
            encodebits = (pack - 4) * 8 // vcnt
            i = (pos - base) >> shift

            def decode(k):
                bit = encodebits * k
                value = int.from_bytes(data[bit // 8:bit // 8 + 4].ljust(4, b"\0"),
                                       "little") >> (bit & 7)
                return (value >> lobits) & 3, value & ((1 << lobits) - 1)

            kind, lo = decode(i)
            if kind == Z_TYPE_NONHEAD:
                if lo & Z_D0_CBLKCNT:
                    out.append((kind, 1 << lcbits, None, lo))
                    continue
                if i + 1 != vcnt:
                    out.append((kind, 1 << lcbits, None, lo))
                    continue
                prev_kind, prev = decode(i - 1)
                if prev_kind != Z_TYPE_NONHEAD:
                    prev = 0
                elif prev & Z_D0_CBLKCNT:
                    prev = 1
                out.append((kind, 1 << lcbits, None, prev + 1))
                continue
            if not big:
                nblk, k = 1, i
                while k > 0:
                    k -= 1
                    kk, lo2 = decode(k)
                    if kk == Z_TYPE_NONHEAD:
                        k -= lo2
                    if k >= 0:
                        nblk += 1
            else:
                nblk, k = 0, i
                while k > 0:
                    k -= 1
                    kk, lo2 = decode(k)
                    if kk == Z_TYPE_NONHEAD:
                        if lo2 & Z_D0_CBLKCNT:
                            k -= 1
                            nblk += lo2 & ~Z_D0_CBLKCNT
                            continue
                        if lo2 <= 1:
                            raise Refusal("erofs-invalid", "big pcluster with delta 1")
                        k -= lo2 - 2
                        continue
                    nblk += 1
            pblk = struct.unpack_from("<I", data, pack - 4)[0] + nblk
            out.append((kind, lo, pblk, 0))
        return out, next_pack

    def _decompress(self, node: Node, layout: int, tail: int) -> bytes:
        advise, algorithms, lcbits, entries, inline = \
            self._lclusters(node, layout, tail)
        bs, size = self.block_size, node.size
        # A head may sit exactly at end-of-file, closing the last extent:
        # it starts nothing.
        heads = [i for i, e in enumerate(entries) if e[0] != Z_TYPE_NONHEAD
                 and (i << lcbits) + e[1] < size]
        if entries and (not heads or heads[0] != 0):
            raise Refusal("erofs-invalid", f"nid {node.number}: no head lcluster first")
        padded = bool(self.incompat & EROFS_INCOMPAT_ZERO_PADDING)
        out = bytearray()
        for n, h in enumerate(heads):
            kind, clusterofs, pblk, _ = entries[h]
            start = (h << lcbits) + clusterofs
            end = size if n + 1 == len(heads) else \
                min((heads[n + 1] << lcbits) + entries[heads[n + 1]][1], size)
            if start != len(out) or end < start:
                raise Refusal("erofs-invalid", f"nid {node.number}: extents overlap")
            blocks = 1
            big = advise & (Z_ADVISE_BIG_PCLUSTER_1 if kind == Z_TYPE_HEAD1
                            else Z_ADVISE_BIG_PCLUSTER_2 if kind == Z_TYPE_HEAD2 else 0)
            if (big or (kind == Z_TYPE_PLAIN and advise & Z_ADVISE_BIG_PCLUSTER_1)) \
                    and h + 1 < len(entries) and entries[h + 1][0] == Z_TYPE_NONHEAD \
                    and entries[h + 1][3] & Z_D0_CBLKCNT:
                blocks = entries[h + 1][3] & ~Z_D0_CBLKCNT
            if inline is not None and n + 1 == len(heads):
                raw = self.source.read(*inline)
            else:
                raw = self.source.read(pblk * bs, blocks * bs)
            want = end - start
            if kind == Z_TYPE_PLAIN:
                out += raw[:want]
                continue
            algorithm = (algorithms >> (4 if kind == Z_TYPE_HEAD2 else 0)) & 0xF
            if algorithm != 0:
                raise Refusal("erofs-compressed-unsupported",
                              f"nid {node.number} is compressed with "
                              f"{Z_ALGORITHMS.get(algorithm, algorithm)}; "
                              "this reader decodes lz4 only")
            if padded:
                raw = raw[len(raw) - len(raw.lstrip(b"\0")):]
            data = lz4_block(raw, want)
            if len(data) != want:
                raise Refusal("erofs-invalid",
                              f"nid {node.number}: pcluster decodes to {len(data)} "
                              f"of {want} bytes")
            out += data
        return bytes(out[:size])

    def entries(self, directory: Node) -> Iterator[tuple[str, int]]:
        data = self.contents(directory)
        bs = self.block_size
        for base in range(0, len(data), bs):
            block = data[base:base + bs]
            if len(block) < 12:
                break
            first_nameoff = struct.unpack_from("<H", block, 8)[0]
            count = first_nameoff // 12
            if count == 0 or first_nameoff > len(block):
                raise Refusal("erofs-invalid",
                              f"bad directory block in nid {directory.number}")
            for i in range(count):
                nid, nameoff = struct.unpack_from("<QH", block, 12 * i)
                if i + 1 < count:
                    end = struct.unpack_from("<H", block, 12 * (i + 1) + 8)[0]
                else:
                    end = block.find(b"\0", nameoff)
                    end = len(block) if end < 0 else end
                yield block[nameoff:end].decode("utf-8", "surrogateescape"), nid


def open_filesystem(source) -> Filesystem:
    probe = source.read(1024, 0x40) if source.size >= 2048 else b""
    if len(probe) == 0x40 and struct.unpack_from("<I", probe, 0)[0] == EROFS_MAGIC:
        return Erofs(source)
    if len(probe) == 0x40 and struct.unpack_from("<H", probe, 0x38)[0] == EXT4_MAGIC:
        return Ext4(source)
    raise Refusal("filesystem-unknown", "neither an ext4 nor an EROFS image")


# --------------------------------------------------------------------------
# Build properties and the manifest.

def parse_properties(text: str, into: dict[str, str]) -> None:
    """Android's property-file grammar: ``key=value`` (later wins),
    ``key?=value`` (only if unset), ``#`` comments; ``import`` lines name
    other files and are ignored here, as they load at boot."""
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#") or line.startswith("import "):
            continue
        optional = False
        if "?=" in line and line.index("?=") < line.find("=") + 1:
            key, value = line.split("?=", 1)
            optional = True
        elif "=" in line:
            key, value = line.split("=", 1)
        else:
            continue
        key, value = key.strip(), value.strip()
        if optional and key in into:
            continue
        into[key] = value


# Where each partition keeps its properties, in load order. The first list
# entry is the one a partition must have.
PROPERTY_FILES = {
    "system": ["/system/build.prop", "/system/etc/prop.default",
               "/system/product/etc/build.prop",
               "/system/system_ext/etc/build.prop"],
    "system-legacy": ["/build.prop", "/etc/prop.default"],
    "vendor": ["/build.prop", "/default.prop", "/odm/etc/build.prop"],
}

KEYS = {
    "system": {
        "api": ["ro.build.version.sdk", "ro.system.build.version.sdk"],
        "release": ["ro.build.version.release", "ro.system.build.version.release"],
        "abis": ["ro.product.cpu.abilist", "ro.system.product.cpu.abilist"],
        "patch": ["ro.build.version.security_patch"],
        "fingerprint": ["ro.build.fingerprint", "ro.system.build.fingerprint"],
        "prefix": ["ro.product.system.", "ro.product."],
        "build": "ro.system.build.",
    },
    "vendor": {
        "api": ["ro.vendor.build.version.sdk", "ro.build.version.sdk"],
        "release": ["ro.vendor.build.version.release", "ro.build.version.release"],
        "abis": ["ro.vendor.product.cpu.abilist", "ro.product.cpu.abilist"],
        "patch": ["ro.vendor.build.security_patch",
                  "ro.build.version.security_patch"],
        "fingerprint": ["ro.vendor.build.fingerprint", "ro.build.fingerprint"],
        "prefix": ["ro.product.vendor.", "ro.product."],
        "build": "ro.vendor.build.",
    },
}
NATIVE_BRIDGE_KEYS = ["ro.dalvik.vm.native.bridge"]
ABI_NAMES = {"arm64-v8a", "armeabi-v7a", "armeabi", "x86", "x86_64",
             "riscv64", "mips", "mips64"}
PATCH_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
FINGERPRINT_RE = re.compile(r"^[^/\s]+/[^/\s]+/[^/:\s]+:[^/\s]+/[^/\s]+/[^/:\s]+:[^/\s]+/[^/\s]+$")


@dataclasses.dataclass(frozen=True)
class Manifest:
    schema: str
    image: dict
    partition: str
    propertyFiles: list
    apiLevel: int
    release: Optional[str]
    abis: list
    nativeBridge: Optional[str]
    securityPatch: Optional[str]
    fingerprint: str
    fingerprintSource: str

    def to_json(self) -> str:
        return json.dumps(dataclasses.asdict(self), indent=2, sort_keys=False) + "\n"


def _first(props: dict, keys: list) -> Optional[str]:
    for key in keys:
        value = props.get(key, "")
        if value:
            return value
    return None


def _derive_fingerprint(props: dict, keys: dict) -> Optional[str]:
    """What init composes when the build sets no fingerprint property."""
    def product(field):
        return _first(props, [p + field for p in keys["prefix"]])
    build = keys["build"]

    def built(field):
        return _first(props, [build + field, "ro.build." + field])
    parts = [product("brand"), product("name"), product("device"),
             built("version.release_or_codename") or built("version.release"),
             built("id"), built("version.incremental"), built("type"),
             built("tags")]
    if any(p is None for p in parts):
        return None
    brand, name, device, release, build_id, incremental, btype, tags = parts
    return f"{brand}/{name}/{device}:{release}/{build_id}/{incremental}:{btype}/{tags}"


def build_manifest(fs: Filesystem, *, partition: str = "auto",
                   image: Optional[dict] = None) -> Manifest:
    if partition not in ("auto", "system", "vendor"):
        raise Refusal("usage", f"unknown partition {partition}")
    candidates = {name: [p for p in paths if fs.read_file(p) is not None]
                  for name, paths in PROPERTY_FILES.items()}
    if partition == "auto":
        if candidates["system"][:1] == ["/system/build.prop"]:
            partition = "system"
        elif candidates["vendor"][:1] == ["/build.prop"]:
            text = fs.read_file("/build.prop").decode("utf-8", "replace")
            partition = "vendor" if "ro.vendor.build." in text and \
                "ro.system.build." not in text else "system"
        else:
            raise Refusal("properties-missing",
                          "no /system/build.prop and no /build.prop in the image")
    if partition == "system":
        files = candidates["system"] if candidates["system"][:1] == \
            ["/system/build.prop"] else candidates["system-legacy"]
        if not files or files[0] not in ("/system/build.prop", "/build.prop"):
            raise Refusal("properties-missing", "the system image has no build.prop")
    else:
        files = candidates["vendor"]
        if files[:1] != ["/build.prop"]:
            raise Refusal("properties-missing", "the vendor image has no /build.prop")
    props: dict[str, str] = {}
    for path in files:
        parse_properties(fs.read_file(path).decode("utf-8", "replace"), props)
    keys = KEYS[partition]

    api = _first(props, keys["api"])
    if api is None or not api.isdigit() or int(api) <= 0:
        raise Refusal("property-invalid", f"API level {api!r}",
                      property=keys["api"][0])
    abis_raw = _first(props, keys["abis"])
    if abis_raw is None:
        raise Refusal("property-missing", "no ABI list", property=keys["abis"][0])
    abis = [a.strip() for a in abis_raw.split(",") if a.strip()]
    unknown = [a for a in abis if a not in ABI_NAMES]
    if not abis or unknown:
        raise Refusal("property-invalid", f"ABI list {abis_raw!r}",
                      property=keys["abis"][0])
    bridge = _first(props, NATIVE_BRIDGE_KEYS)
    bridge = None if bridge in (None, "0") else bridge
    # A partition may declare no patch level at all (Waydroid's vendor
    # image sets the property empty): that is reported as null, never
    # guessed from another partition. One it does declare must be a date.
    patch = _first(props, keys["patch"])
    if patch is not None and not PATCH_RE.match(patch):
        raise Refusal("property-invalid", f"security patch level {patch!r}",
                      property=keys["patch"][0])
    fingerprint = _first(props, keys["fingerprint"])
    source = "property"
    if fingerprint is None:
        fingerprint = _derive_fingerprint(props, keys)
        source = "derived"
    if fingerprint is None or not FINGERPRINT_RE.match(fingerprint):
        raise Refusal("property-invalid", f"fingerprint {fingerprint!r}",
                      property=keys["fingerprint"][0])
    return Manifest(
        schema=MANIFEST_SCHEMA, image=image or {"filesystem": fs.name},
        partition=partition, propertyFiles=files, apiLevel=int(api),
        release=_first(props, keys["release"]), abis=abis, nativeBridge=bridge,
        securityPatch=patch, fingerprint=fingerprint, fingerprintSource=source)


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        while chunk := handle.read(1 << 20):
            digest.update(chunk)
    return digest.hexdigest()


def verify_digest(path: Path, expected: str, *, what: str) -> None:
    expected = expected.lower()
    if not re.fullmatch(r"[0-9a-f]{64}", expected):
        raise Refusal("usage", f"{what}: expected digest is not a sha256")
    observed = sha256_file(path)
    if observed != expected:
        raise Refusal("digest-mismatch", f"{what} does not have the pinned digest",
                      expected=expected, observed=observed)


def inspect_image(path: Path, *, partition: str = "auto",
                  expect_sha256: Optional[str] = None) -> Manifest:
    if expect_sha256 is not None:
        verify_digest(path, expect_sha256, what=str(path))
    with open(path, "rb") as handle:
        source = open_source(handle)
        fs = open_filesystem(source)
        image = {"filesystem": fs.name, "container": source.container,
                 "size": source.size}
        if expect_sha256 is not None:
            image["sha256"] = expect_sha256.lower()
        return build_manifest(fs, partition=partition, image=image)


# --------------------------------------------------------------------------
# Pinned fixture acquisition.

def load_pin(path: Path) -> dict:
    with open(path, "rb") as handle:
        pin = tomllib.load(handle)
    if pin.get("schema") != PIN_SCHEMA:
        raise Refusal("pin-invalid", f"{path}: schema is not {PIN_SCHEMA}")
    if pin.get("kind") != "fixture" or pin.get("staged") is not False:
        raise Refusal("pin-invalid",
                      f"{path}: a fixture pin must say kind = \"fixture\" and staged = false")
    for name, artifact in pin.get("artifact", {}).items():
        fields = ["url", "sha256", "filename"]
        if artifact.get("member"):
            fields.append("member_sha256")
        for field in fields:
            if not artifact.get(field):
                raise Refusal("pin-invalid", f"{path}: artifact {name} lacks {field}")
    return pin


def _land(dest: Path, filename: str, expected: str, what: str,
          write: Callable) -> Path:
    """Write through ``write(handle)`` to a partial file in DEST, and move
    it to its name only once its digest is the pinned one."""
    final = dest / filename
    if final.exists():
        verify_digest(final, expected, what=str(final))
        return final
    handle, partial = tempfile.mkstemp(prefix=".partial-", dir=dest)
    try:
        with os.fdopen(handle, "wb") as out:
            write(out)
        verify_digest(Path(partial), expected, what=what)
        os.replace(partial, final)
    finally:
        if os.path.exists(partial):
            os.unlink(partial)
    return final


def fetch(pin_path: Path, dest: Path, *, names: Optional[list] = None,
          opener: Callable = urllib.request.urlopen) -> dict[str, Path]:
    """Download each pinned artifact and extract its image. Nothing lands
    in DEST unless its digest is the pinned one; returns the image paths
    (the archive path for an artifact that names no member)."""
    pin = load_pin(pin_path)
    dest.mkdir(parents=True, exist_ok=True)
    landed: dict[str, Path] = {}
    for name, artifact in pin["artifact"].items():
        if names and name not in names:
            continue
        url = artifact["url"]

        def download(out, url=url):
            try:
                with opener(url, timeout=120) as response:
                    shutil.copyfileobj(response, out, 1 << 20)
            except OSError as error:
                raise Refusal("unreachable", f"{url}: {error}")

        archive = _land(dest, artifact["filename"], artifact["sha256"], url, download)
        member = artifact.get("member")
        if not member:
            landed[name] = archive
            continue

        def extract(out, archive=archive, member=member):
            try:
                with zipfile.ZipFile(archive) as bundle, bundle.open(member) as data:
                    shutil.copyfileobj(data, out, 1 << 20)
            except (KeyError, zipfile.BadZipFile) as error:
                raise Refusal("package-invalid", f"{archive}: {error}")

        landed[name] = _land(dest, Path(member).name, artifact["member_sha256"],
                             f"{archive}:{member}", extract)
    return landed


def main(argv: Optional[list] = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    sub = parser.add_subparsers(dest="command", required=True)
    one = sub.add_parser("inspect", help="print the manifest of an image")
    one.add_argument("image", type=Path)
    one.add_argument("--partition", default="auto",
                     choices=["auto", "system", "vendor"])
    one.add_argument("--expect-sha256")
    two = sub.add_parser("fetch", help="download and verify pinned artifacts")
    two.add_argument("pin", type=Path)
    two.add_argument("dest", type=Path)
    two.add_argument("--name", action="append")
    args = parser.parse_args(argv)
    try:
        if args.command == "inspect":
            sys.stdout.write(inspect_image(args.image, partition=args.partition,
                                           expect_sha256=args.expect_sha256).to_json())
        else:
            for name, path in fetch(args.pin, args.dest, names=args.name).items():
                print(f"{name}\t{path}")
    except Refusal as refusal:
        sys.stderr.write(json.dumps(refusal.as_dict(), sort_keys=True) + "\n")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
