#!/usr/bin/env bash
# Incremental parallel (-P16) Stage-1 Darwin Mach-O build & link driver for halo-3-macos.
#
# Usage:
#   tools/build_stage1_darwin.sh [--compile-only] [--jobs N] [--clean]
#
# Targets compiled into /Users/ibm/projects/halo3/halo-3-macos/build/stage1-darwin/:
#   1. halo3_game    (tu/**/*.cpp in halo-3-reloaded, excluding port/build/sdk-replaced-units.txt)
#   2. halo3_sdk     (port/sdk/*/*.cpp excluding d3d/{vulkan,gpu,xenos,d3d12}_*.cpp)
#   3. halo3_runtime (shared port/sdk/*/*.c excluding _(windows|linux|darwin).c, preferring halo-3-macos overrides,
#                     plus all halo-3-macos port/sdk/**/*_darwin.c)
#   4. halo3_data    (port/data/*.cpp)
#   5. halo3_gpu     (port/shaders/*.cpp, port/sdk/d3d/{gpu,xenos,vulkan}_*.cpp, metal_backend.mm,
#                     plus gpu_backend_darwin.cpp if present)
#   6. halo3_extra   (port/probe/extra/*.cpp)
#
# Stage-1 Link (unless --compile-only):
#   1. llvm-objcopy --redefine-syms on halo3_game + halo3_sdk + halo3_extra objects (ms_libc_darwin64.map + _main -> _port_game_main)
#   2. Apple ld trial link -> collect undefined symbols
#   3. stubgen_macho64.py + datagen survey against metadata/matching/data-owners.tsv & default.pe
#   4. Final Apple ld link -> /Users/ibm/projects/halo3/halo-3-macos/build/halo3
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
MACOS_ROOT="${HALO3_MACOS_ROOT:-/Users/ibm/projects/halo3/halo-3-macos}"
RELOADED_ROOT="${HALO3_RELOADED_ROOT:-/Users/ibm/projects/halo3/halo-3-reloaded}"
BUILD_ROOT="${HALO3_BUILD_ROOT:-$MACOS_ROOT/build}"
OBJ_ROOT="$BUILD_ROOT/stage1-darwin"
GENERATED_DIR="$BUILD_ROOT/generated"
HELPERS_H="$GENERATED_DIR/helpers_msl.h"
OUT_BIN="$BUILD_ROOT/halo3"
RETAIL_PE="${HALO3_RETAIL_PE:-$MACOS_ROOT/local/reference/default.pe}"
LLVM_OBJCOPY="${LLVM_OBJCOPY:-/opt/local/libexec/llvm-22/bin/llvm-objcopy}"
WRAPPER="$REPO_ROOT/tools/ms-macho-compile.sh"
STUBGEN_PY="$REPO_ROOT/tools/stubgen_macho64.py"
PATCH_VULKAN_PY="$REPO_ROOT/tools/patch_vulkan_device_darwin.py"
VULKAN_RELOADED_SRC="$RELOADED_ROOT/port/sdk/d3d/vulkan_device.cpp"
VULKAN_DARWIN_CPP="$GENERATED_DIR/vulkan_device_darwin.cpp"
JOBS="${HALO3_JOBS:-16}"
COMPILE_ONLY=0
DO_CLEAN=0

usage() {
    cat << 'EOF'
Usage: tools/build_stage1_darwin.sh [options]
  --compile-only   Compile all targets incrementally without running objcopy/link
  --jobs N, -j N   Parallel worker count (default: 16 or $HALO3_JOBS)
  --clean          Remove build/stage1-darwin before building
  -h, --help       Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --compile-only)
            COMPILE_ONLY=1
            shift
            ;;
        --jobs|-j)
            if [[ $# -lt 2 ]]; then
                echo "build_stage1_darwin.sh: missing argument after $1" >&2
                exit 2
            fi
            JOBS="$2"
            shift 2
            ;;
        --clean)
            DO_CLEAN=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        --worker)
            break
            ;;
        *)
            echo "build_stage1_darwin.sh: unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

# Common MS-ABI flags (matching halo-3-reloaded/port/build/CMakeLists.txt + Darwin APFS/SEH/TLS fixes)
MS_DEFINES=(
    -D_M_PPC=1
    -D_M_PPCBE
    -D_XBOX
    -DXBOX
    -DNDEBUG
    -D_WIN32
    -D_Complex=_cplx_arg
    -D__stdcall=
    -D_stdcall=
    -D__forceinline=inline
    -D_STATIC_CPPLIB
    "-DPORT_XDK_CRT_INTRIN_H=\"$RELOADED_ROOT/port/sdk/xbox-api/include/intrin.h\""
    -DPORT_ZERO_XDK=1
    -DHALO3_64BIT=1
)

