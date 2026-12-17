#!/usr/bin/env bash
set -euo pipefail

ANALYZE_ONLY="${ANALYZE_ONLY:-0}"

usage() {
    cat << 'USAGE'
Usage: tests/run_vram_stress_c16.sh [OPTIONS]

Cycle 16 4 GB VRAM Stress Test (AMD Radeon Pro 5300M, 2304x1280 / RES_SCALE=2):
  Tests unified halo3_shaders.{pack,h3msl} across:
    1) 100_citadel (The Covenant, ~483 MB — largest disc map)
    2) 050_floodvoi (Floodgate, 1,450 shader modules — highest shader count)

Options:
  --analyze-only      Skip running halo3; analyze existing OUT_DIR captures
  -h, --help          Show this help message

Environment variables:
  MAPS                Space-separated probe maps (default: "100_citadel 050_floodvoi")
  DURATION            Capture duration per map in seconds (default: 45)
  DUMP_EVERY          Frame dump stride (default: 10)
  SAMPLE_INTERVAL     RSS + IOAccelerator sampling period in seconds (default: 2)
  RES_SCALE           Internal resolution scale 1..3 (default: 2 -> 2304x1280)
  RESOLUTION          Optional custom WxH (overrides RES_SCALE to 1)
  HEADLESS            1 = offscreen headless (default), 0 = windowed Cocoa
  PIPELINE_CACHE      1 = enable MTLBinaryArchive (default), 0 = disable
  HOME_DIR            Isolated HOME (default: $PWD/build/tmp_c16_vram_home)
  METAL_ARCHIVE       HALO3_METAL_ARCHIVE path (default: $HOME_DIR/vram.metallib)
  CLEAN_HOME          1 = wipe HOME_DIR before starting (default: 0)
  OUT_DIR             Output root directory (default: build/frames_c16_vram)
  BIN                 Path to halo3 binary (default: ./build/halo3)
  DISC                Path to Halo 3 disc directory (default: local/disc)
  SHADER_PACK         Unified .pack path (auto-discovers build/shader-sweep-all/halo3_shaders.pack)
  SHADER_PACK_MSL     Unified .h3msl path (auto-discovers build/shader-sweep-all/halo3_shaders.h3msl)
  SKIP_INTRO          1 = HALO3_SKIP_INTRO=1 (default: 1)
  PROBE_INSERTION     HALO3_PROBE_INSERTION (default: 1)
  INPUT_SCRIPT        HALO3_INPUT_SCRIPT (default: 15000:space:100,18000:space:100)
  VRAM_BUDGET_MIB     Metal recommendedMaxWorkingSetSize MiB (default: 4080)
  EXTRA_ENV           Additional whitespace-separated KEY=VAL env overrides
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --analyze-only)
            ANALYZE_ONLY=1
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

MAPS="${MAPS:-100_citadel 050_floodvoi}"
DURATION="${DURATION:-45}"
DUMP_EVERY="${DUMP_EVERY:-10}"
SAMPLE_INTERVAL="${SAMPLE_INTERVAL:-2}"
RES_SCALE="${RES_SCALE:-2}"
RESOLUTION="${RESOLUTION:-}"
HEADLESS="${HEADLESS:-1}"
PIPELINE_CACHE="${PIPELINE_CACHE:-1}"
HOME_DIR="${HOME_DIR:-$PWD/build/tmp_c16_vram_home}"
METAL_ARCHIVE="${METAL_ARCHIVE:-$HOME_DIR/vram.metallib}"
CLEAN_HOME="${CLEAN_HOME:-0}"
OUT_DIR="${OUT_DIR:-build/frames_c16_vram}"
BIN="${BIN:-./build/halo3}"
DISC="${DISC:-local/disc}"
SHADER_PACK="${SHADER_PACK:-}"
SHADER_PACK_MSL="${SHADER_PACK_MSL:-}"
SKIP_INTRO="${SKIP_INTRO:-1}"
PROBE_INSERTION="${PROBE_INSERTION:-1}"
INPUT_SCRIPT="${INPUT_SCRIPT:-15000:space:100,18000:space:100}"
VRAM_BUDGET_MIB="${VRAM_BUDGET_MIB:-4080}"
EXTRA_ENV="${EXTRA_ENV:-}"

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

