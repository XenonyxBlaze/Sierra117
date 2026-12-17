#!/usr/bin/env bash
set -euo pipefail

ANALYZE_ONLY="${ANALYZE_ONLY:-0}"
RUN_MP=1
RUN_CAMPAIGN=1

usage() {
    cat << 'USAGE'
Usage: tests/run_longrun_c17.sh [OPTIONS]

Cycle 17 sustained 90s long-run stability verification (2304x1280 / RES_SCALE=2)
across both un-probed natural-boot gameplay flows:
  1. Custom Games MP: mainmenu -> CUSTOM GAMES -> Slayer on Last Resort (zanzibar.map)
  2. Campaign:        mainmenu -> CAMPAIGN -> Arrival (005_intro.map)

Options:
  --analyze-only      Skip running halo3; analyze existing OUT_ROOT captures
  --mp-only           Run/analyze only Custom Games (zanzibar.map)
  --campaign-only     Run/analyze only Campaign (005_intro.map)
  -h, --help          Show this help message

Environment variables:
  DURATION            Capture duration in seconds per scenario (default: 90)
  DUMP_EVERY          Frame dump stride (default: 10)
  RES_SCALE           Internal resolution scale 1..3 (default: 2 -> 2304x1280)
  RESOLUTION          Optional custom WxH (e.g. 1920x1080; overrides RES_SCALE to 1x)
  HEADLESS            1 = offscreen headless (default), 0 = windowed Cocoa CAMetalLayer
  PIPELINE_CACHE      1 = enable MTLBinaryArchive (default), 0 = disable
  CLEAN_HOME          1 = wipe each scenario's HOME_DIR before launch (default: 0)
  MACOS_ROOT          Repo root holding build/ & local/disc (auto-detected)
  BIN                 Path to halo3 binary (default: $MACOS_ROOT/build/halo3)
  DISC                Path to Halo 3 disc directory (default: $MACOS_ROOT/local/disc)
  SHADER_PACK         Optional .pack override (default: unset -> halo3 auto-discovers)
  SHADER_PACK_MSL     Optional .h3msl override (default: unset -> halo3 auto-discovers)
  OUT_ROOT            Parent output directory (default: $MACOS_ROOT/build/frames_c17_longrun)
  MP_OUT_DIR          MP output directory (default: $OUT_ROOT/mp_zanzibar)
  CAMPAIGN_OUT_DIR    Campaign output directory (default: $OUT_ROOT/campaign_005_intro)
  MP_HOME_DIR         Isolated MP HOME (default: $MACOS_ROOT/build/tmp_c17_longrun_mp_home)
  MP_METAL_ARCHIVE    MP HALO3_METAL_ARCHIVE (default: $MP_HOME_DIR/longrun_mp.metallib)
  CAMPAIGN_HOME_DIR   Isolated Campaign HOME (default: $MACOS_ROOT/build/tmp_c17_longrun_campaign_home)
  CAMPAIGN_METAL_ARCHIVE Campaign HALO3_METAL_ARCHIVE (default: $CAMPAIGN_HOME_DIR/longrun_campaign.metallib)
  SKIP_INTRO          1 = HALO3_SKIP_INTRO=1 (default: 1)
  MP_INPUT_SCRIPT     Override MP HALO3_INPUT_SCRIPT
  CAMPAIGN_INPUT_SCRIPT Override Campaign HALO3_INPUT_SCRIPT
  EXTRA_ENV           Additional whitespace-separated KEY=VAL env overrides
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --analyze-only)
            ANALYZE_ONLY=1
            shift
            ;;
        --mp-only)
            RUN_MP=1
            RUN_CAMPAIGN=0
            shift
            ;;
        --campaign-only)
            RUN_MP=0
            RUN_CAMPAIGN=1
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

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
if [[ -z "${MACOS_ROOT:-}" ]]; then
    if [[ -x "$PWD/build/halo3" && -d "$PWD/local/disc" ]]; then
        MACOS_ROOT="$PWD"
    elif [[ -x "$REPO_ROOT/build/halo3" && -d "$REPO_ROOT/local/disc" ]]; then
        MACOS_ROOT="$REPO_ROOT"
    else
        MACOS_ROOT="/Users/ibm/projects/halo3/halo-3-macos"
    fi
fi

