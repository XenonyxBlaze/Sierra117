#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
RELOADED_DIR="/Users/ibm/projects/halo3/halo-3-reloaded"
BUILD_DIR="${TMPDIR:-/tmp}/halo3_metal_swapchain_test"
mkdir -p "$BUILD_DIR"

OUT_BIN="$BUILD_DIR/test_metal_swapchain"

clang --target=x86_64-apple-darwin \
    -Wall -Wextra -Werror \
    -I"$ROOT_DIR/port/sdk/runtime" \
    -I/opt/local/include \
    -c "$ROOT_DIR/port/sdk/runtime/sdl3_window_darwin.c" \
    -o "$BUILD_DIR/sdl3_window_darwin.o"

clang++ --target=x86_64-apple-darwin \
    -std=c++17 -fno-exceptions -fno-rtti \
    -Wall -Wextra -Werror -Wno-unused-parameter \
    -DHALO3_64BIT=1 \
    -I"$ROOT_DIR/port/sdk/d3d" \
    -I"$RELOADED_DIR/port/sdk/d3d" \
    -I"$RELOADED_DIR/port/shaders" \
    -I"$RELOADED_DIR/port/sdk/runtime" \
    -c "$ROOT_DIR/port/sdk/d3d/gpu_backend_darwin.cpp" \
    -o "$BUILD_DIR/gpu_backend_darwin.o"

clang++ --target=x86_64-apple-darwin \
    -std=c++17 -fobjc-arc -fno-exceptions -fno-rtti \
    -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$ROOT_DIR/port/sdk/d3d" \
    -I"$ROOT_DIR/port/sdk/runtime" \
    -I"$RELOADED_DIR/port/sdk/d3d" \
    -I"$RELOADED_DIR/port/shaders" \
    -I"$RELOADED_DIR/port/sdk/runtime" \
    -I/opt/local/include \
    "$ROOT_DIR/port/sdk/d3d/metal_backend.mm" \
    "$ROOT_DIR/tests/test_metal_swapchain.mm" \
    "$BUILD_DIR/gpu_backend_darwin.o" \
    "$BUILD_DIR/sdl3_window_darwin.o" \
    -L/opt/local/lib -Wl,-rpath,/opt/local/lib -lSDL3 \
    -framework Metal -framework Foundation -framework QuartzCore \
    -o "$OUT_BIN"

"$OUT_BIN"