resolve_unified_shaders() {
    local bin_dir
    bin_dir="$(dirname "$BIN")"

    if [[ -n "$SHADER_PACK" ]]; then
        if [[ ! -f "$SHADER_PACK" ]]; then
            echo "ERROR: SHADER_PACK not found: $SHADER_PACK" >&2
            exit 2
        fi
    else
        local cand
        for cand in \
            "build/shader-sweep-all/halo3_shaders.pack" \
            "$bin_dir/shader-sweep-all/halo3_shaders.pack" \
            "$bin_dir/halo3_shaders.pack" \
            "$bin_dir/shaders/halo3_shaders.pack" \
            "build/halo3_shaders.pack" \
            "build/shaders/halo3_shaders.pack" \
            "shaders/halo3_shaders.pack" \
            "local/shaders/halo3_shaders.pack"
        do
            if [[ -f "$cand" ]]; then
                SHADER_PACK="$cand"
                break
            fi
        done
    fi

    if [[ -n "$SHADER_PACK_MSL" ]]; then
        if [[ ! -f "$SHADER_PACK_MSL" ]]; then
            echo "ERROR: SHADER_PACK_MSL not found: $SHADER_PACK_MSL" >&2
            exit 2
        fi
    else
        local sibling_msl=""
        if [[ -n "$SHADER_PACK" ]]; then
            sibling_msl="${SHADER_PACK%.pack}.h3msl"
        fi
        local cand
        for cand in \
            "$sibling_msl" \
            "build/shader-sweep-all/halo3_shaders.h3msl" \
            "$bin_dir/shader-sweep-all/halo3_shaders.h3msl" \
            "$bin_dir/halo3_shaders.h3msl" \
            "$bin_dir/shaders/halo3_shaders.h3msl" \
            "build/halo3_shaders.h3msl" \
            "build/shaders/halo3_shaders.h3msl" \
            "shaders/halo3_shaders.h3msl" \
            "local/shaders/halo3_shaders.h3msl"
        do
            if [[ -n "$cand" && -f "$cand" ]]; then
                SHADER_PACK_MSL="$cand"
                break
            fi
        done
    fi

    if [[ -z "$SHADER_PACK" || ! -f "$SHADER_PACK" ]]; then
        echo "ERROR: unified halo3_shaders.pack not found (set SHADER_PACK)" >&2
        exit 2
    fi
    if [[ -z "$SHADER_PACK_MSL" || ! -f "$SHADER_PACK_MSL" ]]; then
        echo "ERROR: unified halo3_shaders.h3msl not found (set SHADER_PACK_MSL)" >&2
        exit 2
    fi
}

check_runtime_inputs() {
    if [[ ! -x "$BIN" ]]; then
        echo "ERROR: binary not found or not executable: $BIN" >&2
        exit 2
    fi
    if [[ ! -d "$DISC" ]]; then
        echo "ERROR: disc directory not found: $DISC" >&2
        exit 2
    fi
    resolve_unified_shaders
}

