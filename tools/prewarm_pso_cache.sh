#!/usr/bin/env bash
# Pre-warm Halo 3 Metal PSO cache (metal_pso.metallib + delta shards) across
# Campaign launch maps (010_jungle + 005_intro + mainmenu) in an isolated HOME.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
FALLBACK_MACOS_ROOT="/Users/ibm/projects/halo3/halo-3-macos"

if [[ -x "$REPO_ROOT/build/halo3" ]]; then
    DEFAULT_ROOT="$REPO_ROOT"
else
    DEFAULT_ROOT="$FALLBACK_MACOS_ROOT"
fi

HALO3_BIN="${HALO3_BIN:-$DEFAULT_ROOT/build/halo3}"
if [[ -z "${DISC:-}" ]]; then
    if [[ -f "$REPO_ROOT/local/disc/default.xex" ]]; then
        DISC="$REPO_ROOT/local/disc"
    else
        DISC="$FALLBACK_MACOS_ROOT/local/disc"
    fi
fi

if [[ -z "${SHADER_DIR:-}" ]]; then
    if [[ -f "$REPO_ROOT/build/shader-sweep-all/halo3_shaders.pack" ]]; then
        SHADER_DIR="$REPO_ROOT/build/shader-sweep-all"
    else
        SHADER_DIR="$FALLBACK_MACOS_ROOT/build/shader-sweep-all"
    fi
fi

SHADER_PACK="${SHADER_PACK:-$SHADER_DIR/halo3_shaders.pack}"
SHADER_PACK_MSL="${SHADER_PACK_MSL:-$SHADER_DIR/halo3_shaders.h3msl}"
OUT_ARCHIVE="${OUT_ARCHIVE:-$DEFAULT_ROOT/build/prewarm/metal_pso.metallib}"
JUNGLE_SEC="${JUNGLE_SEC:-45}"
INTRO_SEC="${INTRO_SEC:-40}"
MAINMENU_SEC="${MAINMENU_SEC:-30}"
RES_SCALE="${RES_SCALE:-2}"
CLEAN=1

