#!/usr/bin/env bash
set -euo pipefail

ANALYZE_ONLY="${ANALYZE_ONLY:-0}"
BENCHMARK_CACHE="${BENCHMARK_CACHE:-0}"

usage() {
    cat << 'USAGE'
Usage: tests/run_highres_verify_c10.sh [OPTIONS]

Options:
  --analyze-only      Skip running halo3; analyze existing OUT_DIR frames & boot.log
  --benchmark-cache   Run cold (HALO3_PIPELINE_CACHE=0) vs warm (metal_pso.metallib)
                      first-frame latency benchmark under OUT_DIR/{cold,warm}
  -h, --help          Show this help message

Environment variables:
  MAP                 010_jungle (default), mainmenu, or custom map name
  DURATION            Capture duration per pass in seconds (default: 45)
  DUMP_EVERY          Frame dump stride (default: 10)
  RES_SCALE           Internal resolution scale 1..3 (default: 2 -> 2304x1280)
  RESOLUTION          Optional custom WxH (e.g. 1920x1080; overrides RES_SCALE to 1x)
  HEADLESS            1 = offscreen headless (default), 0 = windowed Cocoa CAMetalLayer
  PIPELINE_CACHE      1 = enable MTLBinaryArchive (default), 0 = disable
  METAL_ARCHIVE       Optional explicit HALO3_METAL_ARCHIVE path
  RESEED_WARM         In --benchmark-cache: 1 = isolate & seed fresh archive in OUT_DIR
  OUT_DIR             Output directory (default: build/frames_c10_highres)
  BIN                 Path to halo3 binary (default: ./build/halo3)
  DISC                Path to Halo 3 disc directory (default: local/disc)
  SHADER_PACK         Override .pack path (auto-selected from MAP if unset)
  SHADER_PACK_MSL     Override .h3msl path (auto-selected from MAP if unset)
  SKIP_INTRO          1 = HALO3_SKIP_INTRO=1 (default: 1)
  PROBE_INSERTION     Insertion index for campaign probe (default: 1 for 010_jungle)
  INPUT_SCRIPT        HALO3_INPUT_SCRIPT (default: 15000:space:100,18000:space:100 for 010_jungle)
  EXTRA_ENV           Additional whitespace-separated KEY=VAL env overrides
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --analyze-only)
            ANALYZE_ONLY=1
            shift
            ;;
        --benchmark-cache)
            BENCHMARK_CACHE=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "ERROR: unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

MAP="${MAP:-010_jungle}"
DURATION="${DURATION:-45}"
DUMP_EVERY="${DUMP_EVERY:-10}"
RES_SCALE="${RES_SCALE:-2}"
RESOLUTION="${RESOLUTION:-}"
HEADLESS="${HEADLESS:-1}"
PIPELINE_CACHE="${PIPELINE_CACHE:-1}"
METAL_ARCHIVE="${METAL_ARCHIVE:-}"
RESEED_WARM="${RESEED_WARM:-0}"
OUT_DIR="${OUT_DIR:-build/frames_c10_highres}"
BIN="${BIN:-./build/halo3}"
DISC="${DISC:-local/disc}"
SKIP_INTRO="${SKIP_INTRO:-1}"
EXTRA_ENV="${EXTRA_ENV:-}"

if [[ -z "${SHADER_PACK:-}" ]]; then
    case "$MAP" in
        mainmenu)
            SHADER_PACK="build/shader-sweep/mainmenu.pack"
            ;;
        *)
            SHADER_PACK="build/shader-sweep-${MAP}/${MAP}.pack"
            ;;
    esac
fi

if [[ -z "${SHADER_PACK_MSL:-}" ]]; then
    case "$MAP" in
        mainmenu)
            SHADER_PACK_MSL="build/shader-sweep/mainmenu.h3msl"
            ;;
        *)
            SHADER_PACK_MSL="build/shader-sweep-${MAP}/${MAP}.h3msl"
            ;;
    esac
fi

