#!/usr/bin/env bash
set -euo pipefail

ANALYZE_ONLY="${ANALYZE_ONLY:-0}"
if [[ "${1:-}" == "--analyze-only" ]]; then
    ANALYZE_ONLY=1
    shift
fi

DURATION="${DURATION:-42}"
DUMP_EVERY="${DUMP_EVERY:-5}"
OUT_DIR="${OUT_DIR:-build/frames_c8_nav}"
BIN="${BIN:-./build/halo3}"
SHADER_PACK="${SHADER_PACK:-build/shader-sweep/mainmenu.pack}"
SHADER_PACK_MSL="${SHADER_PACK_MSL:-build/shader-sweep/mainmenu.h3msl}"
DISC="${DISC:-local/disc}"
INPUT_SCRIPT="${INPUT_SCRIPT:-18000:down:80,20000:space:100}"

LOG_FILE="$OUT_DIR/boot.log"

if [[ "$ANALYZE_ONLY" != "1" ]]; then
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

    mkdir -p "$OUT_DIR"
    rm -f "$OUT_DIR"/frame_*.ppm "$OUT_DIR"/boot.log

    ENV_ARGS=(
        "HALO3_HEADLESS=1"
        "HALO3_RENDERER=metal"
        "HALO3_VULKAN=1"
        "HALO3_DISC=$DISC"
        "HALO3_SHADER_PACK=$SHADER_PACK"
        "HALO3_SHADER_PACK_MSL=$SHADER_PACK_MSL"
        "HALO3_SKIP_INTRO=1"
        "HALO3_KBM_TRACE=1"
        "HALO3_INPUT_SCRIPT=$INPUT_SCRIPT"
        "HALO3_DUMP_FRAMES=$OUT_DIR"
        "HALO3_DUMP_EVERY=$DUMP_EVERY"
    )

    echo "=== Cycle 8 Scripted Menu Navigation Check ==="
    echo "BIN=$BIN"
    echo "OUT_DIR=$OUT_DIR"
    echo "DURATION=${DURATION}s DUMP_EVERY=$DUMP_EVERY"
    echo "HALO3_INPUT_SCRIPT=$INPUT_SCRIPT"

    env "${ENV_ARGS[@]}" "$BIN" > "$LOG_FILE" 2>&1 &
    PID=$!

    sleep "$DURATION"

    kill -TERM "$PID" 2>/dev/null || true
    SIGTERM_EXIT="clean"
    for _ in 1 2 3 4 5 6; do
        if ! kill -0 "$PID" 2>/dev/null; then
            break
        fi
        sleep 0.5
    done
    if kill -0 "$PID" 2>/dev/null; then
        SIGTERM_EXIT="forced_kill"
        echo "NOTE: process $PID ignored SIGTERM after 3s; sending SIGKILL"
        kill -KILL "$PID" 2>/dev/null || true
    fi
    wait "$PID" 2>/dev/null || true
    echo "SIGTERM_EXIT=$SIGTERM_EXIT"
else
    if [[ ! -d "$OUT_DIR" ]]; then
        echo "ERROR: capture directory not found: $OUT_DIR" >&2
        exit 2
    fi
    echo "=== Cycle 8 Scripted Menu Navigation Check (Analyze Only) ==="
    echo "OUT_DIR=$OUT_DIR"
fi

python3 - "$OUT_DIR" "$LOG_FILE" << 'PY'
import glob
import os
import re
import sys

out_dir = sys.argv[1]
log_file = sys.argv[2]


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


def region_diff_pct(a, b, w, h, x_max, y_min=0, y_max=None, step=4, thresh=16):
    if y_max is None:
        y_max = h
    total = 0
    changed = 0
    for y in range(y_min, y_max, step):
        row_off = y * w * 3
        for x in range(0, min(w, x_max), step):
            idx = row_off + x * 3
            total += 1
            if (
                abs(a[idx] - b[idx]) > thresh
                or abs(a[idx + 1] - b[idx + 1]) > thresh
                or abs(a[idx + 2] - b[idx + 2]) > thresh
            ):
                changed += 1
    return (100.0 * changed / total) if total else 0.0


