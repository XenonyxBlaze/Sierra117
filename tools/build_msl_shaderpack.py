#!/usr/bin/env python3
"""Build and verify companion .h3msl (MSL 3.0) binary shader packs from shaderpack --xenos outputs.

Accepts either:
  1) An extracted work directory containing modules/<id>.spv (or <id>.spv) and optional *.pack, OR
  2) A .pack v3 binary file (reads module table + decompresses zlib SPIR-V streams directly).

Outputs a little-endian .h3msl v1 binary pack containing zlib-compressed MSL 3.0 UTF-8 source
strings indexed by module ID, plus a per-module Metal binding table ([[buffer(N)]], [[texture(N)]],
[[sampler(N)]] -> xenos_spirv_abi.h slots).
"""

import argparse
import concurrent.futures
import glob
import os
import re
import struct
import subprocess
import sys
import tempfile
import zlib

H3MSL_MAGIC = 0x534D3348  # 'H3MS' little-endian
H3MSL_VERSION = 1
H3MSL_HEADER_SIZE = 64
H3MSL_MODULE_SIZE = 32
H3MSL_BINDING_SIZE = 8

H3SP_MAGIC = 0x50533348   # 'H3SP' little-endian
H3SP_VERSION_XENOS = 3

STAGE_VERTEX = 0
STAGE_FRAGMENT = 1
STAGE_COMPUTE = 2
STAGE_TESS_CONTROL = 3
STAGE_TESS_EVAL = 4
STAGE_GEOMETRY = 5
STAGE_UNKNOWN = 0xFF

EXEC_MODEL_TO_STAGE = {
    0: STAGE_VERTEX,
    1: STAGE_TESS_CONTROL,
    2: STAGE_TESS_EVAL,
    3: STAGE_GEOMETRY,
    4: STAGE_FRAGMENT,
    5: STAGE_COMPUTE,
}

STAGE_NAMES = {
    STAGE_VERTEX: "vertex",
    STAGE_FRAGMENT: "fragment",
    STAGE_COMPUTE: "compute",
    STAGE_TESS_CONTROL: "tess_control",
    STAGE_TESS_EVAL: "tess_eval",
    STAGE_GEOMETRY: "geometry",
    STAGE_UNKNOWN: "unknown",
}

MOD_FLAG_TRANSLATED = 1 << 0
MOD_FLAG_ALPHA_TEST_FC0 = 1 << 1
MOD_FLAG_USES_BDA = 1 << 2

BIND_KIND_BUFFER = 0
BIND_KIND_TEXTURE = 1
BIND_KIND_SAMPLER = 2

BUFFER_TYPE_MAP = {
    "XeSystem": (0, 0, 0, 0),       # abi_slot, subtype, spirv_set, spirv_binding
    "XeFloatVS": (1, 1, 0, 1),
    "XeFloatPS": (2, 2, 0, 2),
    "XeBoolLoop": (3, 3, 0, 3),
    "XeFetch": (4, 4, 0, 4),
    "XeVertexFetch": (5, 5, 0, 5),
}

TEX_DIM_MAP = {
    "2d": (0, 0),
    "3d": (1, 32),
    "cube": (2, 64),
    "stacked": (3, 96),
}

SIG_RE = re.compile(r"^(?:\[\[[^\]]+\]\]\s+)*(vertex|fragment|kernel)\s+\S+\s+main0\((.*)\)", re.MULTILINE)
BUF_RE = re.compile(r"(\w+)\s*[*&]\s*(\w+)\s*\[\[buffer\((\d+)\)\]\]")
TEX_RE = re.compile(r"\S+\s+tf(\d+)_(2d|3d|cube|stacked)\s*\[\[texture\((\d+)\)\]\]")
SAMP_RE = re.compile(r"sampler\s+tf(\d+)_sampler(\d+)\s*\[\[sampler\((\d+)\)\]\]")


