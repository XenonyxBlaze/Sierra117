#!/usr/bin/env bash
set -euo pipefail

ANALYZE_ONLY="${ANALYZE_ONLY:-0}"
SKIP_AUDIO_PROBE="${SKIP_AUDIO_PROBE:-0}"

usage() {
    cat << 'USAGE'
Usage: tests/run_kb_mouse_audio_c17.sh [OPTIONS]

Cycle 17 Interactive KB/Mouse & Audio Verification Harness:
  1. Non-headless CoreAudio/SDL3 audio device & Bink A/V sync probe (HALO3_HEADLESS=0, HALO3_WINDOW=1)
  2. Headless 2304x1280 (RES_SCALE=2) natural boot -> CUSTOM GAMES -> zanzibar.map playtest
     exercising WASD movement, raw mouse look, jump/crouch/fire/reload/grenade/melee/zoom/tab/esc,
     verifying pre-look vs post-look frame deltas, KBM trace actions, audio null-sink + XAudio telemetry,
     zero XPC/signal errors, and clean SIGTERM exit.

Options:
  --analyze-only      Skip running halo3; analyze existing OUT_DIR & probe logs
  --skip-audio-probe  Skip Phase 1 non-headless SDL3/Bink probe
  -h, --help          Show this help message

Environment variables:
  DURATION            Main playtest duration in seconds (default: 65)
  PROBE_DURATION      Non-headless audio/Bink probe duration in seconds (default: 12)
  DUMP_EVERY          Frame dump stride (default: 10)
  RES_SCALE           Internal resolution scale 1..3 (default: 2 -> 2304x1280)
  PIPELINE_CACHE      1 = enable MTLBinaryArchive (default), 0 = disable
  HOME_DIR            Isolated HOME (default: /Users/ibm/projects/halo3/halo-3-macos/build/tmp_c17_kbmouse_home)
  METAL_ARCHIVE       HALO3_METAL_ARCHIVE path (default: $HOME_DIR/kbmouse.metallib)
  CLEAN_HOME          1 = wipe HOME_DIR before launch (default: 0; always resets preferences.dat)
  OUT_DIR             Output directory (default: build/frames_c17_kbmouse)
  BIN                 Path to halo3 binary (default: ./build/halo3 or /Users/ibm/projects/halo3/halo-3-macos/build/halo3)
  DISC                Path to Halo 3 disc directory (default: local/disc or /Users/ibm/projects/halo3/halo-3-macos/local/disc)
  SHADER_PACK         Optional .pack override (default: unset -> auto-discovers halo3_shaders.pack)
  SHADER_PACK_MSL     Optional .h3msl override (default: unset -> auto-discovers halo3_shaders.h3msl)
  INPUT_SCRIPT        HALO3_INPUT_SCRIPT override
  EXTRA_ENV           Additional whitespace-separated KEY=VAL env overrides
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --analyze-only)
            ANALYZE_ONLY=1
            shift
            ;;
        --skip-audio-probe)
            SKIP_AUDIO_PROBE=1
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

DEFAULT_MAIN_REPO="/Users/ibm/projects/halo3/halo-3-macos"

DURATION="${DURATION:-65}"
PROBE_DURATION="${PROBE_DURATION:-12}"
DUMP_EVERY="${DUMP_EVERY:-10}"
RES_SCALE="${RES_SCALE:-2}"
PIPELINE_CACHE="${PIPELINE_CACHE:-1}"
HOME_DIR="${HOME_DIR:-$DEFAULT_MAIN_REPO/build/tmp_c17_kbmouse_home}"
METAL_ARCHIVE="${METAL_ARCHIVE:-$HOME_DIR/kbmouse.metallib}"
CLEAN_HOME="${CLEAN_HOME:-0}"
OUT_DIR="${OUT_DIR:-build/frames_c17_kbmouse}"
SHADER_PACK="${SHADER_PACK:-}"
SHADER_PACK_MSL="${SHADER_PACK_MSL:-}"
EXTRA_ENV="${EXTRA_ENV:-}"

if [[ -z "${BIN:-}" ]]; then
    if [[ -x "./build/halo3" ]]; then
        BIN="./build/halo3"
    else
        BIN="$DEFAULT_MAIN_REPO/build/halo3"
    fi
