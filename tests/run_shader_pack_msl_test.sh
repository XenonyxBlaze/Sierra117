#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

OUT_BIN="$BUILD_DIR/test_shader_pack_msl"

echo "[CXX] shader_pack_msl.cpp + test_shader_pack_msl.cpp"
clang++ -std=c++17 -Wall -Wextra -Werror -fno-exceptions -fno-rtti \
    -I"$ROOT_DIR/port/shaders" \
    "$ROOT_DIR/port/shaders/shader_pack_msl.cpp" \
    "$ROOT_DIR/tests/test_shader_pack_msl.cpp" \
    -lz \
    -o "$OUT_BIN"

echo "[RUN] test_shader_pack_msl"
"$OUT_BIN" "$@"
