#!/usr/bin/env python3
"""Pure-Python Xbox 360 / OG Xbox ISO (XDVDFS) inspector and extractor.

Supports Raw XISO (0x0), XGD2 (0x0FD90000), XGD3 (0x02080000), and OG Xbox
(0x18300000) partitions. Uses iterative BST traversal over directory tables
and copies files in 4 MiB chunks.
"""

from __future__ import annotations

import argparse
from collections import deque
from dataclasses import dataclass
import os
from pathlib import Path
import struct
import sys
import time
from typing import BinaryIO

SECTOR_SIZE = 2048
MAGIC = b"MICROSOFT*XBOX*MEDIA"
MAGIC_OFFSET_PRIMARY = 0x0
MAGIC_OFFSET_BACKUP = 0x7EC
ROOT_ENTRY_OFFSET = 0x14
ATTR_DIR = 0x10
COPY_CHUNK_SIZE = 4 * 1024 * 1024  # 4 MiB
MAX_DIR_TABLE_SIZE = 64 * 1024 * 1024  # 64 MiB sanity cap

KNOWN_PARTITIONS: tuple[tuple[int, str], ...] = (
    (0x00000000, "Raw XISO"),
    (0x0FD90000, "XGD2"),
    (0x02080000, "XGD3"),
    (0x18300000, "OG Xbox"),
)


@dataclass(frozen=True)
class PartitionInfo:
    offset: int
    kind: str
    root_sector: int
    root_size: int


@dataclass(frozen=True)
class DirEntry:
    rel_path: str
    sector: int
    size: int
    is_dir: bool


def read_exact_at(f: BinaryIO, offset: int, size: int) -> bytes:
    """Read exactly `size` bytes from `offset`, or raise EOFError."""
    f.seek(offset, os.SEEK_SET)
    buf = bytearray()
    while len(buf) < size:
        chunk = f.read(size - len(buf))
        if not chunk:
            raise EOFError(
                f"Unexpected EOF reading {size} bytes at offset 0x{offset:x} "
                f"(got {len(buf)} bytes)"
            )
        buf.extend(chunk)
    return bytes(buf)


def find_partition(f: BinaryIO) -> PartitionInfo:
    """Locate the XDVDFS volume descriptor across known partition offsets."""
    f.seek(0, os.SEEK_END)
    iso_size = f.tell()

    for part_off, kind in KNOWN_PARTITIONS:
        hdr_off = part_off + 32 * SECTOR_SIZE
        if hdr_off + SECTOR_SIZE > iso_size:
            continue
        hdr = read_exact_at(f, hdr_off, SECTOR_SIZE)
        sig1 = hdr[MAGIC_OFFSET_PRIMARY : MAGIC_OFFSET_PRIMARY + len(MAGIC)]
        sig2 = hdr[MAGIC_OFFSET_BACKUP : MAGIC_OFFSET_BACKUP + len(MAGIC)]
        if sig1 == MAGIC and sig2 == MAGIC:
            root_sector, root_size = struct.unpack_from("<II", hdr, ROOT_ENTRY_OFFSET)
            return PartitionInfo(
                offset=part_off,
                kind=kind,
                root_sector=root_sector,
                root_size=root_size,
            )

    raise ValueError(
        "Not a valid XDVDFS/XISO image (MICROSOFT*XBOX*MEDIA header not found at known offsets)"
    )


def validate_entry_name(name: str) -> None:
    """Reject empty, relative traversal, or absolute path entry names."""
    if not name or name == ".." or "\x00" in name:
        raise ValueError(f"Unsafe entry name in ISO directory table: {name!r}")
    if "/" in name or "\\" in name or os.path.isabs(name):
        raise ValueError(f"Path separator or absolute entry name rejected: {name!r}")
    if len(name) >= 2 and name[1] == ":" and name[0].isalpha():
        raise ValueError(f"Drive-prefixed entry name rejected: {name!r}")