MS_FLAGS=(
    -O2
    -msse2
    -mfpmath=sse
    -fno-strict-aliasing
    -fwrapv
    -fno-delete-null-pointer-checks
    -ftrivial-auto-var-init=zero
    -fms-extensions
    -fms-compatibility
    -fms-compatibility-version=14
    -fno-builtin
    -nobuiltininc
    -U_M_X64
    -U_M_AMD64
    -U_M_IX86
    -U__x86_64__
    -U__i386__
    -U_X86_
    -U__SSE__
    -U__SSE2__
    -U__MMX__
    -Wno-everything
    -ferror-limit=0
    -fno-caret-diagnostics
    -fdiagnostics-show-option
    -fno-rtti
    -fno-exceptions
    -fmax-type-align=4
    -include "$RELOADED_ROOT/port/sdk/include/port_game_compat.h"
    -include "$RELOADED_ROOT/port/sdk/include/port_seh.h"
)

MS_INCLUDES=(
    "-I$REPO_ROOT/port/sdk/runtime"
    "-I$RELOADED_ROOT/port/sdk/include"
    "-I$RELOADED_ROOT/include"
    -isystem "$RELOADED_ROOT/metadata/judge-inputs"
    -isystem "$RELOADED_ROOT/port/sdk/xbox-api/include"
)

DARWIN_COMMON_FLAGS=(
    --target=x86_64-apple-darwin
    -mmacosx-version-min=14.4
    -O2
    -DHALO3_64BIT=1
    -mstackrealign
    -include "$RELOADED_ROOT/port/sdk/runtime/port_abi.h"
)

# Check if target object is up-to-date relative to src, stamp, and depfile (.d).
is_up_to_date() {
    local src="$1"
    local obj="$2"
    local dep="$3"
    local stamp="$4"
    [[ -f "$obj" ]] || return 1
    [[ "$src" -nt "$obj" ]] && return 1
    [[ "$stamp" -nt "$obj" ]] && return 1
    if [[ -f "$dep" ]]; then
        if ! python3 - "$obj" "$dep" << 'PY'
import os, sys
obj, dep_path = sys.argv[1], sys.argv[2]
obj_mtime = os.path.getmtime(obj)
with open(dep_path, "r", encoding="utf-8", errors="replace") as f:
    text = f.read().replace("\\\n", " ")
if ":" in text:
    _, deps_part = text.split(":", 1)
else:
    deps_part = text
for tok in deps_part.split():
    if not os.path.exists(tok) or os.path.getmtime(tok) > obj_mtime:
        sys.exit(1)
sys.exit(0)
PY
        then
            return 1
        fi
    fi
    return 0
}

