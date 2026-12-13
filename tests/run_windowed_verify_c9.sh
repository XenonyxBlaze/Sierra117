#!/usr/bin/env bash
set -euo pipefail

ANALYZE_ONLY="${ANALYZE_ONLY:-0}"
if [[ "${1:-}" == "--analyze-only" ]]; then
    ANALYZE_ONLY=1
    shift
fi

DURATION="${DURATION:-60}"
DUMP_EVERY="${DUMP_EVERY:-10}"
DUMP_FRAMES="${DUMP_FRAMES:-1}"
RES_SCALE="${RES_SCALE:-2}"
OUT_DIR="${OUT_DIR:-build/frames_windowed_c9}"
BIN="${BIN:-./build/halo3}"
SHADER_PACK="${SHADER_PACK:-build/shader-sweep/mainmenu.pack}"
SHADER_PACK_MSL="${SHADER_PACK_MSL:-build/shader-sweep/mainmenu.h3msl}"
DISC="${DISC:-local/disc}"
EXTRA_ENV="${EXTRA_ENV:-}"

case "$RES_SCALE" in
    1|2|3)
        EXPECTED_RES="$((1152 * RES_SCALE))x$((640 * RES_SCALE))"
        ;;
    *)
        echo "ERROR: RES_SCALE must be 1, 2, or 3 (got '$RES_SCALE')" >&2
        exit 2
        ;;
esac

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
        "HALO3_HEADLESS=0"
        "HALO3_WINDOW=1"
        "HALO3_SKIP_INTRO=1"
        "HALO3_RENDERER=metal"
        "HALO3_VULKAN=1"
        "HALO3_RES_SCALE=$RES_SCALE"
        "HALO3_DISC=$DISC"
        "HALO3_SHADER_PACK=$SHADER_PACK"
        "HALO3_SHADER_PACK_MSL=$SHADER_PACK_MSL"
    )
    if [[ "$DUMP_FRAMES" == "1" ]]; then
        ENV_ARGS+=(
            "HALO3_DUMP_FRAMES=$OUT_DIR"
            "HALO3_DUMP_EVERY=$DUMP_EVERY"
        )
    fi
    if [[ -n "$EXTRA_ENV" ]]; then
        read -r -a extra_tokens <<< "$EXTRA_ENV"
        for tok in "${extra_tokens[@]}"; do
            [[ -n "$tok" ]] && ENV_ARGS+=("$tok")
        done
    fi

    echo "=== Cycle 9 Windowed Verification (Cocoa CAMetalLayer + Audio) ==="
    echo "BIN=$BIN"
    echo "OUT_DIR=$OUT_DIR"
    echo "DURATION=${DURATION}s RES_SCALE=$RES_SCALE EXPECTED_RES=$EXPECTED_RES DUMP_FRAMES=$DUMP_FRAMES DUMP_EVERY=$DUMP_EVERY"
    if [[ -n "$EXTRA_ENV" ]]; then
        echo "EXTRA_ENV=$EXTRA_ENV"
    fi

    env "${ENV_ARGS[@]}" "$BIN" > "$LOG_FILE" 2>&1 &
    PID=$!

    elapsed=0
    early_exit=0
    while [[ "$elapsed" -lt "$DURATION" ]]; do
        if ! kill -0 "$PID" 2>/dev/null; then
            early_exit=1
            break
        fi
        sleep 1
        elapsed=$((elapsed + 1))
    done

    SIGTERM_EXIT="clean"
    if [[ "$early_exit" -eq 1 ]]; then
        echo "NOTE: process $PID exited before ${DURATION}s (at ~${elapsed}s)"
        SIGTERM_EXIT="early_exit"
    else
        kill -TERM "$PID" 2>/dev/null || true
        for _ in 1 2 3 4 5 6 7 8 9 10; do
            if ! kill -0 "$PID" 2>/dev/null; then
                break
            fi
            sleep 0.5
        done
        if kill -0 "$PID" 2>/dev/null; then
            SIGTERM_EXIT="forced_kill"
            echo "NOTE: process $PID ignored SIGTERM after 5s; sending SIGKILL"
            kill -KILL "$PID" 2>/dev/null || true
        fi
    fi
    wait "$PID" 2>/dev/null || true
    echo "SIGTERM_EXIT=$SIGTERM_EXIT"
else
    if [[ ! -d "$OUT_DIR" ]]; then
        echo "ERROR: capture directory not found: $OUT_DIR" >&2
        exit 2
    fi
    echo "=== Cycle 9 Windowed Verification (Analyze Only) ==="
    echo "OUT_DIR=$OUT_DIR"
fi

python3 - "$OUT_DIR" "$LOG_FILE" "$DUMP_FRAMES" "$EXPECTED_RES" << 'PY'
import glob
import operator
import os
import re
import sys

out_dir = sys.argv[1]
log_file = sys.argv[2]
dump_frames = sys.argv[3] == "1"
expected_res = sys.argv[4]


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


complete_frames = 0
nonzero_frames = 0
truncated_frames = 0
resolutions_seen = []

