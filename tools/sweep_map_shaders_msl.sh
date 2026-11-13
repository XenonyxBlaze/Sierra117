#!/usr/bin/env bash
# Extract all unique retail Xenos SPIR-V modules from <map>.map + default.pe via
# shaderpack --xenos, translate each to MSL 3.0 via spirv-cross in parallel, and
# validate every emitted .metal source with MTLDevice.makeLibrary (MTLLanguageVersion.version3_0).
set -uo pipefail

SHADERPACK="${SHADERPACK:-/Users/ibm/projects/halo3/halo-3-macos/build/tools/shaderpack}"
MAPS_DIR="${MAPS_DIR:-/Users/ibm/projects/halo3/halo-3-macos/local/disc/maps}"
MAP_NAME="${MAP_NAME:-mainmenu}"
EXECUTABLE="${EXECUTABLE:-/Users/ibm/projects/halo3/halo-3-macos/local/reference/default.pe}"
OUT_DIR_SET="${OUT_DIR+x}"
OUT_DIR="${OUT_DIR:-}"
SPIRV_CROSS="${SPIRV_CROSS:-/opt/local/bin/spirv-cross}"
JOBS="${JOBS:-8}"
STRICT_ALL="${STRICT_ALL:-0}"

if [[ "${1:-}" == "--worker" ]]; then
    spv="$2"
    msl_dir="$3"
    base="$(basename "$spv" .spv)"
    metal_out="$msl_dir/$base.metal"
    err_out="$msl_dir/$base.cross.err"
    status_out="$msl_dir/$base.cross.status"

    if "$SPIRV_CROSS" "$spv" --msl --msl-version 30000 --output "$metal_out" 2>"$err_out"; then
        rm -f "$err_out"
        printf 'PASS\t%s\n' "$base" > "$status_out"
    else
        rm -f "$metal_out"
        printf 'FAIL\t%s\n' "$base" > "$status_out"
    fi
    exit 0
fi

while [[ $# -gt 0 ]]; do
    case "$1" in
        --map)
            if [[ $# -lt 2 ]]; then
                echo "ERROR: --map requires an argument" >&2
                exit 2
            fi
            MAP_NAME="$2"
            shift 2
            ;;
        --map=*)
            MAP_NAME="${1#--map=}"
            shift
            ;;
        --out)
            if [[ $# -lt 2 ]]; then
                echo "ERROR: --out requires an argument" >&2
                exit 2
            fi
            OUT_DIR="$2"
            OUT_DIR_SET="x"
            shift 2
            ;;
        --out=*)
            OUT_DIR="${1#--out=}"
            OUT_DIR_SET="x"
            shift
            ;;
        -h|--help)
            echo "Usage: $0 [--map <name>] [--out <dir>]"
            exit 0
            ;;
        *)
            echo "ERROR: unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

MAP_NAME="${MAP_NAME%.map}"
if [[ -z "$OUT_DIR_SET" || -z "$OUT_DIR" ]]; then
    if [[ "$MAP_NAME" == "mainmenu" ]]; then
        OUT_DIR="/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep"
    else
        OUT_DIR="/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep-$MAP_NAME"
    fi
fi

if [[ ! -x "$SHADERPACK" ]]; then
    echo "ERROR: shaderpack not found at $SHADERPACK" >&2
    exit 2
fi
if [[ ! -f "$MAPS_DIR/$MAP_NAME.map" ]]; then
    echo "ERROR: map not found at $MAPS_DIR/$MAP_NAME.map" >&2
    exit 2
fi
if [[ ! -f "$EXECUTABLE" ]]; then
    echo "ERROR: executable not found at $EXECUTABLE" >&2
    exit 2
fi
if [[ ! -x "$SPIRV_CROSS" ]]; then
    echo "ERROR: spirv-cross not found at $SPIRV_CROSS" >&2
    exit 2
fi

modules_dir="$OUT_DIR/modules"
msl_dir="$OUT_DIR/msl"
rm -rf "$modules_dir" "$msl_dir"
mkdir -p "$modules_dir" "$msl_dir"

echo "=== Step 1: shaderpack --xenos ($MAP_NAME.map + $(basename "$EXECUTABLE")) ==="
"$SHADERPACK" --xenos \
    --maps "$MAP_NAME" \
    --maps-dir "$MAPS_DIR" \
    --executable "$EXECUTABLE" \
    --out "$OUT_DIR/$MAP_NAME.pack" \
    --xenos-modules "$modules_dir" \
    -j "$JOBS"

spv_list="$OUT_DIR/spv_list.txt"
python3 - "$modules_dir" "$spv_list" <<'PY'
import glob, os, sys
modules_dir, out_list = sys.argv[1], sys.argv[2]
files = sorted(
    glob.glob(os.path.join(modules_dir, "*.spv")),
    key=lambda p: int(os.path.basename(p).split(".")[0]),
)
with open(out_list, "w", encoding="utf-8") as f:
    for p in files:
        f.write(p + "\n")
