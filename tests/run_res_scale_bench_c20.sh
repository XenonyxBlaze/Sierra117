#!/usr/bin/env bash
# Cycle 20: Render-scale FPS & AMD Radeon Pro 5300M VRAM benchmark (RES_SCALE=1, 2, 3)
set -euo pipefail

BIN="${BIN:-./build/halo3}"
DISC="${DISC:-local/disc}"
HOME_DIR="${HOME_DIR:-$PWD/build/tmp_c20_scale_home}"
OUT_DIR="${OUT_DIR:-$PWD/build/frames_c20_scale}"
PREWARM_DIR="${PREWARM_DIR:-$PWD/build/prewarm}"
MAP="${MAP:-010_jungle}"
DURATION="${DURATION:-35}"
SCALES="${SCALES:-1 2 3}"

[[ -x "$BIN" ]] || { echo "FAIL: missing $BIN" >&2; exit 1; }
[[ -d "$DISC" ]] || { echo "FAIL: missing $DISC" >&2; exit 1; }

rm -rf "$HOME_DIR" "$OUT_DIR"
mkdir -p "$HOME_DIR/Library/Application Support/halo3" "$OUT_DIR"
if [[ -f "$PREWARM_DIR/metal_pso.metallib" ]]; then
    cp "$PREWARM_DIR"/metal_pso*.metallib "$HOME_DIR/Library/Application Support/halo3/"
fi

sample_vram_mib() {
    ioreg -r -c AMDRadeonX6000_AMDNavi14GraphicsAccelerator -d 2 2>/dev/null | \
        python3 -c '
import re, sys
s = sys.stdin.read()
m = re.search(r"\"inUseVidMemoryBytes\"=(\d+)", s)
print(f"{int(m.group(1))/(1024*1024):.1f}" if m else "0.0")
'
}

FAIL=0
for scale in $SCALES; do
    log="$OUT_DIR/${MAP}_s${scale}.log"
    rm -f "$HOME_DIR/Library/Application Support/halo3/console.lock"

    env -u HALO3_SHADER_PACK -u HALO3_SHADER_PACK_MSL -u HALO3_DUMP_FRAMES \
        HOME="$HOME_DIR" \
        HALO3_RENDERER=metal \
        HALO3_VULKAN=1 \
        HALO3_DISC="$DISC" \
        HALO3_PROBE_MAP="$MAP" \
        HALO3_PROBE_INSERTION=1 \
        HALO3_HEADLESS=1 \
        HALO3_RES_SCALE="$scale" \
        HALO3_SKIP_INTRO=1 \
        HALO3_PIPELINE_CACHE=1 \
        HALO3_FRAME_STATS=60 \
        HALO3_INPUT_SCRIPT="12000:space:100" \
        "$BIN" > "$log" 2>&1 &
    pid=$!

    peak_vram="0.0"
    end_t=$((SECONDS + DURATION))
    while [[ "$SECONDS" -lt "$end_t" ]] && kill -0 "$pid" 2>/dev/null; do
        v=$(sample_vram_mib)
        peak_vram=$(python3 -c "print(max(float('$peak_vram'), float('$v')))")
        sleep 2
    done
    kill -TERM "$pid" 2>/dev/null || true
    set +e
    wait "$pid"
    rc=$?
    set -e

    xpc=$(grep -cE 'XPC_ERROR|XPC connection' "$log" 2>/dev/null || true)
    segv=$(grep -cE 'port: signal SIGSEGV' "$log" 2>/dev/null || true)
    ser=$(grep -cE 'serializeToURL error' "$log" 2>/dev/null || true)
    res_line=$(grep -E 'back buffer .* rendered at' "$log" | tail -n1 || echo "none")
    steady=$(python3 - "$log" <<'PY'
import re, sys
fps = []
gpu = []
for line in open(sys.argv[1], errors='replace'):
    m = re.search(r'frames (\d+)\.\.(\d+): [0-9.]+ ms/frame \(([0-9.]+) FPS\)', line)
    if m:
        f0, f = int(m.group(1)), float(m.group(3))
        if f0 >= 121:
            fps.append(f)
    gm = re.search(r'GPU ([0-9.]+) ms/frame', line)
    if gm and fps:
        gpu.append(float(gm.group(1)))
if fps:
    avg_g = f"{sum(gpu)/len(gpu):.2f}" if gpu else "none"
    print(f"steady_fps={sum(fps)/len(fps):.2f} peak_fps={max(fps):.1f} avg_gpu_ms={avg_g} windows={len(fps)}")
else:
    print("steady_fps=none avg_gpu_ms=none windows=0")
PY
)
    echo "[scale=${scale}x] rc=$rc $steady peak_vram_mib=$peak_vram xpc=$xpc segv=$segv ser=$ser ($res_line)"
    if [[ "$xpc" -ne 0 || "$segv" -ne 0 || "$ser" -ne 0 ]]; then
        FAIL=1
    fi
done

[[ "$FAIL" -eq 0 ]] && echo "RESULT=PASS" || { echo "RESULT=FAIL"; exit 1; }
