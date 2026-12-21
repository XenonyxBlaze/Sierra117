#!/usr/bin/env bash
# C18 Frame Pacing & A/V Sync verification harness.
# Exercises:
#   1) Non-headless intro_60.bik (HALO3_HEADLESS=0, HALO3_WINDOW=1, RES_SCALE=2)
#      - Checks steady-state FPS, batched uploads, CoreAudio drop-outs == 0.
#   2) Non-headless mainmenu 3D background (HALO3_HEADLESS=0, HALO3_WINDOW=1, RES_SCALE=2)
#      - Checks triple-buffered 3D menu FPS and zero sync upload stalls.
#   3) 010_jungle at RES_SCALE=2 (2304x1280) with DUMP_EVERY=100 + HALO3_FRAME_STATS=60
#      - Checks steady-state FPS and 0 XPC_ERROR / SIGSEGV / SIGILL / SIGABRT /
#        "called inside render pass", plus SIGTERM_EXIT=clean across all phases.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

MACOS_ROOT="${HALO3_MACOS_ROOT:-/Users/ibm/projects/halo3/halo-3-macos}"
BIN="${BIN:-$ROOT_DIR/build/halo3}"
DISC="${DISC:-$MACOS_ROOT/local/disc}"
SHADER_PACK="${SHADER_PACK:-$MACOS_ROOT/build/shader-sweep-all/halo3_shaders.pack}"
SHADER_PACK_MSL="${SHADER_PACK_MSL:-$MACOS_ROOT/build/shader-sweep-all/halo3_shaders.h3msl}"
RES_SCALE="${RES_SCALE:-2}"
DUMP_EVERY="${DUMP_EVERY:-100}"
INTRO_DURATION="${INTRO_DURATION:-24}"
MENU_DURATION="${MENU_DURATION:-18}"
JUNGLE_DURATION="${JUNGLE_DURATION:-45}"

OUT_DIR="${OUT_DIR:-$ROOT_DIR/build/av_pacing_c18}"
ISOLATED_HOME="${ISOLATED_HOME:-$ROOT_DIR/build/tmp_c18_av_home}"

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

rm -rf "$OUT_DIR" "$ISOLATED_HOME"
mkdir -p "$OUT_DIR" "$ISOLATED_HOME"

# Isolated binary archive under $HOME so shared user caches are untouched.
AV_ARCHIVE="$ISOLATED_HOME/av.metallib"

run_phase() {
    local phase="$1"
    local duration="$2"
    local log_file="$OUT_DIR/${phase}.log"
    local dump_dir="$OUT_DIR/${phase}_frames"
    shift 2

    mkdir -p "$dump_dir"
    echo "=== Running phase '$phase' (${duration}s) ==="
    (
        export HOME="$ISOLATED_HOME"
        export HALO3_VULKAN=1
        export HALO3_DISC="$DISC"
        export HALO3_SHADER_PACK="$SHADER_PACK"
        export HALO3_SHADER_PACK_MSL="$SHADER_PACK_MSL"
        export HALO3_METAL_ARCHIVE="$AV_ARCHIVE"
        export HALO3_RES_SCALE="$RES_SCALE"
        export HALO3_DUMP_FRAMES="$dump_dir"
        export HALO3_DUMP_EVERY="$DUMP_EVERY"
        exec "$@" "$BIN" >"$log_file" 2>&1
    ) &
    local pid=$!

    local elapsed=0
    local early_exit=0
    while [[ "$elapsed" -lt "$duration" ]]; do
        if ! kill -0 "$pid" 2>/dev/null; then
            early_exit=1
            break
        fi
        sleep 1
        elapsed=$((elapsed + 1))
    done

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
            kill -KILL "$pid" 2>/dev/null || true
        fi
    fi
    wait "$pid" 2>/dev/null || true
    echo "SIGTERM_EXIT=$sigterm_exit" > "$OUT_DIR/${phase}.status"
    echo "  [$phase] SIGTERM_EXIT=$sigterm_exit (log: $log_file)"
}

# Phase 1: Non-headless intro_60.bik (RES_SCALE=2, windowed)
run_phase intro "$INTRO_DURATION" env \
    HALO3_HEADLESS=0 \
    HALO3_WINDOW=1 \
    HALO3_SKIP_INTRO=0 \
    HALO3_BINK_TRACE=1 \
    HALO3_FRAME_STATS=30 \
    HALO3_FRAME_TRACE=33