fi

if [[ -z "${DISC:-}" ]]; then
    if [[ -d "local/disc" ]]; then
        DISC="local/disc"
    else
        DISC="$DEFAULT_MAIN_REPO/local/disc"
    fi
fi

DEFAULT_INPUT_SCRIPT="18000:down:80,19500:down:80,21000:down:80,23000:space:100,32000:space:150,38000:space:150"
DEFAULT_INPUT_SCRIPT+=",46000:mouse=1200x0,46500:mouse=1200x-250"
DEFAULT_INPUT_SCRIPT+=",47200:kbm=w:900,48400:kbm=d:500,49200:kbm=space:150,50000:kbm=lctrl:250"
DEFAULT_INPUT_SCRIPT+=",51000:kbm=mouse_left:200,51800:kbm=r:120,52600:kbm=g:150,54000:kbm=f:150"
DEFAULT_INPUT_SCRIPT+=",55200:kbm=mouse_right:150,56200:kbm=v:120,57200:kbm=tab:350,59000:kbm=escape:150"
INPUT_SCRIPT="${INPUT_SCRIPT:-$DEFAULT_INPUT_SCRIPT}"

case "$RES_SCALE" in
    1|2|3)
        EXPECTED_RES="$((1152 * RES_SCALE))x$((640 * RES_SCALE))"
        ;;
    *)
        echo "ERROR: RES_SCALE must be 1, 2, or 3 (got '$RES_SCALE')" >&2
        exit 2
        ;;
esac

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
            "$DEFAULT_MAIN_REPO/build/shader-sweep-all/halo3_shaders.pack" \
            "$HOME_DIR/Library/Application Support/halo3/shaders/halo3_shaders.pack"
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
            "$DEFAULT_MAIN_REPO/build/shader-sweep-all/halo3_shaders.h3msl" \
            "$HOME_DIR/Library/Application Support/halo3/shaders/halo3_shaders.h3msl"
        do
            if [[ -f "$cand" ]]; then
                DISCOVERED_MSL="$cand"
                break
            fi
        done
    fi

    if [[ -z "$DISCOVERED_PACK" || -z "$DISCOVERED_MSL" ]]; then
        echo "ERROR: unified shader pack halo3_shaders.{pack,h3msl} not found" >&2
        exit 2
    fi
}

prepare_home() {
    if [[ "$CLEAN_HOME" == "1" ]]; then
        rm -rf "$HOME_DIR"
    fi
    mkdir -p "$HOME_DIR"
    rm -f "$HOME_DIR/Library/Application Support/halo3/cache0/preferences.dat" \
          "$HOME_DIR/Library/Application Support/halo3/console.lock"
}

terminate_cleanly() {
    local pid="$1"
    local early_exit="$2"
    local sigterm_exit="clean"
    if [[ "$early_exit" -eq 1 ]]; then
        sigterm_exit="early_exit"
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
            echo "NOTE: process $pid ignored SIGTERM after 5s; sending SIGKILL" >&2
            kill -KILL "$pid" 2>/dev/null || true
        fi
    fi
    wait "$pid" 2>/dev/null || true
    echo "$sigterm_exit"
}

