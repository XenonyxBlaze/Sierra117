#!/usr/bin/env bash
# Cycle 18: natural, UN-SKIPPED live Campaign flow verification
#   mainmenu -> CAMPAIGN LOBBY (countdown) -> START GAME -> 005_intro (Arrival)
# The opening cinematic is NOT skipped: no accept/space is sent after START GAME.
#
# Wraps tests/run_transition_verify_c15.sh for boot/launch/frame dumping, then
# adds Cycle 18 checks:
#   - lifecycle: none -> pre-game lobby -> start game -> in game
#   - letterboxed in-map cinematic frames present after "in game" (Arrival opening)
#   - MTLBinaryArchive serializeToURL errors == 0
#   - no XPC / SIGSEGV / SIGILL / SIGABRT / mid-render-pass errors, clean SIGTERM
#
# Usage: bash tests/run_arrival_live_c18.sh [--analyze-only]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ANALYZE_ONLY=0
[[ "${1:-}" == "--analyze-only" ]] && ANALYZE_ONLY=1

DURATION="${DURATION:-150}"
DUMP_EVERY="${DUMP_EVERY:-30}"
RES_SCALE="${RES_SCALE:-2}"
HOME_DIR="${HOME_DIR:-$PWD/build/tmp_c18_arrival_home}"
OUT_DIR="${OUT_DIR:-build/frames_c18_arrival_live}"
CLEAN_HOME="${CLEAN_HOME:-1}"
METAL_ARCHIVE="${METAL_ARCHIVE:-$HOME_DIR/arrival.metallib}"
# down -> CAMPAIGN, accept -> CAMPAIGN LOBBY, accept -> START GAME. Nothing after that.
INPUT_SCRIPT="${INPUT_SCRIPT:-18000:down:80,20000:space:100,24000:space:100}"
MIN_CINEMATIC_FRAMES="${MIN_CINEMATIC_FRAMES:-10}"

if [[ "$ANALYZE_ONLY" -eq 0 ]]; then
    set +e
    DURATION="$DURATION" DUMP_EVERY="$DUMP_EVERY" RES_SCALE="$RES_SCALE" \
    HOME_DIR="$HOME_DIR" OUT_DIR="$OUT_DIR" CLEAN_HOME="$CLEAN_HOME" \
    METAL_ARCHIVE="$METAL_ARCHIVE" INPUT_SCRIPT="$INPUT_SCRIPT" \
        bash "$SCRIPT_DIR/run_transition_verify_c15.sh"
    C15_RC=$?
    set -e
    echo "C15_HARNESS_RC=$C15_RC (informational; C15 expects skip-driven markers)"
fi

LOG="$OUT_DIR/boot.log"
[[ -f "$LOG" ]] || { echo "FAIL: missing $LOG" >&2; exit 1; }

count() { grep -cE "$1" "$LOG" 2>/dev/null || true; }

LOBBY=$(count 'life cycle: none -> pre-game lobby')
START=$(count 'life cycle: pre-game lobby -> start game')
INGAME=$(count 'life cycle: start game -> in game')
SERIALIZE_ERR=$(count 'serializeToURL error')
XPC=$(count 'XPC_ERROR|XPC connection')
SEGV=$(count 'port: signal SIGSEGV')
SIGILL_N=$(count 'port: signal SIGILL')
SIGABRT_N=$(count 'port: signal SIGABRT')
MIDPASS=$(count 'called inside render pass')
SIGTERM_EXIT=$(grep -E '^SIGTERM_EXIT=' "$OUT_DIR/timing.env" 2>/dev/null | cut -d= -f2 || echo unknown)

# Frame analysis: letterboxed cinematic frames have black top/bottom bars with
# non-black content in the middle band.
read -r TOTAL NONZERO CINEMATIC FIRST_CINE LAST_CINE < <(python3 - "$OUT_DIR" <<'PY'
import os, sys
d = sys.argv[1]
def load(p):
    data = open(p, 'rb').read()
    parts, i = [], 0
    while len(parts) < 4:
        while data[i:i+1].isspace(): i += 1
        j = i
        while not data[j:j+1].isspace(): j += 1
        parts.append(data[i:j]); i = j
    w, h = int(parts[1]), int(parts[2])
    px = data[i+1:]
    return (w, h, px) if len(px) >= w*h*3 else (w, h, None)
def band(w, h, px, y0, y1, step=16):
    s = n = 0
    for y in range(y0, y1, step):
        r = y*w*3
        for x in range(0, w, step):
            o = r + x*3
            s += px[o] + px[o+1] + px[o+2]; n += 1
    return s / max(n, 1)
total = nonzero = cine = 0; first = last = "none"
for name in sorted(f for f in os.listdir(d) if f.endswith('.ppm')):
    w, h, px = load(os.path.join(d, name))
    if px is None: continue
    total += 1
    mid = band(w, h, px, h//4, 3*h//4)
    top = band(w, h, px, 0, h//12)
    bot = band(w, h, px, h - h//12, h)
    if mid > 0 or top > 0 or bot > 0: nonzero += 1
    if top == 0 and bot == 0 and mid > 3.0:
        cine += 1; last = name
        if first == "none": first = name
print(total, nonzero, cine, first, last)
PY
)

echo "=== Cycle 18 Arrival Live (un-skipped) Summary ==="
echo "OUT_DIR=$OUT_DIR"
echo "LIFECYCLE lobby=$LOBBY start=$START in_game=$INGAME"
echo "FRAMES total=$TOTAL nonzero=$NONZERO letterboxed_cinematic=$CINEMATIC first=$FIRST_CINE last=$LAST_CINE"
echo "SERIALIZE_TO_URL_ERRORS=$SERIALIZE_ERR XPC=$XPC SIGSEGV=$SEGV SIGILL=$SIGILL_N SIGABRT=$SIGABRT_N MIDPASS=$MIDPASS SIGTERM_EXIT=$SIGTERM_EXIT"

FAIL=0
[[ "$LOBBY" -ge 1 && "$START" -ge 1 && "$INGAME" -ge 1 ]] || { echo "FAIL: lifecycle incomplete"; FAIL=1; }
[[ "$CINEMATIC" -ge "$MIN_CINEMATIC_FRAMES" ]] || { echo "FAIL: <$MIN_CINEMATIC_FRAMES letterboxed cinematic frames"; FAIL=1; }
[[ "$SERIALIZE_ERR" -eq 0 ]] || { echo "FAIL: serializeToURL errors"; FAIL=1; }
[[ "$XPC" -eq 0 && "$SEGV" -eq 0 && "$SIGILL_N" -eq 0 && "$SIGABRT_N" -eq 0 && "$MIDPASS" -eq 0 ]] || { echo "FAIL: fatal log errors"; FAIL=1; }
[[ "$SIGTERM_EXIT" == "clean" ]] || { echo "FAIL: SIGTERM_EXIT=$SIGTERM_EXIT"; FAIL=1; }

if [[ "$FAIL" -eq 0 ]]; then echo "RESULT=PASS"; else echo "RESULT=FAIL"; exit 1; fi
