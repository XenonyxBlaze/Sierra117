#!/usr/bin/env bash
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

clang --target=x86_64-apple-darwin -O2 -Wall -Wextra -Werror "$here/03_mach_vm_alias_spike.c" -o "$tmp/vm_alias"
"$tmp/vm_alias"
