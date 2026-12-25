#!/usr/bin/env bash
# Package Halo 3 macOS build + non-system dylibs + unified all-maps shaders into build/Halo3.app.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

if [[ -n "${HALO3_MACOS_ROOT:-}" ]]; then
    MACOS_ROOT="$HALO3_MACOS_ROOT"
elif [[ -x "$REPO_ROOT/build/halo3" ]]; then
    MACOS_ROOT="$REPO_ROOT"
elif [[ -x "$PWD/build/halo3" ]]; then
    MACOS_ROOT="$PWD"
else
    MACOS_ROOT="/Users/ibm/projects/halo3/halo-3-macos"
fi

HALO3_BIN="${HALO3_BIN:-$MACOS_ROOT/build/halo3}"
SHADER_DIR="${SHADER_DIR:-$MACOS_ROOT/build/shader-sweep-all}"
SHADER_PACK="${SHADER_PACK:-$SHADER_DIR/halo3_shaders.pack}"
SHADER_PACK_MSL="${SHADER_PACK_MSL:-$SHADER_DIR/halo3_shaders.h3msl}"
PSO_ARCHIVE="${PSO_ARCHIVE:-}"
PSO_ARCHIVE_EXPLICIT=0
APP_OUT="${APP_OUT:-$MACOS_ROOT/build/Halo3.app}"

