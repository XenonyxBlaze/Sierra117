#!/usr/bin/env bash
# Cycle 19: Multi-map Campaign 2304x1280 live smoke sweep
# Tests 020_base, 040_voi, 070_waste, 100_citadel, 120_halo with unified halo3_shaders.{pack,h3msl}.
set -euo pipefail

BIN="${BIN:-./build/halo3}"
DISC="${DISC:-local/disc}"
HOME_DIR="${HOME_DIR:-$PWD/build/tmp_c19_sweep_home}"
OUT_DIR="${OUT_DIR:-$PWD/build/frames_c19_sweep}"
RES_SCALE="${RES_SCALE:-2}"
DURATION="${DURATION:-45}"
PREWARM_DIR="${PREWARM_DIR:-$PWD/build/prewarm}"
MAPS="${MAPS:-020_base 040_voi 070_waste 100_citadel 120_halo}"

[[ -x "$BIN" ]] || { echo "FAIL: missing $BIN" >&2; exit 1; }
[[ -d "$DISC" ]] || { echo "FAIL: missing $DISC" >&2; exit 1; }

rm -rf "$HOME_DIR" "$OUT_DIR"
mkdir -p "$HOME_DIR/Library/Application Support/halo3" "$OUT_DIR"
if [[ -f "$PREWARM_DIR/metal_pso.metallib" ]]; then
    cp "$PREWARM_DIR"/metal_pso*.metallib "$HOME_DIR/Library/Application Support/halo3/"
fi

count() { grep -cE "$1" "$2" 2>/dev/null || true; }

FAIL=0
for map in $MAPS; do
    mdir="$OUT_DIR/$map"
    log="$mdir/boot.log"
    mkdir -p "$mdir"
    rm -f "$HOME_DIR/Library/Application Support/halo3/console.lock"

    env -u HALO3_SHADER_PACK -u HALO3_SHADER_PACK_MSL \
        HOME="$HOME_DIR" \
        HALO3_RENDERER=metal \
        HALO3_VULKAN=1 \
        HALO3_DISC="$DISC" \
        HALO3_PROBE_MAP="$map" \
        HALO3_PROBE_INSERTION=1 \
        HALO3_HEADLESS=1 \
        HALO3_RES_SCALE="$RES_SCALE" \
        HALO3_SKIP_INTRO=1 \
        HALO3_DUMP_FRAMES="$mdir" \
        HALO3_DUMP_EVERY=20 \
        HALO3_PIPELINE_CACHE=1 \
        HALO3_INPUT_SCRIPT="12000:space:100,15000:space:100" \
        "$BIN" > "$log" 2>&1 &
    pid=$!
    sleep "$DURATION"
    kill -TERM "$pid" 2>/dev/null || true
    set +e
    wait "$pid"
    rc=$?
    set -e

    xpc=$(count 'XPC_ERROR|XPC connection' "$log")
    segv=$(count 'port: signal SIGSEGV' "$log")
    ill=$(count 'port: signal SIGILL' "$log")
    abrt=$(count 'port: signal SIGABRT' "$log")
    midpass=$(count 'called inside render pass' "$log")
    ser=$(count 'serializeToURL error' "$log")
    packed=$(grep -oE 'loaded [0-9]+ translated shaders' "$log" | head -n1 || echo "none")

    read -r total nonzero res_ok < <(python3 - "$mdir" <<'PY'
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
    echo "[$map] rc=$rc frames=$nonzero/$total res_2304x1280=$res_ok/$total xpc=$xpc segv=$segv ser=$ser shaders=\"$packed\""
    if [[ "$nonzero" -lt 1 || "$res_ok" -ne "$total" || "$xpc" -ne 0 || "$segv" -ne 0 || "$ill" -ne 0 || "$abrt" -ne 0 || "$midpass" -ne 0 || "$ser" -ne 0 ]]; then
        echo "FAIL [$map]"
        FAIL=1
    fi
done

if [[ "$FAIL" -eq 0 ]]; then
    echo "RESULT=PASS"
else
    echo "RESULT=FAIL"
    exit 1
fi
