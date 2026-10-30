#!/usr/bin/env bash
# Build halo-3-reloaded Odin host tools natively for macOS into /Users/ibm/projects/halo3/halo-3-macos/build/tools/
set -uo pipefail

ODIN="${ODIN:-/opt/local/bin/odin}"
RELOADED_ROOT="${HALO3_RELOADED_ROOT:-/Users/ibm/projects/halo3/halo-3-reloaded}"
TOOLS_SRC_ROOT="$RELOADED_ROOT/port/tools"
OUT_DIR="${OUT_DIR:-/Users/ibm/projects/halo3/halo-3-macos/build/tools}"

if [[ ! -x "$ODIN" ]]; then
    echo "ERROR: Odin compiler not found or not executable at $ODIN" >&2
    exit 2
fi

if [[ ! -d "$TOOLS_SRC_ROOT" ]]; then
    echo "ERROR: halo-3-reloaded port/tools directory not found at $TOOLS_SRC_ROOT" >&2
    exit 2
fi

mkdir -p "$OUT_DIR"

TOOLS=(xex2pe datagen stubgen xenos_spirv shaderpack)

log_dir="$(mktemp -d)"
trap 'rm -rf "$log_dir"' EXIT

pass_count=0
fail_count=0
declare -a RESULTS=()

echo "=== Native macOS Odin Tool Build ==="
echo "Odin:    $("$ODIN" version 2>&1 | tr '\n' ' ')"
echo "Source:  $TOOLS_SRC_ROOT"
echo "Output:  $OUT_DIR"
echo ""

for tool in "${TOOLS[@]}"; do
    src_dir="$TOOLS_SRC_ROOT/$tool"
    out_bin="$OUT_DIR/$tool"
    log_file="$log_dir/$tool.log"

    if [[ ! -d "$src_dir" ]]; then
        echo "[FAIL] $tool: source directory missing ($src_dir)"
        RESULTS+=("$tool|FAIL|missing source dir")
        fail_count=$((fail_count + 1))
        continue
    fi

    echo "Building $tool ..."
    if "$ODIN" build "$src_dir" -out:"$out_bin" -o:speed >"$log_file" 2>&1; then
        arch_info="$(file -b "$out_bin" 2>&1 || echo "unknown")"
        size_bytes="$(stat -f%z "$out_bin" 2>/dev/null || echo "0")"
        echo "[PASS] $tool -> $out_bin ($size_bytes bytes, $arch_info)"
        RESULTS+=("$tool|PASS|$size_bytes bytes | $arch_info")
        pass_count=$((pass_count + 1))
    else
        rc=$?
        echo "[FAIL] $tool (exit $rc):"
        sed 's/^/    /' "$log_file"
        err_summary="$(head -n 3 "$log_file" | tr '\n' ' ')"
        RESULTS+=("$tool|FAIL|exit $rc: $err_summary")
        fail_count=$((fail_count + 1))
    fi
done

echo ""
echo "=== Odin Build Summary ($pass_count/${#TOOLS[@]} passed, $fail_count/${#TOOLS[@]} failed) ==="
printf "%-14s | %-6s | %s\n" "Tool" "Status" "Details"
printf "%-14s-+-%-6s-+-%s\n" "--------------" "------" "----------------------------------------"
for row in "${RESULTS[@]}"; do
    IFS='|' read -r t s d <<< "$row"
    printf "%-14s | %-6s | %s\n" "$t" "$s" "$d"
done

if [[ "$fail_count" -ne 0 ]]; then
    exit 1
fi