if [[ "$MAP" == "010_jungle" ]]; then
    PROBE_INSERTION="${PROBE_INSERTION-1}"
    INPUT_SCRIPT="${INPUT_SCRIPT-15000:space:100,18000:space:100}"
else
    PROBE_INSERTION="${PROBE_INSERTION:-}"
    INPUT_SCRIPT="${INPUT_SCRIPT:-}"
fi

if [[ -n "$RESOLUTION" ]]; then
    if [[ ! "$RESOLUTION" =~ ^[0-9]+x[0-9]+$ ]]; then
        echo "ERROR: RESOLUTION must be WxH (got '$RESOLUTION')" >&2
        exit 2
    fi
    EXPECTED_RES="$RESOLUTION"
else
    case "$RES_SCALE" in
        1|2|3)
            EXPECTED_RES="$((1152 * RES_SCALE))x$((640 * RES_SCALE))"
            ;;
        *)
            echo "ERROR: RES_SCALE must be 1, 2, or 3 (got '$RES_SCALE')" >&2
            exit 2
            ;;
    esac
fi

check_runtime_inputs() {
    if [[ ! -x "$BIN" ]]; then
        echo "ERROR: binary not found or not executable: $BIN" >&2
        exit 2
    fi
    if [[ ! -d "$DISC" ]]; then
        echo "ERROR: disc directory not found: $DISC" >&2
        exit 2
    fi
    if [[ ! -f "$SHADER_PACK" ]]; then
        echo "ERROR: shader pack not found: $SHADER_PACK" >&2
        exit 2
    fi
    if [[ ! -f "$SHADER_PACK_MSL" ]]; then
        echo "ERROR: MSL shader pack not found: $SHADER_PACK_MSL" >&2
        exit 2
    fi
}