run_map_stress() {
    local map="$1"
    local map_dir="$OUT_DIR/$map"
    local log_file="$map_dir/boot.log"
    local timing_file="$map_dir/timing.env"
    local samples_file="$map_dir/vram_samples.tsv"

    mkdir -p "$HOME_DIR"
    mkdir -p "$(dirname "$METAL_ARCHIVE")"
    rm -f "$HOME_DIR/Library/Application Support/halo3/console.lock"

    mkdir -p "$map_dir"
    rm -f "$map_dir"/frame_*.ppm "$map_dir"/boot.log "$map_dir"/timing.env "$map_dir"/summary.json "$samples_file"

    local env_args=(
        "HOME=$HOME_DIR"
        "HALO3_RENDERER=metal"
        "HALO3_VULKAN=1"
        "HALO3_DISC=$DISC"
        "HALO3_SHADER_PACK=$SHADER_PACK"
        "HALO3_SHADER_PACK_MSL=$SHADER_PACK_MSL"
        "HALO3_PROBE_MAP=$map"
        "HALO3_PROBE_INSERTION=$PROBE_INSERTION"
        "HALO3_DUMP_FRAMES=$map_dir"
        "HALO3_DUMP_EVERY=$DUMP_EVERY"
        "HALO3_PIPELINE_CACHE=$PIPELINE_CACHE"
        "HALO3_KBM_TRACE=1"
    )

    if [[ "$PIPELINE_CACHE" != "0" && -n "$METAL_ARCHIVE" ]]; then
        env_args+=("HALO3_METAL_ARCHIVE=$METAL_ARCHIVE")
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

    if [[ -n "$INPUT_SCRIPT" ]]; then
        env_args+=("HALO3_INPUT_SCRIPT=$INPUT_SCRIPT")
    fi

    if [[ -n "$EXTRA_ENV" ]]; then
        local extra_tokens=()
        read -r -a extra_tokens <<< "$EXTRA_ENV"
        for tok in "${extra_tokens[@]}"; do
            [[ -n "$tok" ]] && env_args+=("$tok")
        done
    fi

    echo "========================================================================"
    echo "=== Cycle 16 4GB VRAM Stress: $map (insertion=$PROBE_INSERTION) ==="
    echo "BIN=$BIN DISC=$DISC OUT_DIR=$map_dir"
    echo "HOME=$HOME_DIR METAL_ARCHIVE=$METAL_ARCHIVE"
    echo "SHADER_PACK=$SHADER_PACK"
    echo "SHADER_PACK_MSL=$SHADER_PACK_MSL"
    echo "DURATION=${DURATION}s SAMPLE_INTERVAL=${SAMPLE_INTERVAL}s DUMP_EVERY=$DUMP_EVERY HEADLESS=$HEADLESS"
    echo "RES_SCALE=$RES_SCALE EXPECTED_RES=$EXPECTED_RES VRAM_BUDGET_MIB=$VRAM_BUDGET_MIB"
    echo "HALO3_INPUT_SCRIPT=$INPUT_SCRIPT"

    # Capture idle baseline AMD IOAccelerator stats before launching halo3.
    local baseline_line
    baseline_line="$(python3 - << 'PY'
import re, subprocess

def query_amd_vram():
    try:
        out = subprocess.check_output(["ioreg", "-r", "-c", "IOAccelerator", "-d", "2"], text=True, stderr=subprocess.DEVNULL)
    except Exception:
        return {}
    idx = out.find("AMDRadeon")
    if idx == -1:
        return {}
    end = out.find("+-o IntelAccelerator", idx)
    block = out[idx:end] if end != -1 else out[idx:]
    m = re.search(r'"PerformanceStatistics"\s*=\s*\{([^}]*)\}', block)
    stats_str = m.group(1) if m else block
    res = {}
    for k in ("vramUsedBytes", "inUseVidMemoryBytes", "vramFreeBytes", "inUseSysMemoryBytes", "gartUsedBytes", "vramEvictionWaitTime", "Device Utilization %"):
        km = re.search(rf'"{re.escape(k)}"=([0-9]+)', stats_str)
        if km:
            res[k] = int(km.group(1))
    return res

s = query_amd_vram()
key = "vramUsedBytes" if "vramUsedBytes" in s else ("inUseVidMemoryBytes" if "inUseVidMemoryBytes" in s else "none")
used = s.get("vramUsedBytes", s.get("inUseVidMemoryBytes", 0))
free = s.get("vramFreeBytes", 0)
print(f"{key} {used} {free}")
PY
)"
    local base_key base_used base_free
    read -r base_key base_used base_free <<< "$baseline_line"
    echo "Baseline AMD IOAccelerator ($base_key): used=$base_used B ($((base_used / 1048576)) MiB), free=$base_free B ($((base_free / 1048576)) MiB)"

    env "${env_args[@]}" "$BIN" > "$log_file" 2>&1 &
    local pid=$!

    local monitor_out
    monitor_out="$(python3 - "$pid" "$map_dir" "$DURATION" "$SAMPLE_INTERVAL" "$samples_file" << 'PY'
import glob
import os
import re
import subprocess
import sys
import time

pid = int(sys.argv[1])
out_dir = sys.argv[2]
duration = float(sys.argv[3])
sample_interval = float(sys.argv[4])
samples_file = sys.argv[5]

t0 = time.monotonic()
next_sample = 0.0
checked_zero = {}
first_nz_frame = ""
first_nz_latency = ""
first_nz_res = ""
early_exit = 0

