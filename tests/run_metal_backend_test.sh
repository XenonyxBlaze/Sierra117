#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="${TMPDIR:-/tmp}/halo3_metal_backend_test"
mkdir -p "$BUILD_DIR"

OUT_BIN="$BUILD_DIR/test_metal_backend"

clang++ --target=x86_64-apple-darwin -std=c++17 -fobjc-arc -fno-exceptions -fno-rtti \
    -Wall -Wextra -Wno-unused-parameter \
    -I"$ROOT_DIR/port/sdk/d3d" \
    -I/Users/ibm/projects/halo3/halo-3-reloaded/port/sdk/d3d \
    -I/Users/ibm/projects/halo3/halo-3-reloaded/port/shaders \
    "$ROOT_DIR/port/sdk/d3d/metal_backend.mm" \
    "$ROOT_DIR/tests/test_metal_backend.mm" \
    -framework Metal -framework Foundation -framework QuartzCore \
    -o "$OUT_BIN"

"$OUT_BIN"
