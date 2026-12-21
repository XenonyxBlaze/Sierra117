#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_BIN="${OUT_BIN:-/Users/ibm/projects/halo3/halo-3-macos/build/test_lan_darwin}"
cc -arch x86_64 -Wall -Wextra -Werror \
    -I/Users/ibm/projects/halo3/halo-3-reloaded/port/sdk/online \
    "$SCRIPT_DIR/test_lan_darwin.c" \
    "$ROOT/port/sdk/online/lan_darwin.c" \
    -o "$OUT_BIN"
"$OUT_BIN"