run_compile_worker() {
    local line="$1"
    local stamp="$2"
    local kind src obj rel
    IFS=$'\t' read -r kind src obj rel <<< "$line"

    local obj_dir
    obj_dir="$(dirname "$obj")"
    mkdir -p "$obj_dir"

    local dep="${obj%.o}.d"
    local err_log="${obj%.o}.err"
    local status_file="${obj%.o}.status"

    if is_up_to_date "$src" "$obj" "$dep" "$stamp"; then
        printf 'SKIP\t%s\t%s\n' "$kind" "$rel" > "$status_file"
        return 0
    fi

    local extra_inline=()
    local inline_rsp="$OBJ_ROOT/cross-unit-inline.rsp"
    if [[ -s "$inline_rsp" ]]; then
        extra_inline=("@$inline_rsp")
    fi

    local rc=0
    case "$kind" in
        game|sdk|extra)
            local unit_args=()
            if [[ "$kind" == "game" ]]; then
                local flags_line
                flags_line="$(grep -m1 '^// @flags' "$src" | tr -d '\r' || true)"
                if [[ "$flags_line" =~ [[:space:]]/TC([[:space:]]|$) ]]; then
                    unit_args+=(-x c)
                fi
                if [[ "$flags_line" =~ [[:space:]]/J([[:space:]]|$) ]]; then
                    unit_args+=(-funsigned-char)
                fi
            elif [[ "$kind" == "extra" ]]; then
                unit_args+=(
                    -include "$RELOADED_ROOT/port/sdk/runtime/port_abi.h"
                    -iquote "$REPO_ROOT/port/sdk"
                    -iquote "$RELOADED_ROOT/port/sdk"
                )
            else
                unit_args+=(-include "$RELOADED_ROOT/port/sdk/runtime/port_abi.h")
            fi
            "$WRAPPER" \
                ${unit_args[@]+"${unit_args[@]}"} \
                ${extra_inline[@]+"${extra_inline[@]}"} \
                "${MS_DEFINES[@]}" \
                "${MS_FLAGS[@]}" \
                "${MS_INCLUDES[@]}" \
                -MMD -MF "$dep" -MT "$obj" \
                -c "$src" \
                -o "$obj" 2>"$err_log" || rc=$?
            ;;
        runtime)
            local src_dir subdir
            src_dir="$(dirname "$src")"
            subdir="$(basename "$src_dir")"
            local c_std=()
            if [[ "$(basename "$src")" == "hd_font.c" ]]; then
                c_std+=(-std=c23)
            elif [[ "$(basename "$src")" == "hd_font_darwin.c" ]]; then
                c_std+=(-I/opt/local/include/freetype2)
            fi
            clang "${DARWIN_COMMON_FLAGS[@]}" \
                -Wall -Wextra -Werror \
                -fms-extensions -fno-builtin \
                ${c_std[@]+"${c_std[@]}"} \
                "-I$REPO_ROOT/port/sdk/$subdir" \
                "-I$RELOADED_ROOT/port/sdk/$subdir" \
                "-I$REPO_ROOT/port/sdk/runtime" \
                "-I$RELOADED_ROOT/port/sdk/runtime" \
                "-I$REPO_ROOT/port/sdk/kernel" \
                "-I$RELOADED_ROOT/port/sdk/kernel" \
                "-I$REPO_ROOT/port/sdk/audio" \
                "-I$RELOADED_ROOT/port/sdk/audio" \
                "-I$REPO_ROOT/port/sdk/d3d" \
                "-I$RELOADED_ROOT/port/sdk/d3d" \
                -I/opt/local/include \
                -MMD -MF "$dep" -MT "$obj" \
                -c "$src" \
                -o "$obj" 2>"$err_log" || rc=$?
            ;;
        data)
            clang++ "${DARWIN_COMMON_FLAGS[@]}" \
                -std=c++17 \
                -fno-exceptions -fno-rtti -fno-threadsafe-statics \
                -Wall -Wextra -Werror \
                "-I$REPO_ROOT/port/sdk/runtime" \
                "-I$RELOADED_ROOT/port/sdk/runtime" \
                -MMD -MF "$dep" -MT "$obj" \
                -c "$src" \
                -o "$obj" 2>"$err_log" || rc=$?
            ;;
        gpu)
            clang++ "${DARWIN_COMMON_FLAGS[@]}" \
                -std=c++17 \
                -fno-exceptions -fno-rtti -fno-threadsafe-statics \
                "-I$GENERATED_DIR" \
                "-I$REPO_ROOT/port/sdk/d3d" \
                "-I$RELOADED_ROOT/port/sdk/d3d" \
                "-I$REPO_ROOT/port/shaders" \
                "-I$RELOADED_ROOT/port/shaders" \
                "-I$REPO_ROOT/port/sdk/runtime" \
                "-I$RELOADED_ROOT/port/sdk/runtime" \
                "-I$RELOADED_ROOT/include" \
                -MMD -MF "$dep" -MT "$obj" \
                -c "$src" \
                -o "$obj" 2>"$err_log" || rc=$?
            ;;
        gpu_mm)
            clang++ "${DARWIN_COMMON_FLAGS[@]}" \
                -std=c++17 \
                -fobjc-arc \
                -fno-exceptions -fno-rtti -fno-threadsafe-statics \
                -Wall -Wextra -Wno-unused-parameter \
                -DHALO3_HAS_HELPERS_MSL=1 \
                "-I$GENERATED_DIR" \
                "-I$REPO_ROOT/port/sdk/d3d" \
                "-I$RELOADED_ROOT/port/sdk/d3d" \
                "-I$REPO_ROOT/port/shaders" \
                "-I$RELOADED_ROOT/port/shaders" \
                "-I$REPO_ROOT/port/sdk/runtime" \
                "-I$RELOADED_ROOT/port/sdk/runtime" \
                "-I$RELOADED_ROOT/include" \
                -MMD -MF "$dep" -MT "$obj" \
                -c "$src" \
                -o "$obj" 2>"$err_log" || rc=$?
            ;;
        *)
            echo "unknown worker kind: $kind" > "$err_log"
            rc=2
            ;;
    esac

    if [[ "$rc" -eq 0 ]]; then
        rm -f "$err_log"
        printf 'PASS\t%s\t%s\n' "$kind" "$rel" > "$status_file"
    else
        rm -f "$obj"
        printf 'FAIL\t%s\t%s\n' "$kind" "$rel" > "$status_file"
    fi
}

run_objcopy_worker() {
    local line="$1"
    local map_file="$2"
    local raw_obj redef_obj
    IFS=$'\t' read -r raw_obj redef_obj <<< "$line"
    mkdir -p "$(dirname "$redef_obj")"
    if [[ -f "$redef_obj" && ! "$raw_obj" -nt "$redef_obj" && ! "$map_file" -nt "$redef_obj" ]]; then
        return 0
    fi
    "$LLVM_OBJCOPY" --redefine-syms="$map_file" "$raw_obj" "$redef_obj"
}

if [[ "${1:-}" == "--worker" ]]; then
    shift
    mode="$1"; shift
    case "$mode" in
        compile)
            run_compile_worker "$2" "$1"
            ;;
        objcopy)
            run_objcopy_worker "$2" "$1"
            ;;
        *)
            echo "unknown worker mode: $mode" >&2
            exit 2
            ;;
    esac
    exit 0
fi

# ---- Preflight ----
if [[ ! -x "$WRAPPER" ]]; then
    echo "ERROR: ms-macho-compile.sh not executable: $WRAPPER" >&2
    exit 2
fi
if [[ ! -d "$RELOADED_ROOT/tu" ]]; then
    echo "ERROR: halo-3-reloaded not found at $RELOADED_ROOT" >&2
    exit 2
fi
if [[ "$DO_CLEAN" -eq 1 ]]; then
    rm -rf "$OBJ_ROOT"
fi

mkdir -p "$OBJ_ROOT"/{obj,redef,link}

if [[ ! -f "$HELPERS_H" ]]; then
    echo "=== stage1-darwin: generating $HELPERS_H via gen_helpers_msl.sh ==="
    OUT_HEADER="$HELPERS_H" HALO3_RELOADED_ROOT="$RELOADED_ROOT" bash "$REPO_ROOT/tools/gen_helpers_msl.sh"