frames = sorted(glob.glob(os.path.join(out_dir, "frame_*.ppm")))
parsed = []
truncated = 0
nonzero = 0
zero_cache = {}

for fp in frames:
    name = os.path.basename(fp)
    try:
        w, h, maxval, data = read_ppm_p6(fp)
    except ValueError as exc:
        truncated += 1
        print(f"  {name}: SKIPPED ({exc})")
        continue
    zeros = zero_cache.get(len(data))
    if zeros is None:
        zeros = b"\x00" * len(data)
        zero_cache[len(data)] = zeros
    is_nz = data != zeros
    if is_nz:
        nonzero += 1
    parsed.append((name, w, h, data, is_nz))

print(f"COMPLETE_FRAMES={len(parsed)} (truncated={truncated})")
print(f"NONZERO_FRAMES={nonzero}/{len(parsed)}")

if len(parsed) < 2 or nonzero == 0:
    print("FAIL: insufficient nonzero frames captured", file=sys.stderr)
    sys.exit(1)

nz_frames = [entry for entry in parsed if entry[4]]
# Pick an early settled nonzero baseline frame (e.g. ~frame 20) before the scripted transition fires.
base_idx = min(3, len(nz_frames) - 2)
base_name, bw, bh, base_data, _ = nz_frames[base_idx]
last_name, lw, lh, last_data, _ = nz_frames[-1]

if (bw, bh) != (lw, lh):
    print("FAIL: frame dimensions changed unexpectedly", file=sys.stderr)
    sys.exit(1)

# Measure left-half UI panel delta (lobby / menu list sits at x < 520) and full-frame delta.
ui_delta = region_diff_pct(base_data, last_data, bw, bh, x_max=520)
full_delta = region_diff_pct(base_data, last_data, bw, bh, x_max=bw)

max_step_delta = 0.0
max_step_pair = ("", "")
for i in range(1, len(nz_frames)):
    pn, pw, ph, pdata, _ = nz_frames[i - 1]
    cn, cw, ch, cdata, _ = nz_frames[i]
    if (pw, ph) != (cw, ch):
        continue
    d = region_diff_pct(pdata, cdata, cw, ch, x_max=520)
    if d > max_step_delta:
        max_step_delta = d
        max_step_pair = (pn, cn)

print(f"BASELINE_FRAME={base_name} FINAL_FRAME={last_name}")
print(f"UI_PANEL_DELTA={ui_delta:.2f}% FULL_FRAME_DELTA={full_delta:.2f}%")
print(f"MAX_STEP_UI_DELTA={max_step_delta:.2f}% ({max_step_pair[0]} -> {max_step_pair[1]})")

if not os.path.isfile(log_file):
    print(f"FAIL: missing boot log {log_file}", file=sys.stderr)
    sys.exit(1)

with open(log_file, "r", encoding="utf-8", errors="replace") as f:
    log_text = f.read()

has_dpad = bool(re.search(r"controller \{[^}]*\b(20|21|22|23)\b", log_text))
has_accept = bool(re.search(r"controller \{[^}]*\baccept\b", log_text))
has_lobby = "port: life cycle: none -> pre-game lobby" in log_text
fatal_hits = {
    pat: len(re.findall(pat, log_text))
    for pat in ("called inside render pass", "XPC_ERROR", "SIGILL", "SIGSEGV")
}

print(
    f"LOG_TRACE dpad={int(has_dpad)} accept={int(has_accept)} "
    f"lobby={int(has_lobby)} fatal={fatal_hits}"
)

ok = True
if not has_dpad or not has_accept:
    print("FAIL: boot.log missing HALO3_KBM_TRACE scripted input transitions", file=sys.stderr)
    ok = False
if any(v > 0 for v in fatal_hits.values()):
    print(f"FAIL: fatal log entries observed: {fatal_hits}", file=sys.stderr)
    ok = False
if ui_delta < 10.0 and not has_lobby:
    print(
        f"FAIL: UI panel delta too small ({ui_delta:.2f}%) and no pre-game lobby transition",
        file=sys.stderr,
    )
    ok = False

if not ok:
    sys.exit(1)

print("PASS: HALO3_INPUT_SCRIPT navigated main menu UI and verified frame delta + trace")
PY