peak_rss_kib = 0
peak_vram_bytes = 0
min_vram_free_bytes = None
peak_sys_bytes = 0
peak_gart_bytes = 0
peak_gpu_util = 0
max_evict_wait = 0
vram_metric_key = "none"
sample_count = 0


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


def sample_rss_kib(proc_pid):
    try:
        out = subprocess.check_output(["ps", "-o", "rss=", "-p", str(proc_pid)], text=True, stderr=subprocess.DEVNULL).strip()
        return int(out) if out else 0
    except Exception:
        return 0


def sample_amd_ioaccel():
    try:
        out = subprocess.check_output(["ioreg", "-r", "-c", "IOAccelerator", "-d", "2"], text=True, stderr=subprocess.DEVNULL)
    except Exception:
        return {}
    idx = out.find("AMDRadeon")
    if idx == -1:
        return {}
    end = out.find("+-o IntelAccelerator", idx)
    block = out[idx:end] if end != -1 else out[idx:]
    m = re.search(r'"PerformanceStatistics"\s*=\s*\{([^}]*)\}', block)
    stats_str = m.group(1) if m else block
    res = {}
    for k in (
        "vramUsedBytes",
        "inUseVidMemoryBytes",
        "vramFreeBytes",
        "inUseSysMemoryBytes",
        "gartUsedBytes",
        "vramEvictionWaitTime",
        "Device Utilization %",
    ):
        km = re.search(rf'"{re.escape(k)}"=([0-9]+)', stats_str)
        if km:
            res[k] = int(km.group(1))
    return res


with open(samples_file, "w", encoding="utf-8") as sf:
    sf.write("elapsed_s\trss_kib\trss_mib\tvram_key\tvram_used_bytes\tvram_used_mib\tvram_free_bytes\tsys_mem_bytes\tgart_used_bytes\teviction_wait\tgpu_util_pct\n")
    while True:
        now = time.monotonic()
        elapsed = now - t0

        if elapsed >= next_sample:
            rss_kib = sample_rss_kib(pid)
            amd = sample_amd_ioaccel()
            if "vramUsedBytes" in amd:
                v_key = "vramUsedBytes"
                v_used = amd["vramUsedBytes"]
            elif "inUseVidMemoryBytes" in amd:
                v_key = "inUseVidMemoryBytes"
                v_used = amd["inUseVidMemoryBytes"]
            else:
                v_key = "none"
                v_used = 0
            v_free = amd.get("vramFreeBytes", 0)
            sys_b = amd.get("inUseSysMemoryBytes", 0)
            gart_b = amd.get("gartUsedBytes", 0)
            evict_w = amd.get("vramEvictionWaitTime", 0)
            gpu_u = amd.get("Device Utilization %", 0)

            if v_key != "none":
                vram_metric_key = v_key
            if rss_kib > peak_rss_kib:
                peak_rss_kib = rss_kib
            if v_used > peak_vram_bytes:
                peak_vram_bytes = v_used
            if "vramFreeBytes" in amd and (min_vram_free_bytes is None or v_free < min_vram_free_bytes):
                min_vram_free_bytes = v_free
            if sys_b > peak_sys_bytes:
                peak_sys_bytes = sys_b
            if gart_b > peak_gart_bytes:
                peak_gart_bytes = gart_b
            if gpu_u > peak_gpu_util:
                peak_gpu_util = gpu_u
            if evict_w > max_evict_wait:
                max_evict_wait = evict_w

            sample_count += 1
            sf.write(
                f"{elapsed:.2f}\t{rss_kib}\t{rss_kib / 1024.0:.2f}\t{v_key}\t"
                f"{v_used}\t{v_used / 1048576.0:.2f}\t{v_free}\t{sys_b}\t{gart_b}\t{evict_w}\t{gpu_u}\n"
            )
            sf.flush()
            next_sample = elapsed + sample_interval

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
print(f"SAMPLE_COUNT={sample_count}")
print(f"PEAK_RSS_KIB={peak_rss_kib}")
print(f"VRAM_METRIC_KEY={vram_metric_key}")
print(f"PEAK_VRAM_BYTES={peak_vram_bytes}")
print(f"MIN_VRAM_FREE_BYTES={min_vram_free_bytes if min_vram_free_bytes is not None else 0}")
print(f"PEAK_SYS_BYTES={peak_sys_bytes}")
print(f"PEAK_GART_BYTES={peak_gart_bytes}")
print(f"PEAK_GPU_UTIL_PCT={peak_gpu_util}")
print(f"MAX_VRAM_EVICTION_WAIT={max_evict_wait}")
PY
)"

    while IFS= read -r line; do
        [[ -n "$line" ]] && echo "$line" >> "$timing_file"
    done <<< "$monitor_out"

    local early_exit=0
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

    local archive_bytes=0
    if [[ -f "$METAL_ARCHIVE" ]]; then
        archive_bytes="$(wc -c < "$METAL_ARCHIVE" | tr -d ' ')"
    fi

    {
        echo "MAP=$map"
        echo "SIGTERM_EXIT=$sigterm_exit"
        echo "DURATION=$DURATION"
        echo "SAMPLE_INTERVAL=$SAMPLE_INTERVAL"
        echo "RES_SCALE=$RES_SCALE"
        echo "RESOLUTION=${RESOLUTION:-native}"
        echo "EXPECTED_RES=$EXPECTED_RES"
        echo "HEADLESS=$HEADLESS"
        echo "PIPELINE_CACHE=$PIPELINE_CACHE"
        echo "BASELINE_VRAM_KEY=$base_key"
        echo "BASELINE_VRAM_BYTES=$base_used"
        echo "BASELINE_VRAM_FREE_BYTES=$base_free"
        echo "METAL_ARCHIVE_BYTES=$archive_bytes"
    } >> "$timing_file"

    echo "SIGTERM_EXIT=$sigterm_exit METAL_ARCHIVE_BYTES=$archive_bytes"
}

