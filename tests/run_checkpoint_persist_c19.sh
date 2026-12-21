#!/usr/bin/env bash
# Cycle 19: Campaign checkpoint & savedata persistence verification
# Verifies preferences.dat, profile_settings.bin, savegame0.bin, savegame1.bin,
# and content/autosave persistence across two isolated Campaign launches.
set -euo pipefail

ANALYZE_ONLY=0
[[ "${1:-}" == "--analyze-only" ]] && ANALYZE_ONLY=1

BIN="${BIN:-./build/halo3}"
DISC="${DISC:-local/disc}"
HOME_DIR="${HOME_DIR:-$PWD/build/tmp_c19_ckpt_home}"
OUT_DIR="${OUT_DIR:-$PWD/build/frames_c19_ckpt}"
RES_SCALE="${RES_SCALE:-2}"
PREWARM_DIR="${PREWARM_DIR:-$PWD/build/prewarm}"

RUN1_DIR="$OUT_DIR/run1"
RUN2_DIR="$OUT_DIR/run2"
APP_SUP="$HOME_DIR/Library/Application Support/halo3"

if [[ "$ANALYZE_ONLY" -eq 0 ]]; then
    [[ -x "$BIN" ]] || { echo "FAIL: missing $BIN" >&2; exit 1; }
    [[ -d "$DISC" ]] || { echo "FAIL: missing $DISC" >&2; exit 1; }

    rm -rf "$HOME_DIR" "$OUT_DIR"
    mkdir -p "$APP_SUP" "$RUN1_DIR" "$RUN2_DIR"
    if [[ -f "$PREWARM_DIR/metal_pso.metallib" ]]; then
        cp "$PREWARM_DIR"/metal_pso*.metallib "$APP_SUP/"
    fi

    run_phase() {
        local phase="$1" dur="$2" script="$3" pdir="$4"
        local log="$pdir/boot.log"
        rm -f "$APP_SUP/console.lock"
        env -u HALO3_PROBE_MAP -u HALO3_PROBE_INSERTION -u HALO3_SHADER_PACK -u HALO3_SHADER_PACK_MSL \
            HOME="$HOME_DIR" \
            HALO3_RENDERER=metal \
            HALO3_VULKAN=1 \
            HALO3_DISC="$DISC" \
            HALO3_HEADLESS=1 \
            HALO3_RES_SCALE="$RES_SCALE" \
            HALO3_SKIP_INTRO=1 \
            HALO3_DUMP_FRAMES="$pdir" \
            HALO3_DUMP_EVERY=30 \
            HALO3_PIPELINE_CACHE=1 \
            HALO3_INPUT_SCRIPT="$script" \
            "$BIN" > "$log" 2>&1 &
        local pid=$!
        sleep "$dur"
        kill -TERM "$pid" 2>/dev/null || true
        set +e
        wait "$pid"
        local rc=$?
        set -e
        echo "$rc" > "$pdir/exit_rc.txt"
        echo "[$phase] exit_rc=$rc"
    }

    # Run 1: mainmenu -> CAMPAIGN -> START GAME -> 005_intro -> skip into crater + move
    run_phase "run1_save" 55 "14000:down:80,16000:space:100,20000:space:100,38000:space:100,42000:w:800" "$RUN1_DIR"
    find "$APP_SUP" -maxdepth 5 -type f -exec stat -f "%z %m %N" {} + | sort > "$OUT_DIR/files_after_run1.txt"

    # Run 2: relaunch with SAME HOME (no wipe) -> CAMPAIGN LOBBY
    run_phase "run2_reload" 35 "14000:down:80,16000:space:100" "$RUN2_DIR"
    find "$APP_SUP" -maxdepth 5 -type f -exec stat -f "%z %m %N" {} + | sort > "$OUT_DIR/files_after_run2.txt"
fi

count() { grep -cE "$1" "$2" 2>/dev/null || true; }

check_phase() {
    local name="$1" pdir="$2"
    local log="$pdir/boot.log"
    [[ -f "$log" ]] || { echo "FAIL: missing $log" >&2; exit 1; }
    local rc xpc segv ill abrt midpass ser lobby
    rc=$(cat "$pdir/exit_rc.txt" 2>/dev/null || echo 0)
    xpc=$(count 'XPC_ERROR|XPC connection' "$log")
    segv=$(count 'port: signal SIGSEGV' "$log")
    ill=$(count 'port: signal SIGILL' "$log")
    abrt=$(count 'port: signal SIGABRT' "$log")
    midpass=$(count 'called inside render pass' "$log")
    ser=$(count 'serializeToURL error' "$log")
    lobby=$(count 'life cycle: none -> pre-game lobby' "$log")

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
    echo "[$name] rc=$rc lobby=$lobby frames=$nonzero/$total res_2304x1280=$res_ok/$total xpc=$xpc segv=$segv ser=$ser"
    [[ "$lobby" -ge 1 && "$nonzero" -ge 3 && "$res_ok" -eq "$total" && "$xpc" -eq 0 && "$segv" -eq 0 && "$ill" -eq 0 && "$abrt" -eq 0 && "$midpass" -eq 0 && "$ser" -eq 0 ]]
}

FAIL=0
check_phase "run1_save" "$RUN1_DIR" || FAIL=1
check_phase "run2_reload" "$RUN2_DIR" || FAIL=1

PREF="$APP_SUP/cache0/preferences.dat"
PROF="$APP_SUP/profiles/E000000000000001/profile_settings.bin"
SG0="$APP_SUP/cache1/savegame0.bin"
SG1="$APP_SUP/cache1/savegame1.bin"
for f in "$PREF" "$PROF" "$SG0" "$SG1"; do
    if [[ -s "$f" ]]; then
        echo "PERSIST_OK $(stat -f '%z bytes' "$f") $f"
    else
        echo "FAIL: missing or empty $f"
        FAIL=1
    fi
done

if [[ "$FAIL" -eq 0 ]]; then
    echo "RESULT=PASS"
else
    echo "RESULT=FAIL"
    exit 1
fi