fi

METAL_OBJ="$OBJ_ROOT/obj/gpu/port/sdk/d3d/metal_backend.o"
METAL_DEP="$OBJ_ROOT/obj/gpu/port/sdk/d3d/metal_backend.d"
if [[ -f "$METAL_OBJ" ]] && { [[ ! -f "$METAL_DEP" ]] || ! grep -q "helpers_msl\.h" "$METAL_DEP"; }; then
    rm -f "$METAL_OBJ"
fi

PATCHED_VULKAN_SRC=""
if [[ -f "$PATCH_VULKAN_PY" ]]; then
    if [[ ! -f "$VULKAN_DARWIN_CPP" || "$PATCH_VULKAN_PY" -nt "$VULKAN_DARWIN_CPP" || "$VULKAN_RELOADED_SRC" -nt "$VULKAN_DARWIN_CPP" ]]; then
        echo "=== stage1-darwin: generating $VULKAN_DARWIN_CPP via patch_vulkan_device_darwin.py ==="
        mkdir -p "$GENERATED_DIR"
        if grep -q -- '--input' "$PATCH_VULKAN_PY" && grep -q -- '--output' "$PATCH_VULKAN_PY"; then
            python3 "$PATCH_VULKAN_PY" --input "$VULKAN_RELOADED_SRC" --output "$VULKAN_DARWIN_CPP"
        else
            python3 "$PATCH_VULKAN_PY" "$VULKAN_RELOADED_SRC" "$VULKAN_DARWIN_CPP"
        fi
    fi
    if [[ -f "$VULKAN_DARWIN_CPP" ]]; then
        PATCHED_VULKAN_SRC="$VULKAN_DARWIN_CPP"
    fi
fi

# Build stamp so changes to this driver, wrapper, or cross-unit-inline.txt trigger incremental rebuilds
STAMP="$OBJ_ROOT/build_flags.stamp"
CROSS_INLINE="$RELOADED_ROOT/port/build/cross-unit-inline.txt"
INLINE_RSP="$OBJ_ROOT/cross-unit-inline.rsp"
{
    grep -v '^#' "$CROSS_INLINE" 2>/dev/null | awk 'NF { printf "-mllvm \"-force-attribute=%s:noinline\"\n", $1 }' || true
} > "$INLINE_RSP.new"
if [[ ! -f "$INLINE_RSP" ]] || ! cmp -s "$INLINE_RSP.new" "$INLINE_RSP"; then
    mv "$INLINE_RSP.new" "$INLINE_RSP"
else
    rm -f "$INLINE_RSP.new"
fi

STAMP_CONTENT="$(printf 'REPO=%s\nRELOADED=%s\nWRAPPER_MTIME=%s\nINLINE_HASH=%s\n' \
    "$REPO_ROOT" "$RELOADED_ROOT" \
    "$(stat -f '%m' "$WRAPPER")" \
    "$(shasum -a 256 "$INLINE_RSP" | awk '{print $1}')")"
if [[ ! -f "$STAMP" ]] || [[ "$(cat "$STAMP")" != "$STAMP_CONTENT" ]]; then
    printf '%s\n' "$STAMP_CONTENT" > "$STAMP"
fi

# ---- Build Manifest of All Translation Units ----
MANIFEST="$OBJ_ROOT/compile_manifest.tsv"
REDEF_MANIFEST="$OBJ_ROOT/redef_manifest.tsv"
RAW_HOST_OBJECTS="$OBJ_ROOT/host_objects.txt"
REDEF_GAME_SDK_OBJECTS="$OBJ_ROOT/redef_objects.txt"

python3 - "$REPO_ROOT" "$RELOADED_ROOT" "$OBJ_ROOT" "$MANIFEST" "$REDEF_MANIFEST" "$RAW_HOST_OBJECTS" "$REDEF_GAME_SDK_OBJECTS" "$PATCHED_VULKAN_SRC" << 'PY'
import glob
import os
import re
import sys

repo_root, reloaded_root, obj_root, manifest_path, redef_manifest_path, host_objs_path, redef_objs_path, patched_vulkan_src = sys.argv[1:9]

def read_replaced_units(path):
    replaced = set()
    if os.path.isfile(path):
        with open(path, "r", encoding="utf-8") as f:
            for line in f:
                s = line.strip()
                if s and not s.startswith("#"):
                    replaced.add(s)
    return replaced

replaced_units = read_replaced_units(os.path.join(reloaded_root, "port/build/sdk-replaced-units.txt"))

jobs = []          # (kind, src, obj, rel)
redef_jobs = []    # (raw_obj, redef_obj)
host_objs = []
redef_objs = []

# 1. halo3_game: tu/**/*.cpp excluding sdk-replaced-units.txt
tu_root = os.path.join(reloaded_root, "tu")
for root, _, files in os.walk(tu_root):
    for fn in files:
        if not fn.endswith(".cpp"):
            continue
        src = os.path.join(root, fn)
        rel = os.path.relpath(src, reloaded_root).replace(os.sep, "/")
        if rel in replaced_units:
            continue
        obj = os.path.join(obj_root, "obj", "game", rel[:-4] + ".o")
        redef_obj = os.path.join(obj_root, "redef", "game", rel[:-4] + ".o")
        jobs.append(("game", src, obj, rel))
        redef_jobs.append((obj, redef_obj))
        redef_objs.append(redef_obj)

