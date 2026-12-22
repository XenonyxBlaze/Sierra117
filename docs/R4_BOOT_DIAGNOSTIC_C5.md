# R4 Boot Diagnostic — Cycle 5 (`feat/macho-stage1-link`)

**Date:** December 19, 2026  
**Branch / Worktree:** `feat/macho-stage1-link` (`/Users/ibm/projects/halo3/worktrees/macho-stage1-link`)  
**Binary:** `/Users/ibm/projects/halo3/halo-3-macos/build/halo3` (`22,990,512` bytes / `Mach-O 64-bit executable x86_64`)

---

## 1. Stage-1 Build & Link Summary

- **Driver:** `bash tools/build_stage1_darwin.sh`
- **Driver updates:**
  - Linked `-lz` in `LINK_LIBS` (resolves `crc32`, `inflate`, `inflateEnd`, `inflateInit_` from `port/shaders/shader_pack_msl.cpp`).
  - Auto-generates `/Users/ibm/projects/halo3/halo-3-macos/build/generated/helpers_msl.h` via `tools/gen_helpers_msl.sh` if missing, and compiles `port/sdk/d3d/metal_backend.mm` with `-DHALO3_HAS_HELPERS_MSL=1 -I/Users/ibm/projects/halo3/halo-3-macos/build/generated` (verified via `metal_backend.d`).
  - Hooks `tools/patch_vulkan_device_darwin.py` automatically when present (generating `/Users/ibm/projects/halo3/halo-3-macos/build/generated/vulkan_device_darwin.cpp` and compiling it in place of `halo-3-reloaded/port/sdk/d3d/vulkan_device.cpp`). *Note: `tools/patch_vulkan_device_darwin.py` is not yet present on `feat/macho-stage1-link`, so `halo-3-reloaded/port/sdk/d3d/vulkan_device.cpp` was compiled for this baseline.*
- **Total objects compiled & linked:** `1,210` objects (`1210/1210 ready`, `0 failed`)
  - `game`: `1,093`
  - `sdk`: `25`
  - `extra`: `9`
  - `runtime`: `69`
  - `data`: `4`
  - `gpu`: `9` (includes `port/shaders/shader_pack_msl.cpp`)
  - `gpu_mm`: `1` (`port/sdk/d3d/metal_backend.mm` with `HALO3_HAS_HELPERS_MSL=1`)
- **Duplicate external symbols resolved via `llvm-objcopy`:** `4` across `3` objects
- **Trial link undefined symbols (`undefined.txt`):** `2` (`_port_poison_count`, `_port_poison_table`)
- **Stub count (`stubs.tsv`):** **0** (`stubgen_macho64: 0 functions (0 quiet), 0 data (0 poisoned), 0 constants, 0 aliases`)

### Linked Libraries (`otool -L`)

```text
/Users/ibm/projects/halo3/halo-3-macos/build/halo3:
	/usr/lib/libSystem.B.dylib (compatibility version 1.0.0, current version 1356.0.0)
	/opt/local/lib/libz.1.dylib (compatibility version 1.0.0, current version 1.3.2)
	/opt/local/lib/libSDL3.0.dylib (compatibility version 401.0.0, current version 401.18.0)
	/System/Library/Frameworks/Metal.framework/Versions/A/Metal (compatibility version 1.0.0, current version 373.2.0)
	/System/Library/Frameworks/Foundation.framework/Versions/C/Foundation (compatibility version 300.0.0, current version 5026.5.4)
	/System/Library/Frameworks/QuartzCore.framework/Versions/A/QuartzCore (compatibility version 1.2.0, current version 1195.14.4)
	/usr/lib/libc++.1.dylib (compatibility version 1.0.0, current version 2100.43.0)
	/System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation (compatibility version 150.0.0, current version 5026.5.4)
	/usr/lib/libobjc.A.dylib (compatibility version 1.0.0, current version 228.0.0)
```

### `__PAGEZERO` Segment (`otool -l`)

```text
  segname __PAGEZERO
   vmaddr 0x0000000000000000
   vmsize 0x0000000000010000
  fileoff 0
 filesize 0
```

---

## 2. 10-Second Headless Boot Smoke (`bash tests/run_headless_boot_smoke.sh`)

`tests/run_headless_boot_smoke.sh` executes `/Users/ibm/projects/halo3/halo-3-macos/build/halo3` inside isolated `mktemp -d` working directories with a 10-second Python `subprocess.Popen` timeout.

### Exact Output

```text
=== Case a: HALO3_HEADLESS=1 HALO3_DISC=/Users/ibm/projects/halo3/halo-3-macos/local/disc ===
cwd: /var/folders/91/7ck_5v592dvbhwq4ql16tf_00000gn/T/tmp.rjdxhNkLST/case_a
timeout: 10s
status: timeout=alive (killed after 10.02s)
--- stdout ---
(empty)
--- stderr ---
port: config: scripted or headless launch (HALO3_WINDOW set, or no display): no halo3.ini
port: entering main()
port: rasterizer: rendering at 1152x640 (native)
port: audio: output sdl3, stereo at 48000 Hz
--- written files ---
(none)

=== Case b: HALO3_HEADLESS=1 HALO3_RENDERER=metal HALO3_DISC=/Users/ibm/projects/halo3/halo-3-macos/local/disc ===
cwd: /var/folders/91/7ck_5v592dvbhwq4ql16tf_00000gn/T/tmp.rjdxhNkLST/case_b
timeout: 10s
status: timeout=alive (killed after 10.02s)
--- stdout ---
(empty)
--- stderr ---
port: config: scripted or headless launch (HALO3_WINDOW set, or no display): no halo3.ini
port: entering main()
port: rasterizer: rendering at 1152x640 (native)
port: audio: output sdl3, stereo at 48000 Hz
--- written files ---
(none)
```

---

## 3. Observations

1. **Both headless launches remain alive for the full 10-second window** (`timeout=alive` after `10.02s`), booting through `port: entering main()`, `port: rasterizer: rendering at 1152x640 (native)`, and `port: audio: output sdl3, stereo at 48000 Hz`.
2. **Working directory stays clean (`(none)` written in `cwd`):** `port_host_user_data_directory` in `port/sdk/kernel/storage_darwin.c` directs user data, `console.txt`, and cache files to `$HOME/Library/Application Support/halo3` rather than the process working directory. Inspection of `$HOME/Library/Application Support/halo3` confirmed `cache0/cache000.map`, `cache0/cache001.map`, `cache0/test.dat`, `cache1/savegame0.bin`, `cache1/savegame1.bin`, and `cache1/webcache` were updated at run time (`01:52`), while `console.txt` (`34` bytes) and `console.lock` already existed from Cycle 4 (`01:05`).
3. **Renderer selection note:** `HALO3_RENDERER=metal` (Case b) behaves identically to default (Case a) until `tools/patch_vulkan_device_darwin.py` is landed from `feat/metal-xenos-device` to wire `k_gpu_backend_metal` into `vulkan_device.cpp`.