usage() {
    cat << 'USAGE'
Usage: tools/package_macos_app.sh [OPTIONS]

Packages build/halo3, its non-system dylib dependencies, and the unified
all-maps shader packs into build/Halo3.app, rewrites Mach-O load paths to
@executable_path/../Frameworks/, and ad-hoc signs the bundle.

Options:
  --bin <path>          Path to compiled halo3 binary (default: <root>/build/halo3)
  --shaders-dir <dir>   Directory containing halo3_shaders.{pack,h3msl}
  --pso-cache <path>    Pre-warmed metal_pso.metallib to bundle (optional; auto-probed if unset)
  --out <path>          Output .app bundle path (default: <root>/build/Halo3.app)
  -h, --help            Show this help message
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --bin)
            [[ $# -ge 2 ]] || { echo "ERROR: --bin requires an argument" >&2; exit 2; }
            HALO3_BIN="$2"
            shift 2
            ;;
        --shaders-dir)
            [[ $# -ge 2 ]] || { echo "ERROR: --shaders-dir requires an argument" >&2; exit 2; }
            SHADER_DIR="$2"
            SHADER_PACK="$SHADER_DIR/halo3_shaders.pack"
            SHADER_PACK_MSL="$SHADER_DIR/halo3_shaders.h3msl"
            shift 2
            ;;
        --pso-cache)
            [[ $# -ge 2 ]] || { echo "ERROR: --pso-cache requires an argument" >&2; exit 2; }
            PSO_ARCHIVE="$2"
            PSO_ARCHIVE_EXPLICIT=1
            shift 2
            ;;
        --out)
            [[ $# -ge 2 ]] || { echo "ERROR: --out requires an argument" >&2; exit 2; }
            APP_OUT="$2"
            shift 2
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

for tool in otool install_name_tool codesign plutil; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "ERROR: required macOS tool not found: $tool" >&2
        exit 2
    fi
done

if [[ ! -x "$HALO3_BIN" ]]; then
    echo "ERROR: halo3 binary not found or not executable: $HALO3_BIN" >&2
    exit 2
fi
if [[ ! -f "$SHADER_PACK" ]]; then
    echo "ERROR: shader pack not found: $SHADER_PACK" >&2
    exit 2
fi
if [[ ! -f "$SHADER_PACK_MSL" ]]; then
    echo "ERROR: MSL shader pack not found: $SHADER_PACK_MSL" >&2
    exit 2
fi

if [[ -n "$PSO_ARCHIVE" ]]; then
    if [[ ! -s "$PSO_ARCHIVE" ]]; then
        echo "ERROR: pre-warmed PSO cache not found or empty: $PSO_ARCHIVE" >&2
        exit 2
    fi
else
    for cand in \
        "$SHADER_DIR/metal_pso.metallib" \
        "$MACOS_ROOT/build/prewarm/metal_pso.metallib" \
        "$MACOS_ROOT/build/metal_pso.metallib" \
        "$REPO_ROOT/build/prewarm/metal_pso.metallib" \
        "$REPO_ROOT/build/metal_pso.metallib"
    do
        if [[ -s "$cand" ]]; then
            PSO_ARCHIVE="$cand"
            break
        fi
    done
fi

CONTENTS_DIR="$APP_OUT/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
SHADERS_RES_DIR="$RESOURCES_DIR/shaders"

echo "=== Packaging Halo3.app ==="
echo "  Binary:      $HALO3_BIN"
echo "  Shader Pack: $SHADER_PACK"
echo "  MSL Pack:    $SHADER_PACK_MSL"
echo "  PSO Cache:   ${PSO_ARCHIVE:-<none; cold PSO cache>}"
echo "  Output App:  $APP_OUT"

rm -rf "$APP_OUT"
mkdir -p "$MACOS_DIR" "$FRAMEWORKS_DIR" "$SHADERS_RES_DIR"

# 1. Info.plist
cat > "$CONTENTS_DIR/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Halo 3</string>
    <key>CFBundleExecutable</key>
    <string>Halo3Launcher</string>
    <key>CFBundleIdentifier</key>
    <string>com.halo3macos.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Halo 3</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.16.0</string>
    <key>CFBundleVersion</key>
    <string>16</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <false/>
    <key>MetalCaptureEnabled</key>
    <true/>
</dict>
</plist>
EOF
plutil -lint "$CONTENTS_DIR/Info.plist" >/dev/null

# 2. Main Mach-O binary
BUNDLED_BIN="$MACOS_DIR/halo3"
cp -f "$HALO3_BIN" "$BUNDLED_BIN"
chmod 755 "$BUNDLED_BIN"
codesign --remove-signature "$BUNDLED_BIN" 2>/dev/null || true

# 3. Discover & bundle all non-system dylib dependencies recursively
list_non_system_deps() {
    local target="$1"
    otool -L "$target" | tail -n +2 | awk '{print $1}' | while IFS= read -r dep; do
        case "$dep" in
            /usr/lib/*|/System/*|@*)
                continue
                ;;
            /*)
                printf '%s\n' "$dep"
                ;;
        esac
    done
}

declare -a QUEUE=()
declare -a BUNDLED_DEPS=()
declare -a BUNDLED_BASENAMES=()

contains_item() {
    local needle="$1"
    shift
    local item
    for item in "$@"; do
        if [[ "$item" == "$needle" ]]; then
            return 0
        fi
    done
    return 1
}

while IFS= read -r dep; do
    [[ -n "$dep" ]] && QUEUE+=("$dep")
done < <(list_non_system_deps "$BUNDLED_BIN")

idx=0
while [[ $idx -lt ${#QUEUE[@]} ]]; do
    dep="${QUEUE[$idx]}"
    idx=$((idx + 1))

    if [[ ${#BUNDLED_DEPS[@]} -gt 0 ]] && contains_item "$dep" "${BUNDLED_DEPS[@]}"; then
        continue
    fi
    if [[ ! -f "$dep" ]]; then
        echo "ERROR: non-system dylib dependency not found on disk: $dep" >&2
        exit 1
    fi

    base="$(basename "$dep")"
    dest="$FRAMEWORKS_DIR/$base"
    if [[ ! -f "$dest" ]]; then
        cp -L "$dep" "$dest"
        chmod 755 "$dest"
        codesign --remove-signature "$dest" 2>/dev/null || true
    fi

    BUNDLED_DEPS+=("$dep")
    if [[ ${#BUNDLED_BASENAMES[@]} -eq 0 ]] || ! contains_item "$base" "${BUNDLED_BASENAMES[@]}"; then
        BUNDLED_BASENAMES+=("$base")
    fi

    while IFS= read -r sub_dep; do
        [[ -n "$sub_dep" ]] || continue
        if [[ "$sub_dep" != "$dep" ]] && ! contains_item "$sub_dep" "${QUEUE[@]}"; then
            QUEUE+=("$sub_dep")
        fi
    done < <(list_non_system_deps "$dest")
done

# Also bundle libusb-1.0.dylib (loaded via dlopen for USB Xbox GIP controllers)
for usb_cand in /opt/local/lib/libusb-1.0.dylib /usr/local/lib/libusb-1.0.dylib /opt/homebrew/lib/libusb-1.0.dylib; do
    if [[ -f "$usb_cand" ]]; then
        cp -L "$usb_cand" "$FRAMEWORKS_DIR/libusb-1.0.dylib"
        chmod 755 "$FRAMEWORKS_DIR/libusb-1.0.dylib"
        codesign --remove-signature "$FRAMEWORKS_DIR/libusb-1.0.dylib" 2>/dev/null || true
        BUNDLED_BASENAMES+=("libusb-1.0.dylib")
        break
    fi
done

echo "  Bundled dylibs (${#BUNDLED_BASENAMES[@]}):"
for base in "${BUNDLED_BASENAMES[@]}"; do
    echo "    - Contents/Frameworks/$base"
done

# 4. Rewrite install names and rpath in Frameworks/*.dylib and Contents/MacOS/halo3
for base in "${BUNDLED_BASENAMES[@]}"; do
    fw="$FRAMEWORKS_DIR/$base"
    install_name_tool -id "@executable_path/../Frameworks/$base" "$fw"
    while IFS= read -r sub_dep; do
        [[ -n "$sub_dep" ]] || continue
        sub_base="$(basename "$sub_dep")"
        install_name_tool -change "$sub_dep" "@executable_path/../Frameworks/$sub_base" "$fw"
    done < <(list_non_system_deps "$fw")
done

for dep in "${BUNDLED_DEPS[@]}"; do
    dep_base="$(basename "$dep")"
    install_name_tool -change "$dep" "@executable_path/../Frameworks/$dep_base" "$BUNDLED_BIN"
done

# Rewrite external LC_RPATH entries to @executable_path/../Frameworks
has_fw_rpath=0
while IFS= read -r rp; do
    [[ -n "$rp" ]] || continue
    if [[ "$rp" == "@executable_path/../Frameworks" ]]; then
        has_fw_rpath=1
    else
        case "$rp" in
            /opt/local/*|/usr/local/*|/opt/homebrew/*)
                install_name_tool -delete_rpath "$rp" "$BUNDLED_BIN"
                ;;
        esac
    fi
done < <(otool -l "$BUNDLED_BIN" | awk '/cmd LC_RPATH/{in_rpath=1; next} in_rpath && /path /{print $2; in_rpath=0}')

if [[ "$has_fw_rpath" -eq 0 ]]; then
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$BUNDLED_BIN"
fi

# Verify no /opt/local/ references remain
if otool -L "$BUNDLED_BIN" "$FRAMEWORKS_DIR"/*.dylib | grep -q '/opt/local/'; then
    echo "ERROR: /opt/local/ references remain after install_name_tool rewrite!" >&2
    otool -L "$BUNDLED_BIN" "$FRAMEWORKS_DIR"/*.dylib >&2
    exit 1
fi

# 5. Copy unified shader packs (and optional pre-warmed metal_pso.metallib + shards)
cp -f "$SHADER_PACK" "$SHADERS_RES_DIR/halo3_shaders.pack"
cp -f "$SHADER_PACK_MSL" "$SHADERS_RES_DIR/halo3_shaders.h3msl"
if [[ -n "$PSO_ARCHIVE" && -s "$PSO_ARCHIVE" ]]; then
    cp -f "$PSO_ARCHIVE" "$SHADERS_RES_DIR/metal_pso.metallib"
    pso_base="${PSO_ARCHIVE%.metallib}"
    shopt -s nullglob
    for shard in "${pso_base}".d*.metallib; do
        [[ -s "$shard" ]] || continue
        shard_idx="${shard#"${pso_base}"}"
        cp -f "$shard" "$SHADERS_RES_DIR/metal_pso${shard_idx}"
    done
    shopt -u nullglob
fi

# 6. Create Halo3Launcher wrapper
cat > "$MACOS_DIR/Halo3Launcher" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
CONTENTS_DIR="$(cd "$DIR/.." && pwd)"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

if [ -z "${HALO3_SHADER_PACK:-}" ] && [ -f "$RESOURCES_DIR/shaders/halo3_shaders.pack" ]; then
    export HALO3_SHADER_PACK="$RESOURCES_DIR/shaders/halo3_shaders.pack"
fi

if [ -z "${HALO3_SHADER_PACK_MSL:-}" ] && [ -f "$RESOURCES_DIR/shaders/halo3_shaders.h3msl" ]; then
    if [ "${HALO3_SHADER_PACK:-}" = "$RESOURCES_DIR/shaders/halo3_shaders.pack" ]; then
        export HALO3_SHADER_PACK_MSL="$RESOURCES_DIR/shaders/halo3_shaders.h3msl"
    fi
fi

if [ "${HALO3_PIPELINE_CACHE:-1}" != "0" ] && [ -z "${HALO3_METAL_ARCHIVE:-}" ] && [ -z "${HALO3_METAL_ARCHIVE_SEED:-}" ]; then
    if [ -s "$RESOURCES_DIR/shaders/metal_pso.metallib" ]; then
        export HALO3_METAL_ARCHIVE_SEED="$RESOURCES_DIR/shaders/metal_pso.metallib"
    fi
fi

export HALO3_VULKAN="${HALO3_VULKAN:-1}"
export HALO3_RENDERER="${HALO3_RENDERER:-metal}"

if [ -z "${HALO3_DISC:-}" ]; then
    for cand in \
        "$RESOURCES_DIR/disc" \
        "${HOME:-}/Library/Application Support/halo3/disc" \
        "/Users/ibm/projects/halo3/halo-3-macos/local/disc"
    do
        if [ -n "$cand" ] && [ -f "$cand/default.xex" ]; then
            export HALO3_DISC="$cand"
            break
        fi
    done
    if [ -z "${HALO3_DISC:-}" ]; then
        for cand in \
            "$RESOURCES_DIR/disc" \
            "${HOME:-}/Library/Application Support/halo3/disc" \
            "/Users/ibm/projects/halo3/halo-3-macos/local/disc"
        do
            if [ -n "$cand" ] && [ -d "$cand" ]; then
                export HALO3_DISC="$cand"
                break
            fi
        done
    fi
fi

exec "$DIR/halo3" "$@"
EOF
chmod 755 "$MACOS_DIR/Halo3Launcher"

# 7. Ad-hoc codesign (nested Mach-O code first, then outer bundle)
for fw in "$FRAMEWORKS_DIR"/*.dylib; do
    codesign --force --sign - "$fw"
done
codesign --force --sign - "$BUNDLED_BIN"
codesign --force --deep --sign - "$APP_OUT"
codesign --verify --deep --strict "$APP_OUT"

echo "=== Packaged & signed: $APP_OUT ==="
du -sh "$APP_OUT"