run_audio_bink_probe() {
    local probe_dir="$OUT_DIR/probe_audio"
    local probe_log="$probe_dir/boot.log"
    local probe_timing="$probe_dir/timing.env"

    mkdir -p "$probe_dir"
    rm -f "$probe_log" "$probe_timing"
    rm -f "$HOME_DIR/Library/Application Support/halo3/console.lock"

    local env_args=(
        "HOME=$HOME_DIR"
        "HALO3_HEADLESS=0"
        "HALO3_WINDOW=1"
        "HALO3_RENDERER=metal"
        "HALO3_VULKAN=1"
        "HALO3_RES_SCALE=$RES_SCALE"
        "HALO3_DISC=$DISC"
        "HALO3_SKIP_INTRO=0"
        "HALO3_AUDIO_TRACE=1"
        "HALO3_BINK_TRACE=1"
        "HALO3_PIPELINE_CACHE=$PIPELINE_CACHE"
    )
    if [[ -n "$SHADER_PACK" || ! -f "./build/shader-sweep-all/halo3_shaders.pack" ]]; then
        env_args+=("HALO3_SHADER_PACK=$DISCOVERED_PACK" "HALO3_SHADER_PACK_MSL=$DISCOVERED_MSL")
    fi
    if [[ "$PIPELINE_CACHE" != "0" && -n "$METAL_ARCHIVE" ]]; then
        env_args+=("HALO3_METAL_ARCHIVE=$METAL_ARCHIVE")
    fi

    echo "=== Phase 1: Non-Headless CoreAudio/SDL3 & Bink Sync Probe (${PROBE_DURATION}s) ==="
    echo "HOME=$HOME_DIR METAL_ARCHIVE=$METAL_ARCHIVE"

    env -u HALO3_PROBE_MAP -u HALO3_PROBE_INSERTION -u HALO3_INPUT_SCRIPT \
        "${env_args[@]}" "$BIN" > "$probe_log" 2>&1 &
    local pid=$!

    local elapsed=0
    local early_exit=0
    while [[ "$elapsed" -lt "$PROBE_DURATION" ]]; do
        if ! kill -0 "$pid" 2>/dev/null; then
            early_exit=1
            break
        fi
        sleep 1
        elapsed=$((elapsed + 1))
    done

    local sigterm_exit
    sigterm_exit="$(terminate_cleanly "$pid" "$early_exit")"
    {
        echo "PROBE_SIGTERM_EXIT=$sigterm_exit"
        echo "PROBE_DURATION=$PROBE_DURATION"
    } > "$probe_timing"
    echo "PROBE_SIGTERM_EXIT=$sigterm_exit"
}

run_playtest_capture() {
    local log_file="$OUT_DIR/boot.log"
    local timing_file="$OUT_DIR/timing.env"

    prepare_home
    mkdir -p "$OUT_DIR"
    rm -f "$OUT_DIR"/frame_*.ppm "$OUT_DIR"/boot.log "$OUT_DIR"/timing.env "$OUT_DIR"/summary.json

    local env_args=(
        "HOME=$HOME_DIR"
        "HALO3_HEADLESS=1"
        "HALO3_RENDERER=metal"
        "HALO3_VULKAN=1"
        "HALO3_RES_SCALE=$RES_SCALE"
        "HALO3_DISC=$DISC"
        "HALO3_SKIP_INTRO=1"
        "HALO3_KBM_TRACE=1"
        "HALO3_AUDIO_TRACE=1"
        "HALO3_INPUT_SCRIPT=$INPUT_SCRIPT"
        "HALO3_DUMP_FRAMES=$OUT_DIR"
        "HALO3_DUMP_EVERY=$DUMP_EVERY"
        "HALO3_PIPELINE_CACHE=$PIPELINE_CACHE"
    )
    if [[ -n "$SHADER_PACK" || ! -f "./build/shader-sweep-all/halo3_shaders.pack" ]]; then
        env_args+=("HALO3_SHADER_PACK=$DISCOVERED_PACK" "HALO3_SHADER_PACK_MSL=$DISCOVERED_MSL")
    fi
    if [[ "$PIPELINE_CACHE" != "0" && -n "$METAL_ARCHIVE" ]]; then
        env_args+=("HALO3_METAL_ARCHIVE=$METAL_ARCHIVE")
    fi
    if [[ -n "$EXTRA_ENV" ]]; then
        local extra_tokens=()
        read -r -a extra_tokens <<< "$EXTRA_ENV"
        for tok in "${extra_tokens[@]}"; do
            [[ -n "$tok" ]] && env_args+=("$tok")
        done
    fi

    echo "=== Phase 2: Headless 2304x1280 KB/Mouse + Audio Playtest (${DURATION}s) ==="
    echo "BIN=$BIN DISC=$DISC OUT_DIR=$OUT_DIR"
    echo "HOME=$HOME_DIR HALO3_METAL_ARCHIVE=$METAL_ARCHIVE"
    echo "SHADER_PACK=$DISCOVERED_PACK SHADER_PACK_MSL=$DISCOVERED_MSL"
    echo "HALO3_INPUT_SCRIPT=$INPUT_SCRIPT"

    env -u HALO3_PROBE_MAP -u HALO3_PROBE_INSERTION \
        "${env_args[@]}" "$BIN" > "$log_file" 2>&1 &
    local pid=$!

    local elapsed=0
    local early_exit=0
    local t0
    t0="$(date +%s)"
    while [[ "$elapsed" -lt "$DURATION" ]]; do
        if ! kill -0 "$pid" 2>/dev/null; then
            early_exit=1
            break
        fi
        sleep 1
        elapsed=$(($(date +%s) - t0))
    done

    local sigterm_exit
    sigterm_exit="$(terminate_cleanly "$pid" "$early_exit")"
    {
        echo "SIGTERM_EXIT=$sigterm_exit"
        echo "DURATION=$DURATION"
        echo "ELAPSED_S=$elapsed"
        echo "EXPECTED_RES=$EXPECTED_RES"
    } > "$timing_file"
    echo "SIGTERM_EXIT=$sigterm_exit (elapsed=${elapsed}s)"
}