# 2. halo3_sdk: port/sdk/*/*.cpp excluding d3d/{vulkan,gpu,xenos,d3d12}_*.cpp
sdk_excl_re = re.compile(r"/sdk/d3d/(vulkan|gpu|xenos|d3d12)_[^/]*\.cpp$")
sdk_seen = {}
for base_root in (reloaded_root, repo_root):
    for src in sorted(glob.glob(os.path.join(base_root, "port/sdk/*/*.cpp"))):
        norm = src.replace(os.sep, "/")
        if sdk_excl_re.search(norm) or norm.endswith("_darwin.cpp"):
            continue
        rel = os.path.relpath(src, base_root).replace(os.sep, "/")
        sdk_seen[rel] = src  # repo_root overrides reloaded_root if present

for rel in sorted(sdk_seen):
    src = sdk_seen[rel]
    obj = os.path.join(obj_root, "obj", "sdk", rel[:-4] + ".o")
    redef_obj = os.path.join(obj_root, "redef", "sdk", rel[:-4] + ".o")
    jobs.append(("sdk", src, obj, rel))
    redef_jobs.append((obj, redef_obj))
    redef_objs.append(redef_obj)

# 3. halo3_runtime: shared port/sdk/*/*.c (preferring halo-3-macos overrides) + all *_darwin.c
rt_seen = {}
for src in sorted(glob.glob(os.path.join(reloaded_root, "port/sdk/*/*.c"))):
    if re.search(r"_(windows|linux|darwin)\.c$", src):
        continue
    rel = os.path.relpath(src, reloaded_root).replace(os.sep, "/")
    override = os.path.join(repo_root, rel)
    rt_seen[rel] = override if os.path.isfile(override) else src

for src in sorted(glob.glob(os.path.join(repo_root, "port/sdk/**/*_darwin.c"), recursive=True)):
    rel = os.path.relpath(src, repo_root).replace(os.sep, "/")
    rt_seen[rel] = src

for rel in sorted(rt_seen):
    src = rt_seen[rel]
    obj = os.path.join(obj_root, "obj", "runtime", rel[:-2] + ".o")
    jobs.append(("runtime", src, obj, rel))
    host_objs.append(obj)

# 4. halo3_data: port/data/*.cpp
data_seen = {}
for base_root in (reloaded_root, repo_root):
    for src in sorted(glob.glob(os.path.join(base_root, "port/data/*.cpp"))):
        rel = os.path.relpath(src, base_root).replace(os.sep, "/")
        data_seen[rel] = src

for rel in sorted(data_seen):
    src = data_seen[rel]
    obj = os.path.join(obj_root, "obj", "data", rel[:-4] + ".o")
    jobs.append(("data", src, obj, rel))
    host_objs.append(obj)

# 5. halo3_gpu: port/shaders/*.cpp + port/sdk/d3d/{gpu,xenos,vulkan}_*.cpp + metal_backend.mm (+ gpu_backend_darwin.cpp)
gpu_darwin_backend = os.path.join(repo_root, "port/sdk/d3d/gpu_backend_darwin.cpp")
darwin_replaces_gpu_backend = False
if os.path.isfile(gpu_darwin_backend):
    with open(gpu_darwin_backend, "r", encoding="utf-8", errors="replace") as f:
        if "gpu_backend_create" in f.read():
            darwin_replaces_gpu_backend = True

gpu_seen = {}
for base_root in (reloaded_root, repo_root):
    for pat in ("port/shaders/*.cpp", "port/sdk/d3d/gpu_*.cpp", "port/sdk/d3d/xenos_*.cpp", "port/sdk/d3d/vulkan_*.cpp"):
        for src in sorted(glob.glob(os.path.join(base_root, pat))):
            rel = os.path.relpath(src, base_root).replace(os.sep, "/")
            if darwin_replaces_gpu_backend and rel == "port/sdk/d3d/gpu_backend.cpp" and base_root == reloaded_root:
                continue
            gpu_seen[rel] = src

if patched_vulkan_src and os.path.isfile(patched_vulkan_src):
    gpu_seen["port/sdk/d3d/vulkan_device.cpp"] = patched_vulkan_src

for rel in sorted(gpu_seen):
    src = gpu_seen[rel]
    obj = os.path.join(obj_root, "obj", "gpu", rel[:-4] + ".o")
    jobs.append(("gpu", src, obj, rel))
    host_objs.append(obj)

metal_mm = os.path.join(repo_root, "port/sdk/d3d/metal_backend.mm")
if os.path.isfile(metal_mm):
    rel = "port/sdk/d3d/metal_backend.mm"
    obj = os.path.join(obj_root, "obj", "gpu", rel[:-3] + ".o")
    jobs.append(("gpu_mm", metal_mm, obj, rel))
    host_objs.append(obj)

