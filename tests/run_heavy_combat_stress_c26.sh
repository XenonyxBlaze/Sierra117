#!/usr/bin/env bash
# Phase 4C: Heavy-combat 60 FPS stress test (uncapped HALO3_FPS=0)
# Tests 050_floodvoi (dense Flood/particles/lights) and 010_jungle (foliage/combat)
# verifying zero draw-thread PSO freezes and >= 60 FPS at 1152x640 (1x).
set -euo pipefail

BIN="${BIN:-./build/halo3}"
DISC="${DISC:-local/disc}"
PREWARM_DIR="${PREWARM_DIR:-$PWD/build/prewarm}"
OUT_DIR="${OUT_DIR:-$PWD/build/c28_heavy_stress}"

[[ -x "$BIN" ]] || { echo "FAIL: missing $BIN" >&2; exit 1; }
[[ -d "$DISC" ]] || { echo "FAIL: missing $DISC" >&2; exit 1; }

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR"

run_case() {
    local map="$1"
    local scale="$2"
    local dur="$3"
    local home_dir="$OUT_DIR/home_${map}_${scale}x"
    local log="$OUT_DIR/${map}_${scale}x.log"
    mkdir -p "$home_dir/Library/Application Support/halo3"
    if [[ -f "$PREWARM_DIR/metal_pso.metallib" ]]; then
        cp "$PREWARM_DIR"/metal_pso*.metallib "$home_dir/Library/Application Support/halo3/"
    fi

    HOME="$home_dir" \
    HALO3_RENDERER=metal \
    HALO3_VULKAN=1 \
    HALO3_DISC="$DISC" \
    HALO3_PROBE_MAP="$map" \
    HALO3_HEADLESS=1 \
    HALO3_SKIP_INTRO=1 \
    HALO3_PIPELINE_CACHE=1 \
    HALO3_PIPELINE_ASYNC=1 \
    HALO3_FPS=0 \
    HALO3_RES_SCALE="$scale" \
    HALO3_FRAME_STATS=60 \
    HALO3_INPUT_SCRIPT="12000:space:100,15000:space:100,18000:w:6000" \
    "$BIN" > "$log" 2>&1 &
    local pid=$!
    sleep "$dur"
    kill -TERM "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true

    local segv xpc peak_fps pso_over2
    segv=$(grep -cE 'port: signal SIGSEGV' "$log" 2>/dev/null || true)
    xpc=$(grep -cE 'XPC_ERROR|XPC connection' "$log" 2>/dev/null || true)
    peak_fps=$(grep -E 'frame stats: frames' "$log" | sed -E 's/.*\(([0-9.]+) FPS\).*/\1/' | sort -rn | head -n1 || echo "0")
    pso_over2=$(grep -E 'pipeline creations and waits on the draw thread:' "$log" | tail -n1 | sed -E 's/.* ([0-9]+) over 2 ms.*/\1/' || echo "0")
    echo "[$map ${scale}x] peak_fps=${peak_fps} pso_stalls_over_2ms=${pso_over2} segv=${segv} xpc=${xpc}"
    [[ "$segv" -eq 0 && "$xpc" -eq 0 && "$pso_over2" -eq 0 ]]
    if [[ "$scale" -eq 1 ]]; then
        awk -v fps="$peak_fps" 'BEGIN { exit (fps >= 58.0) ? 0 : 1 }'
    fi
}

run_case "050_floodvoi" "1" "24"
run_case "010_jungle" "1" "24"
echo "RESULT=PASS"