run_single_pass() {
    local pass_dir="$1"
    local pass_cache="$2"
    local pass_label="$3"
    local pass_archive="${4:-$METAL_ARCHIVE}"
    local log_file="$pass_dir/boot.log"
    local timing_file="$pass_dir/timing.env"

    mkdir -p "$pass_dir"
    rm -f "$pass_dir"/frame_*.ppm "$pass_dir"/boot.log "$pass_dir"/timing.env

    local env_args=(
        "HALO3_RENDERER=metal"
        "HALO3_VULKAN=1"
        "HALO3_DISC=$DISC"
        "HALO3_SHADER_PACK=$SHADER_PACK"
        "HALO3_SHADER_PACK_MSL=$SHADER_PACK_MSL"
        "HALO3_DUMP_FRAMES=$pass_dir"
        "HALO3_DUMP_EVERY=$DUMP_EVERY"
        "HALO3_PIPELINE_CACHE=$pass_cache"
    )

    if [[ "$pass_cache" != "0" && -n "$pass_archive" ]]; then
        env_args+=("HALO3_METAL_ARCHIVE=$pass_archive")
    fi

    if [[ "$HEADLESS" == "1" ]]; then
        env_args+=("HALO3_HEADLESS=1")
    else
        env_args+=("HALO3_HEADLESS=0" "HALO3_WINDOW=1")
    fi

    if [[ -n "$RESOLUTION" ]]; then
        env_args+=("HALO3_RESOLUTION=$RESOLUTION" "HALO3_RES_SCALE=1")
    else
        env_args+=("HALO3_RES_SCALE=$RES_SCALE")
    fi

    if [[ "$SKIP_INTRO" == "1" ]]; then
        env_args+=("HALO3_SKIP_INTRO=1")
    fi

    if [[ "$MAP" != "mainmenu" ]]; then
        env_args+=("HALO3_PROBE_MAP=$MAP")
        if [[ -n "$PROBE_INSERTION" ]]; then
            env_args+=("HALO3_PROBE_INSERTION=$PROBE_INSERTION")
        fi
        if [[ -n "$INPUT_SCRIPT" ]]; then
            env_args+=("HALO3_INPUT_SCRIPT=$INPUT_SCRIPT")
        fi
    fi

    if [[ -n "$EXTRA_ENV" ]]; then
        read -r -a extra_tokens <<< "$EXTRA_ENV"
        for tok in "${extra_tokens[@]}"; do
            [[ -n "$tok" ]] && env_args+=("$tok")
        done
    fi

    echo "=== Cycle 10 High-Res Verification ($pass_label) ==="
    echo "BIN=$BIN MAP=$MAP OUT_DIR=$pass_dir"
    echo "DURATION=${DURATION}s DUMP_EVERY=$DUMP_EVERY HEADLESS=$HEADLESS PIPELINE_CACHE=$pass_cache"
    echo "RES_SCALE=$RES_SCALE RESOLUTION=${RESOLUTION:-native} EXPECTED_RES=$EXPECTED_RES"
    if [[ "$pass_cache" != "0" && -n "$pass_archive" ]]; then
        echo "METAL_ARCHIVE=$pass_archive"
    fi
    if [[ -n "$EXTRA_ENV" ]]; then
        echo "EXTRA_ENV=$EXTRA_ENV"
    fi

    env "${env_args[@]}" "$BIN" > "$log_file" 2>&1 &
    local pid=$!

    local early_exit=0
    local monitor_out
    monitor_out="$(python3 - "$pid" "$pass_dir" "$DURATION" << 'PY'
import glob
import os
import sys
import time

pid = int(sys.argv[1])
out_dir = sys.argv[2]
duration = float(sys.argv[3])

t0 = time.monotonic()
checked_zero = {}
first_nz_frame = ""
first_nz_latency = ""
first_nz_res = ""
early_exit = 0


def parse_complete_ppm_payload(path):
    with open(path, "rb") as f:
        raw = f.read()
    tokens = []
    i = 0
    n = len(raw)
    while len(tokens) < 4 and i < n:
        c = raw[i:i + 1]
        if c in b" \t\r\n":
            i += 1
        elif c == b"#":
            nl = raw.find(b"\n", i)
            i = n if nl == -1 else nl + 1
        else:
            j = i
            while j < n and raw[j:j + 1] not in b" \t\r\n#":
                j += 1
            tokens.append(raw[i:j])
            i = j
    if len(tokens) < 4 or tokens[0] != b"P6":
        return None
    if i < n and raw[i:i + 1] in b" \t\r\n":
        i += 1
    try:
        w = int(tokens[1])
        h = int(tokens[2])
        int(tokens[3])
    except ValueError:
        return None
    expected = w * h * 3
    payload = raw[i:]
    if len(payload) != expected or expected <= 0:
        return None
    return w, h, payload


while True:
    now = time.monotonic()
    elapsed = now - t0

    if not first_nz_frame:
        for fp in sorted(glob.glob(os.path.join(out_dir, "frame_*.ppm"))):
            name = os.path.basename(fp)
            if name == "frame_0000.ppm":
                continue
            try:
                st = os.stat(fp)
            except FileNotFoundError:
                continue
            sig = (st.st_size, st.st_mtime_ns)
            if checked_zero.get(name) == sig:
                continue
            try:
                parsed = parse_complete_ppm_payload(fp)
            except OSError:
                continue
            if parsed is None:
                continue
            w, h, payload = parsed
            if len(payload.lstrip(b"\x00")) > 0:
                first_nz_frame = name
                first_nz_latency = f"{time.monotonic() - t0:.3f}"
                first_nz_res = f"{w}x{h}"
                break
            checked_zero[name] = sig

    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        early_exit = 1
        break

    if elapsed >= duration:
        break

    time.sleep(0.2)

total_elapsed = time.monotonic() - t0
print(f"EARLY_EXIT={early_exit}")
print(f"ELAPSED_S={total_elapsed:.3f}")
print(f"FIRST_NONZERO_FRAME={first_nz_frame or 'none'}")
print(f"FIRST_NONZERO_LATENCY_S={first_nz_latency or 'NA'}")
print(f"FIRST_NONZERO_RES={first_nz_res or 'none'}")
PY
)"

    while IFS= read -r line; do
        [[ -n "$line" ]] && echo "$line" >> "$timing_file"
    done <<< "$monitor_out"

    if grep -q '^EARLY_EXIT=1$' "$timing_file"; then
        early_exit=1
    fi

    local sigterm_exit="clean"
    if [[ "$early_exit" -eq 1 ]]; then
        sigterm_exit="early_exit"
        echo "NOTE: process $pid exited before ${DURATION}s"
    else
        kill -TERM "$pid" 2>/dev/null || true
        for _ in 1 2 3 4 5 6 7 8 9 10; do
            if ! kill -0 "$pid" 2>/dev/null; then
                break
            fi
            sleep 0.5
        done
        if kill -0 "$pid" 2>/dev/null; then
            sigterm_exit="forced_kill"
            echo "NOTE: process $pid ignored SIGTERM after 5s; sending SIGKILL"
            kill -KILL "$pid" 2>/dev/null || true
        fi
    fi
    wait "$pid" 2>/dev/null || true

    {
        echo "SIGTERM_EXIT=$sigterm_exit"
        echo "MAP=$MAP"
        echo "DURATION=$DURATION"
        echo "RES_SCALE=$RES_SCALE"
        echo "RESOLUTION=${RESOLUTION:-native}"
        echo "EXPECTED_RES=$EXPECTED_RES"
        echo "HEADLESS=$HEADLESS"
        echo "PIPELINE_CACHE=$pass_cache"
    } >> "$timing_file"

    echo "SIGTERM_EXIT=$sigterm_exit"
}

