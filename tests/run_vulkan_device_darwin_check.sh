#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RELOADED_ROOT="${HALO3_RELOADED_ROOT:-/Users/ibm/projects/halo3/halo-3-reloaded}"
MACOS_ROOT="${HALO3_MACOS_ROOT:-/Users/ibm/projects/halo3/halo-3-macos}"

PATCHER="$ROOT_DIR/tools/patch_vulkan_device_darwin.py"
IN_CPP="$RELOADED_ROOT/port/sdk/d3d/vulkan_device.cpp"
OUT_CPP="$MACOS_ROOT/build/generated/vulkan_device_darwin.cpp"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
TMP_OBJ="$TMP_DIR/vulkan_device_darwin.o"

if [[ ! -x "$PATCHER" ]]; then
    echo "FAIL: patcher not executable: $PATCHER" >&2
    exit 1
fi
if [[ ! -f "$IN_CPP" ]]; then
    echo "FAIL: upstream vulkan_device.cpp not found: $IN_CPP" >&2
    exit 1
fi

# Negative check: verify patcher fails loudly when anchors are missing.
echo "/* missing anchors */" > "$TMP_DIR/empty.cpp"
if python3 "$PATCHER" "$TMP_DIR/empty.cpp" "$TMP_DIR/should_fail.cpp" >/dev/null 2>&1; then
    echo "FAIL: patcher did not fail on missing anchors" >&2
    exit 1
fi
echo "[PASS] negative anchor check (fails loudly on missing anchor)"

echo "[GEN] $OUT_CPP"
python3 "$PATCHER" "$IN_CPP" "$OUT_CPP"

DARWIN_COMMON_FLAGS=(
    --target=x86_64-apple-darwin
    -mmacosx-version-min=14.4
    -O2
    -DHALO3_64BIT=1
    -mstackrealign
    -include "$RELOADED_ROOT/port/sdk/runtime/port_abi.h"
)

echo "[CXX] compiling vulkan_device_darwin.cpp with halo3_gpu flags -> $TMP_OBJ"
clang++ "${DARWIN_COMMON_FLAGS[@]}" \
    -std=c++17 \
    -fno-exceptions -fno-rtti -fno-threadsafe-statics \
    "-I$ROOT_DIR/port/sdk/d3d" \
    "-I$RELOADED_ROOT/port/sdk/d3d" \
    "-I$ROOT_DIR/port/shaders" \
    "-I$RELOADED_ROOT/port/shaders" \
    "-I$ROOT_DIR/port/sdk/runtime" \
    "-I$RELOADED_ROOT/port/sdk/runtime" \
    "-I$RELOADED_ROOT/include" \
    -c "$OUT_CPP" \
    -o "$TMP_OBJ"

if [[ ! -s "$TMP_OBJ" ]]; then
    echo "FAIL: object file missing or empty: $TMP_OBJ" >&2
    exit 1
fi

echo "PASS: vulkan_device_darwin.cpp generated and compiled cleanly ($(wc -c < "$TMP_OBJ" | tr -d ' ') bytes .o)"