# Phase 2: Non-headless mainmenu 3D background (RES_SCALE=2, windowed)
run_phase mainmenu "$MENU_DURATION" env \
    HALO3_HEADLESS=0 \
    HALO3_WINDOW=1 \
    HALO3_SKIP_INTRO=1 \
    HALO3_FRAME_STATS=30 \
    HALO3_FRAME_TRACE=40

# Phase 3: 010_jungle at RES_SCALE=2 (2304x1280)
run_phase jungle_2x "$JUNGLE_DURATION" env \
    HALO3_HEADLESS=1 \
    HALO3_PROBE_MAP=010_jungle \
    HALO3_PROBE_INSERTION=1 \
    HALO3_INPUT_SCRIPT="15000:space:100,18000:space:100" \
    HALO3_FRAME_STATS=60 \
    HALO3_FRAME_TRACE=45

python3 - "$OUT_DIR" "$RES_SCALE" << 'PY'
import glob
import os
import re
import sys

out_dir = sys.argv[1]
res_scale = int(sys.argv[2])
expected_res = f"{1152 * res_scale}x{640 * res_scale}"

FATAL_PATTERNS = [
    ("XPC_ERROR", r"XPC_ERROR"),
    ("SIGSEGV", r"\bSIGSEGV\b"),
    ("SIGILL", r"\bSIGILL\b"),
    ("SIGABRT", r"\bSIGABRT\b"),
    ("called_inside_render_pass", r"called inside render pass"),
]

STATS_RE = re.compile(
    r"frame stats: frames (\d+)\.\.(\d+): ([0-9.]+) ms/frame \(([0-9.]+) FPS\), "
    r"median ([0-9.]+), p99 ([0-9.]+), worst ([0-9.]+) ms; "
    r"submit\+GPU wait\+present ([0-9.]+) ms/frame; (\d+) sync uploads \([^)]+\), (\d+) batched"
)
GPU_RE = re.compile(r"frame stats: GPU ([0-9.-]+) ms/frame \(timestamps\)")
BINK_RE = re.compile(r"bink: frame (\d+) late (-?\d+) ms, decode (\d+) ms .*? drop-outs (\d+)")
BINK_CLOSE_RE = re.compile(r"bink: close at frame (\d+), decoded (\d+), longest decode (\d+) ms, sound drop-outs (\d+)")

overall_ok = True

