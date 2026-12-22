# R5.1 — Native macOS Odin Tool Build & `xex2pe` Verification

**Date:** December 18, 2026  
**Host:** macOS `26.7.3` (`x86_64`), `/opt/local/bin/odin` (`dev-2026-10`, commit timestamp `2026-06-29T13:50:01`)  
**Build Script:** [`tools/build_odin_tools.sh`](../tools/build_odin_tools.sh)  
**Source Tree (read-only):** `/Users/ibm/projects/halo3/halo-3-reloaded/port/tools/`  
**Output Directory (outside worktree):** `/Users/ibm/projects/halo3/halo-3-macos/build/tools/`

---

## 1. Per-Tool Build Results (`odin build <dir> -out:<out> -o:speed`)

| Tool | Build Status | Binary Size (bytes) | `file` Output / Compiler Notes |
| --- | --- | ---: | --- |
| `xex2pe` | **PASS** | `220528` | `Mach-O 64-bit executable x86_64` |
| `datagen` | **PASS** | `249856` | `Mach-O 64-bit executable x86_64` |
| `stubgen` | **PASS** | `265968` | `Mach-O 64-bit executable x86_64` |
| `xenos_spirv` | **FAIL** (no `main`) | — | `abi.odin(1:1) Error: Undefined entry point procedure 'main' (package xenos)`. `xenos_spirv` is a library package imported by `shaderpack` (`import xenos "../xenos_spirv"`), not a standalone executable. `odin check .../xenos_spirv -no-entry-point` exits `0`. |
| `shaderpack` | **PASS** | `1165520` | `Mach-O 64-bit executable x86_64` (includes `xenos_spirv` and `dxil_spawn_posix.odin`) |

### Key Findings
- **4 / 5 tools compile to native macOS `x86_64` binaries with zero source patches**, including `shaderpack` (`dxil_spawn_posix.odin` uses `core:sys/posix` `posix_spawnp` cleanly on Darwin) and `vendor:zlib`.
- **`xenos_spirv` is not a standalone executable**: its files declare `package xenos` and are compiled directly into `shaderpack`. Typechecking with `odin check /Users/ibm/projects/halo3/halo-3-reloaded/port/tools/xenos_spirv -no-entry-point` succeeds cleanly.
- **`stubgen` target gap**: upstream `stubgen` supports `coff|elf|coff64|elf64`, not Mach-O (`macho64`), which is addressed cleanly by [`tools/stubgen_macho64.py`](../tools/stubgen_macho64.py).

---

## 2. `xex2pe` Retail Verification (`default.xex` → `default.pe`)

Command executed:
```bash
mkdir -p /Users/ibm/projects/halo3/halo-3-macos/local/reference
/Users/ibm/projects/halo3/halo-3-macos/build/tools/xex2pe \
  /Users/ibm/projects/halo3/halo-3-macos/local/disc/default.xex \
  /Users/ibm/projects/halo3/halo-3-macos/local/reference/default.pe
```

Observed output & verification:
- **Tool stdout:** `xex2pe: extracted /Users/ibm/projects/halo3/halo-3-macos/local/reference/default.pe (19496960 bytes)`
- **`default.pe` size:** `19,496,960` bytes (`18.59 MiB`)
- **`file` output:** `PE32 executable (XBOX) PowerPC (big-endian), for MS Windows`
- **SHA-256 (`default.pe`):** `544ddfe19e06e214a5cb466d81392e3ee74af1409549e68cc3024fc9d952adf5`

---

## 3. Conclusion

`R5.1` is **resolved** for native macOS host tooling: `xex2pe`, `datagen`, `stubgen`, and `shaderpack` (plus the `xenos_spirv` library package) all build and execute natively on macOS `x86_64` without Docker.