DURATION="${DURATION:-90}"
DUMP_EVERY="${DUMP_EVERY:-10}"
RES_SCALE="${RES_SCALE:-2}"
RESOLUTION="${RESOLUTION:-}"
HEADLESS="${HEADLESS:-1}"
PIPELINE_CACHE="${PIPELINE_CACHE:-1}"
CLEAN_HOME="${CLEAN_HOME:-0}"
BIN="${BIN:-$MACOS_ROOT/build/halo3}"
DISC="${DISC:-$MACOS_ROOT/local/disc}"
SHADER_PACK="${SHADER_PACK:-}"
SHADER_PACK_MSL="${SHADER_PACK_MSL:-}"
SKIP_INTRO="${SKIP_INTRO:-1}"
EXTRA_ENV="${EXTRA_ENV:-}"

OUT_ROOT="${OUT_ROOT:-$MACOS_ROOT/build/frames_c17_longrun}"
MP_OUT_DIR="${MP_OUT_DIR:-$OUT_ROOT/mp_zanzibar}"
CAMPAIGN_OUT_DIR="${CAMPAIGN_OUT_DIR:-$OUT_ROOT/campaign_005_intro}"
MP_HOME_DIR="${MP_HOME_DIR:-$MACOS_ROOT/build/tmp_c17_longrun_mp_home}"
MP_METAL_ARCHIVE="${MP_METAL_ARCHIVE:-$MP_HOME_DIR/longrun_mp.metallib}"
CAMPAIGN_HOME_DIR="${CAMPAIGN_HOME_DIR:-$MACOS_ROOT/build/tmp_c17_longrun_campaign_home}"
CAMPAIGN_METAL_ARCHIVE="${CAMPAIGN_METAL_ARCHIVE:-$CAMPAIGN_HOME_DIR/longrun_campaign.metallib}"

MP_INPUT_SCRIPT="${MP_INPUT_SCRIPT:-18000:down:80,19500:down:80,21000:down:80,23000:space:100,32000:space:150,38000:space:150}"
CAMPAIGN_INPUT_SCRIPT="${CAMPAIGN_INPUT_SCRIPT:-18000:down:80,20000:space:100,24000:space:100,45000:space:100,50000:space:100}"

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

DISCOVERED_PACK=""
DISCOVERED_MSL=""

verify_runtime_inputs() {
    if [[ ! -x "$BIN" ]]; then
        echo "ERROR: binary not found or not executable: $BIN" >&2
        exit 2
    fi
    if [[ ! -d "$DISC" ]]; then
        echo "ERROR: disc directory not found: $DISC" >&2
        exit 2
    fi

    if [[ -n "$SHADER_PACK" ]]; then
        if [[ ! -f "$SHADER_PACK" ]]; then
            echo "ERROR: SHADER_PACK not found: $SHADER_PACK" >&2
            exit 2
        fi
        DISCOVERED_PACK="$SHADER_PACK"
    else
        local cand
        for cand in \
            "$MACOS_ROOT/build/shader-sweep-all/halo3_shaders.pack" \
            "$MACOS_ROOT/build/halo3_shaders.pack" \
            "$MACOS_ROOT/build/shader-sweep/mainmenu.pack"
        do
            if [[ -f "$cand" ]]; then
                DISCOVERED_PACK="$cand"
                break
            fi
        done
    fi

    if [[ -n "$SHADER_PACK_MSL" ]]; then
        if [[ ! -f "$SHADER_PACK_MSL" ]]; then
            echo "ERROR: SHADER_PACK_MSL not found: $SHADER_PACK_MSL" >&2
            exit 2
        fi
        DISCOVERED_MSL="$SHADER_PACK_MSL"
    else
        local cand
        for cand in \
            "$MACOS_ROOT/build/shader-sweep-all/halo3_shaders.h3msl" \
            "$MACOS_ROOT/build/halo3_shaders.h3msl" \
            "$MACOS_ROOT/build/shader-sweep/mainmenu.h3msl"
        do
            if [[ -f "$cand" ]]; then
                DISCOVERED_MSL="$cand"
                break
            fi
        done
    fi

    if [[ -z "$DISCOVERED_PACK" || -z "$DISCOVERED_MSL" ]]; then
        echo "ERROR: unified shader pack halo3_shaders.{pack,h3msl} not found under $MACOS_ROOT/build" >&2
        exit 2
    fi
}