print(f"Discovered {len(files)} SPIR-V modules in {modules_dir}")
PY

echo ""
echo "=== Step 2: Parallel SPIRV-Cross (--msl --msl-version 30000, -P$JOBS) ==="
t_cross_start="$(python3 -c 'import time; print(time.monotonic())')"
xargs -P "$JOBS" -I {} "$0" --worker "{}" "$msl_dir" < "$spv_list"
t_cross_end="$(python3 -c 'import time; print(time.monotonic())')"

echo ""
echo "=== Step 3: MTLDevice.makeLibrary Validation (MTLLanguageVersion.version3_0) ==="
mtl_validator_src="$OUT_DIR/mtl_validate.swift"
mtl_validator_bin="$OUT_DIR/mtl_validate"
cat > "$mtl_validator_src" <<'SWIFT'
import Metal
import Foundation

guard let dev = MTLCreateSystemDefaultDevice() else {
    fputs("ERROR: no Metal device available\n", stderr)
    exit(2)
}

let listPath = CommandLine.arguments[1]
let outTsv = CommandLine.arguments[2]
let rawList = try String(contentsOfFile: listPath, encoding: .utf8)
let paths = rawList.split(separator: "\n").map(String.init).filter { !$0.isEmpty }

let opts = MTLCompileOptions()
opts.languageVersion = .version3_0

let lock = NSLock()
var results = Array(repeating: "", count: paths.count)

DispatchQueue.concurrentPerform(iterations: paths.count) { i in
    let path = paths[i]
    let base = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    var line = ""
    do {
        let src = try String(contentsOfFile: path, encoding: .utf8)
        let lib = try dev.makeLibrary(source: src, options: opts)
        let fns = lib.functionNames.joined(separator: ",")
        line = "\(base)\tPASS\t\(fns)"
    } catch {
        let msg = error.localizedDescription.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ")
        line = "\(base)\tFAIL\t\(msg)"
    }
    lock.lock()
    results[i] = line
    lock.unlock()
}

try (results.joined(separator: "\n") + "\n").write(toFile: outTsv, atomically: true, encoding: .utf8)
print("Metal device: \(dev.name)")
print("Validated \(paths.count) MSL modules")
SWIFT

swiftc -O "$mtl_validator_src" -o "$mtl_validator_bin"

metal_list="$OUT_DIR/metal_list.txt"
python3 - "$msl_dir" "$metal_list" <<'PY'
import glob, os, sys
msl_dir, out_list = sys.argv[1], sys.argv[2]
files = sorted(
    glob.glob(os.path.join(msl_dir, "*.metal")),
    key=lambda p: int(os.path.basename(p).split(".")[0]),
)
with open(out_list, "w", encoding="utf-8") as f:
    for p in files:
        f.write(p + "\n")
PY

mtl_tsv="$OUT_DIR/mtl_results.tsv"
t_mtl_start="$(python3 -c 'import time; print(time.monotonic())')"
"$mtl_validator_bin" "$metal_list" "$mtl_tsv"
t_mtl_end="$(python3 -c 'import time; print(time.monotonic())')"

echo ""
echo "=== Step 4: Sweep Summary (by Stage / Execution Model) ==="
python3 - "$modules_dir" "$msl_dir" "$mtl_tsv" "$OUT_DIR" "$t_cross_start" "$t_cross_end" "$t_mtl_start" "$t_mtl_end" "$STRICT_ALL" <<'PY'
import collections, glob, os, struct, sys

(modules_dir, msl_dir, mtl_tsv, out_dir,
 tcs, tce, tms, tme, strict_all) = sys.argv[1:]
cross_elapsed = float(tce) - float(tcs)
mtl_elapsed = float(tme) - float(tms)
strict_all = int(strict_all)

EM_NAMES = {
    0: "Vertex",
    1: "TessellationControl",
    2: "TessellationEvaluation",
    3: "Geometry",
    4: "Fragment",
    5: "GLCompute",
}

def read_exec_model(spv_path):
    data = open(spv_path, "rb").read()
    words = struct.unpack_from(f"<{len(data)//4}I", data, 0)
    idx = 5
    while idx < len(words):
        op = words[idx] & 0xffff
        wc = words[idx] >> 16
        if wc == 0:
            break
        if op == 15:  # OpEntryPoint
            return words[idx + 1]
        idx += wc
    return -1

mtl_status = {}
if os.path.exists(mtl_tsv):
    with open(mtl_tsv, "r", encoding="utf-8") as f:
        for line in f:
            line = line.rstrip("\n")
            if not line:
                continue
            parts = line.split("\t", 2)
            mtl_status[int(parts[0])] = (parts[1], parts[2] if len(parts) > 2 else "")

