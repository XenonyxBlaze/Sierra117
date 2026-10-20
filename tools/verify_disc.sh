#!/usr/bin/env bash
set -euo pipefail

EXPECTED_XEX_SHA1="927a8c49062a55179d84116e33f8a5a0b3db13c1"

if [[ $# -ne 1 ]]; then
    echo "Usage: $0 <disc_dir>" >&2
    exit 2
fi

DISC_DIR="$1"
if [[ ! -d "$DISC_DIR" ]]; then
    echo "ERROR: disc directory does not exist: $DISC_DIR" >&2
    exit 1
fi

missing=0

check_required_file() {
    local rel="$1"
    local path="$DISC_DIR/$rel"
    if [[ -f "$path" ]]; then
        local size
        size=$(wc -c < "$path" | tr -d ' ')
        echo "[OK]      $rel ($size bytes)"
    else
        echo "[MISSING] $rel" >&2
        missing=1
    fi
}

echo "Verifying extracted Halo 3 disc in: $DISC_DIR"
check_required_file "default.xex"
check_required_file "maps/mainmenu.map"
check_required_file "maps/shared.map"

XEX_PATH="$DISC_DIR/default.xex"
if [[ -f "$XEX_PATH" ]]; then
    ACTUAL_SHA1=$(shasum -a 1 "$XEX_PATH" | awk '{print $1}')
    echo "default.xex SHA-1:   $ACTUAL_SHA1"
    echo "expected retail SHA-1: $EXPECTED_XEX_SHA1"
    if [[ "$ACTUAL_SHA1" == "$EXPECTED_XEX_SHA1" ]]; then
        echo "SHA-1 match: YES (matches known retail Halo 3)"
    else
        echo "SHA-1 match: NO (differs from expected retail Halo 3 SHA-1)"
    fi
fi

echo ""
echo "Map files found in maps/*.map:"
shopt -s nullglob
map_files=("$DISC_DIR"/maps/*.map)
shopt -u nullglob

if [[ ${#map_files[@]} -eq 0 ]]; then
    echo "  (none found)"
else
    for map_path in "${map_files[@]}"; do
        size=$(wc -c < "$map_path" | tr -d ' ')
        echo "  - $(basename "$map_path") ($size bytes)"
    done
    echo "Total .map files: ${#map_files[@]}"
fi

if [[ $missing -ne 0 ]]; then
    echo "Verification FAILED: missing required disc files." >&2
    exit 1
fi

echo "Verification PASSED."
