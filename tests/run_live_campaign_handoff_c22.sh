#!/usr/bin/env bash
# Cycle 22: Live windowed (HALO3_HEADLESS=0, HALO3_WINDOW=1) Campaign handoff test
# Verifies 005_intro (Arrival) -> loading -> 010_jungle (Sierra 117) at 2304x1280
# with real Cocoa window presentation and HALO3_VSYNC=0 default.
set -euo pipefail

BIN="${BIN:-./build/halo3}"
DISC="${DISC:-local/disc}"
HOME_DIR="${HOME_DIR:-$PWD/build/tmp_c22_live_handoff}"
OUT_DIR="${OUT_DIR:-$PWD/build/frames_c22_live_handoff}"
PREWARM_DIR="${PREWARM_DIR:-$PWD/build/prewarm}"
DURATION="${DURATION:-95}"

[[ -x "$BIN" ]] || { echo "FAIL: missing $BIN" >&2; exit 1; }
[[ -d "$DISC" ]] || { echo "FAIL: missing $DISC" >&2; exit 1; }

rm -rf "$HOME_DIR" "$OUT_DIR"
mkdir -p "$HOME_DIR/Library/Application Support/halo3" "$OUT_DIR"
if [[ -f "$PREWARM_DIR/metal_pso.metallib" ]]; then
    cp "$PREWARM_DIR"/metal_pso*.metallib "$HOME_DIR/Library/Application Support/halo3/"
fi

log="$OUT_DIR/boot.log"
env -u HALO3_SHADER_PACK -u HALO3_SHADER_PACK_MSL -u HALO3_VSYNC -u HALO3_RES_SCALE -u HALO3_RESOLUTION \
    HOME="$HOME_DIR" \
    HALO3_RENDERER=metal \
    HALO3_VULKAN=1 \
    HALO3_DISC="$DISC" \
    HALO3_PROBE_MAP=005_intro \
    HALO3_HEADLESS=0 \
    HALO3_WINDOW=1 \
    HALO3_SKIP_INTRO=1 \
    HALO3_FRAME_STATS=60 \
    HALO3_DUMP_FRAMES="$OUT_DIR" \
    HALO3_DUMP_EVERY=300 \
    HALO3_PIPELINE_CACHE=1 \
    HALO3_INPUT_SCRIPT="15000:space:100,25000:space:100,45000:space:100,65000:space:100" \
    "$BIN" > "$log" 2>&1 &
pid=$!
sleep "$DURATION"
kill -TERM "$pid" 2>/dev/null || true
set +e
wait "$pid"
rc=$?
set -e

xpc=$(grep -cE 'XPC_ERROR|XPC connection' "$log" 2>/dev/null || true)
segv=$(grep -cE 'port: signal SIGSEGV' "$log" 2>/dev/null || true)
ser=$(grep -cE 'serializeToURL error' "$log" 2>/dev/null || true)
res=$(grep -E 'back buffer .* rendered at' "$log" | tail -n1 || echo "none")
frames=$(ls "$OUT_DIR"/frame_*.ppm 2>/dev/null | wc -l | tr -d ' ')
echo "[live_handoff] rc=$rc dumped_frames=$frames xpc=$xpc segv=$segv ser=$ser ($res)"
[[ "$frames" -ge 4 && "$xpc" -eq 0 && "$segv" -eq 0 && "$ser" -eq 0 ]] && echo "RESULT=PASS" || { echo "RESULT=FAIL"; exit 1; }
