#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
RELOADED_SDK="/Users/ibm/projects/halo3/halo-3-reloaded/port/sdk"
TMP_DIR="$(mktemp -d /tmp/halo3_unified_pack_test.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/probe_entry.c" <<'EOF'
#include "port_abi.h"
#include <stdio.h>
#include <stdlib.h>

void port_install_crash_handler(void) {}
void port_protect_poisoned_data(void) {}
void port_config_init(void) {}
void port_exit_flush(void) {}
void port_input_hardware_shutdown(void) {}

static const char *val_or_unset(const char *name)
{
    const char *v = getenv(name);
    return v != 0 ? v : "(unset)";
}

int PORT_MS_ABI port_game_main(void)
{
    printf("HALO3_DISC=%s\n", val_or_unset("HALO3_DISC"));
    printf("HALO3_SHADER_PACK=%s\n", val_or_unset("HALO3_SHADER_PACK"));
    printf("HALO3_SHADER_PACK_MSL=%s\n", val_or_unset("HALO3_SHADER_PACK_MSL"));
    return 0;
}
EOF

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
    -I/opt/local/include
    -include "$RELOADED_SDK/runtime/port_abi.h"
)

echo "[CC] entry_darwin.c & probe_entry.c"
clang "${CFLAGS[@]}" -c "$ROOT_DIR/port/sdk/runtime/entry_darwin.c" -o "$TMP_DIR/entry_darwin.o"
clang "${CFLAGS[@]}" -c "$TMP_DIR/probe_entry.c" -o "$TMP_DIR/probe_entry.o"

echo "[LD] probe_entry"
clang --target=x86_64-apple-darwin -mmacosx-version-min=14.4 \
    "$TMP_DIR/entry_darwin.o" "$TMP_DIR/probe_entry.o" \
    -L/opt/local/lib -Wl,-rpath,/opt/local/lib -lSDL3 \
    -o "$TMP_DIR/probe_entry"

BIN="$TMP_DIR/probe_entry"
WS="$TMP_DIR/workspace"
FAKE_HOME="$TMP_DIR/home"
APP_SUPPORT="$FAKE_HOME/Library/Application Support/halo3"

mkdir -p "$WS/local/disc" \
         "$WS/build/shader-sweep-all" \
         "$WS/build/shader-sweep" \
         "$APP_SUPPORT/disc" \
         "$APP_SUPPORT/shaders" \
         "$TMP_DIR/custom_packs"

touch "$WS/local/disc/default.xex" \
      "$WS/build/shader-sweep-all/halo3_shaders.pack" \
      "$WS/build/shader-sweep-all/halo3_shaders.h3msl" \
      "$WS/build/shader-sweep/mainmenu.pack" \
      "$WS/build/shader-sweep/mainmenu.h3msl" \
      "$APP_SUPPORT/disc/default.xex" \
      "$APP_SUPPORT/shaders/halo3_shaders.pack" \
      "$APP_SUPPORT/shaders/halo3_shaders.h3msl" \
      "$TMP_DIR/custom_packs/010_jungle.pack" \
      "$TMP_DIR/custom_packs/010_jungle.h3msl" \
      "$TMP_DIR/custom_packs/020_base.pack"

assert_case() {
    local name="$1"
    local workdir="$2"
    local exp_disc="$3"
    local exp_pack="$4"
    local exp_msl="$5"
    shift 5

    local out
    out="$(cd "$workdir" && env -i PATH="$PATH" HOME="$FAKE_HOME" HALO3_HEADLESS=1 "$@" "$BIN")"

    local got_disc got_pack got_msl
    got_disc="$(printf '%s\n' "$out" | sed -n 's/^HALO3_DISC=//p')"
    got_pack="$(printf '%s\n' "$out" | sed -n 's/^HALO3_SHADER_PACK=//p')"
    got_msl="$(printf '%s\n' "$out" | sed -n 's/^HALO3_SHADER_PACK_MSL=//p')"

    if [ "$got_disc" != "$exp_disc" ] || [ "$got_pack" != "$exp_pack" ] || [ "$got_msl" != "$exp_msl" ]; then
        echo "FAIL [$name]:" >&2
        echo "  expected: DISC='$exp_disc' PACK='$exp_pack' MSL='$exp_msl'" >&2
        echo "  actual:   DISC='$got_disc' PACK='$got_pack' MSL='$got_msl'" >&2
        exit 1
    fi
    echo "PASS: $name"
}

