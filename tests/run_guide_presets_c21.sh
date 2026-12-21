#!/usr/bin/env bash
# Cycle 21: Xbox Guide toggle + KBM preset switching (modern vs classic) verification
set -euo pipefail

BIN="${BIN:-./build/halo3}"
DISC="${DISC:-local/disc}"
HOME_DIR="${HOME_DIR:-$PWD/build/tmp_c21_guide_home}"
OUT_DIR="${OUT_DIR:-$PWD/build/frames_c21_guide}"
PREWARM_DIR="${PREWARM_DIR:-$PWD/build/prewarm}"

[[ -x "$BIN" ]] || { echo "FAIL: missing $BIN" >&2; exit 1; }
[[ -d "$DISC" ]] || { echo "FAIL: missing $DISC" >&2; exit 1; }

rm -rf "$HOME_DIR" "$OUT_DIR"
mkdir -p "$HOME_DIR/Library/Application Support/halo3" "$OUT_DIR"
if [[ -f "$PREWARM_DIR/metal_pso.metallib" ]]; then
    cp "$PREWARM_DIR"/metal_pso*.metallib "$HOME_DIR/Library/Application Support/halo3/"
fi

FAIL=0
for preset in modern classic; do
    pdir="$OUT_DIR/$preset"
    log="$pdir/boot.log"
    mkdir -p "$pdir"
    rm -f "$HOME_DIR/Library/Application Support/halo3/console.lock"

    env -u HALO3_SHADER_PACK -u HALO3_SHADER_PACK_MSL \
        HOME="$HOME_DIR" \
        HALO3_RENDERER=metal \
        HALO3_VULKAN=1 \
        HALO3_DISC="$DISC" \
        HALO3_HEADLESS=1 \
        HALO3_RES_SCALE=2 \
        HALO3_SKIP_INTRO=1 \
        HALO3_KBM_PRESET="$preset" \
        HALO3_KBM_TRACE=1 \
        HALO3_DUMP_FRAMES="$pdir" \
        HALO3_DUMP_EVERY=30 \
        HALO3_PIPELINE_CACHE=1 \
        HALO3_INPUT_SCRIPT="10000:home:120,12000:escape:120,14000:down:80,15500:space:100" \
        "$BIN" > "$log" 2>&1 &
    pid=$!
    sleep 22
    kill -TERM "$pid" 2>/dev/null || true
    set +e
    wait "$pid"
    rc=$?
    set -e

    xpc=$(grep -cE 'XPC_ERROR|XPC connection' "$log" 2>/dev/null || true)
    segv=$(grep -cE 'port: signal SIGSEGV' "$log" 2>/dev/null || true)
    ser=$(grep -cE 'serializeToURL error' "$log" 2>/dev/null || true)
    lobby=$(grep -cE 'life cycle: none -> pre-game lobby' "$log" 2>/dev/null || true)

    read -r total nonzero res_ok < <(python3 - "$pdir" <<'PY'
import os, sys
d = sys.argv[1]
tot = nz = ok = 0
for f in sorted(os.listdir(d)):
    if not f.endswith('.ppm'): continue
    data = open(os.path.join(d, f), 'rb').read()
    parts, i = [], 0
    while len(parts) < 4:
        while data[i:i+1].isspace(): i += 1
        j = i
        while not data[j:j+1].isspace(): j += 1
        parts.append(data[i:j]); i = j
    w, h = int(parts[1]), int(parts[2])
    px = data[i+1:]
    if len(px) < w*h*3: continue
    tot += 1
    if w == 2304 and h == 1280: ok += 1
    if any(px[k] or px[k+1] or px[k+2] for k in range(0, len(px), 48)): nz += 1
print(tot, nz, ok)
PY
)
    echo "[$preset] rc=$rc lobby=$lobby frames=$nonzero/$total res_2304x1280=$res_ok/$total xpc=$xpc segv=$segv ser=$ser"
    if [[ "$nonzero" -lt 2 || "$res_ok" -ne "$total" || "$xpc" -ne 0 || "$segv" -ne 0 || "$ser" -ne 0 ]]; then
        FAIL=1
    fi
done

[[ "$FAIL" -eq 0 ]] && echo "RESULT=PASS" || { echo "RESULT=FAIL"; exit 1; }