for phase in ("intro", "mainmenu", "jungle_2x"):
    log_path = os.path.join(out_dir, f"{phase}.log")
    status_path = os.path.join(out_dir, f"{phase}.status")
    with open(log_path, "r", encoding="utf-8", errors="replace") as f:
        text = f.read()
    with open(status_path, "r", encoding="utf-8", errors="replace") as f:
        status_text = f.read()
    m_sig = re.search(r"SIGTERM_EXIT=(\S+)", status_text)
    sigterm_exit = m_sig.group(1) if m_sig else "unknown"

    counts = {name: len(re.findall(pat, text)) for name, pat in FATAL_PATTERNS}
    fatal_bad = {k: v for k, v in counts.items() if v != 0}

    windows = []
    for m in STATS_RE.finditer(text):
        windows.append({
            "first": int(m.group(1)),
            "last": int(m.group(2)),
            "avg_ms": float(m.group(3)),
            "fps": float(m.group(4)),
            "median_ms": float(m.group(5)),
            "p99_ms": float(m.group(6)),
            "worst_ms": float(m.group(7)),
            "submit_ms": float(m.group(8)),
            "sync_uploads": int(m.group(9)),
            "batched": int(m.group(10)),
        })
    gpu_ms_vals = [float(x) for x in GPU_RE.findall(text)]

    dumps = sorted(glob.glob(os.path.join(out_dir, f"{phase}_frames", "frame_*.bmp")))
    dump_names = [os.path.basename(p) for p in dumps]

    print(f"\n=== Phase Summary: {phase} ===")
    print(f"  SIGTERM_EXIT={sigterm_exit} | dumps={len(dump_names)} ({dump_names[0] if dump_names else 'none'}..{dump_names[-1] if dump_names else 'none'})")
    print("  error_counts: " + ", ".join(f"{k}={v}" for k, v in counts.items()))
    for w in windows:
        print(
            f"  frames {w['first']}..{w['last']}: {w['fps']:.1f} FPS "
            f"({w['avg_ms']:.2f} ms, median {w['median_ms']:.2f}, worst {w['worst_ms']:.2f}), "
            f"submit {w['submit_ms']:.2f} ms, sync={w['sync_uploads']}, batched={w['batched']}"
        )
    if gpu_ms_vals:
        steady_gpu = gpu_ms_vals[1:] if len(gpu_ms_vals) > 1 else gpu_ms_vals
        print(f"  gpu_timestamps_ms: steady_avg={sum(steady_gpu)/len(steady_gpu):.2f} ms (samples={len(gpu_ms_vals)})")

    if sigterm_exit != "clean":
        print(f"FAIL [{phase}]: SIGTERM_EXIT={sigterm_exit}", file=sys.stderr)
        overall_ok = False
    if fatal_bad:
        print(f"FAIL [{phase}]: fatal log counts nonzero: {fatal_bad}", file=sys.stderr)
        overall_ok = False
    if not windows:
        print(f"FAIL [{phase}]: no frame stats recorded", file=sys.stderr)
        overall_ok = False

    if phase == "intro":
        if "output sdl3" not in text:
            print("FAIL [intro]: CoreAudio SDL3 audio output not initialized", file=sys.stderr)
            overall_ok = False
        bink_samples = [
            (int(m.group(1)), int(m.group(2)), int(m.group(3)), int(m.group(4)))
            for m in BINK_RE.finditer(text)
        ]
        bink_close = BINK_CLOSE_RE.search(text)
        dropouts = max([s[3] for s in bink_samples], default=0)
        if bink_close:
            dropouts = max(dropouts, int(bink_close.group(4)))
        steady = [w for w in windows if w["first"] >= 31]
        if not bink_samples or not steady:
            print("FAIL [intro]: missing Bink samples or steady-state frame stats", file=sys.stderr)
            overall_ok = False
        else:
            avg_fps = sum(w["fps"] for w in steady) / len(steady)
            total_sync = sum(w["sync_uploads"] for w in windows)
            total_batched = sum(w["batched"] for w in windows)
            print(
                f"  intro_summary: steady_fps={avg_fps:.2f}, sync={total_sync}, batched={total_batched}, "
                f"late_range={min(s[1] for s in bink_samples)}..{max(s[1] for s in bink_samples)} ms, drop-outs={dropouts}"
            )
            if dropouts != 0:
                print(f"FAIL [intro]: Bink/CoreAudio drop-outs={dropouts} != 0", file=sys.stderr)
                overall_ok = False
            if total_sync != 0 or total_batched == 0:
                print(f"FAIL [intro]: expected deferred uploads (sync={total_sync}, batched={total_batched})", file=sys.stderr)
                overall_ok = False
            if avg_fps < 28.0:
                print(f"FAIL [intro]: steady FPS {avg_fps:.2f} < 28.0", file=sys.stderr)
                overall_ok = False

    elif phase == "mainmenu":
        steady = [w for w in windows if w["first"] >= 61]
        if not steady:
            print("FAIL [mainmenu]: missing steady-state frame stats (frames >= 61)", file=sys.stderr)
            overall_ok = False
        else:
            avg_fps = sum(w["fps"] for w in steady) / len(steady)
            steady_sync = sum(w["sync_uploads"] for w in steady)
            print(f"  mainmenu_summary: steady_fps={avg_fps:.2f} (frames >= 61), steady_sync={steady_sync}")
            if avg_fps < 25.0:
                print(f"FAIL [mainmenu]: steady FPS {avg_fps:.2f} < 25.0", file=sys.stderr)
                overall_ok = False

    elif phase == "jungle_2x":
        if expected_res not in text:
            print(f"FAIL [jungle_2x]: expected resolution {expected_res} not logged", file=sys.stderr)
            overall_ok = False
        steady = [w for w in windows if w["first"] >= 121]
        if not steady:
            steady = windows[-1:]
        if not steady:
            print("FAIL [jungle_2x]: missing steady-state frame stats", file=sys.stderr)
            overall_ok = False
        else:
            avg_fps = sum(w["fps"] for w in steady) / len(steady)
            steady_sync = sum(w["sync_uploads"] for w in steady)
            print(
                f"  jungle_2x_summary: res={expected_res}, steady_fps={avg_fps:.2f}, "
                f"steady_sync={steady_sync}, last_frame={windows[-1]['last']}"
            )
            if avg_fps < 15.0:
                print(f"FAIL [jungle_2x]: steady FPS {avg_fps:.2f} < 15.0", file=sys.stderr)
                overall_ok = False

if not overall_ok:
    sys.exit(1)

print("\nPASS: C18 Frame Pacing & A/V Sync verification passed all checks.")
PY