analyze_dir() {
    local target_dir="$1"
    local expected_res="$2"
    local write_summary="${3:-0}"
    local log_file="$target_dir/boot.log"
    local timing_file="$target_dir/timing.env"
    local summary_file="$target_dir/summary.json"

    python3 - "$target_dir" "$log_file" "$timing_file" "$expected_res" "$write_summary" "$summary_file" << 'PY'
import glob
import json
import operator
import os
import re
import sys

out_dir = sys.argv[1]
log_file = sys.argv[2]
timing_file = sys.argv[3]
expected_res = sys.argv[4]
write_summary = sys.argv[5] == "1"
summary_file = sys.argv[6]

timing = {}
if os.path.isfile(timing_file):
    with open(timing_file, "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.strip()
            if "=" in line:
                k, v = line.split("=", 1)
                timing[k] = v


def read_ppm_p6(path):
    with open(path, "rb") as f:
        raw = f.read()
    tokens = []
    i = 0
    n = len(raw)
    while len(tokens) < 4 and i < n:
        c = raw[i:i + 1]
        if c in b" \t\r\n":
            i += 1
        elif c == b"#":
            nl = raw.find(b"\n", i)
            i = n if nl == -1 else nl + 1
        else:
            j = i
            while j < n and raw[j:j + 1] not in b" \t\r\n#":
                j += 1
            tokens.append(raw[i:j])
            i = j
    if len(tokens) < 4 or tokens[0] != b"P6":
        raise ValueError(f"Invalid P6 PPM header in {path}: {tokens[:4]}")
    if i < n and raw[i:i + 1] in b" \t\r\n":
        i += 1
    w = int(tokens[1])
    h = int(tokens[2])
    maxval = int(tokens[3])
    payload = raw[i:]
    expected = w * h * 3
    if len(payload) != expected:
        raise ValueError(f"Truncated/unexpected payload in {path}: got {len(payload)}, expected {expected}")
    return w, h, maxval, payload


frames = sorted(glob.glob(os.path.join(out_dir, "frame_*.ppm")))
total_files = len(frames)
complete_entries = []
truncated_frames = 0
nonzero_frames = 0
resolutions_seen = []
first_nonzero_on_disk = None
zero_cache = {}

print(f"\n--- PPM Frame Analysis ({total_files} files in {out_dir}) ---")

for fp in frames:
    name = os.path.basename(fp)
    try:
        w, h, maxval, data = read_ppm_p6(fp)
    except ValueError as exc:
        truncated_frames += 1
        print(f"  {name}: SKIPPED (incomplete/truncated: {exc})")
        continue

    res_str = f"{w}x{h}"
    if res_str not in resolutions_seen:
        resolutions_seen.append(res_str)

    zeros = zero_cache.get(len(data))
    if zeros is None:
        zeros = b"\x00" * len(data)
        zero_cache[len(data)] = zeros

    is_nz = data != zeros
    if is_nz:
        nonzero_frames += 1
        if first_nonzero_on_disk is None and name != "frame_0000.ppm":
            first_nonzero_on_disk = name
    complete_entries.append((fp, name, w, h, maxval, is_nz))

complete_frames = len(complete_entries)
sample_cap = 65536
detailed_limit = 16

if complete_frames <= detailed_limit:
    detailed_indices = list(range(complete_frames))
else:
    step = (complete_frames - 1) / float(detailed_limit - 1)
    idx_set = {int(round(i * step)) for i in range(detailed_limit)}
    idx_set.add(0)
    idx_set.add(complete_frames - 1)
    if first_nonzero_on_disk is not None:
        for i, entry in enumerate(complete_entries):
            if entry[1] == first_nonzero_on_disk:
                idx_set.add(i)
                break
    detailed_indices = sorted(idx_set)

if complete_frames > len(detailed_indices):
    print(
        f"  (checked data != zeros across all {complete_frames} complete frames; "
        f"showing detailed RGB/luminance stats on {len(detailed_indices)} frames)"
    )

for idx in detailed_indices:
    fp, name, w, h, maxval, is_nz = complete_entries[idx]
    n_pix = w * h
    if not is_nz:
        print(
            f"  {name}: {w}x{h} maxval={maxval} min=(0,0,0) max=(0,0,0) "
            f"nonzero=0/{n_pix} (0.00%) unique=1 mean_lum=0.00"
        )
        continue

    _, _, _, data = read_ppm_p6(fp)
    r = data[0::3]
    g = data[1::3]
    b = data[2::3]
    rgb_min = (min(r), min(g), min(b))
    rgb_max = (max(r), max(g), max(b))

    nz_mask = bytes(map(operator.or_, r, map(operator.or_, g, b)))
    nz_count = n_pix - nz_mask.count(0)
    nz_pct = (100.0 * nz_count / n_pix) if n_pix else 0.0
    mean_lum = (0.2126 * sum(r) + 0.7152 * sum(g) + 0.0722 * sum(b)) / n_pix if n_pix else 0.0

    stride = max(1, n_pix // sample_cap)
    uniq_colors = len(set(zip(r[::stride], g[::stride], b[::stride])))
    uniq_tag = f"~{uniq_colors}(sampled 1/{stride})" if stride > 1 else f"{uniq_colors}"

    print(
        f"  {name}: {w}x{h} maxval={maxval} min={rgb_min} max={rgb_max} "
        f"nonzero={nz_count}/{n_pix} ({nz_pct:.2f}%) unique={uniq_tag} mean_lum={mean_lum:.2f}"
    )

rendered_res = ",".join(resolutions_seen) if resolutions_seen else "none"
res_verified = (len(resolutions_seen) == 1 and resolutions_seen[0] == expected_res)
first_nz_frame = timing.get("FIRST_NONZERO_FRAME") or (first_nonzero_on_disk or "none")
first_nz_latency = timing.get("FIRST_NONZERO_LATENCY_S", "NA")
sigterm_exit = timing.get("SIGTERM_EXIT", "unknown")

print(f"COMPLETE_FRAMES={complete_frames} (truncated={truncated_frames})")
print(f"NONZERO_FRAMES={nonzero_frames}/{complete_frames}")
print(f"RENDERED_RES={rendered_res}")
print(f"EXPECTED_RES={expected_res}")
print(f"RES_VERIFIED={int(res_verified)}")
print(f"FIRST_NONZERO_FRAME={first_nz_frame}")
print(f"FIRST_NONZERO_LATENCY_S={first_nz_latency}")
print(f"SIGTERM_EXIT={sigterm_exit}")

print("\n--- Boot Log Summary ---")
log_counts = {}
loaded_archive_bytes = None
if os.path.isfile(log_file):
    with open(log_file, "r", encoding="utf-8", errors="replace") as f:
        log_text = f.read()
    lines = log_text.splitlines()
    print(f"Log lines: {len(lines)}")

    patterns = [
        ("failed", r"failed"),
        ("XPC_ERROR", r"XPC_ERROR"),
        ("occlusion", r"occlusion"),
        ("binary archive", r"binary archive"),
        ("SIGILL", r"SIGILL"),
        ("SIGSEGV", r"SIGSEGV"),
        ("called inside render pass", r"called inside render pass"),
        ("SIGABRT", r"SIGABRT"),
        ("UNIMPL", r"UNIMPL"),
        ("loaded binary archive", r"loaded binary archive"),
        ("serializeToURL error", r"serializeToURL error"),
    ]
    for label, pat in patterns:
        cnt = len(re.findall(pat, log_text, flags=re.IGNORECASE))
        log_counts[label] = cnt
        print(f"  {label}: {cnt}")
    print(f"  SIGTERM_EXIT: {sigterm_exit}")

    m_arch = re.search(r"loaded binary archive \((\d+) bytes\) from (.+)", log_text)
    if m_arch:
        loaded_archive_bytes = int(m_arch.group(1))
        print(f"  loaded_archive_bytes: {loaded_archive_bytes}")
        print(f"  loaded_archive_path: {m_arch.group(2).strip()}")

    m_rast = re.search(r"port: rasterizer: rendering at .+", log_text)
    if m_rast:
        print(f"  rasterizer: {m_rast.group(0).strip()}")
else:
    print(f"  (boot.log not found at {log_file})")

if write_summary:
    summary = {
        "out_dir": out_dir,
        "complete_frames": complete_frames,
        "truncated_frames": truncated_frames,
        "nonzero_frames": nonzero_frames,
        "rendered_res": rendered_res,
        "expected_res": expected_res,
        "res_verified": res_verified,
        "first_nonzero_frame": first_nz_frame,
        "first_nonzero_latency_s": first_nz_latency,
        "sigterm_exit": sigterm_exit,
        "loaded_archive_bytes": loaded_archive_bytes,
        "log_counts": log_counts,
    }
    with open(summary_file, "w", encoding="utf-8") as f:
        json.dump(summary, f, indent=2)

ok = (complete_frames >= 1) and (nonzero_frames >= 1) and res_verified
if not res_verified:
    print(
        f"FAIL: rendered resolution '{rendered_res}' != expected '{expected_res}'",
        file=sys.stderr,
    )
if complete_frames < 1 or nonzero_frames < 1:
    print(
        f"FAIL: expected at least 1 complete nonzero PPM frame (complete={complete_frames}, nonzero={nonzero_frames})",
        file=sys.stderr,
    )

sys.exit(0 if ok else 1)
PY
}

if [[ "$ANALYZE_ONLY" == "1" ]]; then
    if [[ ! -d "$OUT_DIR" ]]; then
        echo "ERROR: capture directory not found: $OUT_DIR" >&2
        exit 2
    fi
    echo "=== Cycle 10 High-Res Verification (Analyze Only) ==="
    echo "OUT_DIR=$OUT_DIR EXPECTED_RES=$EXPECTED_RES"
    analyze_dir "$OUT_DIR" "$EXPECTED_RES" "0"
    exit $?
fi

check_runtime_inputs

if [[ "$BENCHMARK_CACHE" == "1" ]]; then
    mkdir -p "$OUT_DIR"
    COLD_DIR="$OUT_DIR/cold"
    WARM_DIR="$OUT_DIR/warm"
    SEED_DIR="$OUT_DIR/warm_seed"

    if [[ -n "$METAL_ARCHIVE" ]]; then
        TARGET_ARCHIVE="$METAL_ARCHIVE"
    elif [[ "$RESEED_WARM" == "1" ]]; then
        TARGET_ARCHIVE="$OUT_DIR/metal_pso.metallib"
        rm -f "$TARGET_ARCHIVE"
    else
        TARGET_ARCHIVE="$HOME/Library/Application Support/halo3/metal_pso.metallib"
    fi

    echo "=== Cycle 10 High-Res PSO Cache Benchmark (Cold vs Warm) ==="
    echo "MAP=$MAP EXPECTED_RES=$EXPECTED_RES DURATION=${DURATION}s DUMP_EVERY=$DUMP_EVERY"
    echo "TARGET_ARCHIVE=$TARGET_ARCHIVE"

    run_single_pass "$COLD_DIR" "0" "cold (HALO3_PIPELINE_CACHE=0)" "$TARGET_ARCHIVE"
    analyze_dir "$COLD_DIR" "$EXPECTED_RES" "1"

    if [[ ! -s "$TARGET_ARCHIVE" ]]; then
        echo ""
        echo "NOTE: $TARGET_ARCHIVE not present/non-empty yet; running priming pass to populate metal_pso.metallib..."
        run_single_pass "$SEED_DIR" "1" "warm-seed (populate archive)" "$TARGET_ARCHIVE"
        analyze_dir "$SEED_DIR" "$EXPECTED_RES" "1" || true
    fi

    if [[ ! -s "$TARGET_ARCHIVE" ]]; then
        echo "ERROR: warm PSO archive was not created at $TARGET_ARCHIVE" >&2
        exit 1
    fi

    run_single_pass "$WARM_DIR" "1" "warm (metal_pso.metallib)" "$TARGET_ARCHIVE"
    analyze_dir "$WARM_DIR" "$EXPECTED_RES" "1"

    python3 - "$COLD_DIR/summary.json" "$WARM_DIR/summary.json" "$TARGET_ARCHIVE" << 'PY'
import json
import os
import sys

with open(sys.argv[1], "r", encoding="utf-8") as f:
    cold = json.load(f)
with open(sys.argv[2], "r", encoding="utf-8") as f:
    warm = json.load(f)
archive_path = sys.argv[3]
archive_bytes = os.path.getsize(archive_path) if os.path.isfile(archive_path) else 0

print("\n=== Cold vs Warm PSO Cache Summary ===")
print(f"Archive: {archive_path} ({archive_bytes} bytes)")

def fmt_lat(s):
    try:
        return float(s)
    except (TypeError, ValueError):
        return None

c_lat = fmt_lat(cold.get("first_nonzero_latency_s"))
w_lat = fmt_lat(warm.get("first_nonzero_latency_s"))

print(f"Cold: first_nonzero={cold.get('first_nonzero_frame')} latency={cold.get('first_nonzero_latency_s')}s "
      f"frames={cold.get('nonzero_frames')}/{cold.get('complete_frames')} res={cold.get('rendered_res')} "
      f"exit={cold.get('sigterm_exit')}")
print(f"Warm: first_nonzero={warm.get('first_nonzero_frame')} latency={warm.get('first_nonzero_latency_s')}s "
      f"frames={warm.get('nonzero_frames')}/{warm.get('complete_frames')} res={warm.get('rendered_res')} "
      f"exit={warm.get('sigterm_exit')}")

if c_lat is not None and w_lat is not None and w_lat > 0:
    delta = c_lat - w_lat
    speedup = c_lat / w_lat
    pct = (100.0 * delta / c_lat) if c_lat > 0 else 0.0
    print(f"COLD_FIRST_NONZERO_S={c_lat:.3f}")
    print(f"WARM_FIRST_NONZERO_S={w_lat:.3f}")
    print(f"CACHE_DELTA_S={delta:+.3f}")
    print(f"CACHE_SPEEDUP={speedup:.2f}x ({pct:+.1f}%)")
PY
else
    run_single_pass "$OUT_DIR" "$PIPELINE_CACHE" "single (PIPELINE_CACHE=$PIPELINE_CACHE)" "$METAL_ARCHIVE"
    analyze_dir "$OUT_DIR" "$EXPECTED_RES" "1"
fi