def fnv1a_64(data: bytes) -> int:
    h = 0xCBF29CE484222325
    for b in data:
        h ^= b
        h = (h * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return h


def read_spirv_exec_model(spv_bytes: bytes) -> int:
    if len(spv_bytes) < 20 or len(spv_bytes) % 4 != 0:
        return STAGE_UNKNOWN
    magic = struct.unpack_from("<I", spv_bytes, 0)[0]
    if magic != 0x07230203:
        return STAGE_UNKNOWN
    word_count = len(spv_bytes) // 4
    words = struct.unpack_from(f"<{word_count}I", spv_bytes, 0)
    idx = 5
    while idx < word_count:
        op = words[idx] & 0xFFFF
        wc = words[idx] >> 16
        if wc == 0:
            break
        if op == 15 and idx + 1 < word_count:  # OpEntryPoint
            return EXEC_MODEL_TO_STAGE.get(words[idx + 1], STAGE_UNKNOWN)
        idx += wc
    return STAGE_UNKNOWN


def load_pack_v3(pack_path: str):
    data = open(pack_path, "rb").read()
    if len(data) < 104:
        raise ValueError(f"Pack too small: {pack_path}")
    hdr = struct.unpack_from("<26I", data, 0)
    (
        magic,
        version,
        header_size,
        file_size,
        abi_version,
        module_count,
        module_offset,
        _xenos_count,
        _xenos_offset,
        _tex_count,
        _tex_offset,
        _el_count,
        _el_offset,
        _def_count,
        _def_offset,
        _stream_count,
        _stream_offset,
        _str_size,
        _str_offset,
        blob_size,
        blob_offset,
        table_crc32,
        _tess_vs,
        _tess_tcs,
        _rect_count,
        _rect_offset,
    ) = hdr
    if magic != H3SP_MAGIC or version != H3SP_VERSION_XENOS:
        raise ValueError(f"Not an H3SP v3 pack: magic={hex(magic)} version={version}")
    if file_size != len(data):
        raise ValueError(f"File size mismatch in {pack_path}: header={file_size} actual={len(data)}")
    actual_crc = zlib.crc32(data[header_size:blob_offset]) & 0xFFFFFFFF
    if actual_crc != table_crc32:
        raise ValueError(f"Table CRC mismatch in {pack_path}: expected={hex(table_crc32)} actual={hex(actual_crc)}")

    modules = []
    for i in range(module_count):
        m_off, c_sz, spv_sz, spv_crc, _h_lo, _h_hi = struct.unpack_from("<6I", data, module_offset + i * 24)
        comp = data[blob_offset + m_off : blob_offset + m_off + c_sz]
        spv = zlib.decompress(comp)
        if len(spv) != spv_sz:
            raise ValueError(f"Module {i} size mismatch: expected={spv_sz} actual={len(spv)}")
        if (zlib.crc32(spv) & 0xFFFFFFFF) != spv_crc:
            raise ValueError(f"Module {i} CRC mismatch")
        modules.append((i, spv))
    return modules, abi_version, table_crc32


def load_work_dir(work_dir: str):
    candidates = [os.path.join(work_dir, "modules"), work_dir]
    spv_files = []
    for d in candidates:
        found = glob.glob(os.path.join(d, "*.spv"))
        if found:
            spv_files = sorted(found, key=lambda p: int(os.path.basename(p).split(".")[0]))
            break
    if not spv_files:
        raise ValueError(f"No .spv modules found under {work_dir}")

    # Verify contiguous 0..N-1 indexing
    modules = []
    for expected_id, path in enumerate(spv_files):
        stem = int(os.path.basename(path).split(".")[0])
        if stem != expected_id:
            raise ValueError(f"Non-contiguous module ID {stem} (expected {expected_id}) in {path}")
        spv = open(path, "rb").read()
        if len(spv) < 20 or struct.unpack_from("<I", spv, 0)[0] != 0x07230203:
            raise ValueError(f"Invalid SPIR-V magic in {path}")
        modules.append((expected_id, spv))

    abi_version = 5
    pack_table_crc = 0
    for pack_cand in sorted(glob.glob(os.path.join(work_dir, "*.pack"))):
        try:
            data = open(pack_cand, "rb").read(104)
            if len(data) == 104:
                magic, version, _hs, _fs, abi = struct.unpack_from("<5I", data, 0)
                if magic == H3SP_MAGIC and version == H3SP_VERSION_XENOS:
                    abi_version = abi
                    pack_table_crc = struct.unpack_from("<I", data, 21 * 4)[0]
                    break
        except OSError:
            pass
    return modules, abi_version, pack_table_crc


def parse_msl_bindings(msl_text: str):
    bindings = []
    m = SIG_RE.search(msl_text)
    if not m:
        return bindings
    params = m.group(2)

    for ctype, pname, slot_s in BUF_RE.findall(params):
        slot = int(slot_s)
        if ctype in BUFFER_TYPE_MAP:
            abi_slot, subtype, sset, sbind = BUFFER_TYPE_MAP[ctype]
        elif pname == "spvTessLevel" or ctype == "MTLQuadTessellationFactorsHalf":
            abi_slot, subtype, sset, sbind = (0xFE, 6, 0xFFFF, 0xFFFF)
        elif pname == "spvIndirectParams":
            abi_slot, subtype, sset, sbind = (0xFF, 7, 0xFFFF, 0xFFFF)
        else:
            abi_slot, subtype, sset, sbind = (0xFD, 0xFF, 0xFFFF, 0xFFFF)
        bindings.append((BIND_KIND_BUFFER, slot, abi_slot, subtype, sset, sbind))

    for fetch_s, dim_name, slot_s in TEX_RE.findall(params):
        fetch = int(fetch_s)
        slot = int(slot_s)
        subtype, base_bind = TEX_DIM_MAP[dim_name]
        bindings.append((BIND_KIND_TEXTURE, slot, fetch, subtype, 1, base_bind + fetch))

    for fetch_s, var_s, slot_s in SAMP_RE.findall(params):
        fetch = int(fetch_s)
        variant = int(var_s)
        slot = int(slot_s)
        bindings.append((BIND_KIND_SAMPLER, slot, fetch, variant, 1, 128 + 32 * variant + fetch))

    return bindings


def translate_one(args):
    mid, spv_bytes, tmp_dir, spirv_cross, msl_version, reuse_msl_dir = args
    stage = read_spirv_exec_model(spv_bytes)
    spv_hash = fnv1a_64(spv_bytes)

    msl_bytes = None
    if reuse_msl_dir:
        cand = os.path.join(reuse_msl_dir, f"{mid}.metal")
        if os.path.exists(cand):
            msl_bytes = open(cand, "rb").read()

    if msl_bytes is None:
        spv_path = os.path.join(tmp_dir, f"{mid}.spv")
        msl_path = os.path.join(tmp_dir, f"{mid}.metal")
        with open(spv_path, "wb") as f:
            f.write(spv_bytes)
        res = subprocess.run(
            [spirv_cross, spv_path, "--msl", "--msl-version", str(msl_version), "--output", msl_path],
            capture_output=True,
            text=True,
        )
        try:
            os.remove(spv_path)
        except OSError:
            pass
        if res.returncode == 0 and os.path.exists(msl_path):
            msl_bytes = open(msl_path, "rb").read()
            try:
                os.remove(msl_path)
            except OSError:
                pass
        else:
            try:
                os.remove(msl_path)
            except OSError:
                pass
            return (mid, stage, 0, spv_hash, b"", b"", 0, [], res.stderr.strip())

    msl_text = msl_bytes.decode("utf-8", errors="replace")
    flags = MOD_FLAG_TRANSLATED
    if "[[function_constant(0)]]" in msl_text:
        flags |= MOD_FLAG_ALPHA_TEST_FC0
    if "reinterpret_cast<const device XeWords*>" in msl_text or "reinterpret_cast<device XeWords*>" in msl_text:
        flags |= MOD_FLAG_USES_BDA

    bindings = parse_msl_bindings(msl_text)
    compressed = zlib.compress(msl_bytes, level=9)
    msl_crc = zlib.crc32(msl_bytes) & 0xFFFFFFFF
    return (mid, stage, flags, spv_hash, msl_bytes, compressed, msl_crc, bindings, "")


def build_h3msl(input_path: str, out_path: str, spirv_cross: str, msl_version: int, jobs: int, reuse_msl_dir: str):
    if os.path.isfile(input_path):
        modules, abi_version, pack_table_crc = load_pack_v3(input_path)
    elif os.path.isdir(input_path):
        modules, abi_version, pack_table_crc = load_work_dir(input_path)
    else:
        raise ValueError(f"Input path does not exist: {input_path}")

    with tempfile.TemporaryDirectory(prefix="h3msl_") as tmp_dir:
        tasks = [
            (mid, spv_bytes, tmp_dir, spirv_cross, msl_version, reuse_msl_dir)
            for mid, spv_bytes in modules
        ]
        with concurrent.futures.ThreadPoolExecutor(max_workers=max(jobs, 1)) as ex:
            results = list(ex.map(translate_one, tasks))

    results.sort(key=lambda r: r[0])
    module_table = bytearray()
    binding_table = bytearray()
    blob = bytearray()

    translated_count = 0
    skipped_count = 0
    total_bindings = 0
    total_msl_bytes = 0
    non_geom_errors = []

    for mid, stage, flags, spv_hash, msl_bytes, compressed, msl_crc, bindings, err in results:
        if flags & MOD_FLAG_TRANSLATED:
            translated_count += 1
            m_blob_off = len(blob)
            blob.extend(compressed)
            comp_sz = len(compressed)
            msl_sz = len(msl_bytes)
            total_msl_bytes += msl_sz
            first_bind = total_bindings
            bind_cnt = len(bindings)
            for kind, msl_slot, abi_slot, subtype, sset, sbind in bindings:
                binding_table.extend(struct.pack("<4B2H", kind, msl_slot, abi_slot, subtype, sset, sbind))
            total_bindings += bind_cnt
        else:
            skipped_count += 1
            m_blob_off = 0
            comp_sz = 0
            msl_sz = 0
            msl_crc = 0
            first_bind = 0
            bind_cnt = 0
            if stage != STAGE_GEOMETRY:
                non_geom_errors.append((mid, stage, err))

        module_table.extend(
            struct.pack(
                "<4I2BH3I",
                m_blob_off,
                comp_sz,
                msl_sz,
                msl_crc,
                stage,
                flags,
                bind_cnt,
                first_bind,
                spv_hash & 0xFFFFFFFF,
                (spv_hash >> 32) & 0xFFFFFFFF,
            )
        )

    if non_geom_errors:
        for mid, st, err in non_geom_errors[:10]:
            print(f"ERROR: non-geometry module {mid} ({STAGE_NAMES.get(st, st)}) failed: {err}", file=sys.stderr)
        raise RuntimeError(f"{len(non_geom_errors)} non-geometry modules failed translation")

    module_offset = H3MSL_HEADER_SIZE
    binding_offset = module_offset + len(module_table)
    # 4-byte align blob_offset
    pad = (4 - ((binding_offset + len(binding_table)) % 4)) % 4
    blob_offset = binding_offset + len(binding_table) + pad
    file_size = blob_offset + len(blob)

    tables_bytes = bytes(module_table) + bytes(binding_table) + (b"\x00" * pad)
    table_crc32 = zlib.crc32(tables_bytes) & 0xFFFFFFFF

    header = struct.pack(
        "<16I",
        H3MSL_MAGIC,
        H3MSL_VERSION,
        H3MSL_HEADER_SIZE,
        file_size,
        abi_version,
        len(results),
        module_offset,
        translated_count,
        skipped_count,
        total_bindings,
        binding_offset,
        len(blob),
        blob_offset,
        table_crc32,
        pack_table_crc,
        0,
    )
    assert len(header) == H3MSL_HEADER_SIZE

    os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)
    with open(out_path, "wb") as f:
        f.write(header)
        f.write(tables_bytes)
        f.write(blob)

    print(
        f"Built {out_path}: {len(results)} modules ({translated_count} translated, {skipped_count} skipped), "
        f"{total_bindings} bindings, MSL {total_msl_bytes / 1e6:.2f} MB -> {len(blob) / 1e6:.2f} MB zlib, "
        f"pack {file_size / 1e6:.2f} MB (ABI v{abi_version})"
    )


