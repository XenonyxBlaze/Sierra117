#!/usr/bin/env bash
set -euo pipefail

ANALYZE_ONLY="${ANALYZE_ONLY:-0}"

usage() {
    cat << 'USAGE'
Usage: tests/run_mp_transition_c16.sh [OPTIONS]

End-to-end Cycle 16 Custom Games (MP) transition verification:
  mainmenu.map -> CUSTOM GAMES -> CUSTOM GAMES LOBBY -> START GAME -> default MP map
  (launches ./build/halo3 naturally WITHOUT HALO3_PROBE_MAP at 2304x1280 / RES_SCALE=2)

Options:
  --analyze-only      Skip running halo3; analyze existing OUT_DIR frames & boot.log
  -h, --help          Show this help message

Environment variables:
  DURATION            Capture duration in seconds (default: 65)
  DUMP_EVERY          Frame dump stride (default: 10)
  RES_SCALE           Internal resolution scale 1..3 (default: 2 -> 2304x1280)
  RESOLUTION          Optional custom WxH (e.g. 1920x1080; overrides RES_SCALE to 1x)
  HEADLESS            1 = offscreen headless (default), 0 = windowed Cocoa CAMetalLayer
  PIPELINE_CACHE      1 = enable MTLBinaryArchive (default), 0 = disable
  HOME_DIR            Isolated HOME (default: $PWD/build/tmp_c16_mp_home)
  METAL_ARCHIVE       HALO3_METAL_ARCHIVE path (default: $HOME_DIR/mp.metallib)
  CLEAN_HOME          1 = wipe HOME_DIR before launch (default: 0; always resets preferences.dat)
  OUT_DIR             Output directory (default: build/frames_c16_mp_transition)
  BIN                 Path to halo3 binary (default: ./build/halo3)
  DISC                Path to Halo 3 disc directory (default: local/disc)
  SHADER_PACK         Optional .pack override (default: unset -> halo3 auto-discovers halo3_shaders.pack)
  SHADER_PACK_MSL     Optional .h3msl override (default: unset -> halo3 auto-discovers halo3_shaders.h3msl)
  SKIP_INTRO          1 = HALO3_SKIP_INTRO=1 (default: 1)
  INPUT_SCRIPT        HALO3_INPUT_SCRIPT
                      (default: 18000:down:80,19500:down:80,21000:down:80,23000:space:100,32000:space:150,38000:space:150)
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

DURATION="${DURATION:-65}"
DUMP_EVERY="${DUMP_EVERY:-10}"
RES_SCALE="${RES_SCALE:-2}"
RESOLUTION="${RESOLUTION:-}"
HEADLESS="${HEADLESS:-1}"
PIPELINE_CACHE="${PIPELINE_CACHE:-1}"
HOME_DIR="${HOME_DIR:-$PWD/build/tmp_c16_mp_home}"
METAL_ARCHIVE="${METAL_ARCHIVE:-$HOME_DIR/mp.metallib}"
CLEAN_HOME="${CLEAN_HOME:-0}"
OUT_DIR="${OUT_DIR:-build/frames_c16_mp_transition}"
BIN="${BIN:-./build/halo3}"
DISC="${DISC:-local/disc}"
SHADER_PACK="${SHADER_PACK:-}"
SHADER_PACK_MSL="${SHADER_PACK_MSL:-}"
SKIP_INTRO="${SKIP_INTRO:-1}"
INPUT_SCRIPT="${INPUT_SCRIPT:-18000:down:80,19500:down:80,21000:down:80,23000:space:100,32000:space:150,38000:space:150}"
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
            "./build/shader-sweep-all/halo3_shaders.pack" \
            "$HOME_DIR/Library/Application Support/halo3/shaders/halo3_shaders.pack" \
            "./build/shader-sweep/mainmenu.pack"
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
            "./build/shader-sweep-all/halo3_shaders.h3msl" \
            "$HOME_DIR/Library/Application Support/halo3/shaders/halo3_shaders.h3msl" \
            "./build/shader-sweep/mainmenu.h3msl"
        do
            if [[ -f "$cand" ]]; then
                DISCOVERED_MSL="$cand"
                break
            fi
        done
    fi

    if [[ -z "$DISCOVERED_PACK" || -z "$DISCOVERED_MSL" ]]; then
        echo "ERROR: unified shader pack halo3_shaders.{pack,h3msl} not found for auto-discovery" >&2
        exit 2
    fi
}