# 6. halo3_extra: port/probe/extra/*.cpp (MS-ABI probe/UI units matching probe64.sh, omitting xdk-compat)
for src in sorted(glob.glob(os.path.join(reloaded_root, "port/probe/extra/*.cpp"))):
    rel = os.path.relpath(src, reloaded_root).replace(os.sep, "/")
    obj = os.path.join(obj_root, "obj", "extra", rel[:-4] + ".o")
    redef_obj = os.path.join(obj_root, "redef", "extra", rel[:-4] + ".o")
    jobs.append(("extra", src, obj, rel))
    redef_jobs.append((obj, redef_obj))
    redef_objs.append(redef_obj)

jobs.sort(key=lambda item: (item[0], item[3]))
with open(manifest_path, "w", encoding="utf-8") as f:
    for kind, src, obj, rel in jobs:
        f.write(f"{kind}\t{src}\t{obj}\t{rel}\n")

with open(redef_manifest_path, "w", encoding="utf-8") as f:
    for raw_obj, redef_obj in redef_jobs:
        f.write(f"{raw_obj}\t{redef_obj}\n")

with open(host_objs_path, "w", encoding="utf-8") as f:
    for obj in sorted(host_objs):
        f.write(obj + "\n")

with open(redef_objs_path, "w", encoding="utf-8") as f:
    for obj in sorted(redef_objs):
        f.write(obj + "\n")
PY

TOTAL_UNITS="$(wc -l < "$MANIFEST" | tr -d ' ')"
echo "=== stage1-darwin: compiling $TOTAL_UNITS units (-P$JOBS) ==="

# Clear stale status files before parallel compile run
find "$OBJ_ROOT/obj" -name '*.status' -delete 2>/dev/null || true

start_ts="$(python3 -c 'import time; print(time.monotonic())')"
tr '\n' '\0' < "$MANIFEST" | xargs -0 -P "$JOBS" -n 1 "$0" --worker compile "$STAMP" || true
end_ts="$(python3 -c 'import time; print(time.monotonic())')"

if ! python3 - "$OBJ_ROOT/obj" "$start_ts" "$end_ts" << 'PY'
import collections
import os
import sys

obj_root = sys.argv[1]
elapsed = float(sys.argv[3]) - float(sys.argv[2])

counts = collections.defaultdict(lambda: {"PASS": 0, "SKIP": 0, "FAIL": 0})
fails = []

for root, _, files in os.walk(obj_root):
    for fn in sorted(files):
        if not fn.endswith(".status"):
            continue
        sf = os.path.join(root, fn)
        with open(sf, "r", encoding="utf-8", errors="replace") as f:
            line = f.read().strip()
        if not line:
            continue
        status, kind, rel = line.split("\t", 2)
        counts[kind][status] += 1
        if status == "FAIL":
            fails.append((kind, rel, sf[:-7] + ".err"))

total_ok = sum(v["PASS"] + v["SKIP"] for v in counts.values())
total_fail = sum(v["FAIL"] for v in counts.values())
print(f"Compile finished in {elapsed:.2f}s: {total_ok}/{total_ok + total_fail} ready ({total_fail} failed)")
for kind in ("game", "sdk", "extra", "runtime", "data", "gpu", "gpu_mm"):
    if kind in counts:
        c = counts[kind]
        print(f"  {kind:8s}: {c['PASS']} compiled, {c['SKIP']} cached, {c['FAIL']} failed")

if fails:
    print("\n=== Failed Units ===")
    for kind, rel, err_path in fails[:30]:
        print(f"  [{kind}] {rel}")
        try:
            with open(err_path, "r", encoding="utf-8", errors="replace") as ef:
                for i, l in enumerate(ef):
                    if i >= 8:
                        break
                    print(f"      | {l.rstrip()}")
        except OSError:
            pass
    if len(fails) > 30:
        print(f"  ... and {len(fails) - 30} more")
    sys.exit(1)
sys.exit(0)
PY
then
    exit 1
fi

if [[ "$COMPILE_ONLY" -eq 1 ]]; then
    echo "stage1-darwin: --compile-only complete"
    exit 0
fi

# ---- Stage-1 Link ----
if [[ ! -x "$LLVM_OBJCOPY" ]]; then
    echo "ERROR: llvm-objcopy not found at $LLVM_OBJCOPY" >&2
    exit 2
fi
if [[ ! -f "$RETAIL_PE" ]]; then
    echo "ERROR: retail PE not found at $RETAIL_PE (override with HALO3_RETAIL_PE=...)" >&2
    exit 2
fi

MS_MAP="$REPO_ROOT/port/sdk/runtime/ms_libc_darwin64.map"
if [[ ! -f "$MS_MAP" ]]; then
    echo "ERROR: ms_libc_darwin64.map not found at $MS_MAP" >&2
    exit 2
fi

LINK_DIR="$OBJ_ROOT/link"
REDEF_MAP="$OBJ_ROOT/redef/ms_libc_and_main.map"
{
    cat "$MS_MAP"
    printf '\n_main _port_game_main\n'
} > "$REDEF_MAP.new"
if [[ ! -f "$REDEF_MAP" ]] || ! cmp -s "$REDEF_MAP.new" "$REDEF_MAP"; then
    mv "$REDEF_MAP.new" "$REDEF_MAP"
