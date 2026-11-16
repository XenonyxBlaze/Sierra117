#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RELOADED_D3D="/Users/ibm/projects/halo3/halo-3-reloaded/port/sdk/d3d"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

OUT_BIN="$BUILD_DIR/test_msl_bridge"

echo "[CXX] shader_pack_msl.cpp + shader_pack_msl_bridge.cpp + test_msl_bridge.cpp"
clang++ -std=c++17 -Wall -Wextra -Werror -fno-exceptions -fno-rtti -fno-threadsafe-statics \
    -I"$ROOT_DIR/port/shaders" \
    -I"$ROOT_DIR/port/sdk/d3d" \
    -I"$RELOADED_D3D" \
    "$ROOT_DIR/port/shaders/shader_pack_msl.cpp" \
    "$ROOT_DIR/port/shaders/shader_pack_msl_bridge.cpp" \
    "$ROOT_DIR/tests/test_msl_bridge.cpp" \
    -lz \
    -o "$OUT_BIN"

echo "[RUN] test_msl_bridge"
"$OUT_BIN" "$@"