run_capture() {
    local scenario="$1"
    local home_dir="$2"
    local metal_archive="$3"
    local out_dir="$4"
    local input_script="$5"

    local log_file="$out_dir/boot.log"
    local timing_file="$out_dir/timing.env"

    if [[ "$CLEAN_HOME" == "1" ]]; then
        rm -rf "$home_dir"
    fi
    mkdir -p "$home_dir"
    rm -f "$home_dir/Library/Application Support/halo3/cache0/preferences.dat" \
          "$home_dir/Library/Application Support/halo3/console.lock"

    mkdir -p "$out_dir"
    rm -f "$out_dir"/frame_*.ppm "$out_dir"/boot.log "$out_dir"/timing.env "$out_dir"/summary.json

    unset HALO3_PROBE_MAP HALO3_PROBE_INSERTION || true

    local env_args=(
        "HOME=$home_dir"
        "HALO3_RENDERER=metal"
        "HALO3_VULKAN=1"
        "HALO3_DISC=$DISC"
        "HALO3_KBM_TRACE=1"
        "HALO3_INPUT_SCRIPT=$input_script"
        "HALO3_DUMP_FRAMES=$out_dir"
        "HALO3_DUMP_EVERY=$DUMP_EVERY"
        "HALO3_PIPELINE_CACHE=$PIPELINE_CACHE"
    )

    if [[ -n "$SHADER_PACK" ]]; then
        env_args+=("HALO3_SHADER_PACK=$SHADER_PACK")
    fi
    if [[ -n "$SHADER_PACK_MSL" ]]; then
        env_args+=("HALO3_SHADER_PACK_MSL=$SHADER_PACK_MSL")
    fi
    if [[ "$PIPELINE_CACHE" != "0" && -n "$metal_archive" ]]; then
        env_args+=("HALO3_METAL_ARCHIVE=$metal_archive")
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

    if [[ -n "$EXTRA_ENV" ]]; then
        local extra_tokens=()
        read -r -a extra_tokens <<< "$EXTRA_ENV"
        for tok in "${extra_tokens[@]}"; do
            [[ -n "$tok" ]] && env_args+=("$tok")
        done
    fi

    echo "=== Cycle 17 Long-Run ($scenario) ==="
    echo "BIN=$BIN DISC=$DISC OUT_DIR=$out_dir"
    echo "HOME=$home_dir METAL_ARCHIVE=${metal_archive:-disabled}"
    echo "DURATION=${DURATION}s DUMP_EVERY=$DUMP_EVERY HEADLESS=$HEADLESS PIPELINE_CACHE=$PIPELINE_CACHE EXPECTED_RES=$EXPECTED_RES"
    echo "HALO3_INPUT_SCRIPT=$input_script"

    (
        cd "$MACOS_ROOT"
        env -u HALO3_PROBE_MAP -u HALO3_PROBE_INSERTION -u HALO3_SHADER_PACK -u HALO3_SHADER_PACK_MSL \
            "${env_args[@]}" "$BIN" > "$log_file" 2>&1
    ) &
    local pid=$!

    local early_exit=0
    local monitor_out
    monitor_out="$(python3 - "$pid" "$out_dir" "$DURATION" << 'PY'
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
in_game_ts = ""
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


log_path = os.path.join(out_dir, "boot.log")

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

    if not in_game_ts and os.path.isfile(log_path):
        try:
            with open(log_path, "r", encoding="utf-8", errors="replace") as lf:
                txt = lf.read()
            if "life cycle: start game -> in game" in txt or "life cycle: pre-game lobby -> in-game" in txt:
                in_game_ts = f"{elapsed:.3f}"
        except OSError:
            pass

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
print(f"IN_GAME_WALL_S={in_game_ts or 'NA'}")
if in_game_ts:
    post_spawn = max(0.0, total_elapsed - float(in_game_ts))
    print(f"POST_SPAWN_S={post_spawn:.3f}")
else:
    print("POST_SPAWN_S=NA")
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
        echo "SCENARIO=$scenario"
        echo "SIGTERM_EXIT=$sigterm_exit"
        echo "DURATION=$DURATION"
        echo "RES_SCALE=$RES_SCALE"
        echo "RESOLUTION=${RESOLUTION:-native}"
        echo "EXPECTED_RES=$EXPECTED_RES"
        echo "HEADLESS=$HEADLESS"
        echo "PIPELINE_CACHE=$PIPELINE_CACHE"
    } >> "$timing_file"

    echo "[$scenario] SIGTERM_EXIT=$sigterm_exit"
}

