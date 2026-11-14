#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
GENERATED_DIR="/Users/ibm/projects/halo3/halo-3-macos/build/generated"
HELPERS_H="$GENERATED_DIR/helpers_msl.h"
BUILD_DIR="${TMPDIR:-/tmp}/halo3_metal_helpers_test"
mkdir -p "$BUILD_DIR"

if [[ ! -f "$HELPERS_H" ]]; then
    bash "$ROOT_DIR/tools/gen_helpers_msl.sh"
fi

OUT_BIN="$BUILD_DIR/test_metal_helpers"

clang++ --target=x86_64-apple-darwin -std=c++17 -fobjc-arc -fno-exceptions -fno-rtti \
    -Wall -Wextra -Werror -Wno-unused-parameter \
    -DHALO3_HAS_HELPERS_MSL=1 \
    -I"$ROOT_DIR/port/sdk/d3d" \
    -I"$GENERATED_DIR" \
    -I/Users/ibm/projects/halo3/halo-3-reloaded/port/sdk/d3d \
    -I/Users/ibm/projects/halo3/halo-3-reloaded/port/shaders \
    "$ROOT_DIR/port/sdk/d3d/metal_backend.mm" \
    "$ROOT_DIR/tests/test_metal_helpers.mm" \
    -framework Metal -framework Foundation -framework QuartzCore \
    -o "$OUT_BIN"

"$OUT_BIN"
