#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RELOADED_SDK="/Users/ibm/projects/halo3/halo-3-reloaded/port/sdk"
BUILD_DIR="$(mktemp -d)"
trap 'rm -rf "$BUILD_DIR"' EXIT

CFLAGS=(
    --target=x86_64-apple-darwin
    -mmacosx-version-min=14.4
    -Wall -Wextra -Werror
    -mstackrealign
    -fms-extensions
    -fno-builtin
    -DHALO3_64BIT=1
    -I"$ROOT_DIR/port/sdk/runtime"
    -I"$ROOT_DIR/port/sdk/kernel"
    -I"$ROOT_DIR/port/sdk/audio"
    -I"$RELOADED_SDK/runtime"
    -I"$RELOADED_SDK/kernel"
    -I"$RELOADED_SDK/audio"
    -I/opt/local/include
)

SRCS=(
    "$ROOT_DIR/port/sdk/runtime/entry_darwin.c"
    "$ROOT_DIR/port/sdk/runtime/libc_msabi_darwin.c"
    "$ROOT_DIR/port/sdk/runtime/crt_darwin.c"
    "$ROOT_DIR/port/sdk/runtime/crash_darwin.c"
    "$ROOT_DIR/port/sdk/runtime/sdl3_window_darwin.c"
    "$ROOT_DIR/port/sdk/kernel/storage_darwin.c"
    "$ROOT_DIR/port/sdk/kernel/minidump_darwin.c"
    "$ROOT_DIR/port/sdk/audio/audio_darwin.c"
)

OBJS=()
for src in "${SRCS[@]}"; do
    obj="$BUILD_DIR/$(basename "$src" .c).o"
    echo "[CC] $(basename "$src")"
    clang "${CFLAGS[@]}" -c "$src" -o "$obj"
    OBJS+=("$obj")
done

echo "[CC] test_darwin_c2.c"
clang "${CFLAGS[@]}" -c "$ROOT_DIR/tests/test_darwin_c2.c" -o "$BUILD_DIR/test_darwin_c2.o"
OBJS+=("$BUILD_DIR/test_darwin_c2.o")

echo "[LD] test_darwin_c2"
clang --target=x86_64-apple-darwin -mmacosx-version-min=14.4 \
    "${OBJS[@]}" \
    -L/opt/local/lib -Wl,-rpath,/opt/local/lib -lSDL3 -lpthread \
    -o "$BUILD_DIR/test_darwin_c2"

echo "[RUN] test_darwin_c2 (SDL_AUDIO_DRIVER=dummy)"
SDL_AUDIO_DRIVER=dummy "$BUILD_DIR/test_darwin_c2"