analyze_capture() {
    local scenario="$1"
    local target_dir="$2"
    local expected_res="$3"
    local min_dpad_down="$4"
    local log_file="$target_dir/boot.log"
    local timing_file="$target_dir/timing.env"
    local summary_file="$target_dir/summary.json"

    python3 - "$scenario" "$target_dir" "$log_file" "$timing_file" "$expected_res" "$summary_file" "$ANALYZE_ONLY" "$min_dpad_down" << 'PY'
import glob
import json
import operator
import os
import re
import sys

scenario = sys.argv[1]
out_dir = sys.argv[2]
log_file = sys.argv[3]
timing_file = sys.argv[4]
expected_res = sys.argv[5]
summary_file = sys.argv[6]
analyze_only = sys.argv[7] == "1"
min_dpad_down = int(sys.argv[8])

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


def sample_delta_pct(a, b, w, h, stride=8, thresh=16):
    total = 0
    changed = 0
    row_bytes = w * 3
    for y in range(0, h, stride):
        off = y * row_bytes
        for x in range(0, w, stride):
            idx = off + x * 3
            total += 1
            if (
                abs(a[idx] - b[idx]) > thresh
                or abs(a[idx + 1] - b[idx + 1]) > thresh
                or abs(a[idx + 2] - b[idx + 2]) > thresh
            ):
                changed += 1
    return (100.0 * changed / total) if total else 0.0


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


frames = sorted(glob.glob(os.path.join(out_dir, "frame_*.ppm")))
total_files = len(frames)
complete_entries = []
truncated_frames = 0
nonzero_frames = 0
resolutions_seen = []
first_nonzero_on_disk = None
zero_cache = {}
step_deltas = []

print(f"\n--- [{scenario}] PPM Frame Analysis ({total_files} files in {out_dir}) ---")

prev_sample = None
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
        if first_nonzero_on_disk is None and name != "frame_0000.ppm":
            first_nonzero_on_disk = name

    if prev_sample is not None and prev_sample[1] == w and prev_sample[2] == h:
        delta = sample_delta_pct(prev_sample[3], data, w, h, stride=8, thresh=16)
        step_deltas.append((prev_sample[0], name, delta))
    prev_sample = (name, w, h, data)
    complete_entries.append((fp, name, w, h, maxval, is_nz))

complete_frames = len(complete_entries)
tail_entries = complete_entries[-5:] if complete_frames >= 5 else complete_entries
tail_nonzero = sum(1 for entry in tail_entries if entry[5])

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
    name_to_idx = {entry[1]: i for i, entry in enumerate(complete_entries)}
    for _, dst_name, delta in sorted(step_deltas, key=lambda x: x[2], reverse=True)[:6]:
        if delta >= 15.0 and dst_name in name_to_idx:
            idx_set.add(name_to_idx[dst_name])
    detailed_indices = sorted(idx_set)

last_frame_stats = None
for idx in detailed_indices:
    fp, name, w, h, maxval, is_nz = complete_entries[idx]
    n_pix = w * h
    if not is_nz:
        print(
            f"  {name}: {w}x{h} maxval={maxval} min=(0,0,0) max=(0,0,0) "
            f"nonzero=0/{n_pix} (0.00%) unique=1 mean_lum=0.00"
        )
        if idx == complete_frames - 1:
            last_frame_stats = {"nz_pct": 0.0, "mean_lum": 0.0, "uniq_colors": 1}
        continue
    _, _, _, data = read_ppm_p6(fp)
    st = frame_stats(data, w, h)
    uniq_tag = f"~{st['uniq_colors']}(sampled 1/{st['uniq_stride']})" if st["uniq_stride"] > 1 else f"{st['uniq_colors']}"
    print(
        f"  {name}: {w}x{h} maxval={maxval} min={st['rgb_min']} max={st['rgb_max']} "
        f"nonzero={st['nz_count']}/{n_pix} ({st['nz_pct']:.2f}%) "
        f"unique={uniq_tag} mean_lum={st['mean_lum']:.2f}"
    )
    if idx == complete_frames - 1:
        last_frame_stats = st

major_transitions = [(src, dst, d) for (src, dst, d) in step_deltas if d >= 15.0]
print(f"\n--- [{scenario}] Visual Transition Spikes (>= 15%) ---")
for src, dst, d in major_transitions:
    print(f"  {src} -> {dst}: {d:.2f}% sampled pixels changed")

rendered_res = ",".join(resolutions_seen) if resolutions_seen else "none"
res_verified = (len(resolutions_seen) == 1 and resolutions_seen[0] == expected_res)
first_nz_frame = timing.get("FIRST_NONZERO_FRAME") or (first_nonzero_on_disk or "none")
first_nz_latency = timing.get("FIRST_NONZERO_LATENCY_S", "NA")
elapsed_s = timing.get("ELAPSED_S", "NA")
in_game_wall_s = timing.get("IN_GAME_WALL_S", "NA")
post_spawn_s = timing.get("POST_SPAWN_S", "NA")
sigterm_exit = timing.get("SIGTERM_EXIT", "unknown")

print(f"\nCOMPLETE_FRAMES={complete_frames} (truncated={truncated_frames})")
print(f"NONZERO_FRAMES={nonzero_frames}/{complete_frames} (tail_nonzero={tail_nonzero}/{len(tail_entries)})")
print(f"RENDERED_RES={rendered_res} EXPECTED_RES={expected_res} RES_VERIFIED={int(res_verified)}")
print(f"ELAPSED_S={elapsed_s} IN_GAME_WALL_S={in_game_wall_s} POST_SPAWN_S={post_spawn_s}")
print(f"SIGTERM_EXIT={sigterm_exit}")

if not os.path.isfile(log_file):
    print(f"FAIL [{scenario}]: missing boot log {log_file}", file=sys.stderr)
    sys.exit(1)

with open(log_file, "r", encoding="utf-8", errors="replace") as f:
    log_text = f.read()

lines = log_text.splitlines()
dpad_down_hits = len(re.findall(r"controller \{[^}]*\b20\b", log_text))
accept_hits = len(re.findall(r"controller \{[^}]*\baccept\b", log_text))
has_pregame_lobby = "life cycle: none -> pre-game lobby" in log_text
has_start_game = "life cycle: pre-game lobby -> start game" in log_text
has_in_game = ("life cycle: start game -> in game" in log_text) or ("life cycle: pre-game lobby -> in-game" in log_text)
has_unified_pack = ("8341 translated shaders / 2896 modules" in log_text) or ("Xenos shader pack" in log_text)

patterns = [
    ("failed", r"\bfailed\b"),
    ("XPC_ERROR", r"\bXPC_ERROR\b"),
    ("occlusion", r"\bocclusion\b"),
    ("SIGILL", r"\bSIGILL\b"),
    ("SIGSEGV", r"\bSIGSEGV\b"),
    ("SIGABRT", r"\bSIGABRT\b"),
    ("called inside render pass", r"called inside render pass"),
    ("UNIMPL", r"\bUNIMPL\b"),
]
log_counts = {label: len(re.findall(pat, log_text, flags=re.IGNORECASE)) for label, pat in patterns}

print(f"\n--- [{scenario}] Boot Log Health ---")
for label, _ in patterns:
    print(f"  {label}: {log_counts[label]}")
print(f"  dpad_down_events={dpad_down_hits} accept_events={accept_hits} pregame={has_pregame_lobby} start={has_start_game} in_game={has_in_game}")

summary = {
    "scenario": scenario,
    "out_dir": out_dir,
    "elapsed_s": elapsed_s,
    "in_game_wall_s": in_game_wall_s,
    "post_spawn_s": post_spawn_s,
    "complete_frames": complete_frames,
    "truncated_frames": truncated_frames,
    "nonzero_frames": nonzero_frames,
    "tail_nonzero": tail_nonzero,
    "tail_checked": len(tail_entries),
    "rendered_res": rendered_res,
    "expected_res": expected_res,
    "res_verified": res_verified,
    "first_nonzero_frame": first_nz_frame,
    "first_nonzero_latency_s": first_nz_latency,
    "sigterm_exit": sigterm_exit,
    "milestones": {
        "unified_shader_pack": has_unified_pack,
        "dpad_down_events": dpad_down_hits,
        "accept_events": accept_hits,
        "lifecycle_pregame_lobby": has_pregame_lobby,
        "lifecycle_start_game": has_start_game,
        "lifecycle_in_game": has_in_game,
        "major_visual_transitions": len(major_transitions),
    },
    "final_frame": last_frame_stats,
    "log_counts": log_counts,
}
with open(summary_file, "w", encoding="utf-8") as f:
    json.dump(summary, f, indent=2)

ok = True
if complete_frames < 1 or nonzero_frames < 1 or tail_nonzero < len(tail_entries):
    print(
        f"FAIL [{scenario}]: insufficient nonzero frames "
        f"(complete={complete_frames}, nonzero={nonzero_frames}, tail={tail_nonzero}/{len(tail_entries)})",
        file=sys.stderr,
    )
    ok = False
if last_frame_stats is None or last_frame_stats.get("nz_pct", 0.0) <= 0.0:
    print(f"FAIL [{scenario}]: final frame is zeroed", file=sys.stderr)
    ok = False
if not res_verified:
    print(f"FAIL [{scenario}]: rendered resolution '{rendered_res}' != expected '{expected_res}'", file=sys.stderr)
    ok = False
if dpad_down_hits < min_dpad_down:
    print(f"FAIL [{scenario}]: expected >= {min_dpad_down} D-Pad down events, got {dpad_down_hits}", file=sys.stderr)
    ok = False
if not (has_pregame_lobby and has_start_game and has_in_game):
    print(
        f"FAIL [{scenario}]: missing lifecycle transitions "
        f"(pregame={has_pregame_lobby}, start={has_start_game}, in_game={has_in_game})",
        file=sys.stderr,
    )
    ok = False

fatal_keys = ("XPC_ERROR", "occlusion", "SIGILL", "SIGSEGV", "SIGABRT", "called inside render pass")
fatal_nonzero = {k: log_counts[k] for k in fatal_keys if log_counts[k] > 0}
if fatal_nonzero:
    print(f"FAIL [{scenario}]: fatal log entries observed: {fatal_nonzero}", file=sys.stderr)
    ok = False

if not analyze_only and sigterm_exit != "clean":
    print(f"FAIL [{scenario}]: expected SIGTERM_EXIT=clean, got '{sigterm_exit}'", file=sys.stderr)
    ok = False

if not ok:
    sys.exit(1)

print(f"\nPASS [{scenario}]: {elapsed_s}s run (post_spawn={post_spawn_s}s), {nonzero_frames}/{complete_frames} nonzero {expected_res} frames, SIGSEGV=0, XPC_ERROR=0, SIGTERM_EXIT={sigterm_exit}")
PY
}

