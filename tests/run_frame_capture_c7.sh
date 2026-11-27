#!/usr/bin/env bash
set -euo pipefail

ANALYZE_ONLY="${ANALYZE_ONLY:-0}"
if [[ "${1:-}" == "--analyze-only" ]]; then
    ANALYZE_ONLY=1
    shift
fi

DURATION="${DURATION:-55}"
DUMP_EVERY="${DUMP_EVERY:-10}"
OUT_DIR="${OUT_DIR:-build/frames_c7}"
BIN="${BIN:-./build/halo3}"
SHADER_PACK="${SHADER_PACK:-build/shader-sweep/mainmenu.pack}"
SHADER_PACK_MSL="${SHADER_PACK_MSL:-build/shader-sweep/mainmenu.h3msl}"
DISC="${DISC:-local/disc}"
TRACE_FRAME="${TRACE_FRAME:-0}"
PIPELINE_PREWARM="${PIPELINE_PREWARM:-}"
PIPELINE_THREADS="${PIPELINE_THREADS:-}"
EXTRA_ENV="${EXTRA_ENV:-}"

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
        "HALO3_DUMP_FRAMES=$OUT_DIR"
        "HALO3_DUMP_EVERY=$DUMP_EVERY"
    )

    if [[ -n "$TRACE_FRAME" ]]; then
        ENV_ARGS+=("HALO3_TRACE_FRAME=$TRACE_FRAME")
    fi
    if [[ -n "$PIPELINE_PREWARM" ]]; then
        ENV_ARGS+=("HALO3_PIPELINE_PREWARM=$PIPELINE_PREWARM")
    fi
    if [[ -n "$PIPELINE_THREADS" ]]; then
        ENV_ARGS+=("HALO3_PIPELINE_THREADS=$PIPELINE_THREADS")
    fi
    if [[ -n "$EXTRA_ENV" ]]; then
        # Split whitespace-separated KEY=VAL tokens from EXTRA_ENV
        read -r -a extra_tokens <<< "$EXTRA_ENV"
        for tok in "${extra_tokens[@]}"; do
            [[ -n "$tok" ]] && ENV_ARGS+=("$tok")
        done
    fi

    echo "=== Cycle 7 Frame Capture ==="
    echo "BIN=$BIN"
    echo "OUT_DIR=$OUT_DIR"
    echo "DURATION=${DURATION}s DUMP_EVERY=$DUMP_EVERY"
    echo "TRACE_FRAME=${TRACE_FRAME:-unset} PIPELINE_PREWARM=${PIPELINE_PREWARM:-default} PIPELINE_THREADS=${PIPELINE_THREADS:-default}"
    if [[ -n "$EXTRA_ENV" ]]; then
        echo "EXTRA_ENV=$EXTRA_ENV"
    fi

    env "${ENV_ARGS[@]}" "$BIN" > "$LOG_FILE" 2>&1 &
    PID=$!

    sleep "$DURATION"

    # Send SIGTERM first and poll up to 3s (6 x 0.5s); fall back to SIGKILL if still alive.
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
    echo "=== Cycle 7 Frame Capture (Analyze Only) ==="
    echo "OUT_DIR=$OUT_DIR"
fi

python3 - "$OUT_DIR" "$LOG_FILE" << 'PY'
import glob
import operator
import os
import re
import sys

out_dir = sys.argv[1]
log_file = sys.argv[2]


def read_ppm_p6(path):
    with open(path, "rb") as f:
        raw = f.read()
    # Parse P6 header: magic, width, height, maxval (skipping # comments)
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
        raise ValueError(f"Invalid P6 PPM header in {path}: {tokens[:4]}")
    # Single whitespace byte after maxval separates header from binary RGB payload
    if i < n and raw[i:i + 1] in b" \t\r\n":
        i += 1
    w = int(tokens[1])
    h = int(tokens[2])
    maxval = int(tokens[3])
    payload = raw[i:]
    expected = w * h * 3
    if len(payload) != expected:
        raise ValueError(f"Truncated/unexpected payload in {path}: got {len(payload)}, expected {expected}")
    return w, h, maxval, payload