# 1. Unified default discovery (tier 1 wins over tier 2 & tier 3)
assert_case "default unified pack discovery" "$WS" \
    "./local/disc" \
    "./build/shader-sweep-all/halo3_shaders.pack" \
    "./build/shader-sweep-all/halo3_shaders.h3msl"

# 2. Empty env vars treated as unset/empty
assert_case "empty env vars trigger auto-discovery" "$WS" \
    "./local/disc" \
    "./build/shader-sweep-all/halo3_shaders.pack" \
    "./build/shader-sweep-all/halo3_shaders.h3msl" \
    HALO3_DISC="" HALO3_SHADER_PACK="" HALO3_SHADER_PACK_MSL=""

# 3. Explicit overrides always preserved
assert_case "explicit overrides preserved" "$WS" \
    "/tmp/explicit_disc" \
    "/tmp/explicit.pack" \
    "/tmp/explicit.h3msl" \
    HALO3_DISC="/tmp/explicit_disc" \
    HALO3_SHADER_PACK="/tmp/explicit.pack" \
    HALO3_SHADER_PACK_MSL="/tmp/explicit.h3msl"

# 4. Side-by-side .h3msl fallback when HALO3_SHADER_PACK is explicit and MSL is unset
assert_case "side-by-side .h3msl fallback for explicit pack" "$WS" \
    "./local/disc" \
    "$TMP_DIR/custom_packs/010_jungle.pack" \
    "$TMP_DIR/custom_packs/010_jungle.h3msl" \
    HALO3_SHADER_PACK="$TMP_DIR/custom_packs/010_jungle.pack"

# 5. Explicit HALO3_SHADER_PACK without side-by-side .h3msl must NOT pick unified/mainmenu .h3msl
assert_case "explicit pack without sidecar leaves MSL unset" "$WS" \
    "./local/disc" \
    "$TMP_DIR/custom_packs/020_base.pack" \
    "(unset)" \
    HALO3_SHADER_PACK="$TMP_DIR/custom_packs/020_base.pack"

# 6. Tier 2 (Application Support) when Tier 1 (./local/disc/default.xex & ./build/shader-sweep-all) absent
rm -f "$WS/local/disc/default.xex"
rm -rf "$WS/build/shader-sweep-all"
assert_case "Application Support fallback when tier 1 absent" "$WS" \
    "$APP_SUPPORT/disc" \
    "$APP_SUPPORT/shaders/halo3_shaders.pack" \
    "$APP_SUPPORT/shaders/halo3_shaders.h3msl"

# 7. Tier 3 (./build/shader-sweep/mainmenu.*) when Tiers 1 & 2 shaders absent
rm -f "$APP_SUPPORT/shaders/halo3_shaders.pack" "$APP_SUPPORT/shaders/halo3_shaders.h3msl"
assert_case "mainmenu fallback when unified & home packs absent" "$WS" \
    "$APP_SUPPORT/disc" \
    "./build/shader-sweep/mainmenu.pack" \
    "./build/shader-sweep/mainmenu.h3msl"

# 8. Empty workspace with no HOME files leaves all unset
EMPTY_WS="$TMP_DIR/empty_ws"
mkdir -p "$EMPTY_WS"
rm -f "$APP_SUPPORT/disc/default.xex"
assert_case "missing everything leaves all unset" "$EMPTY_WS" \
    "(unset)" "(unset)" "(unset)"

echo "ALL UNIFIED PACK AUTO-DISCOVERY TESTS PASSED"