else
    rm -f "$REDEF_MAP.new"
fi

echo "=== stage1-darwin: redefining MS libc symbols + _main -> _port_game_main (-P$JOBS) ==="
tr '\n' '\0' < "$REDEF_MANIFEST" | xargs -0 -P "$JOBS" -n 1 "$0" --worker objcopy "$REDEF_MAP"

cat "$REDEF_GAME_SDK_OBJECTS" "$RAW_HOST_OBJECTS" > "$LINK_DIR/objects.txt"
echo "stage1-darwin: $(wc -l < "$LINK_DIR/objects.txt" | tr -d ' ') objects queued for link"

# Apple ld has no --allow-multiple-definition; weaken non-weak duplicate external definitions
# (precedence: runtime > data > gpu > sdk > game) so Apple ld coalesces them like lld's --allow-multiple-definition.
python3 - "$LINK_DIR/objects.txt" "$OBJ_ROOT" "$LLVM_OBJCOPY" << 'PY'
import collections
import os
import shutil
import subprocess
import sys

objs_file, obj_root, llvm_objcopy = sys.argv[1], sys.argv[2], sys.argv[3]
with open(objs_file, "r", encoding="utf-8") as f:
    objs = [l.strip() for l in f if l.strip()]

p = subprocess.run(["xargs", "nm", "-gm", "-A"], input="\n".join(objs), text=True, capture_output=True)
if p.returncode != 0:
    print(p.stderr, file=sys.stderr)
    sys.exit(p.returncode)

defs = collections.defaultdict(list)
for line in p.stdout.splitlines():
    if ": " not in line:
        continue
    path, rest = line.split(": ", 1)
    if " weak " in rest or " undefined " in rest or "(undefined)" in rest:
        continue
    if " external " not in rest:
        continue
    sym = rest.rsplit(" ", 1)[-1]
    is_common = "(__DATA,__common)" in rest
    defs[sym].append((path, is_common))

def rank(item):
    path, _ = item
    norm = path.replace(os.sep, "/")
    if "/obj/runtime/" in norm:
        return (0, norm)
    if "/obj/data/" in norm:
        return (1, norm)
    if "/obj/gpu/" in norm:
        return (2, norm)
    if "/redef/sdk/" in norm or "/redef/extra/" in norm:
        return (3, norm)
    if "/tu/graphicslibxbox/" in norm:
        return (4, norm)
    return (5, norm)

to_fix = collections.defaultdict(list)  # path -> list of (sym, is_common)
dup_count = 0
for sym, entries in sorted(defs.items()):
    if len(entries) <= 1:
        continue
    dup_count += 1
    ordered = sorted(entries, key=rank)
    for loser_path, is_common in ordered[1:]:
        to_fix[loser_path].append((sym, is_common))

if dup_count:
    print(f"stage1-darwin: resolving {dup_count} non-weak duplicate symbol(s) across {len(to_fix)} object(s)")

updated_map = {}
for path, items in to_fix.items():
    flags = [
        f"--localize-symbol={s}" if is_common else f"--weaken-symbol={s}"
        for s, is_common in items
    ]
    norm = path.replace(os.sep, "/")
    if "/redef/" in norm:
        tmp = path + ".weak.tmp"
        subprocess.run([llvm_objcopy, *flags, path, tmp], check=True)
        os.replace(tmp, path)
    else:
        rel = os.path.relpath(path, os.path.join(obj_root, "obj"))
        dst = os.path.join(obj_root, "redef", "dedup", rel)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copy2(path, dst)
        tmp = dst + ".weak.tmp"
        subprocess.run([llvm_objcopy, *flags, dst, tmp], check=True)
        os.replace(tmp, dst)
        updated_map[path] = dst

if updated_map:
    with open(objs_file, "w", encoding="utf-8") as f:
        for p_item in objs:
            f.write(updated_map.get(p_item, p_item) + "\n")
PY

# Ensure native Odin datagen is available
DATAGEN="$BUILD_ROOT/tools/datagen"
if [[ ! -x "$DATAGEN" ]] || [[ "$RELOADED_ROOT/port/tools/datagen/main.odin" -nt "$DATAGEN" ]]; then
    mkdir -p "$BUILD_ROOT/tools"
    odin build "$RELOADED_ROOT/port/tools/datagen" -out:"$DATAGEN" -o:speed
fi

LINK_FLAGS=(
    -Wl,-pagezero_size,0x10000
)

LINK_LIBS=(
    -lpthread
    -lz
    -L/opt/local/lib
    -Wl,-rpath,/opt/local/lib
    -lSDL3
    -framework Metal
    -framework Foundation
    -framework QuartzCore
    -framework ImageIO
    -framework CoreGraphics
)

# 1. Trial link (Apple ld)
echo "=== stage1-darwin: trial link ==="
clang++ --target=x86_64-apple-darwin -mmacosx-version-min=14.4 \
    "${LINK_FLAGS[@]}" \
    -Wl,-filelist,"$LINK_DIR/objects.txt" \
    "${LINK_LIBS[@]}" \
    -o "$LINK_DIR/trial" > "$LINK_DIR/trial.log" 2>&1 || true

