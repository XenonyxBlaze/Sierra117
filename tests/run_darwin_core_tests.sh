#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RELOADED_SDK="/Users/ibm/projects/halo3/halo-3-reloaded/port/sdk"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

CFLAGS=(
    --target=x86_64-apple-darwin
    -Wall -Wextra -Werror
    -mstackrealign
    -fms-extensions
    -fno-builtin
    -DHALO3_64BIT=1
    -include "$RELOADED_SDK/runtime/port_abi.h"
    -I"$RELOADED_SDK/runtime"
    -I"$RELOADED_SDK/d3d"
    -I"$RELOADED_SDK/xam"
)

SRCS=(
    "$ROOT_DIR/port/sdk/kernel/time_darwin.c"
    "$ROOT_DIR/port/sdk/kernel/fibers_darwin.c"
    "$ROOT_DIR/port/sdk/runtime/config_darwin.c"
    "$ROOT_DIR/port/sdk/runtime/gpu_host_darwin.c"
    "$ROOT_DIR/port/sdk/runtime/crash_darwin.c"
    "$ROOT_DIR/port/sdk/runtime/vulkan_host_darwin.c"
    "$ROOT_DIR/port/sdk/xam/locale_darwin.c"
)

OBJS=()
for src in "${SRCS[@]}"; do
    obj="$BUILD_DIR/$(basename "$src" .c).o"
    echo "[CC] $(basename "$src")"
    clang "${CFLAGS[@]}" -c "$src" -o "$obj"
    OBJS+=("$obj")
done

echo "[CC] test_darwin_core.c"
clang "${CFLAGS[@]}" -c "$ROOT_DIR/tests/test_darwin_core.c" -o "$BUILD_DIR/test_darwin_core.o"
OBJS+=("$BUILD_DIR/test_darwin_core.o")

echo "[LD] test_darwin_core"
clang --target=x86_64-apple-darwin "${OBJS[@]}" -lpthread -o "$BUILD_DIR/test_darwin_core"

echo "[RUN] test_darwin_core"
"$BUILD_DIR/test_darwin_core"