if dump_frames:
    frames = sorted(glob.glob(os.path.join(out_dir, "frame_*.ppm")))
    zero_cache = {}
    entries = []
    print(f"\n--- PPM Frame Analysis ({len(frames)} files) ---")
    for fp in frames:
        name = os.path.basename(fp)
        try:
            w, h, maxval, data = read_ppm_p6(fp)
        except ValueError as exc:
            truncated_frames += 1
            print(f"  {name}: SKIPPED ({exc})")
            continue
        res_tag = f"{w}x{h}"
        if res_tag not in resolutions_seen:
            resolutions_seen.append(res_tag)
        zeros = zero_cache.get(len(data))
        if zeros is None:
            zeros = b"\x00" * len(data)
            zero_cache[len(data)] = zeros
        is_nz = data != zeros
        if is_nz:
            nonzero_frames += 1
        entries.append((fp, name, w, h, maxval, is_nz))

    complete_frames = len(entries)
    for idx in (0, complete_frames // 2, complete_frames - 1) if complete_frames >= 3 else range(complete_frames):
        fp, name, w, h, maxval, is_nz = entries[idx]
        n_pix = w * h
        if not is_nz:
            print(f"  {name}: {w}x{h} maxval={maxval} nonzero=0/{n_pix} (0.00%)")
            continue
        _, _, _, data = read_ppm_p6(fp)
        r = data[0::3]
        g = data[1::3]
        b = data[2::3]
        nz_mask = bytes(map(operator.or_, r, map(operator.or_, g, b)))
        nz_count = n_pix - nz_mask.count(0)
        nz_pct = (100.0 * nz_count / n_pix) if n_pix else 0.0
        mean_lum = (0.2126 * sum(r) + 0.7152 * sum(g) + 0.0722 * sum(b)) / n_pix if n_pix else 0.0
        print(f"  {name}: {w}x{h} maxval={maxval} nonzero={nz_count}/{n_pix} ({nz_pct:.2f}%) mean_lum={mean_lum:.2f}")

    rendered_res = ",".join(resolutions_seen) if resolutions_seen else "none"
    res_verified = (len(resolutions_seen) == 1 and resolutions_seen[0] == expected_res)
    print(f"COMPLETE_FRAMES={complete_frames} (truncated={truncated_frames})")
    print(f"NONZERO_FRAMES={nonzero_frames}/{complete_frames}")
    print(f"RENDERED_RES={rendered_res}")
    print(f"EXPECTED_RES={expected_res}")
    print(f"RES_VERIFIED={int(res_verified)}")
else:
    rendered_res = "none"
    res_verified = True

print("\n--- Boot Log Summary ---")
if not os.path.isfile(log_file):
    print(f"FAIL: boot.log not found at {log_file}", file=sys.stderr)
    sys.exit(1)

with open(log_file, "r", encoding="utf-8", errors="replace") as f:
    log_text = f.read()

print(f"Log lines: {len(log_text.splitlines())}")

forbidden = {
    "NSInternalInconsistencyException": len(re.findall(r"NSInternalInconsistencyException", log_text)),
    "XPC_ERROR": len(re.findall(r"XPC_ERROR", log_text)),
    "SIGILL": len(re.findall(r"SIGILL", log_text)),
    "SIGABRT": len(re.findall(r"SIGABRT", log_text)),
    "cannot open SDL3 Metal window": len(re.findall(r"cannot open SDL3 Metal window", log_text)),
    "window surface creation failed": len(re.findall(r"window surface creation failed", log_text)),
}
for label, cnt in forbidden.items():
    print(f"  {label}: {cnt}")

window_match = re.search(r"window (\d+x\d+)", log_text)
has_window_1152x640 = "window 1152x640" in log_text
has_sdl3_audio = "port: audio: output sdl3, stereo at 48000 Hz" in log_text
sigsegv_count = len(re.findall(r"SIGSEGV", log_text))
serialize_err_count = len(re.findall(r"serializeToURL error", log_text))
print(f"  window_match: {window_match.group(0) if window_match else 'none'} (1152x640={int(has_window_1152x640)})")
print(f"  audio_sdl3: {int(has_sdl3_audio)}")
print(f"  SIGSEGV (informational): {sigsegv_count}")
print(f"  serializeToURL error: {serialize_err_count}")

ok = True
for label, cnt in forbidden.items():
    if cnt > 0:
        print(f"FAIL: forbidden log pattern '{label}' occurred {cnt} time(s)", file=sys.stderr)
        ok = False
if not has_window_1152x640:
    print("FAIL: expected 'window 1152x640' in boot.log", file=sys.stderr)
    ok = False
if not has_sdl3_audio:
    print("FAIL: expected 'port: audio: output sdl3, stereo at 48000 Hz' in boot.log", file=sys.stderr)
    ok = False
if dump_frames and (complete_frames < 1 or nonzero_frames < 1):
    print("FAIL: expected at least 1 complete nonzero PPM frame", file=sys.stderr)
    ok = False
if dump_frames and not res_verified:
    print(f"FAIL: expected RENDERED_RES={expected_res}, got {rendered_res}", file=sys.stderr)
    ok = False

if not ok:
    sys.exit(1)

print("PASS: Windowed Cocoa CAMetalLayer + SDL3 audio verification succeeded")
PY