spv_files = sorted(
    glob.glob(os.path.join(modules_dir, "*.spv")),
    key=lambda p: int(os.path.basename(p).split(".")[0]),
)

by_stage = collections.defaultdict(lambda: {"total": 0, "cross_pass": 0, "cross_fail": 0, "mtl_pass": 0, "mtl_fail": 0})
cross_fail_reasons = collections.Counter()
mtl_fail_reasons = collections.Counter()
rows = []
unexpected_fails = 0

for spv in spv_files:
    mid = int(os.path.basename(spv).split(".")[0])
    em = read_exec_model(spv)
    stage = EM_NAMES.get(em, f"Unknown({em})")
    st = by_stage[stage]
    st["total"] += 1

    c_status_path = os.path.join(msl_dir, f"{mid}.cross.status")
    c_status = open(c_status_path, "r", encoding="utf-8").read().strip().split("\t")[0]
    c_err = ""
    if c_status == "PASS":
        st["cross_pass"] += 1
    else:
        st["cross_fail"] += 1
        err_path = os.path.join(msl_dir, f"{mid}.cross.err")
        c_err = open(err_path, "r", encoding="utf-8", errors="replace").read().strip().replace("\n", " ")
        cross_fail_reasons[(stage, c_err)] += 1
        if em != 3:  # non-Geometry failure is unexpected
            unexpected_fails += 1

    m_res, m_info = mtl_status.get(mid, ("SKIP", ""))
    if m_res == "PASS":
        st["mtl_pass"] += 1
    elif m_res == "FAIL":
        st["mtl_fail"] += 1
        mtl_fail_reasons[(stage, m_info)] += 1
        unexpected_fails += 1

    rows.append((mid, stage, c_status, m_res, c_err or m_info))

summary_tsv = os.path.join(out_dir, "sweep_summary.tsv")
with open(summary_tsv, "w", encoding="utf-8") as f:
    f.write("module_id\tstage\tspirv_cross\tmtl_library\tinfo\n")
    for mid, stage, cs, ms, info in rows:
        f.write(f"{mid}\t{stage}\t{cs}\t{ms}\t{info}\n")

total = len(spv_files)
cross_pass = sum(v["cross_pass"] for v in by_stage.values())
cross_fail = sum(v["cross_fail"] for v in by_stage.values())
mtl_pass = sum(v["mtl_pass"] for v in by_stage.values())
mtl_fail = sum(v["mtl_fail"] for v in by_stage.values())

print(f"SPIRV-Cross elapsed:         {cross_elapsed:.2f}s")
print(f"MTLDevice.makeLibrary time:  {mtl_elapsed:.2f}s")
print(f"Total unique modules:        {total}")
print(f"SPIRV-Cross MSL 3.0:         {cross_pass} passed, {cross_fail} failed")
print(f"MTLDevice.makeLibrary 3.0:   {mtl_pass} passed, {mtl_fail} failed (of {cross_pass} emitted)")
print("")
print(f"{'Stage':<24} {'Total':>6} {'Cross PASS':>11} {'Cross FAIL':>11} {'MTL PASS':>9} {'MTL FAIL':>9}")
print("-" * 74)
for stage in ["Vertex", "Fragment", "GLCompute", "TessellationControl", "TessellationEvaluation", "Geometry"]:
    if stage not in by_stage:
        continue
    v = by_stage[stage]
    print(f"{stage:<24} {v['total']:>6} {v['cross_pass']:>11} {v['cross_fail']:>11} {v['mtl_pass']:>9} {v['mtl_fail']:>9}")
for stage, v in sorted(by_stage.items()):
    if stage not in {"Vertex", "Fragment", "GLCompute", "TessellationControl", "TessellationEvaluation", "Geometry"}:
        print(f"{stage:<24} {v['total']:>6} {v['cross_pass']:>11} {v['cross_fail']:>11} {v['mtl_pass']:>9} {v['mtl_fail']:>9}")

if cross_fail_reasons:
    print("\nSPIRV-Cross failure breakdown:")
    for (stage, msg), cnt in cross_fail_reasons.most_common():
        print(f"  [{cnt}x {stage}] {msg}")

if mtl_fail_reasons:
    print("\nMTLDevice.makeLibrary failure breakdown:")
    for (stage, msg), cnt in mtl_fail_reasons.most_common():
        print(f"  [{cnt}x {stage}] {msg}")

print(f"\nReport written to: {summary_tsv}")
print(f"Unexpected (non-Geometry) failures: {unexpected_fails}")
if strict_all and (cross_fail > 0 or mtl_fail > 0):
    sys.exit(1)
sys.exit(0 if unexpected_fails == 0 else 1)
PY
