#!/usr/bin/env bash
# Phase 4C: Heavy-combat 60 FPS stress test (uncapped HALO3_FPS=0)
# Tests deeper combat/particle checkpoints on 050_floodvoi (insertion 2) and
# 010_jungle (45s walkthrough into jungle combat) verifying >= 60 FPS sustained.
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
    local ins="$2"
    local scale="$3"
    local dur="$4"
    local script="$5"
    local home_dir="$OUT_DIR/home_${map}_ins${ins}_${scale}x"
    local log="$OUT_DIR/${map}_ins${ins}_${scale}x.log"
    mkdir -p "$home_dir/Library/Application Support/halo3"
    if [[ -f "$PREWARM_DIR/metal_pso.metallib" ]]; then
        cp "$PREWARM_DIR"/metal_pso*.metallib "$home_dir/Library/Application Support/halo3/"
    fi

    HOME="$home_dir" \
    HALO3_RENDERER=metal \
    HALO3_VULKAN=1 \
    HALO3_DISC="$DISC" \
    HALO3_PROBE_MAP="$map" \
    HALO3_PROBE_INSERTION="$ins" \
    HALO3_HEADLESS=1 \
    HALO3_SKIP_INTRO=1 \
    HALO3_PIPELINE_CACHE=1 \
    HALO3_PIPELINE_ASYNC=1 \
    HALO3_FPS=0 \
    HALO3_RES_SCALE="$scale" \
    HALO3_FRAME_STATS=60 \
    HALO3_INPUT_SCRIPT="$script" \
    "$BIN" > "$log" 2>&1 &
    local pid=$!
    sleep "$dur"
    kill -TERM "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true

    local segv xpc peak_fps steady_fps pso_over2
    segv=$(grep -cE 'port: signal SIGSEGV' "$log" 2>/dev/null || true)
    xpc=$(grep -cE 'XPC_ERROR|XPC connection' "$log" 2>/dev/null || true)
    peak_fps=$(grep -E 'frame stats: frames' "$log" | sed -E 's/.*\(([0-9.]+) FPS\).*/\1/' | sort -rn | head -n1 || echo "0")
    steady_fps=$(grep -E 'frame stats: frames' "$log" | tail -n3 | sed -E 's/.*\(([0-9.]+) FPS\).*/\1/' | awk '{s+=$1; n++} END { if(n>0) printf "%.1f", s/n; else print "0" }')
    pso_over2=$(grep -E 'pipeline creations and waits on the draw thread:' "$log" | tail -n1 | sed -E 's/.* ([0-9]+) over 2 ms.*/\1/' || echo "0")
    echo "[$map ins=$ins ${scale}x] steady_fps=${steady_fps} peak_fps=${peak_fps} pso_stalls_over_2ms=${pso_over2} segv=${segv} xpc=${xpc}"
    [[ "$segv" -eq 0 && "$xpc" -eq 0 && "$pso_over2" -eq 0 ]]
    if [[ "$scale" -eq 1 ]]; then
        awk -v fps="$steady_fps" 'BEGIN { exit (fps >= 60.0) ? 0 : 1 }'
    fi
}

run_case "050_floodvoi" "2" "1" "35" "10000:space:100,12000:w:18000,15000:fire:5000,22000:fire:5000"
run_case "010_jungle"   "1" "1" "45" "12000:space:100,15000:space:100,18000:w:25000,26000:fire:4000,32000:fire:4000"
echo "RESULT=PASS"
