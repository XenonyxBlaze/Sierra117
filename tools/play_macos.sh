#!/usr/bin/env bash
# Launch Halo 3 from build/Halo3.app (rebuilding the bundle if missing or stale).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [[ -n "${HALO3_MACOS_ROOT:-}" ]]; then
    MACOS_ROOT="$HALO3_MACOS_ROOT"
elif [[ -x "$REPO_ROOT/build/halo3" ]]; then
    MACOS_ROOT="$REPO_ROOT"
elif [[ -x "$PWD/build/halo3" ]]; then
    MACOS_ROOT="$PWD"
else
    MACOS_ROOT="/Users/ibm/projects/halo3/halo-3-macos"
fi

APP_OUT="${APP_OUT:-$MACOS_ROOT/build/Halo3.app}"
LAUNCHER="$APP_OUT/Contents/MacOS/Halo3Launcher"
BUNDLED_BIN="$APP_OUT/Contents/MacOS/halo3"
SRC_BIN="${HALO3_BIN:-$MACOS_ROOT/build/halo3}"
REBUILD=0
USE_OPEN=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --rebuild)
            REBUILD=1
            shift
            ;;
        --open)
            USE_OPEN=1
            shift
            ;;
        -h|--help)
            cat << 'USAGE'
Usage: tools/play_macos.sh [--rebuild] [--open] [-- <halo3 args...>]

Launches build/Halo3.app/Contents/MacOS/Halo3Launcher, building or updating
build/Halo3.app first if it is missing or older than build/halo3.

Options:
  --rebuild   Force repackaging build/Halo3.app before launching
  --open      Launch via macOS `open` (LaunchServices) instead of exec
  -h, --help  Show this help message
USAGE
            exit 0
            ;;
        --)
            shift
            break
            ;;
        *)
            break
            ;;
    esac
done

if [[ "$REBUILD" -eq 1 ]] || [[ ! -x "$LAUNCHER" ]] || [[ ! -x "$BUNDLED_BIN" ]] || { [[ -x "$SRC_BIN" ]] && [[ "$SRC_BIN" -nt "$BUNDLED_BIN" ]]; }; then
    bash "$SCRIPT_DIR/package_macos_app.sh" --out "$APP_OUT"
fi

if [[ "$USE_OPEN" -eq 1 ]]; then
    if [[ $# -gt 0 ]]; then
        exec open "$APP_OUT" --args "$@"
    else
        exec open "$APP_OUT"
    fi
fi

exec "$LAUNCHER" "$@"
