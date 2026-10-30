#!/usr/bin/env bash
# Extract embedded SPIR-V arrays from halo-3-reloaded/port/sdk/d3d/*_spirv.h,
# translate each to Metal Shading Language 3.0 via SPIRV-Cross, and validate compilation.
set -uo pipefail

SPIRV_CROSS="${SPIRV_CROSS:-/opt/local/bin/spirv-cross}"
RELOADED_ROOT="${HALO3_RELOADED_ROOT:-/Users/ibm/projects/halo3/halo-3-reloaded}"
D3D_SDK_DIR="$RELOADED_ROOT/port/sdk/d3d"
SAMPLE_SPV_DIR="${SAMPLE_SPV_DIR:-}"
STRICT_XCRUN_METAL="${STRICT_XCRUN_METAL:-0}"

if [[ ! -x "$SPIRV_CROSS" ]]; then
    echo "ERROR: spirv-cross not found at $SPIRV_CROSS" >&2
    exit 2
fi
if [[ ! -d "$D3D_SDK_DIR" ]]; then
    echo "ERROR: d3d SDK dir not found at $D3D_SDK_DIR" >&2
    exit 2
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

spv_dir="$tmp/spv"
msl_dir="$tmp/msl"
mkdir -p "$spv_dir" "$msl_dir"

# 1. Extract all uint32_t SPIR-V arrays from *_spirv.h into little-endian .spv files.
python3 - "$D3D_SDK_DIR" "$spv_dir" <<'PY'
import glob
import os
import re
import struct
import sys

d3d_dir, out_dir = sys.argv[1], sys.argv[2]
header_paths = sorted(glob.glob(os.path.join(d3d_dir, "*_spirv.h")))
if not header_paths:
    print(f"ERROR: no *_spirv.h files found in {d3d_dir}", file=sys.stderr)
    sys.exit(2)

arr_re = re.compile(
    r"static\s+const\s+uint32_t\s+([A-Za-z0-9_]+)\s*\[\s*\]\s*=\s*\{(.*?)\};",
    re.DOTALL,
)
word_re = re.compile(r"0x[0-9a-fA-F]+|\d+")

count = 0
for hp in header_paths:
    text = open(hp, "r", encoding="utf-8").read()
    # Strip // line comments before parsing hex literals
    text_nocomment = re.sub(r"//.*", "", text)
    matches = arr_re.findall(text_nocomment)
    if not matches:
        print(f"WARNING: no uint32_t array found in {os.path.basename(hp)}", file=sys.stderr)
        continue
    for arr_name, body in matches:
        words = [int(w, 0) for w in word_re.findall(body)]
        if not words or words[0] != 0x07230203:
            print(f"ERROR: invalid SPIR-V magic in {hp}:{arr_name}", file=sys.stderr)
            sys.exit(1)
        short_name = arr_name
        if short_name.startswith("k_"):
            short_name = short_name[2:]
        if short_name.endswith("_spirv"):
            short_name = short_name[:-6]
        spv_path = os.path.join(out_dir, f"{short_name}.spv")
        with open(spv_path, "wb") as out_f:
            out_f.write(struct.pack(f"<{len(words)}I", *words))
        print(f"EXTRACTED {short_name} ({len(words)} words, {len(words)*4} bytes) <- {os.path.basename(hp)}")
        count += 1

print(f"Total extracted SPIR-V helper shaders: {count}")
PY

# Probe xcrun metal availability once.
xcrun_metal_ok=1
probe_err="$tmp/metal_probe.err"
if ! xcrun metal --version >/dev/null 2>"$probe_err"; then
    xcrun_metal_ok=0
fi

# Compile Swift runtime validator helper if xcrun metal is missing MetalToolchain.
mtl_validator_bin="$tmp/mtl_validate"
if [[ "$xcrun_metal_ok" -eq 0 ]]; then
    cat > "$tmp/mtl_validate.swift" <<'SWIFT'
import Metal
import Foundation

guard let dev = MTLCreateSystemDefaultDevice() else {
    fputs("ERROR: no Metal device available\n", stderr)
    exit(2)
}
let opts = MTLCompileOptions()
opts.languageVersion = .version3_0
var failed = 0
for path in CommandLine.arguments.dropFirst() {
    do {
        let src = try String(contentsOfFile: path, encoding: .utf8)
        let lib = try dev.makeLibrary(source: src, options: opts)
        let fns = lib.functionNames.joined(separator: ",")
        print("MTL_OK\t\(path)\t\(fns)")
    } catch {
        print("MTL_FAIL\t\(path)\t\(error.localizedDescription)")
        failed += 1
    }
}
exit(failed == 0 ? 0 : 1)
SWIFT
    swiftc -O "$tmp/mtl_validate.swift" -o "$mtl_validator_bin"
