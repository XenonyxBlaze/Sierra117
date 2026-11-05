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
    -I/opt/local/include
    -I/opt/local/include/freetype2
    -I"$ROOT_DIR/port/sdk/runtime"
    -I"$ROOT_DIR/port/sdk/kernel"
    -I"$ROOT_DIR/port/sdk/d3d"
    -I"$RELOADED_SDK/runtime"
    -I"$RELOADED_SDK/kernel"
    -I"$RELOADED_SDK/d3d"
    -I"$RELOADED_SDK/xam"
    -I"$RELOADED_SDK/input"
    -I"$RELOADED_SDK/online"
    -I"$RELOADED_SDK/xhv"
    -I"$RELOADED_SDK/audio"
    -include "$RELOADED_SDK/runtime/port_abi.h"
)

count=0
while IFS= read -r src; do
    rel="${src#$ROOT_DIR/}"
    obj="$BUILD_DIR/${rel//\//_}.o"
    echo "[CC] $rel"
    clang "${CFLAGS[@]}" -c "$src" -o "$obj"
    count=$((count + 1))
done < <(find "$ROOT_DIR/port/sdk" -type f -name '*_darwin.c' | sort)

if [ "$count" -eq 0 ]; then
    echo "FAIL: no *_darwin.c files found" >&2
    exit 1
fi

echo "PASS: compiled $count Darwin SDK C files with -Wall -Wextra -Werror"
