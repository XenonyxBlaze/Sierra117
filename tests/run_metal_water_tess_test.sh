#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="${TMPDIR:-/tmp}/halo3_metal_water_tess_test"
mkdir -p "$BUILD_DIR"

OUT_BIN="$BUILD_DIR/test_metal_water_tess"

echo "[CXX] shader_pack_msl.cpp + test_metal_water_tess.mm"
clang++ --target=x86_64-apple-darwin -std=c++17 -fobjc-arc -fno-exceptions -fno-rtti \
    -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$ROOT_DIR/port/sdk/d3d" \
    -I"$ROOT_DIR/port/shaders" \
    "$ROOT_DIR/port/shaders/shader_pack_msl.cpp" \
    "$ROOT_DIR/tests/test_metal_water_tess.mm" \
    -lz -framework Metal -framework Foundation \
    -o "$OUT_BIN"

echo "[RUN] test_metal_water_tess"
"$OUT_BIN" "$@"