if [[ "$ANALYZE_ONLY" == "0" ]]; then
    verify_runtime_inputs
fi

mkdir -p "$OUT_ROOT"

if [[ "$RUN_MP" == "1" ]]; then
    if [[ "$ANALYZE_ONLY" == "0" ]]; then
        run_capture "mp_zanzibar" "$MP_HOME_DIR" "$MP_METAL_ARCHIVE" "$MP_OUT_DIR" "$MP_INPUT_SCRIPT"
    fi
    analyze_capture "mp_zanzibar" "$MP_OUT_DIR" "$EXPECTED_RES" 3
fi

if [[ "$RUN_CAMPAIGN" == "1" ]]; then
    if [[ "$ANALYZE_ONLY" == "0" ]]; then
        run_capture "campaign_005_intro" "$CAMPAIGN_HOME_DIR" "$CAMPAIGN_METAL_ARCHIVE" "$CAMPAIGN_OUT_DIR" "$CAMPAIGN_INPUT_SCRIPT"
    fi
    analyze_capture "campaign_005_intro" "$CAMPAIGN_OUT_DIR" "$EXPECTED_RES" 1
fi

python3 - "$OUT_ROOT" "$MP_OUT_DIR" "$CAMPAIGN_OUT_DIR" "$RUN_MP" "$RUN_CAMPAIGN" << 'PY'
import json
import os
import sys

out_root, mp_dir, camp_dir, run_mp, run_camp = sys.argv[1:6]
combined = {"scenarios": {}}
for enabled, key, d in ((run_mp == "1", "mp_zanzibar", mp_dir), (run_camp == "1", "campaign_005_intro", camp_dir)):
    if enabled:
        p = os.path.join(d, "summary.json")
        if os.path.isfile(p):
            with open(p, "r", encoding="utf-8") as f:
                combined["scenarios"][key] = json.load(f)
with open(os.path.join(out_root, "summary.json"), "w", encoding="utf-8") as f:
    json.dump(combined, f, indent=2)
PY

echo ""
echo "PASS: Cycle 17 sustained DURATION=${DURATION}s verification succeeded for all requested scenarios."
