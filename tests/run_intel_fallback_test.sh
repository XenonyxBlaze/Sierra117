#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
WORK_DIR="/tmp/halo3_intel_fallback_test_$$"
mkdir -p "$WORK_DIR"
trap 'rm -rf "$WORK_DIR"' EXIT

echo "=== Enumerating Metal devices ==="
INTEL_IDX="$(swift - <<'SWIFT'
import Metal
let devices = MTLCopyAllDevices()
var lowPowerIdx: Int = -1
for (idx, dev) in devices.enumerated() {
    let line = "  [\(idx)] \(dev.name) (isLowPower=\(dev.isLowPower), rwTier=\(dev.readWriteTextureSupport.rawValue), D24S8=\(dev.isDepth24Stencil8PixelFormatSupported))"
    FileHandle.standardError.write((line + "\n").data(using: .utf8)!)
    if dev.isLowPower && lowPowerIdx < 0 {
        lowPowerIdx = idx
    }
}
if lowPowerIdx < 0 {
    exit(2)
}
print(lowPowerIdx)
SWIFT
)"

echo "Detected integrated lowPower Metal device index: $INTEL_IDX"

GENERATED_DIR="/Users/ibm/projects/halo3/halo-3-macos/build/generated"
HELPERS_H="$GENERATED_DIR/helpers_msl.h"
if [[ ! -f "$HELPERS_H" ]]; then
    bash "$ROOT_DIR/tools/gen_helpers_msl.sh"
fi

echo "=== Building Metal backend & helper binaries for Intel UHD 630 ==="
INTEL_BACKEND_BIN="$WORK_DIR/test_metal_backend"
clang++ --target=x86_64-apple-darwin -std=c++17 -fobjc-arc -fno-exceptions -fno-rtti \
    -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$ROOT_DIR/port/sdk/d3d" \
    -I/Users/ibm/projects/halo3/halo-3-reloaded/port/sdk/d3d \
    -I/Users/ibm/projects/halo3/halo-3-reloaded/port/shaders \
    "$ROOT_DIR/port/sdk/d3d/metal_backend.mm" \
    "$ROOT_DIR/tests/test_metal_backend.mm" \
    -framework Metal -framework Foundation -framework QuartzCore \
    -o "$INTEL_BACKEND_BIN"

INTEL_RENDER_BIN="$WORK_DIR/test_metal_render"
clang++ --target=x86_64-apple-darwin -std=c++17 -fobjc-arc -fno-exceptions -fno-rtti \
    -Wall -Wextra -Werror -Wno-unused-parameter \
    -I"$ROOT_DIR/port/sdk/d3d" \
    -I/Users/ibm/projects/halo3/halo-3-reloaded/port/sdk/d3d \
    -I/Users/ibm/projects/halo3/halo-3-reloaded/port/shaders \
    "$ROOT_DIR/port/sdk/d3d/metal_backend.mm" \
    "$ROOT_DIR/tests/test_metal_render.mm" \
    -framework Metal -framework Foundation -framework QuartzCore \
    -o "$INTEL_RENDER_BIN"

INTEL_EDRAM_BIN="$WORK_DIR/test_metal_edram_ops"
clang++ --target=x86_64-apple-darwin -std=c++17 -fobjc-arc -fno-exceptions -fno-rtti \
    -Wall -Wextra -Werror \
    -DHALO3_HAS_HELPERS_MSL=1 \
    -I"$ROOT_DIR/port/sdk/d3d" \
    -I"$GENERATED_DIR" \
    -I/Users/ibm/projects/halo3/halo-3-reloaded/port/sdk/d3d \
    -I/Users/ibm/projects/halo3/halo-3-reloaded/port/shaders \
    "$ROOT_DIR/port/sdk/d3d/metal_backend.mm" \
    "$ROOT_DIR/tests/test_metal_edram_ops.mm" \
    -framework Metal -framework Foundation -framework QuartzCore \
    -o "$INTEL_EDRAM_BIN"

echo "=== Running test_metal_backend on Intel UHD 630 (HALO3_METAL_DEVICE_INDEX=$INTEL_IDX) ==="
HALO3_METAL_DEVICE_INDEX="$INTEL_IDX" \
HALO3_METAL_ARCHIVE="$WORK_DIR/intel_backend.metallib" \
    "$INTEL_BACKEND_BIN"

echo "=== Running test_metal_render on Intel UHD 630 (HALO3_METAL_DEVICE_INDEX=integrated) ==="
HALO3_METAL_DEVICE_INDEX="integrated" \
HALO3_METAL_ARCHIVE="$WORK_DIR/intel_render.metallib" \
    "$INTEL_RENDER_BIN"

echo "=== Running test_metal_edram_ops on Intel UHD 630 (HALO3_METAL_DEVICE_INDEX=$INTEL_IDX) ==="
HALO3_METAL_DEVICE_INDEX="$INTEL_IDX" \
HALO3_METAL_ARCHIVE="$WORK_DIR/intel_edram.metallib" \
    "$INTEL_EDRAM_BIN"

echo "=== Running primary AMD Radeon Pro 5300M verification suite ==="
bash "$ROOT_DIR/tests/run_metal_backend_test.sh"
bash "$ROOT_DIR/tests/run_metal_render_test.sh"
bash "$ROOT_DIR/tests/run_metal_edram_ops_test.sh"
bash "$ROOT_DIR/tests/run_metal_water_tess_test.sh"

echo "PASS: Intel UHD 630 fallback and AMD Radeon Pro 5300M primary Metal test suite completed cleanly"