def decode_entry_name(raw_name: bytes) -> str:
    """Decode an XDVDFS entry name cleanly."""
    try:
        return raw_name.decode("utf-8")
    except UnicodeDecodeError:
        return raw_name.decode("latin-1")


def parse_dir_table_iterative(table: bytes, prefix: str) -> list[tuple[str, int, int, int]]:
    """Iteratively traverse an XDVDFS directory BST/AVL table in-order."""
    if not table:
        return []

    results: list[tuple[str, int, int, int]] = []
    # Stack items: (byte_offset, expanded_left_flag)
    stack: list[tuple[int, bool]] = [(0, False)]
    visited: set[int] = set()
    table_len = len(table)

    while stack:
        offset, expanded = stack.pop()
        if offset < 0 or offset + 14 > table_len:
            continue
        if table[offset : offset + 2] == b"\xff\xff":
            continue

        left_words, right_words, start_sector, file_size, attributes, name_len = (
            struct.unpack_from("<HHIIBB", table, offset)
        )

        if expanded:
            if name_len == 0 or offset + 14 + name_len > table_len:
                continue
            raw_name = table[offset + 14 : offset + 14 + name_len]
            name = decode_entry_name(raw_name)
            if name == ".":
                continue
            validate_entry_name(name)
            rel_path = f"{prefix}/{name}" if prefix else name
            results.append((rel_path, start_sector, file_size, attributes))
            continue

        if offset in visited:
            continue
        visited.add(offset)

        left_off = left_words * 4
        right_off = right_words * 4

        # In-order traversal: push right, self (expanded), then left.
        if 0 < right_off < table_len and right_off != offset and right_off not in visited:
            stack.append((right_off, False))
        stack.append((offset, True))
        if 0 < left_off < table_len and left_off != offset and left_off not in visited:
            stack.append((left_off, False))

    return results


def collect_entries(f: BinaryIO, part: PartitionInfo) -> list[DirEntry]:
    """Iteratively walk all directories in the partition and return sorted entries."""
    entries: list[DirEntry] = []
    dir_queue: deque[tuple[str, int, int]] = deque([("", part.root_sector, part.root_size)])
    seen_dirs: set[tuple[int, int]] = set()

    while dir_queue:
        prefix, sector, size = dir_queue.popleft()
        if size == 0:
            continue
        if size > MAX_DIR_TABLE_SIZE:
            raise ValueError(
                f"Directory table for {prefix or '<root>'} exceeds sanity cap ({size} bytes)"
            )
        key = (sector, size)
        if key in seen_dirs:
            raise ValueError(f"Cycle detected in directory sectors at sector {sector}")
        seen_dirs.add(key)

        table = read_exact_at(f, part.offset + sector * SECTOR_SIZE, size)
        for rel_path, start_sector, file_size, attributes in parse_dir_table_iterative(
            table, prefix
        ):
            is_dir = (attributes & ATTR_DIR) != 0
            entries.append(
                DirEntry(
                    rel_path=rel_path,
                    sector=start_sector,
                    size=file_size,
                    is_dir=is_dir,
                )
            )
            if is_dir and file_size > 0:
                dir_queue.append((rel_path, start_sector, file_size))

    return entries


def format_size(num_bytes: int) -> str:
    """Format byte counts concisely in human-readable units."""
    if num_bytes >= 1024 * 1024 * 1024:
        return f"{num_bytes / (1024 ** 3):.2f} GiB"
    if num_bytes >= 1024 * 1024:
        return f"{num_bytes / (1024 ** 2):.1f} MiB"
    if num_bytes >= 1024:
        return f"{num_bytes / 1024:.1f} KiB"
    return f"{num_bytes} B"


def cmd_list(iso_path: Path) -> int:
    with iso_path.open("rb") as f:
        part = find_partition(f)
        entries = collect_entries(f, part)

    files = [e for e in entries if not e.is_dir]
    total_bytes = sum(e.size for e in files)

    for entry in files:
        print(f"{entry.size:10d}  {entry.rel_path}")

    print(
        f"xiso: {part.kind} partition at 0x{part.offset:08x} — "
        f"{len(files)} files ({format_size(total_bytes)})",
        file=sys.stderr,
    )
    return 0


