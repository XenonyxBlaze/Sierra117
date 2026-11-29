#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

export DURATION="${DURATION:-40}"
export DUMP_EVERY="${DUMP_EVERY:-5}"
export OUT_DIR="${OUT_DIR:-build/frames_c8_jungle}"
export SHADER_PACK="${SHADER_PACK:-build/shader-sweep-010_jungle/010_jungle.pack}"
export SHADER_PACK_MSL="${SHADER_PACK_MSL:-build/shader-sweep-010_jungle/010_jungle.h3msl}"
export EXTRA_ENV="${EXTRA_ENV:-HALO3_SKIP_INTRO=1 HALO3_PROBE_MAP=010_jungle}"

exec "$SCRIPT_DIR/run_frame_capture_c7.sh" "$@"
