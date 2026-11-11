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
    -mmacosx-version-min=14.4
    -I"$ROOT_DIR/port/sdk/runtime"
    -I"$ROOT_DIR/port/sdk/kernel"
    -I"$RELOADED_SDK/runtime"
    -I"$RELOADED_SDK/kernel"
    -include "$RELOADED_SDK/runtime/port_abi.h"
)

SRCS=(
    "$ROOT_DIR/port/sdk/kernel/kernel_darwin.c"
    "$ROOT_DIR/port/sdk/kernel/time_darwin.c"
    "$ROOT_DIR/port/sdk/runtime/crash_darwin.c"
    "$ROOT_DIR/port/sdk/runtime/config_darwin.c"
    "$ROOT_DIR/port/sdk/kernel/storage_darwin.c"
)

OBJS=()
for src in "${SRCS[@]}"; do
    obj="$BUILD_DIR/$(basename "$src" .c).o"
    echo "[CC] $(basename "$src")"
    clang "${CFLAGS[@]}" -c "$src" -o "$obj"
    OBJS+=("$obj")
done

echo "[CC] test_kernel_darwin.c"
clang "${CFLAGS[@]}" -c "$ROOT_DIR/tests/test_kernel_darwin.c" -o "$BUILD_DIR/test_kernel_darwin.o"
OBJS+=("$BUILD_DIR/test_kernel_darwin.o")

echo "[LD] test_kernel_darwin (-Wl,-pagezero_size,0x10000)"
clang --target=x86_64-apple-darwin -mmacosx-version-min=14.4 \
    "${OBJS[@]}" \
    -Wl,-pagezero_size,0x10000 \
    -lpthread \
    -o "$BUILD_DIR/test_kernel_darwin"

echo "[RUN] test_kernel_darwin"
"$BUILD_DIR/test_kernel_darwin"