def safe_target_path(out_root: Path, rel_path: str) -> Path:
    """Resolve destination path and verify it stays strictly within `out_root`."""
    parts = rel_path.split("/")
    for part in parts:
        validate_entry_name(part)
    dst = (out_root / Path(*parts)).resolve()
    if not dst.is_relative_to(out_root):
        raise ValueError(f"Path traversal blocked: {rel_path!r} resolves outside {out_root}")
    return dst


def cmd_extract(iso_path: Path, out_dir: Path) -> int:
    out_root = out_dir.resolve()
    out_root.mkdir(parents=True, exist_ok=True)

    start_time = time.monotonic()
    with iso_path.open("rb") as f:
        part = find_partition(f)
        print(
            f"xiso: found {part.kind} partition at offset 0x{part.offset:08x}, "
            f"scanning directory tree..."
        )
        entries = collect_entries(f, part)
        files = [e for e in entries if not e.is_dir]
        dirs = [e for e in entries if e.is_dir]
        total_bytes = sum(e.size for e in files)

        print(
            f"xiso: extracting {len(files)} files ({format_size(total_bytes)}) to {out_root}"
        )

        # Create empty directories too so directory structure matches the disc.
        for d in dirs:
            safe_target_path(out_root, d.rel_path).mkdir(parents=True, exist_ok=True)

        buf = bytearray(COPY_CHUNK_SIZE)
        mv = memoryview(buf)
        bytes_done = 0
        last_reported_pct = -5
        last_report_time = start_time

        for idx, entry in enumerate(files, start=1):
            dst_path = safe_target_path(out_root, entry.rel_path)
            dst_path.parent.mkdir(parents=True, exist_ok=True)

            src_off = part.offset + entry.sector * SECTOR_SIZE
            f.seek(src_off, os.SEEK_SET)
            rem = entry.size

            with dst_path.open("wb") as out_f:
                while rem > 0:
                    to_read = min(rem, COPY_CHUNK_SIZE)
                    chunk_view = mv[:to_read]
                    n = f.readinto(chunk_view)
                    if not n:
                        raise EOFError(
                            f"Truncated read while extracting {entry.rel_path} "
                            f"at offset 0x{f.tell():x}"
                        )
                    out_f.write(chunk_view[:n])
                    rem -= n
                    bytes_done += n

                    pct = int((bytes_done * 100) / total_bytes) if total_bytes > 0 else 100
                    now = time.monotonic()
                    if pct >= last_reported_pct + 5 or (now - last_report_time) >= 2.0:
                        last_reported_pct = pct
                        last_report_time = now
                        print(
                            f"  [{pct:3d}%] {idx}/{len(files)} files "
                            f"({format_size(bytes_done)} / {format_size(total_bytes)}) "
                            f"- {entry.rel_path}",
                            flush=True,
                        )

    elapsed = time.monotonic() - start_time
    print(
        f"xiso: extracted {len(files)} files ({total_bytes} bytes, {format_size(total_bytes)}) "
        f"in {elapsed:.2f}s"
    )
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="xiso.py",
        description="Inspect and extract Xbox 360 / OG Xbox XDVDFS ISO images.",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_list = sub.add_parser("list", help="List files inside an XDVDFS ISO image")
    p_list.add_argument("iso", type=Path, help="Path to the ISO image")

    p_extract = sub.add_parser("extract", help="Extract an XDVDFS ISO image")
    p_extract.add_argument("iso", type=Path, help="Path to the ISO image")
    p_extract.add_argument("out_dir", type=Path, help="Destination directory")

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        if args.command == "list":
            return cmd_list(args.iso)
        if args.command == "extract":
            return cmd_extract(args.iso, args.out_dir)
    except (OSError, EOFError, ValueError) as exc:
        print(f"xiso: error: {exc}", file=sys.stderr)
        return 1

    parser.print_help()
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