frames = sorted(glob.glob(os.path.join(out_dir, "frame_*.ppm")))
total_files = len(frames)
complete_entries = []
truncated_frames = 0
nonzero_frames = 0
zero_cache = {}

print(f"\n--- PPM Frame Analysis ({total_files} files) ---")

for fp in frames:
    name = os.path.basename(fp)
    try:
        w, h, maxval, data = read_ppm_p6(fp)
    except ValueError as exc:
        truncated_frames += 1
        print(f"  {name}: SKIPPED (incomplete/truncated: {exc})")
        continue

    zeros = zero_cache.get(len(data))
    if zeros is None:
        zeros = b"\x00" * len(data)
        zero_cache[len(data)] = zeros

    is_nz = data != zeros
    if is_nz:
        nonzero_frames += 1
    complete_entries.append((fp, name, w, h, maxval, is_nz))

complete_frames = len(complete_entries)
sample_cap = 65536
detailed_limit = 16

if complete_frames <= detailed_limit:
    detailed_indices = list(range(complete_frames))
else:
    step = (complete_frames - 1) / float(detailed_limit - 1)
    idx_set = {int(round(i * step)) for i in range(detailed_limit)}
    idx_set.add(0)
    idx_set.add(complete_frames - 1)
    detailed_indices = sorted(idx_set)

if complete_frames > len(detailed_indices):
    print(
        f"  (checked data != zeros across all {complete_frames} complete frames; "
        f"showing detailed RGB/luminance stats on {len(detailed_indices)} evenly spaced frames)"
    )

for idx in detailed_indices:
    fp, name, w, h, maxval, is_nz = complete_entries[idx]
    n_pix = w * h
    if not is_nz:
        print(
            f"  {name}: {w}x{h} maxval={maxval} min=(0,0,0) max=(0,0,0) "
            f"nonzero=0/{n_pix} (0.00%) unique=1 mean_lum=0.00"
        )
        continue

    _, _, _, data = read_ppm_p6(fp)
    r = data[0::3]
    g = data[1::3]
    b = data[2::3]
    rgb_min = (min(r), min(g), min(b))
    rgb_max = (max(r), max(g), max(b))

    nz_mask = bytes(map(operator.or_, r, map(operator.or_, g, b)))
    nz_count = n_pix - nz_mask.count(0)
    nz_pct = (100.0 * nz_count / n_pix) if n_pix else 0.0

    mean_lum = (0.2126 * sum(r) + 0.7152 * sum(g) + 0.0722 * sum(b)) / n_pix if n_pix else 0.0

    stride = max(1, n_pix // sample_cap)
    uniq_colors = len(set(zip(r[::stride], g[::stride], b[::stride])))
    uniq_tag = f"~{uniq_colors}(sampled 1/{stride})" if stride > 1 else f"{uniq_colors}"

    print(
        f"  {name}: {w}x{h} maxval={maxval} min={rgb_min} max={rgb_max} "
        f"nonzero={nz_count}/{n_pix} ({nz_pct:.2f}%) unique={uniq_tag} mean_lum={mean_lum:.2f}"
    )

print(f"COMPLETE_FRAMES={complete_frames} (truncated={truncated_frames})")
print(f"NONZERO_FRAMES={nonzero_frames}/{complete_frames}")

print("\n--- Boot Log Summary ---")
if os.path.isfile(log_file):
    with open(log_file, "r", encoding="utf-8", errors="replace") as f:
        log_text = f.read()
    lines = log_text.splitlines()
    print(f"Log lines: {len(lines)}")
    patterns = [
        ("called inside render pass", r"called inside render pass"),
        ("XPC_ERROR", r"XPC_ERROR"),
        ("failed", r"failed"),
        ("RECTLIST", r"RECTLIST"),
        ("SIGILL", r"SIGILL"),
        ("UNIMPL", r"UNIMPL"),
        ("buffer_device_address/BDA", r"buffer_device_address|\bBDA\b"),
    ]
    for label, pat in patterns:
        cnt = len(re.findall(pat, log_text, flags=re.IGNORECASE))
        print(f"  {label}: {cnt}")
else:
    print(f"  (boot.log not found at {log_file})")

sys.exit(0 if complete_frames >= 1 else 1)
PY