fi

echo ""
echo "=== Helper Shader SPIRV-Cross -> MSL 3.0 Pipeline ==="
if [[ "$xcrun_metal_ok" -eq 0 ]]; then
    echo "NOTE: xcrun metal unavailable ($(tr '\n' ' ' < "$probe_err"))"
    echo "      Running xcrun metal check per shader AND validating via MTLDevice (MTLLanguageVersion.version3_0)."
fi
echo ""

spv_files=("$spv_dir"/*.spv)
if [[ -n "$SAMPLE_SPV_DIR" && -d "$SAMPLE_SPV_DIR" ]]; then
    for extra in "$SAMPLE_SPV_DIR"/*.spv; do
        [[ -f "$extra" ]] && spv_files+=("$extra")
    done
fi

cross_pass=0
cross_fail=0
xcrun_pass=0
xcrun_fail=0
mtl_pass=0
mtl_fail=0

declare -a METAL_FILES=()

for spv in "${spv_files[@]}"; do
    base="$(basename "$spv" .spv)"
    metal_out="$msl_dir/$base.metal"
    air_out="$tmp/out.air"
    cross_err="$tmp/$base.cross.err"
    metal_err="$tmp/$base.metal.err"

    if "$SPIRV_CROSS" "$spv" --msl --msl-version 30000 --output "$metal_out" 2>"$cross_err"; then
        cross_pass=$((cross_pass + 1))
        METAL_FILES+=("$metal_out")
        lines="$(wc -l < "$metal_out" | tr -d ' ')"

        if xcrun metal -std=metal3.0 -c "$metal_out" -o "$air_out" 2>"$metal_err"; then
            xcrun_pass=$((xcrun_pass + 1))
            echo "[PASS] $base | spirv-cross -> ${lines} lines | xcrun metal -> PASS"
        else
            xcrun_fail=$((xcrun_fail + 1))
            err_msg="$(head -n 2 "$metal_err" | tr '\n' ' ')"
            if [[ "$xcrun_metal_ok" -eq 0 ]]; then
                echo "[MSL_EMITTED] $base | spirv-cross -> ${lines} lines | xcrun metal -> MISSING_TOOLCHAIN ($err_msg)"
            else
                echo "[FAIL] $base | spirv-cross -> ${lines} lines | xcrun metal -> FAIL: $err_msg"
            fi
        fi
    else
        cross_fail=$((cross_fail + 1))
        echo "[FAIL] $base | spirv-cross failed: $(head -n 3 "$cross_err" | tr '\n' ' ')"
    fi
done

if [[ "$xcrun_metal_ok" -eq 0 && ${#METAL_FILES[@]} -gt 0 ]]; then
    echo ""
    echo "=== Secondary Validation: MTLDevice.makeLibrary (MTLLanguageVersion.version3_0) ==="
    while IFS=$'\t' read -r status path info; do
        name="$(basename "$path" .metal)"
        if [[ "$status" == "MTL_OK" ]]; then
            mtl_pass=$((mtl_pass + 1))
            echo "[PASS] $name | MTLDevice MSL 3.0 -> functions=[$info]"
        else
            mtl_fail=$((mtl_fail + 1))
            echo "[FAIL] $name | MTLDevice MSL 3.0 -> $info"
        fi
    done < <("$mtl_validator_bin" "${METAL_FILES[@]}" || true)
fi

echo ""
echo "=== Summary ==="
echo "SPIRV-Cross (--msl --msl-version 30000): $cross_pass passed, $cross_fail failed (total ${#spv_files[@]})"
echo "xcrun metal (-std=metal3.0):             $xcrun_pass passed, $xcrun_fail failed"
if [[ "$xcrun_metal_ok" -eq 0 ]]; then
    echo "MTLDevice runtime MSL 3.0 compiler:      $mtl_pass passed, $mtl_fail failed"
fi

if [[ "$cross_fail" -ne 0 ]]; then
    exit 1
fi
if [[ "$STRICT_XCRUN_METAL" -eq 1 && "$xcrun_fail" -ne 0 ]]; then
    exit 1
fi
if [[ "$xcrun_metal_ok" -eq 1 && "$xcrun_fail" -ne 0 ]]; then
    exit 1
fi
if [[ "$xcrun_metal_ok" -eq 0 && "$mtl_fail" -ne 0 ]]; then
    exit 1
fi
exit 0