analyze_all() {
    python3 - "$OUT_DIR" "$EXPECTED_RES" "$ANALYZE_ONLY" "$SKIP_AUDIO_PROBE" << 'PY'
import glob
import json
import operator
import os
import re
import sys

out_dir = sys.argv[1]
expected_res = sys.argv[2]
analyze_only = sys.argv[3] == "1"
skip_audio_probe = sys.argv[4] == "1"

log_file = os.path.join(out_dir, "boot.log")
timing_file = os.path.join(out_dir, "timing.env")
probe_log_file = os.path.join(out_dir, "probe_audio", "boot.log")
probe_timing_file = os.path.join(out_dir, "probe_audio", "timing.env")
summary_file = os.path.join(out_dir, "summary.json")


def load_env(path):
    res = {}
    if os.path.isfile(path):
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            for ln in f:
                ln = ln.strip()
                if "=" in ln:
                    k, v = ln.split("=", 1)
                    res[k] = v
    return res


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
        raise ValueError(f"Invalid P6 PPM header in {path}")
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
    nz_mask = bytes(map(operator.or_, r, map(operator.or_, g, b)))
    nz_count = n_pix - nz_mask.count(0)
    nz_pct = (100.0 * nz_count / n_pix) if n_pix else 0.0
    mean_lum = (0.2126 * sum(r) + 0.7152 * sum(g) + 0.0722 * sum(b)) / n_pix if n_pix else 0.0
    stride = max(1, n_pix // sample_cap)
    uniq_colors = len(set(zip(r[::stride], g[::stride], b[::stride])))
    return {
        "nz_count": nz_count,
        "nz_pct": nz_pct,
        "mean_lum": mean_lum,
        "uniq_colors": uniq_colors,
    }


timing = load_env(timing_file)
probe_timing = load_env(probe_timing_file)

frames = sorted(glob.glob(os.path.join(out_dir, "frame_*.ppm")))
parsed = []
truncated = 0
nonzero = 0
resolutions_seen = []
zero_cache = {}
step_deltas = []

prev_entry = None
for fp in frames:
    name = os.path.basename(fp)
    try:
        w, h, maxval, data = read_ppm_p6(fp)
    except ValueError as exc:
        truncated += 1
        print(f"  {name}: SKIPPED ({exc})")
        continue
    res_tag = f"{w}x{h}"
    if res_tag not in resolutions_seen:
        resolutions_seen.append(res_tag)
    zeros = zero_cache.get(len(data))
    if zeros is None:
        zeros = b"\x00" * len(data)
        zero_cache[len(data)] = zeros
    is_nz = data != zeros
    if is_nz:
        nonzero += 1
    if prev_entry is not None and prev_entry[1] == w and prev_entry[2] == h:
        d = sample_delta_pct(prev_entry[3], data, w, h, stride=8, thresh=16)
        step_deltas.append((prev_entry[0], name, d))
    prev_entry = (name, w, h, data)
    parsed.append((fp, name, w, h, data, is_nz))

rendered_res = ",".join(resolutions_seen) if resolutions_seen else "none"
res_verified = (len(resolutions_seen) == 1 and resolutions_seen[0] == expected_res)

# Identify the spawn transition spike into zanzibar: the last blackout-to-3D transition
# (preceding frame mean_lum < 2.0 followed by >= 50% delta into >90% nonzero, >1000-color 3D scene).
spawn_idx = None
for i in range(len(step_deltas) - 1, -1, -1):
    src_name, dst_name, d = step_deltas[i]
    if d >= 50.0 and i < len(parsed) - 1:
        src_entry = parsed[i]
        dst_entry = parsed[i + 1]
        src_st = frame_stats(src_entry[4], src_entry[2], src_entry[3])
        dst_st = frame_stats(dst_entry[4], dst_entry[2], dst_entry[3])
        if src_st["mean_lum"] < 2.0 and dst_st["nz_pct"] > 90.0 and dst_st["uniq_colors"] > 1000:
            spawn_idx = i + 1
            break

if spawn_idx is None and len(parsed) >= 10:
    # Fallback: first major spike >= 50% in the latter half before pause
    for i in range(len(step_deltas) - 1, -1, -1):
        if step_deltas[i][2] >= 50.0 and i + 1 < int(len(parsed) * 0.85):
            spawn_idx = i + 1
            break

pre_look_entry = None
post_look_entry = None
pause_entry = None
pre_post_look_delta = 0.0
post_pause_delta = 0.0

if spawn_idx is not None and spawn_idx + 2 < len(parsed):
    # Pre-look: ~2 dumped frames after spawn settle (before 46s mouse look)
    pre_idx = min(spawn_idx + 2, len(parsed) - 3)
    # Post-look: ~7 dumped frames after spawn (after mouse look + WASD, before Tab/Esc)
    post_idx = min(spawn_idx + 7, len(parsed) - 2)
    pause_idx = len(parsed) - 1

    pre_look_entry = parsed[pre_idx]
    post_look_entry = parsed[post_idx]
    pause_entry = parsed[pause_idx]

    pre_post_look_delta = sample_delta_pct(
        pre_look_entry[4], post_look_entry[4], pre_look_entry[2], pre_look_entry[3], stride=8, thresh=16
    )
    post_pause_delta = sample_delta_pct(
        post_look_entry[4], pause_entry[4], post_look_entry[2], post_look_entry[3], stride=8, thresh=16
    )

print("\n=== Frame & Camera Delta Analysis ===")
print(f"COMPLETE_FRAMES={len(parsed)} (truncated={truncated}) NONZERO_FRAMES={nonzero}/{len(parsed)}")
print(f"RENDERED_RES={rendered_res} EXPECTED_RES={expected_res} RES_VERIFIED={int(res_verified)}")
if pre_look_entry and post_look_entry:
    pre_st = frame_stats(pre_look_entry[4], pre_look_entry[2], pre_look_entry[3])
    post_st = frame_stats(post_look_entry[4], post_look_entry[2], post_look_entry[3])
    pause_st = frame_stats(pause_entry[4], pause_entry[2], pause_entry[3])
    print(f"SPAWN_FRAME={parsed[spawn_idx][1]}")
    print(f"PRE_LOOK_FRAME={pre_look_entry[1]} (nz={pre_st['nz_pct']:.2f}%, mean_lum={pre_st['mean_lum']:.2f}, unique~{pre_st['uniq_colors']})")
    print(f"POST_LOOK_FRAME={post_look_entry[1]} (nz={post_st['nz_pct']:.2f}%, mean_lum={post_st['mean_lum']:.2f}, unique~{post_st['uniq_colors']})")
    print(f"FINAL_FRAME={pause_entry[1]} (nz={pause_st['nz_pct']:.2f}%, mean_lum={pause_st['mean_lum']:.2f}, unique~{pause_st['uniq_colors']})")
    print(f"PRE_VS_POST_LOOK_DELTA={pre_post_look_delta:.2f}%")
    print(f"POST_VS_FINAL_DELTA={post_pause_delta:.2f}%")

if not os.path.isfile(log_file):
    print(f"FAIL: missing playtest boot log: {log_file}", file=sys.stderr)
    sys.exit(1)

with open(log_file, "r", encoding="utf-8", errors="replace") as f:
    log_text = f.read()

fatal_patterns = ("XPC_ERROR", "occlusion", "SIGILL", "SIGSEGV", "SIGABRT", "called inside render pass", "UNIMPL")
log_counts = {pat: len(re.findall(pat, log_text, flags=re.IGNORECASE)) for pat in fatal_patterns}

has_null_audio = "port: audio: output null, stereo at 48000 Hz" in log_text
has_audio_start = bool(re.search(r"^audio: start ", log_text, flags=re.MULTILINE))
has_audio_bus = bool(re.search(r"^audio: bus ", log_text, flags=re.MULTILINE))
has_in_game = ("life cycle: start game -> in game" in log_text) or ("life cycle: pre-game lobby -> in-game" in log_text)

kbm_checks = {
    "play_context": bool(re.search(r"kbm: play context ", log_text)),
    "jump": bool(re.search(r"kbm: play .*\{[^}]*\bjump\b", log_text)),
    "crouch": bool(re.search(r"kbm: play .*\{[^}]*\bcrouch\b", log_text)),
    "fire": bool(re.search(r"kbm: play .*\{[^}]*\bfire\b", log_text)),
    "reload": bool(re.search(r"kbm: play .*\{[^}]*\baction_reload\b", log_text)),
    "grenade": bool(re.search(r"kbm: play .*\{[^}]*\bthrow_grenade\b", log_text)),
    "melee": bool(re.search(r"kbm: play .*\{[^}]*\bmelee\b", log_text)),
    "zoom": bool(re.search(r"kbm: play .*\{[^}]*\bzoom\b", log_text)),
    "flashlight": bool(re.search(r"kbm: play .*\{[^}]*\bflashlight\b", log_text)),
    "scoreboard_tab": bool(re.search(r"kbm: play .*controller buttons 0x20\b", log_text)),
    "pause_esc": bool(re.search(r"kbm: (play|menus) .*controller buttons 0x10\b", log_text)),
}

print("\n=== Playtest KBM & Null-Sink Audio Telemetry ===")
print(f"  in_game={int(has_in_game)} null_audio={int(has_null_audio)} audio_start={int(has_audio_start)} audio_bus={int(has_audio_bus)}")
print(f"  kbm_checks={kbm_checks}")
print(f"  log_counts={log_counts}")
print(f"  SIGTERM_EXIT={timing.get('SIGTERM_EXIT', 'unknown')}")

probe_checks = {}
probe_counts = {}
if not skip_audio_probe:
    if not os.path.isfile(probe_log_file):
        print(f"FAIL: missing audio probe log: {probe_log_file}", file=sys.stderr)
        sys.exit(1)
    with open(probe_log_file, "r", encoding="utf-8", errors="replace") as f:
        probe_text = f.read()
    probe_counts = {pat: len(re.findall(pat, probe_text, flags=re.IGNORECASE)) for pat in fatal_patterns}
    probe_counts["NSInternalInconsistencyException"] = len(re.findall(r"NSInternalInconsistencyException", probe_text))
    probe_checks = {
        "window_1152x640": "window 1152x640" in probe_text,
        "backbuffer_2304x1280": "2304x1280" in probe_text,
        "audio_sdl3_48khz": "port: audio: output sdl3, stereo at 48000 Hz" in probe_text,
        "audio_start": bool(re.search(r"^audio: start ", probe_text, flags=re.MULTILINE)),
        "audio_bus_active": bool(re.search(r"^audio: bus \d+ v=0 .*peak=-[0-9]", probe_text, flags=re.MULTILINE)),
        "bink_open": bool(re.search(r"^bink: open .*intro_60\.bik", probe_text, flags=re.MULTILINE)),
        "bink_sound_started": bool(re.search(r"^bink: sound started at ", probe_text, flags=re.MULTILINE)),
        "bink_zero_dropouts": bool(re.search(r"^bink: frame .*drop-outs 0\b", probe_text, flags=re.MULTILINE)),
        "probe_sigterm_clean": probe_timing.get("PROBE_SIGTERM_EXIT") == "clean",
    }
    print("\n=== Phase 1 Non-Headless CoreAudio/SDL3 & Bink Sync Telemetry ===")
    print(f"  probe_checks={probe_checks}")
    print(f"  probe_counts={probe_counts}")

summary = {
    "out_dir": out_dir,
    "complete_frames": len(parsed),
    "truncated_frames": truncated,
    "nonzero_frames": nonzero,
    "rendered_res": rendered_res,
    "expected_res": expected_res,
    "res_verified": res_verified,
    "spawn_frame": parsed[spawn_idx][1] if spawn_idx is not None else None,
    "pre_look_frame": pre_look_entry[1] if pre_look_entry else None,
    "post_look_frame": post_look_entry[1] if post_look_entry else None,
    "final_frame": pause_entry[1] if pause_entry else None,
    "pre_vs_post_look_delta_pct": round(pre_post_look_delta, 2),
    "post_vs_final_delta_pct": round(post_pause_delta, 2),
    "sigterm_exit": timing.get("SIGTERM_EXIT", "unknown"),
    "kbm_checks": kbm_checks,
    "playtest_audio": {
        "null_audio": has_null_audio,
        "audio_start": has_audio_start,
        "audio_bus": has_audio_bus,
    },
    "playtest_log_counts": log_counts,
    "probe_checks": probe_checks,
    "probe_log_counts": probe_counts,
}
with open(summary_file, "w", encoding="utf-8") as f:
    json.dump(summary, f, indent=2)

ok = True
if len(parsed) < 2 or nonzero < 1:
    print("FAIL: insufficient nonzero frames", file=sys.stderr)
    ok = False
if not res_verified:
    print(f"FAIL: resolution mismatch ({rendered_res} != {expected_res})", file=sys.stderr)
    ok = False
if not has_in_game:
    print("FAIL: did not reach in-game state", file=sys.stderr)
    ok = False
if pre_post_look_delta < 20.0:
    print(f"FAIL: pre-look vs post-look frame delta too low ({pre_post_look_delta:.2f}% < 20%)", file=sys.stderr)
    ok = False
if not has_null_audio or not has_audio_start or not has_audio_bus:
    print("FAIL: missing headless null-sink or XAudio telemetry in boot.log", file=sys.stderr)
    ok = False
missing_kbm = [k for k, v in kbm_checks.items() if not v]
if missing_kbm:
    print(f"FAIL: missing KBM trace checks in boot.log: {missing_kbm}", file=sys.stderr)
    ok = False
for k in ("XPC_ERROR", "occlusion", "SIGILL", "SIGSEGV", "SIGABRT", "called inside render pass"):
    if log_counts.get(k, 0) > 0:
        print(f"FAIL: fatal log pattern in playtest boot.log: {k}={log_counts[k]}", file=sys.stderr)
        ok = False
if not analyze_only and timing.get("SIGTERM_EXIT") != "clean":
    print(f"FAIL: playtest SIGTERM_EXIT={timing.get('SIGTERM_EXIT')}", file=sys.stderr)
    ok = False

if not skip_audio_probe:
    missing_probe = [k for k, v in probe_checks.items() if not v]
    if missing_probe:
        print(f"FAIL: missing non-headless probe checks: {missing_probe}", file=sys.stderr)
        ok = False
    for k in ("XPC_ERROR", "SIGILL", "SIGSEGV", "SIGABRT", "NSInternalInconsistencyException"):
        if probe_counts.get(k, 0) > 0:
            print(f"FAIL: fatal log pattern in probe boot.log: {k}={probe_counts[k]}", file=sys.stderr)
            ok = False

if not ok:
    sys.exit(1)

print("\nPASS: Interactive KB/Mouse camera/action verification & CoreAudio/SDL3/Bink audio verification succeeded!")
PY
}

if [[ "$ANALYZE_ONLY" == "1" ]]; then
    analyze_all
    exit $?
fi

verify_runtime_inputs
prepare_home
if [[ "$SKIP_AUDIO_PROBE" != "1" ]]; then
    run_audio_bink_probe
fi
run_playtest_capture
analyze_all