usage() {
    cat << 'USAGE'
Usage: tools/prewarm_pso_cache.sh [OPTIONS]

Runs a fast headless Campaign PSO warm-up (010_jungle + 005_intro + mainmenu)
inside an isolated HOME and writes a clean metal_pso.metallib (plus any delta
shards) ready to bundle into Halo3.app via tools/package_macos_app.sh.

Options:
  --out <path>           Output metal_pso.metallib path
  --bin <path>           Path to halo3 executable
  --disc <dir>           Path to Halo 3 disc directory
  --shaders-dir <dir>    Directory containing halo3_shaders.{pack,h3msl}
  --jungle-sec <N>       Duration in seconds for 010_jungle (default: 45)
  --intro-sec <N>        Duration in seconds for 005_intro (default: 40)
  --mainmenu-sec <N>     Duration in seconds for mainmenu (default: 30)
  --res-scale <1|2|3>    Render scale (default: 2)
  --keep-existing        Append/reuse existing output archive instead of wiping
  -h, --help             Show this help message
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --out)
            [[ $# -ge 2 ]] || { echo "ERROR: --out requires an argument" >&2; exit 2; }
            OUT_ARCHIVE="$2"
            shift 2
            ;;
        --bin)
            [[ $# -ge 2 ]] || { echo "ERROR: --bin requires an argument" >&2; exit 2; }
            HALO3_BIN="$2"
            shift 2
            ;;
        --disc)
            [[ $# -ge 2 ]] || { echo "ERROR: --disc requires an argument" >&2; exit 2; }
            DISC="$2"
            shift 2
            ;;
        --shaders-dir)
            [[ $# -ge 2 ]] || { echo "ERROR: --shaders-dir requires an argument" >&2; exit 2; }
            SHADER_DIR="$2"
            SHADER_PACK="$SHADER_DIR/halo3_shaders.pack"
            SHADER_PACK_MSL="$SHADER_DIR/halo3_shaders.h3msl"
            shift 2
            ;;
        --jungle-sec)
            [[ $# -ge 2 ]] || { echo "ERROR: --jungle-sec requires an argument" >&2; exit 2; }
            JUNGLE_SEC="$2"
            shift 2
            ;;
        --intro-sec)
            [[ $# -ge 2 ]] || { echo "ERROR: --intro-sec requires an argument" >&2; exit 2; }
            INTRO_SEC="$2"
            shift 2
            ;;
        --mainmenu-sec)
            [[ $# -ge 2 ]] || { echo "ERROR: --mainmenu-sec requires an argument" >&2; exit 2; }
            MAINMENU_SEC="$2"
            shift 2
            ;;
        --res-scale)
            [[ $# -ge 2 ]] || { echo "ERROR: --res-scale requires an argument" >&2; exit 2; }
            RES_SCALE="$2"
            shift 2
            ;;
        --keep-existing)
            CLEAN=0
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "ERROR: unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ ! -x "$HALO3_BIN" ]]; then
    echo "ERROR: halo3 binary not found or not executable: $HALO3_BIN" >&2
    exit 2
fi
if [[ ! -f "$DISC/default.xex" ]]; then
    echo "ERROR: Halo 3 disc directory invalid (missing default.xex): $DISC" >&2
    exit 2
fi
if [[ ! -f "$SHADER_PACK" || ! -f "$SHADER_PACK_MSL" ]]; then
    echo "ERROR: unified shader packs not found in $SHADER_DIR" >&2
    exit 2
fi

OUT_DIR="$(cd "$(dirname "$OUT_ARCHIVE")" 2>/dev/null && pwd || dirname "$OUT_ARCHIVE")"
mkdir -p "$OUT_DIR"
OUT_BASE="$(basename "$OUT_ARCHIVE")"
OUT_ARCHIVE="$OUT_DIR/$OUT_BASE"
OUT_STEM="${OUT_ARCHIVE%.metallib}"

WORK_HOME="$OUT_DIR/.prewarm_home"
LOG_DIR="$OUT_DIR/logs"
mkdir -p "$WORK_HOME" "$LOG_DIR"

if [[ "$CLEAN" -eq 1 ]]; then
    rm -rf "$WORK_HOME"
    mkdir -p "$WORK_HOME"
    rm -f "$OUT_ARCHIVE" "${OUT_STEM}".d*.metallib "${OUT_ARCHIVE}".tmp.* "$LOG_DIR"/*.log
fi

echo "=== Halo 3 Metal PSO Pre-Warm ==="
echo "  Binary:      $HALO3_BIN"
echo "  Disc:        $DISC"
echo "  Shaders:     $SHADER_PACK"
echo "  Output:      $OUT_ARCHIVE"
echo "  IsolatedHOME:$WORK_HOME"
echo "  Durations:   010_jungle=${JUNGLE_SEC}s, 005_intro=${INTRO_SEC}s, mainmenu=${MAINMENU_SEC}s (RES_SCALE=$RES_SCALE)"

run_warmup_pass() {
    local map_name="$1"
    local dur_s="$2"
    local log_file="$LOG_DIR/prewarm_${map_name}.log"

    rm -f "$WORK_HOME/Library/Application Support/halo3/console.lock" \
          "$WORK_HOME/Library/Application Support/halo3/cache0/preferences.dat"

    local env_args=(
        "HOME=$WORK_HOME"
        "HALO3_RENDERER=metal"
        "HALO3_VULKAN=1"
        "HALO3_HEADLESS=1"
        "HALO3_SKIP_INTRO=1"
        "HALO3_RES_SCALE=$RES_SCALE"
        "HALO3_DISC=$DISC"
        "HALO3_SHADER_PACK=$SHADER_PACK"
        "HALO3_SHADER_PACK_MSL=$SHADER_PACK_MSL"
        "HALO3_PIPELINE_CACHE=1"
        "HALO3_METAL_ARCHIVE=$OUT_ARCHIVE"
        "HALO3_METAL_ARCHIVE_SEED=0"
    )
    case "$map_name" in
        010_jungle)
            env_args+=(
                "HALO3_PROBE_MAP=010_jungle"
                "HALO3_PROBE_INSERTION=1"
                "HALO3_INPUT_SCRIPT=15000:space:100,18000:space:100"
            )
            ;;
        005_intro)
            env_args+=(
                "HALO3_PROBE_MAP=005_intro"
                "HALO3_INPUT_SCRIPT=15000:space:100,20000:space:100"
            )
            ;;
        mainmenu)
            env_args+=(
                "HALO3_INPUT_SCRIPT=14000:down:80,16000:space:100"
            )
            ;;
        *)
            env_args+=("HALO3_PROBE_MAP=$map_name")
            ;;
    esac

    echo "--- Pre-warming $map_name (${dur_s}s) ---"
    env "${env_args[@]}" "$HALO3_BIN" > "$log_file" 2>&1 &
    local pid=$!

    local elapsed=0
    while [[ "$elapsed" -lt "$dur_s" ]]; do
        if ! kill -0 "$pid" 2>/dev/null; then
            break
        fi
        sleep 1
        elapsed=$((elapsed + 1))
    done

    if kill -0 "$pid" 2>/dev/null; then
        kill -TERM "$pid" 2>/dev/null || true
        for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do
            if ! kill -0 "$pid" 2>/dev/null; then
                break
            fi
            sleep 0.5
        done
        if kill -0 "$pid" 2>/dev/null; then
            kill -KILL "$pid" 2>/dev/null || true
        fi
    fi
    wait "$pid" 2>/dev/null || true

    local ser_errs fail_cnt xpc_cnt crash_cnt
    ser_errs="$(grep -ci 'serializeToURL' "$log_file" || true)"
    fail_cnt="$(grep -ci 'failed' "$log_file" || true)"
    xpc_cnt="$(grep -ci 'XPC_ERROR' "$log_file" || true)"
    crash_cnt="$(grep -cE 'SIGSEGV|SIGABRT|SIGILL' "$log_file" || true)"
    echo "  $map_name: serializeToURL_err=$ser_errs failed=$fail_cnt XPC_ERROR=$xpc_cnt crashes=$crash_cnt"
    if [[ "$ser_errs" -ne 0 || "$fail_cnt" -ne 0 || "$xpc_cnt" -ne 0 || "$crash_cnt" -ne 0 ]]; then
        echo "ERROR: pre-warm pass '$map_name' reported errors (see $log_file)" >&2
        cat "$log_file" >&2
        return 1
    fi
}

run_warmup_pass "010_jungle" "$JUNGLE_SEC"
run_warmup_pass "005_intro" "$INTRO_SEC"
run_warmup_pass "mainmenu" "$MAINMENU_SEC"

if [[ ! -s "$OUT_ARCHIVE" ]]; then
    echo "ERROR: pre-warmed metal_pso.metallib was not created at $OUT_ARCHIVE" >&2
    exit 1
fi

echo "=== Pre-warmed PSO archive summary ==="
ls -lh "$OUT_ARCHIVE" "${OUT_STEM}".d*.metallib 2>/dev/null || ls -lh "$OUT_ARCHIVE"
