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
    -I"$RELOADED_SDK/runtime"
    -I"$RELOADED_SDK/input"
    -I/opt/local/include
    -include "$RELOADED_SDK/runtime/port_abi.h"
)

echo "[CC] port/sdk/runtime/input_darwin.c"
clang "${CFLAGS[@]}" -c "$ROOT_DIR/port/sdk/runtime/input_darwin.c" -o "$BUILD_DIR/input_darwin.o"

echo "[CC] tests/test_libusb_xinput.c"
clang "${CFLAGS[@]}" -c "$ROOT_DIR/tests/test_libusb_xinput.c" -o "$BUILD_DIR/test_libusb_xinput.o"

echo "[LD] test_libusb_xinput (no -lusb-1.0 link; dlopen only)"
clang --target=x86_64-apple-darwin -mmacosx-version-min=14.4 \
    "$BUILD_DIR/input_darwin.o" "$BUILD_DIR/test_libusb_xinput.o" \
    -L/opt/local/lib -Wl,-rpath,/opt/local/lib -lSDL3 -lpthread \
    -o "$BUILD_DIR/test_libusb_xinput"

echo "[RUN] test_libusb_xinput"
"$BUILD_DIR/test_libusb_xinput"