run_capture() {
    local log_file="$OUT_DIR/boot.log"
    local timing_file="$OUT_DIR/timing.env"

    if [[ "$CLEAN_HOME" == "1" ]]; then
        rm -rf "$HOME_DIR"
    fi
    mkdir -p "$HOME_DIR"
    # Always reset preferences.dat so mainmenu deterministically starts on START SOLO GAME
    # (3 downs: START SOLO GAME -> CAMPAIGN -> MATCHMAKING -> CUSTOM GAMES).
    rm -f "$HOME_DIR/Library/Application Support/halo3/cache0/preferences.dat" \
          "$HOME_DIR/Library/Application Support/halo3/console.lock"

    mkdir -p "$OUT_DIR"
    rm -f "$OUT_DIR"/frame_*.ppm "$OUT_DIR"/boot.log "$OUT_DIR"/timing.env "$OUT_DIR"/summary.json

    # Explicitly ensure HALO3_PROBE_MAP is unset so halo3 boots naturally into mainmenu.map.
    unset HALO3_PROBE_MAP HALO3_PROBE_INSERTION || true

    local env_args=(
        "HOME=$HOME_DIR"
        "HALO3_RENDERER=metal"
        "HALO3_VULKAN=1"
        "HALO3_DISC=$DISC"
        "HALO3_KBM_TRACE=1"
        "HALO3_INPUT_SCRIPT=$INPUT_SCRIPT"
        "HALO3_DUMP_FRAMES=$OUT_DIR"
        "HALO3_DUMP_EVERY=$DUMP_EVERY"
        "HALO3_PIPELINE_CACHE=$PIPELINE_CACHE"
    )

    # Leave HALO3_SHADER_PACK / HALO3_SHADER_PACK_MSL unset unless explicitly overridden,
    # exercising halo3's built-in port_auto_discover_env().
    if [[ -n "$SHADER_PACK" ]]; then
        env_args+=("HALO3_SHADER_PACK=$SHADER_PACK")
    fi
    if [[ -n "$SHADER_PACK_MSL" ]]; then
        env_args+=("HALO3_SHADER_PACK_MSL=$SHADER_PACK_MSL")
    fi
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

    if [[ -n "$EXTRA_ENV" ]]; then
        local extra_tokens=()
        read -r -a extra_tokens <<< "$EXTRA_ENV"
        for tok in "${extra_tokens[@]}"; do
            [[ -n "$tok" ]] && env_args+=("$tok")
        done
    fi

    echo "=== Cycle 16 Custom Games (MP) End-to-End Transition Verification ==="
    echo "BIN=$BIN DISC=$DISC OUT_DIR=$OUT_DIR"
    echo "HOME=$HOME_DIR (natural boot: HALO3_PROBE_MAP unset)"
    echo "METAL_ARCHIVE=${METAL_ARCHIVE:-disabled}"
    echo "DURATION=${DURATION}s DUMP_EVERY=$DUMP_EVERY HEADLESS=$HEADLESS PIPELINE_CACHE=$PIPELINE_CACHE"
    echo "RES_SCALE=$RES_SCALE RESOLUTION=${RESOLUTION:-native} EXPECTED_RES=$EXPECTED_RES"
    echo "SHADER_PACK=${SHADER_PACK:-<auto-discover: $DISCOVERED_PACK>}"
    echo "SHADER_PACK_MSL=${SHADER_PACK_MSL:-<auto-discover: $DISCOVERED_MSL>}"
    echo "HALO3_INPUT_SCRIPT=$INPUT_SCRIPT"
    if [[ -n "$EXTRA_ENV" ]]; then
        echo "EXTRA_ENV=$EXTRA_ENV"
    fi

    env -u HALO3_PROBE_MAP -u HALO3_PROBE_INSERTION -u HALO3_SHADER_PACK -u HALO3_SHADER_PACK_MSL \
        "${env_args[@]}" "$BIN" > "$log_file" 2>&1 &
    local pid=$!

    local early_exit=0
    local monitor_out
    monitor_out="$(python3 - "$pid" "$OUT_DIR" "$DURATION" << 'PY'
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
        echo "DURATION=$DURATION"
        echo "RES_SCALE=$RES_SCALE"
        echo "RESOLUTION=${RESOLUTION:-native}"
        echo "EXPECTED_RES=$EXPECTED_RES"
        echo "HEADLESS=$HEADLESS"
        echo "PIPELINE_CACHE=$PIPELINE_CACHE"
    } >> "$timing_file"

    echo "SIGTERM_EXIT=$sigterm_exit"
}