analyze_map() {
    local map="$1"
    local map_dir="$OUT_DIR/$map"
    local log_file="$map_dir/boot.log"
    local timing_file="$map_dir/timing.env"
    local samples_file="$map_dir/vram_samples.tsv"
    local summary_file="$map_dir/summary.json"

    python3 - "$map" "$map_dir" "$log_file" "$timing_file" "$samples_file" "$summary_file" "$EXPECTED_RES" "$VRAM_BUDGET_MIB" "$ANALYZE_ONLY" << 'PY'
import glob
import json
import operator
import os
import re
import sys

map_name = sys.argv[1]
map_dir = sys.argv[2]
log_file = sys.argv[3]
timing_file = sys.argv[4]
samples_file = sys.argv[5]
summary_file = sys.argv[6]
expected_res = sys.argv[7]
vram_budget_mib = float(sys.argv[8])
analyze_only = sys.argv[9] == "1"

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
        raise ValueError(f"Truncated payload in {path}: got {len(payload)}, expected {expected}")
    return w, h, maxval, payload


def frame_stats(data, w, h, sample_cap=65536):
    n_pix = w * h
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
    return {
        "rgb_min": rgb_min,
        "rgb_max": rgb_max,
        "nz_count": nz_count,
        "nz_pct": nz_pct,
        "mean_lum": mean_lum,
        "uniq_colors": uniq_colors,
        "uniq_stride": stride,
    }


frames = sorted(glob.glob(os.path.join(map_dir, "frame_*.ppm")))
total_files = len(frames)
complete_entries = []
truncated_frames = 0
nonzero_frames = 0
resolutions_seen = []
first_nonzero_on_disk = None
last_nonzero_path = None
zero_cache = {}

print(f"\n--- [{map_name}] PPM Frame Analysis ({total_files} files in {map_dir}) ---")

for fp in frames:
    name = os.path.basename(fp)
    try:
        w, h, maxval, data = read_ppm_p6(fp)
    except ValueError as exc:
        truncated_frames += 1
        print(f"  {name}: SKIPPED ({exc})")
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
        last_nonzero_path = fp
        if first_nonzero_on_disk is None and name != "frame_0000.ppm":
            first_nonzero_on_disk = name

    complete_entries.append((fp, name, w, h, maxval, is_nz))

complete_frames = len(complete_entries)
rendered_res = ",".join(resolutions_seen) if resolutions_seen else "none"
res_verified = (len(resolutions_seen) == 1 and resolutions_seen[0] == expected_res)

last_frame_stats = None
if complete_frames > 0:
    sample_indices = sorted({0, complete_frames // 2, complete_frames - 1})
    for idx in sample_indices:
        fp, name, w, h, maxval, is_nz = complete_entries[idx]
        if not is_nz:
            print(f"  {name}: {w}x{h} nonzero=0/{w*h} (0.00%) mean_lum=0.00")
            if idx == complete_frames - 1:
                last_frame_stats = {"name": name, "nz_pct": 0.0, "mean_lum": 0.0, "uniq_colors": 1}
        else:
            _, _, _, data = read_ppm_p6(fp)
            st = frame_stats(data, w, h)
            print(
                f"  {name}: {w}x{h} min={st['rgb_min']} max={st['rgb_max']} "
                f"nonzero={st['nz_count']}/{w*h} ({st['nz_pct']:.2f}%) "
                f"unique=~{st['uniq_colors']} mean_lum={st['mean_lum']:.2f}"
            )
            if idx == complete_frames - 1:
                last_frame_stats = {"name": name, **st}

if last_nonzero_path and (not last_frame_stats or last_frame_stats.get("name") != os.path.basename(last_nonzero_path)):
    lw, lh, _, ldata = read_ppm_p6(last_nonzero_path)
    lst = frame_stats(ldata, lw, lh)
    print(
        f"  (last nonzero) {os.path.basename(last_nonzero_path)}: {lw}x{lh} "
        f"nonzero={lst['nz_pct']:.2f}% unique=~{lst['uniq_colors']} mean_lum={lst['mean_lum']:.2f}"
    )

# Telemetry summary from samples_file (or timing.env fallback)
samples = []
if os.path.isfile(samples_file):
    with open(samples_file, "r", encoding="utf-8", errors="replace") as sf:
        header = sf.readline()
        for line in sf:
            parts = line.rstrip("\n").split("\t")
            if len(parts) >= 11:
                samples.append({
                    "elapsed_s": float(parts[0]),
                    "rss_kib": int(parts[1]),
                    "rss_mib": float(parts[2]),
                    "vram_key": parts[3],
                    "vram_used_bytes": int(parts[4]),
                    "vram_used_mib": float(parts[5]),
                    "vram_free_bytes": int(parts[6]),
                    "sys_mem_bytes": int(parts[7]),
                    "gart_used_bytes": int(parts[8]),
                    "eviction_wait": int(parts[9]),
                    "gpu_util_pct": int(parts[10]),
                })

peak_rss_kib = max((s["rss_kib"] for s in samples), default=int(timing.get("PEAK_RSS_KIB", 0)))
peak_rss_mib = peak_rss_kib / 1024.0
peak_vram_bytes = max((s["vram_used_bytes"] for s in samples), default=int(timing.get("PEAK_VRAM_BYTES", 0)))
peak_vram_mib = peak_vram_bytes / 1048576.0
base_vram_bytes = int(timing.get("BASELINE_VRAM_BYTES", 0))
base_vram_mib = base_vram_bytes / 1048576.0
delta_vram_bytes = max(0, peak_vram_bytes - base_vram_bytes) if peak_vram_bytes > 0 else 0
delta_vram_mib = delta_vram_bytes / 1048576.0
min_vram_free_bytes = min((s["vram_free_bytes"] for s in samples if s["vram_free_bytes"] > 0), default=int(timing.get("MIN_VRAM_FREE_BYTES", 0)))
min_vram_free_mib = min_vram_free_bytes / 1048576.0
peak_gart_mib = max((s["gart_used_bytes"] for s in samples), default=int(timing.get("PEAK_GART_BYTES", 0))) / 1048576.0
max_evict_wait = max((s["eviction_wait"] for s in samples), default=int(timing.get("MAX_VRAM_EVICTION_WAIT", 0)))
vram_pct_budget = (100.0 * peak_vram_mib / vram_budget_mib) if vram_budget_mib > 0 else 0.0
vram_metric_key = timing.get("VRAM_METRIC_KEY", samples[0]["vram_key"] if samples else "none")

if not os.path.isfile(log_file):
    print(f"FAIL [{map_name}]: missing boot log {log_file}", file=sys.stderr)
    sys.exit(1)

with open(log_file, "r", encoding="utf-8", errors="replace") as f:
    log_text = f.read()

patterns = [
    ("out_of_memory", r"(out[- ]of[- ]memory|insufficient memory|cannot allocate|allocation failed)"),
    ("newTextureWithDescriptor", r"newTextureWithDescriptor"),
    ("newBufferWithLength", r"newBufferWithLength"),
    ("XPC_ERROR", r"XPC_ERROR"),
    ("SIGSEGV", r"SIGSEGV"),
    ("SIGILL", r"SIGILL"),
    ("SIGABRT", r"SIGABRT"),
    ("called inside render pass", r"called inside render pass"),
    ("occlusion", r"occlusion"),
    ("failed", r"failed"),
]
log_counts = {}
for label, pat in patterns:
    log_counts[label] = len(re.findall(pat, log_text, flags=re.IGNORECASE))

sigterm_exit = timing.get("SIGTERM_EXIT", "unknown")
first_nz_frame = timing.get("FIRST_NONZERO_FRAME") or (first_nonzero_on_disk or "none")
first_nz_latency = timing.get("FIRST_NONZERO_LATENCY_S", "NA")

print(f"\n--- [{map_name}] Memory & Health Summary ---")
print(f"  COMPLETE_FRAMES={complete_frames} (truncated={truncated_frames}) NONZERO_FRAMES={nonzero_frames}/{complete_frames}")
print(f"  RENDERED_RES={rendered_res} EXPECTED_RES={expected_res} RES_VERIFIED={int(res_verified)}")
print(f"  FIRST_NONZERO_FRAME={first_nz_frame} FIRST_NONZERO_LATENCY_S={first_nz_latency}")
print(f"  SAMPLES={len(samples)} PEAK_RSS={peak_rss_kib} KiB ({peak_rss_mib:.2f} MiB)")
print(
    f"  AMD_VRAM ({vram_metric_key}): baseline={base_vram_mib:.2f} MiB, "
    f"peak={peak_vram_mib:.2f} MiB ({peak_vram_bytes} B, {vram_pct_budget:.2f}% of {vram_budget_mib:.0f} MiB budget), "
    f"delta=+{delta_vram_mib:.2f} MiB, min_free={min_vram_free_mib:.2f} MiB"
)
print(f"  PEAK_GART={peak_gart_mib:.2f} MiB MAX_VRAM_EVICTION_WAIT={max_evict_wait} SIGTERM_EXIT={sigterm_exit}")
print(
    "  LOG_COUNTS: "
    + ", ".join(f"{k}={log_counts[k]}" for k, _ in patterns)
)

summary = {
    "map": map_name,
    "out_dir": map_dir,
    "complete_frames": complete_frames,
    "truncated_frames": truncated_frames,
    "nonzero_frames": nonzero_frames,
    "rendered_res": rendered_res,
    "expected_res": expected_res,
    "res_verified": res_verified,
    "first_nonzero_frame": first_nz_frame,
    "first_nonzero_latency_s": first_nz_latency,
    "last_nonzero_frame": os.path.basename(last_nonzero_path) if last_nonzero_path else "none",
    "sigterm_exit": sigterm_exit,
    "sample_count": len(samples),
    "peak_rss_kib": peak_rss_kib,
    "peak_rss_mib": round(peak_rss_mib, 2),
    "vram_metric_key": vram_metric_key,
    "baseline_vram_bytes": base_vram_bytes,
    "baseline_vram_mib": round(base_vram_mib, 2),
    "peak_vram_bytes": peak_vram_bytes,
    "peak_vram_mib": round(peak_vram_mib, 2),
    "delta_vram_mib": round(delta_vram_mib, 2),
    "min_vram_free_bytes": min_vram_free_bytes,
    "min_vram_free_mib": round(min_vram_free_mib, 2),
    "vram_budget_mib": vram_budget_mib,
    "vram_pct_of_budget": round(vram_pct_budget, 2),
    "peak_gart_mib": round(peak_gart_mib, 2),
    "max_vram_eviction_wait": max_evict_wait,
    "metal_archive_bytes": int(timing.get("METAL_ARCHIVE_BYTES", 0)),
    "final_frame": last_frame_stats,
    "log_counts": log_counts,
}
with open(summary_file, "w", encoding="utf-8") as f:
    json.dump(summary, f, indent=2)

ok = True
if complete_frames < 1 or nonzero_frames < 1:
    print(f"FAIL [{map_name}]: no complete nonzero frames", file=sys.stderr)
    ok = False
if not res_verified:
    print(f"FAIL [{map_name}]: rendered_res '{rendered_res}' != '{expected_res}'", file=sys.stderr)
    ok = False
if peak_vram_mib > vram_budget_mib:
    print(f"FAIL [{map_name}]: peak VRAM {peak_vram_mib:.2f} MiB exceeded {vram_budget_mib:.0f} MiB budget", file=sys.stderr)
    ok = False

fatal_keys = (
    "out_of_memory",
    "newTextureWithDescriptor",
    "newBufferWithLength",
    "XPC_ERROR",
    "SIGSEGV",
    "SIGILL",
    "SIGABRT",
    "called inside render pass",
)
fatal_nonzero = {k: log_counts[k] for k in fatal_keys if log_counts[k] > 0}
if fatal_nonzero:
    print(f"FAIL [{map_name}]: fatal/OOM log entries detected: {fatal_nonzero}", file=sys.stderr)
    ok = False

if not analyze_only and sigterm_exit != "clean":
    print(f"FAIL [{map_name}]: expected SIGTERM_EXIT=clean, got '{sigterm_exit}'", file=sys.stderr)
    ok = False

sys.exit(0 if ok else 1)
PY
}

if [[ "$ANALYZE_ONLY" == "1" ]]; then
    if [[ ! -d "$OUT_DIR" ]]; then
        echo "ERROR: capture directory not found: $OUT_DIR" >&2
        exit 2
    fi
    echo "=== Cycle 16 4GB VRAM Stress Analysis (Analyze Only) ==="
    overall_rc=0
    for map in $MAPS; do
        analyze_map "$map" || overall_rc=1
    done
    exit "$overall_rc"
fi

check_runtime_inputs

if [[ "$CLEAN_HOME" == "1" ]]; then
    rm -rf "$HOME_DIR"
fi

overall_rc=0
for map in $MAPS; do
    run_map_stress "$map"
    analyze_map "$map" || overall_rc=1
done

python3 - "$OUT_DIR" "$MAPS" "$VRAM_BUDGET_MIB" << 'PY'
import json
import os
import sys

out_dir = sys.argv[1]
maps = sys.argv[2].split()
budget_mib = float(sys.argv[3])
summaries = []
for m in maps:
    p = os.path.join(out_dir, m, "summary.json")
    if os.path.isfile(p):
        with open(p, "r", encoding="utf-8") as f:
            summaries.append(json.load(f))

combined = {
    "vram_budget_mib": budget_mib,
    "maps": summaries,
    "overall_peak_rss_mib": max((s["peak_rss_mib"] for s in summaries), default=0.0),
    "overall_peak_vram_mib": max((s["peak_vram_mib"] for s in summaries), default=0.0),
}
with open(os.path.join(out_dir, "summary.json"), "w", encoding="utf-8") as f:
    json.dump(combined, f, indent=2)

print("\n========================================================================")
print("=== Cycle 16 4GB VRAM Stress Overall Summary ===")
for s in summaries:
    print(
        f"  {s['map']}: frames={s['nonzero_frames']}/{s['complete_frames']} ({s['rendered_res']}), "
        f"peak_rss={s['peak_rss_mib']:.2f} MiB, "
        f"peak_vram={s['peak_vram_mib']:.2f}/{budget_mib:.0f} MiB ({s['vram_pct_of_budget']:.2f}%), "
        f"delta=+{s['delta_vram_mib']:.2f} MiB, "
        f"oom={s['log_counts']['out_of_memory']}, "
        f"tex_fail={s['log_counts']['newTextureWithDescriptor']}, "
        f"buf_fail={s['log_counts']['newBufferWithLength']}, "
        f"xpc={s['log_counts']['XPC_ERROR']}, "
        f"sigsegv={s['log_counts']['SIGSEGV']}, "
        f"sigill={s['log_counts']['SIGILL']}"
    )
PY

if [[ "$overall_rc" -eq 0 ]]; then
    echo "PASS: Cycle 16 4GB VRAM Stress Test passed across [$MAPS] at $EXPECTED_RES"
else
    echo "FAIL: Cycle 16 4GB VRAM Stress Test failed" >&2
fi
exit "$overall_rc"