python3 - "$LINK_DIR/trial.log" "$LINK_DIR/undefined.txt" << 'PY'
import re
import sys

log_path, out_path = sys.argv[1], sys.argv[2]
pat = re.compile(r'^\s*"([^"]+)", referenced from:\s*$')
syms = []
seen = set()
with open(log_path, "r", encoding="utf-8", errors="replace") as f:
    for line in f:
        m = pat.match(line)
        if m:
            s = m.group(1)
            if s not in seen:
                seen.add(s)
                syms.append(s)
syms.sort()
with open(out_path, "w", encoding="utf-8") as f:
    for s in syms:
        f.write(s + "\n")
print(f"stage1-darwin: {len(syms)} undefined symbols collected from trial link")
PY

if [[ ! -s "$LINK_DIR/undefined.txt" ]] && grep -q 'duplicate symbol' "$LINK_DIR/trial.log"; then
    echo "ERROR: trial link failed with duplicate symbols before listing undefined symbols:" >&2
    head -n 40 "$LINK_DIR/trial.log" >&2
    exit 1
fi

# 2. Relocations, defined symbols, datagen retail survey, and stubgen_macho64.py
echo "=== stage1-darwin: generating Mach-O stubs via stubgen_macho64.py ==="
LLVM_OBJDUMP="${LLVM_OBJDUMP:-/opt/local/libexec/llvm-22/bin/llvm-objdump}"
LLVM_NM="${LLVM_NM:-/opt/local/libexec/llvm-22/bin/llvm-nm}"

tr '\n' '\0' < "$LINK_DIR/objects.txt" | xargs -0 "$LLVM_OBJDUMP" -r > "$LINK_DIR/relocs.txt"
tr '\n' '\0' < "$LINK_DIR/objects.txt" | xargs -0 "$LLVM_NM" --defined-only --extern-only --format=just-symbols 2>/dev/null \
    | sort -u > "$LINK_DIR/defined.txt"

OWNERS="$RELOADED_ROOT/metadata/matching/data-owners.tsv"
NULL_FNS="$RELOADED_ROOT/port/sdk/d3d/null-functions.txt"
NULL_ARGS=()
if [[ -f "$NULL_FNS" ]]; then
    NULL_ARGS=(--null-functions "$NULL_FNS")
fi

# Pass 1: discover data stubs for retail survey
python3 "$STUBGEN_PY" \
    --undefined "$LINK_DIR/undefined.txt" \
    --relocs "$LINK_DIR/relocs.txt" \
    --data-owners "$OWNERS" \
    --defined "$LINK_DIR/defined.txt" \
    "${NULL_ARGS[@]}" \
    --out-asm /dev/null \
    --out-aliases "$LINK_DIR/aliases.ld" \
    --out-manifest "$LINK_DIR/stubs.tsv" \
    2> "$LINK_DIR/stubgen-list.log"

awk -F'\t' '$1 == "data" { print $2 }' "$LINK_DIR/stubs.tsv" > "$LINK_DIR/data-stubs.txt"
"$DATAGEN" survey "$LINK_DIR/data-stubs.txt" "$RETAIL_PE" "$RELOADED_ROOT" \
    > "$LINK_DIR/retail-data.tsv" 2> "$LINK_DIR/retail-data.log"

# Pass 2: emit poisoned + bss + function stubs
python3 "$STUBGEN_PY" \
    --undefined "$LINK_DIR/undefined.txt" \
    --relocs "$LINK_DIR/relocs.txt" \
    --data-owners "$OWNERS" \
    --defined "$LINK_DIR/defined.txt" \
    --retail-data "$LINK_DIR/retail-data.tsv" \
    "${NULL_ARGS[@]}" \
    --out-asm "$LINK_DIR/stubs.s" \
    --out-aliases "$LINK_DIR/aliases.ld" \
    --out-manifest "$LINK_DIR/stubs.tsv"

clang --target=x86_64-apple-darwin -mmacosx-version-min=14.4 -c "$LINK_DIR/stubs.s" -o "$LINK_DIR/stubs.o"

# 3. Final link
echo "=== stage1-darwin: final link -> $OUT_BIN ==="
ALIAS_ARGS=()
if grep -qvE '^[[:space:]]*(#|$)' "$LINK_DIR/aliases.ld"; then
    ALIAS_ARGS=(-Wl,-alias_list,"$LINK_DIR/aliases.ld")
fi

if ! clang++ --target=x86_64-apple-darwin -mmacosx-version-min=14.4 \
    "${LINK_FLAGS[@]}" \
    -Wl,-filelist,"$LINK_DIR/objects.txt" \
    "$LINK_DIR/stubs.o" \
    ${ALIAS_ARGS[@]+"${ALIAS_ARGS[@]}"} \
    "${LINK_LIBS[@]}" \
    -Wl,-map,"$LINK_DIR/halo3.map" \
    -o "$OUT_BIN" > "$LINK_DIR/link.log" 2>&1; then
    echo "ERROR: final link failed (see $LINK_DIR/link.log):" >&2
    tail -n 40 "$LINK_DIR/link.log" >&2
    exit 1
fi

echo "stage1-darwin: linked $OUT_BIN ($(file -b "$OUT_BIN"))"