analyze_capture() {
    local target_dir="$1"
    local expected_res="$2"
    local log_file="$target_dir/boot.log"
    local timing_file="$target_dir/timing.env"
    local summary_file="$target_dir/summary.json"

    python3 - "$target_dir" "$log_file" "$timing_file" "$expected_res" "$summary_file" "$ANALYZE_ONLY" << 'PY'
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
summary_file = sys.argv[5]
analyze_only = sys.argv[6] == "1"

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

print(f"\n--- PPM Frame Analysis ({total_files} files in {out_dir}) ---")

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

if complete_frames > len(detailed_indices):
    print(
        f"  (checked all {complete_frames} complete frames; "
        f"showing detailed RGB/luminance stats on {len(detailed_indices)} frames)"
    )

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

major_transitions = [
    (src, dst, d) for (src, dst, d) in step_deltas if d >= 15.0
]
print("\n--- Visual Transition Spikes (frame-to-frame delta >= 15%) ---")
if major_transitions:
    for src, dst, d in major_transitions:
        print(f"  {src} -> {dst}: {d:.2f}% sampled pixels changed")
else:
    print("  (none >= 15.0%)")

rendered_res = ",".join(resolutions_seen) if resolutions_seen else "none"
res_verified = (len(resolutions_seen) == 1 and resolutions_seen[0] == expected_res)
first_nz_frame = timing.get("FIRST_NONZERO_FRAME") or (first_nonzero_on_disk or "none")
first_nz_latency = timing.get("FIRST_NONZERO_LATENCY_S", "NA")
sigterm_exit = timing.get("SIGTERM_EXIT", "unknown")

print(f"\nCOMPLETE_FRAMES={complete_frames} (truncated={truncated_frames})")
print(f"NONZERO_FRAMES={nonzero_frames}/{complete_frames}")
print(f"RENDERED_RES={rendered_res}")
print(f"EXPECTED_RES={expected_res}")
print(f"RES_VERIFIED={int(res_verified)}")
print(f"FIRST_NONZERO_FRAME={first_nz_frame}")
print(f"FIRST_NONZERO_LATENCY_S={first_nz_latency}")
print(f"SIGTERM_EXIT={sigterm_exit}")

if not os.path.isfile(log_file):
    print(f"FAIL: missing boot log {log_file}", file=sys.stderr)
    sys.exit(1)

with open(log_file, "r", encoding="utf-8", errors="replace") as f:
    log_text = f.read()

lines = log_text.splitlines()
dpad_down_hits = len(re.findall(r"controller \{[^}]*\b20\b", log_text))
has_dpad = dpad_down_hits >= 3 or bool(re.search(r"controller \{[^}]*\b(20|21|22|23)\b", log_text))
accept_hits = len(re.findall(r"controller \{[^}]*\baccept\b", log_text))
has_pregame_lobby = "life cycle: none -> pre-game lobby" in log_text
has_start_game = "life cycle: pre-game lobby -> start game" in log_text
has_in_game = ("life cycle: start game -> in game" in log_text) or ("life cycle: pre-game lobby -> in-game" in log_text)
has_unified_pack = ("8341 translated shaders / 2896 modules" in log_text) or ("Xenos shader pack" in log_text)

lifecycle_lines = [ln.strip() for ln in lines if "life cycle:" in ln]
shader_lines = [
    ln.strip() for ln in lines
    if re.search(r"(Xenos shader pack|HALO3_SHADER|halo3_shaders|metal: up on)", ln, flags=re.IGNORECASE)
]

patterns = [
    ("failed", r"failed"),
    ("XPC_ERROR", r"XPC_ERROR"),
    ("occlusion", r"occlusion"),
    ("SIGILL", r"SIGILL"),
    ("SIGSEGV", r"SIGSEGV"),
    ("SIGABRT", r"SIGABRT"),
    ("called inside render pass", r"called inside render pass"),
    ("UNIMPL", r"UNIMPL"),
]
log_counts = {}
for label, pat in patterns:
    log_counts[label] = len(re.findall(pat, log_text, flags=re.IGNORECASE))

print("\n--- Custom Games Transition Milestones ---")
print(f"  [1] Natural mainmenu boot (no HALO3_PROBE_MAP): "
      f"{'OK' if nonzero_frames >= 1 and res_verified else 'FAIL'} "
      f"(first_nz={first_nz_frame}, res={rendered_res})")
print(f"  [2] Unified shader pack loaded: "
      f"{'OK' if has_unified_pack else 'MISSING'}")
print(f"  [3] Scripted D-Pad down x3 (-> CUSTOM GAMES): "
      f"{'OK' if dpad_down_hits >= 3 else 'PARTIAL/MISSING'} (dpad_down_events={dpad_down_hits})")
print(f"  [4] life cycle: none -> pre-game lobby (CUSTOM GAMES LOBBY): "
      f"{'OK' if has_pregame_lobby else 'MISSING'} (accept_events={accept_hits})")
print(f"  [5] life cycle: pre-game lobby -> start game -> in game: "
      f"{'OK' if (has_start_game and has_in_game) else 'MISSING'}")
if last_frame_stats:
    print(f"  [6] Final MP frame stats: "
          f"nz={last_frame_stats['nz_pct']:.2f}%, mean_lum={last_frame_stats['mean_lum']:.2f}, "
          f"unique~{last_frame_stats['uniq_colors']}")

if lifecycle_lines:
    print("\n  Life-cycle transitions logged:")
    for ln in lifecycle_lines:
        print(f"    {ln}")

if shader_lines:
    print("\n  Shader / Metal startup log entries (up to 6):")
    for ln in shader_lines[:6]:
        print(f"    {ln}")

print("\n--- Boot Log Health ---")
print(f"  Log lines: {len(lines)}")
for label, _ in patterns:
    print(f"  {label}: {log_counts[label]}")
print(f"  SIGTERM_EXIT: {sigterm_exit}")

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
    "milestones": {
        "unified_shader_pack": has_unified_pack,
        "dpad_input": has_dpad,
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
if complete_frames < 1 or nonzero_frames < 1:
    print(
        f"FAIL: insufficient complete nonzero PPM frames (complete={complete_frames}, nonzero={nonzero_frames})",
        file=sys.stderr,
    )
    ok = False
if not res_verified:
    print(
        f"FAIL: rendered resolution '{rendered_res}' != expected '{expected_res}'",
        file=sys.stderr,
    )
    ok = False
if dpad_down_hits < 3:
    print(
        f"FAIL: expected >= 3 D-Pad down events to reach CUSTOM GAMES, got {dpad_down_hits}",
        file=sys.stderr,
    )
    ok = False
if not has_pregame_lobby:
    print("FAIL: missing 'life cycle: none -> pre-game lobby' in boot.log", file=sys.stderr)
    ok = False
if not has_start_game:
    print("FAIL: missing 'life cycle: pre-game lobby -> start game' in boot.log", file=sys.stderr)
    ok = False
if not has_in_game:
    print("FAIL: missing 'life cycle: start game -> in game' in boot.log", file=sys.stderr)
    ok = False

fatal_keys = ("XPC_ERROR", "occlusion", "SIGILL", "SIGSEGV", "SIGABRT", "called inside render pass")
fatal_nonzero = {k: log_counts[k] for k in fatal_keys if log_counts[k] > 0}
if fatal_nonzero:
    print(f"FAIL: fatal log entries observed: {fatal_nonzero}", file=sys.stderr)
    ok = False

if not analyze_only and sigterm_exit != "clean":
    print(f"FAIL: expected SIGTERM_EXIT=clean, got '{sigterm_exit}'", file=sys.stderr)
    ok = False

if not ok:
    sys.exit(1)

print("\nPASS: End-to-end mainmenu -> CUSTOM GAMES LOBBY -> MP match transition verified at " + expected_res)
PY
}

if [[ "$ANALYZE_ONLY" == "1" ]]; then
    if [[ ! -d "$OUT_DIR" ]]; then
        echo "ERROR: capture directory not found: $OUT_DIR" >&2
        exit 2
    fi
    echo "=== Cycle 16 Custom Games Transition Verification (Analyze Only) ==="
    echo "OUT_DIR=$OUT_DIR EXPECTED_RES=$EXPECTED_RES"
    analyze_capture "$OUT_DIR" "$EXPECTED_RES"
    exit $?
fi

verify_runtime_inputs
run_capture
analyze_capture "$OUT_DIR" "$EXPECTED_RES"