def verify_h3msl(path: str):
    data = open(path, "rb").read()
    if len(data) < H3MSL_HEADER_SIZE:
        raise ValueError(f"{path}: file smaller than header ({len(data)} bytes)")

    hdr = struct.unpack_from("<16I", data, 0)
    (
        magic,
        version,
        header_size,
        file_size,
        abi_version,
        module_count,
        module_offset,
        translated_count,
        skipped_count,
        binding_count,
        binding_offset,
        blob_size,
        blob_offset,
        table_crc32,
        pack_table_crc32,
        reserved,
    ) = hdr

    if magic != H3MSL_MAGIC:
        raise ValueError(f"{path}: bad magic {hex(magic)} (expected {hex(H3MSL_MAGIC)})")
    if version != H3MSL_VERSION:
        raise ValueError(f"{path}: bad version {version} (expected {H3MSL_VERSION})")
    if header_size != H3MSL_HEADER_SIZE:
        raise ValueError(f"{path}: bad header_size {header_size}")
    if file_size != len(data):
        raise ValueError(f"{path}: file_size mismatch header={file_size} actual={len(data)}")
    if reserved != 0:
        raise ValueError(f"{path}: non-zero reserved field {reserved}")
    if module_offset != header_size or (module_offset & 3) != 0 or (binding_offset & 3) != 0 or (blob_offset & 3) != 0:
        raise ValueError(f"{path}: unaligned or unexpected table offsets")
    if module_offset + module_count * H3MSL_MODULE_SIZE > binding_offset:
        raise ValueError(f"{path}: module table overlaps binding table")
    if binding_offset + binding_count * H3MSL_BINDING_SIZE > blob_offset:
        raise ValueError(f"{path}: binding table overlaps blob")
    if blob_offset + blob_size != file_size:
        raise ValueError(f"{path}: blob_offset + blob_size != file_size")

    actual_table_crc = zlib.crc32(data[header_size:blob_offset]) & 0xFFFFFFFF
    if actual_table_crc != table_crc32:
        raise ValueError(f"{path}: table_crc32 mismatch header={hex(table_crc32)} actual={hex(actual_table_crc)}")

    obs_translated = 0
    obs_skipped = 0
    obs_bindings = 0
    stage_counts = {}
    total_uncompressed = 0

    for i in range(module_count):
        off = module_offset + i * H3MSL_MODULE_SIZE
        m_blob_off, comp_sz, msl_sz, msl_crc, stage, flags, bind_cnt, first_bind, _h_lo, _h_hi = struct.unpack_from(
            "<4I2BH3I", data, off
        )
        sname = STAGE_NAMES.get(stage, f"unknown({stage})")
        stage_counts[sname] = stage_counts.get(sname, 0) + 1
        if flags & MOD_FLAG_TRANSLATED:
            obs_translated += 1
            if comp_sz == 0 or msl_sz == 0 or m_blob_off + comp_sz > blob_size:
                raise ValueError(f"{path}: invalid blob range on module {i}")
            if first_bind + bind_cnt > binding_count:
                raise ValueError(f"{path}: invalid binding slice on module {i}")
            obs_bindings += bind_cnt
            comp_bytes = data[blob_offset + m_blob_off : blob_offset + m_blob_off + comp_sz]
            msl_bytes = zlib.decompress(comp_bytes)
            if len(msl_bytes) != msl_sz:
                raise ValueError(f"{path}: module {i} decompressed size mismatch ({len(msl_bytes)} vs {msl_sz})")
            if (zlib.crc32(msl_bytes) & 0xFFFFFFFF) != msl_crc:
                raise ValueError(f"{path}: module {i} CRC-32 mismatch")
            if b"main0" not in msl_bytes:
                raise ValueError(f"{path}: module {i} missing main0 entry point")
            total_uncompressed += msl_sz
        else:
            obs_skipped += 1
            if comp_sz != 0 or msl_sz != 0:
                raise ValueError(f"{path}: skipped module {i} has non-zero payload")

    if obs_translated != translated_count or obs_skipped != skipped_count:
        raise ValueError(
            f"{path}: translated/skipped mismatch ({obs_translated}/{obs_skipped} vs {translated_count}/{skipped_count})"
        )

    print(
        f"VERIFIED {path}: magic='H3MS' version={version} abi={abi_version} "
        f"modules={module_count} (translated={translated_count}, skipped={skipped_count}) "
        f"bindings={binding_count} table_crc32={hex(table_crc32)} pack_table_crc32={hex(pack_table_crc32)} "
        f"uncompressed_msl={total_uncompressed} bytes blob={blob_size} bytes file_size={file_size} bytes"
    )
    print("  Stage breakdown:", ", ".join(f"{k}={v}" for k, v in sorted(stage_counts.items())))


def main():
    p = argparse.ArgumentParser(description="Build or verify .h3msl MSL 3.0 shader packs.")
    p.add_argument("input", nargs="?", help="Input .pack v3 file or shaderpack work dir (with modules/*.spv)")
    p.add_argument("-o", "--out", help="Output .h3msl path")
    p.add_argument("--spirv-cross", default="/opt/local/bin/spirv-cross", help="Path to spirv-cross")
    p.add_argument("--msl-version", type=int, default=30000, help="MSL version (default 30000)")
    p.add_argument("-j", "--jobs", type=int, default=8, help="Parallel worker threads")
    p.add_argument("--reuse-msl", default="", help="Optional directory of pre-translated <id>.metal files")
    p.add_argument("--verify", help="Verify an existing .h3msl file without rebuilding")
    args = p.parse_args()

    if args.verify:
        verify_h3msl(args.verify)
        return 0

    if not args.input or not args.out:
        p.error("Both <input> and --out are required when building an .h3msl pack (or use --verify)")

    build_h3msl(args.input, args.out, args.spirv_cross, args.msl_version, args.jobs, args.reuse_msl)
    verify_h3msl(args.out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
