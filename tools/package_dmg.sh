#!/usr/bin/env bash
# Package build/Halo3.app into a compressed UDZO macOS disk image (.dmg) and verify it.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [[ -n "${HALO3_MACOS_ROOT:-}" ]]; then
    MACOS_ROOT="$HALO3_MACOS_ROOT"
elif [[ -x "$REPO_ROOT/build/halo3" || -d "$REPO_ROOT/build/Halo3.app" ]]; then
    MACOS_ROOT="$REPO_ROOT"
elif [[ -x "$PWD/build/halo3" || -d "$PWD/build/Halo3.app" ]]; then
    MACOS_ROOT="$PWD"
else
    MACOS_ROOT="/Users/ibm/projects/halo3/halo-3-macos"
fi

APP_PATH="${APP_PATH:-$MACOS_ROOT/build/Halo3.app}"
SRC_BIN="${HALO3_BIN:-$MACOS_ROOT/build/halo3}"
DMG_OUT="${DMG_OUT:-$MACOS_ROOT/build/Halo3-macOS-x86_64.dmg}"
VOL_NAME="${VOL_NAME:-Halo 3 macOS}"
REBUILD=0

usage() {
    cat << 'USAGE'
Usage: tools/package_dmg.sh [OPTIONS]

Ensures build/Halo3.app is built and verified (codesign --verify --deep --strict,
0 /opt/local/ dylib references), stages Halo3.app + /Applications symlink +
README_MACOS.txt inside a temporary staging directory under build/, creates a
compressed UDZO disk image at build/Halo3-macOS-x86_64.dmg, and verifies the
mounted image contents and code signature.

Options:
  --root <dir>      macOS build root (default: auto-detected halo-3-macos root)
  --app <path>      Input .app bundle path (default: <root>/build/Halo3.app)
  --out <path>      Output .dmg path (default: <root>/build/Halo3-macOS-x86_64.dmg)
  --volname <name>  DMG volume name (default: "Halo 3 macOS")
  --rebuild         Force rebuilding Halo3.app via tools/package_macos_app.sh
  -h, --help        Show this help message
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --root)
            [[ $# -ge 2 ]] || { echo "ERROR: --root requires an argument" >&2; exit 2; }
            MACOS_ROOT="$2"
            APP_PATH="$MACOS_ROOT/build/Halo3.app"
            SRC_BIN="$MACOS_ROOT/build/halo3"
            DMG_OUT="$MACOS_ROOT/build/Halo3-macOS-x86_64.dmg"
            shift 2
            ;;
        --app)
            [[ $# -ge 2 ]] || { echo "ERROR: --app requires an argument" >&2; exit 2; }
            APP_PATH="$2"
            shift 2
            ;;
        --out)
            [[ $# -ge 2 ]] || { echo "ERROR: --out requires an argument" >&2; exit 2; }
            DMG_OUT="$2"
            shift 2
            ;;
        --volname)
            [[ $# -ge 2 ]] || { echo "ERROR: --volname requires an argument" >&2; exit 2; }
            VOL_NAME="$2"
            shift 2
            ;;
        --rebuild)
            REBUILD=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "ERROR: unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

for tool in hdiutil codesign otool ditto; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "ERROR: required macOS tool not found: $tool" >&2
        exit 2
    fi
done

BUILD_DIR="$MACOS_ROOT/build"
mkdir -p "$BUILD_DIR" "$(dirname "$DMG_OUT")"

verify_app_bundle() {
    local bundle="$1"
    local label="$2"
    local bin="$bundle/Contents/MacOS/halo3"
    local launcher="$bundle/Contents/MacOS/Halo3Launcher"
    local pack="$bundle/Contents/Resources/shaders/halo3_shaders.pack"
    local h3msl="$bundle/Contents/Resources/shaders/halo3_shaders.h3msl"

    if [[ ! -d "$bundle" || ! -x "$bin" || ! -x "$launcher" ]]; then
        echo "ERROR: [$label] invalid or incomplete app bundle: $bundle" >&2
        return 1
    fi
    if [[ ! -s "$pack" ]]; then
        echo "ERROR: [$label] missing or empty shader pack: $pack" >&2
        return 1
    fi
    if [[ ! -s "$h3msl" ]]; then
        echo "ERROR: [$label] missing or empty MSL shader pack: $h3msl" >&2
        return 1
    fi

    local opt_local_refs
    opt_local_refs="$(otool -L "$bin" "$bundle/Contents/Frameworks"/*.dylib 2>/dev/null | grep -c '/opt/local/' || true)"
    if [[ "$opt_local_refs" -ne 0 ]]; then
        echo "ERROR: [$label] found $opt_local_refs /opt/local/ dylib references in $bundle" >&2
        otool -L "$bin" "$bundle/Contents/Frameworks"/*.dylib >&2
        return 1
    fi

    codesign --verify --deep --strict "$bundle"
    echo "  [$label] codesign --verify --deep --strict: PASS"
    echo "  [$label] /opt/local/ dylib refs: $opt_local_refs"
    echo "  [$label] shader packs: halo3_shaders.pack ($(wc -c < "$pack" | tr -d ' ') B), halo3_shaders.h3msl ($(wc -c < "$h3msl" | tr -d ' ') B)"
}

# 1. Ensure build/Halo3.app exists, is up to date, and passes verification
if [[ "$REBUILD" -eq 1 ]] \
    || [[ ! -d "$APP_PATH" ]] \
    || [[ ! -x "$APP_PATH/Contents/MacOS/Halo3Launcher" ]] \
    || [[ ! -x "$APP_PATH/Contents/MacOS/halo3" ]] \
    || { [[ -x "$SRC_BIN" ]] && [[ "$SRC_BIN" -nt "$APP_PATH/Contents/MacOS/halo3" ]]; }; then
    echo "=== Building Halo3.app via package_macos_app.sh ==="
    HALO3_MACOS_ROOT="$MACOS_ROOT" bash "$SCRIPT_DIR/package_macos_app.sh" --out "$APP_PATH"
fi

echo "=== Verifying source Halo3.app ==="
verify_app_bundle "$APP_PATH" "source"

# 2. Prepare staging directory and mountpoint inside build/, cleaned up on exit
STAGE_DIR="$(mktemp -d "$BUILD_DIR/dmg-staging.XXXXXX")"
MOUNT_DIR="$(mktemp -d "$BUILD_DIR/dmg-mount.XXXXXX")"
ATTACHED=0

cleanup() {
    if [[ "$ATTACHED" -eq 1 ]]; then
        hdiutil detach "$MOUNT_DIR" -quiet >/dev/null 2>&1 || hdiutil detach "$MOUNT_DIR" -force -quiet >/dev/null 2>&1 || true
    fi
    rm -rf "$STAGE_DIR" "$MOUNT_DIR"
}
trap cleanup EXIT

echo "=== Staging DMG contents in $STAGE_DIR ==="
ditto "$APP_PATH" "$STAGE_DIR/Halo3.app"
ln -s /Applications "$STAGE_DIR/Applications"

APP_VERSION="0.16.0"
if [[ -f "$APP_PATH/Contents/Info.plist" ]] && command -v plutil >/dev/null 2>&1; then
    APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Contents/Info.plist" 2>/dev/null || echo "0.16.0")"
fi

cat > "$STAGE_DIR/README_MACOS.txt" << EOF
Halo 3 for macOS (x86_64 / Metal 3) — Version $APP_VERSION
==========================================================

1. INSTALLATION
---------------
Drag Halo3.app onto the Applications shortcut inside this disk image to copy it
into /Applications.


2. FIRST-LAUNCH DISC DATA (CLEANROOM NOTICE)
--------------------------------------------
This distribution contains NO copyrighted Xbox 360 Halo 3 game assets. You must
supply your own legally dumped retail Xbox 360 Halo 3 disc directory (containing
default.xex, maps/, bink/, and waves/).

On launch, Halo3Launcher automatically searches for your disc directory in this
order (unless HALO3_DISC is already set in your environment):

  1. Halo3.app/Contents/Resources/disc
  2. ~/Library/Application Support/halo3/disc   (recommended for /Applications)
  3. Developer workspace local/disc (if running alongside the source checkout)

Recommended setup:
  mkdir -p ~/Library/Application\ Support/halo3
  cp -R /path/to/extracted_halo3_disc ~/Library/Application\ Support/halo3/disc

Verify that ~/Library/Application Support/halo3/disc/default.xex and the maps/
directory exist before launching Halo 3.

You can also specify an explicit disc path from Terminal:
  HALO3_DISC=/path/to/disc /Applications/Halo3.app/Contents/MacOS/Halo3Launcher


3. UNIFIED SHADER PACKS (PRE-BUNDLED)
-------------------------------------
Halo3.app/Contents/Resources/shaders/ already includes the unified all-23-maps
retail shader packs:
  - halo3_shaders.pack   (8,341 unique Xenos shaders / 2,896 SPIR-V modules)
  - halo3_shaders.h3msl  (2,872 validated Metal 3.0 MSL modules)

No separate shader extraction or compilation step is required.


4. DEFAULT RESOLUTION & GRAPHICS
--------------------------------
- Default resolution: 2304x1280 (HALO3_RES_SCALE=2, ~1440p HiDPI 2x).
- Renderer: Metal 3 (HALO3_RENDERER=metal, HALO3_VULKAN=1) with discrete GPU
  preference enabled (NSSupportsAutomaticGraphicsSwitching=false).
- To override resolution, set HALO3_RES_SCALE (e.g. HALO3_RES_SCALE=1 for
  1152x640), HALO3_RESOLUTION, or edit:
  ~/Library/Application Support/halo3/halo3.ini


5. MACOS GATEKEEPER & AD-HOC CODE SIGNING
-----------------------------------------
Halo3.app is ad-hoc code signed (codesign --sign -) and is NOT Apple-notarized.
If macOS Gatekeeper blocks launch or reports that the app cannot be verified or
is damaged after downloading, clear the quarantine attribute on the copied app:

  xattr -cr /Applications/Halo3.app

Alternatively, Control-click Halo3.app -> Open -> Open, or allow it under
System Settings -> Privacy & Security.
EOF

# Verify staged bundle integrity before imaging
codesign --verify --deep --strict "$STAGE_DIR/Halo3.app"

# 3. Create compressed UDZO DMG
echo "=== Creating compressed UDZO DMG: $DMG_OUT ==="
rm -f "$DMG_OUT"
hdiutil create \
    -volname "$VOL_NAME" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_OUT"

# 4. Verify DMG checksum/structure and mount read-only to inspect contents
echo "=== Verifying DMG with hdiutil verify ==="
hdiutil verify "$DMG_OUT"

echo "=== Mounting DMG read-only for content & signature verification ==="
hdiutil attach "$DMG_OUT" -readonly -nobrowse -mountpoint "$MOUNT_DIR" >/dev/null
ATTACHED=1

if [[ ! -L "$MOUNT_DIR/Applications" ]] || [[ "$(readlink "$MOUNT_DIR/Applications")" != "/Applications" ]]; then
    echo "ERROR: mounted DMG missing /Applications symlink" >&2
    exit 1
fi
if [[ ! -s "$MOUNT_DIR/README_MACOS.txt" ]]; then
    echo "ERROR: mounted DMG missing or empty README_MACOS.txt" >&2
    exit 1
fi

verify_app_bundle "$MOUNT_DIR/Halo3.app" "mounted-dmg"

echo "=== Detaching DMG ==="
hdiutil detach "$MOUNT_DIR" >/dev/null
ATTACHED=0

DMG_BYTES="$(wc -c < "$DMG_OUT" | tr -d ' ')"
DMG_HUMAN="$(du -sh "$DMG_OUT" | awk '{print $1}')"
echo "=== PASS: $DMG_OUT ($DMG_HUMAN / $DMG_BYTES bytes) ==="
