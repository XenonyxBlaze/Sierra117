# Cycle 6 Report — First Real Halo 3 Pixels on macOS Metal 3

**Date:** 2026-12-19  
**Base commit:** `4b45a7b` (end of Cycle 5)  
**Test cleanup commit:** `2c772ad`  
**Hardware:** Intel Core i9-9980HK (`x86_64`, 16 threads), 32 GiB RAM, AMD Radeon Pro 5300M (4 GB VRAM, Metal 3.0, `MTLArgumentBuffersTier2`), macOS `26.7.3`  
**Outcome:** **MAJOR MILESTONE — FIRST RAZOR-SHARP, FULL-COLOR RETAIL HALO 3 RENDERED FRAMES ON MACOS METAL 3!**

---

## Usage-Limit Transparency Note
There is no live billing or quota API available in this environment to read an exact remaining `5%` usage percentage. Development proceeded cleanly with zero quota, capacity, or rate-limit errors. If any such error occurs in a future cycle, work stops immediately and a handoff report is written.

---

## Headline Breakthrough

Cycle 5 ended with 29 all-black `1152x640` `.ppm` frames and `XPC_ERROR_CONNECTION_INTERRUPTED` on every Xenos render pipeline. In Cycle 6:

1. **Worker 4's baseline trace** (`HALO3_PIPELINE_PREWARM=0 HALO3_PIPELINE_THREADS=1`) proved single-threaded compilation did **not** fix XPC (`6/6` Xenos render PSOs still failed).
2. **Crash log root cause** (`~/Library/Logs/DiagnosticReports/MTLCompilerService-*.ips`): **29/29 crashes** were a deterministic `EXC_BAD_ACCESS (NULL + 0x18)` inside Apple/AMD's RDNA1/GFX10 LLVM backend (`libAMDIL902.dylib`):
   - `25x` `llvm::ILTargetLowering::getPtrRsrcId <- getRsrcDescNode <- LowerLOAD`
   - `4x`  `llvm::ILTargetLowering::getPtrRsrcId <- getRsrcDescNode <- LowerSTORE`
   Triggered by `spirv-cross` emitting raw 64-bit integer-to-pointer BDA casts (`reinterpret_cast<[const ]device XeWords*>(as_type<ulong>(uint2(...)))`) from constant-buffer `uint4` arrays (`XeVertexFetch.stream[16]` / `XeSystem.memexport[4]`).
3. **Clean fix (`rewrite_msl_bda_structs` in `metal_backend.mm`):** Replaces `uint4 stream[16]` with layout-preserving `struct XeStreamDesc { device XeWords* ptr; uint z; uint w; }` and `uint4 memexport[4]` with `struct XeMemexportDesc { uint x; uint y; device XeWords* ptr; }`, rewriting the cast accesses to `.ptr`. Preserves the exact 16-byte layout while giving AMDIL valid Metal pointer resource descriptors.
4. **Live integrated capture (`build/frames_c6`, 20s):**
   - **`0` `XPC_ERROR_CONNECTION_INTERRUPTED`**
   - **`0` pipeline creation failures**
   - **`0` `RECTLIST` skips**
   - **`0` `SIGILL` crashes**
   - **`0` Metal validation errors**
   - **`413` complete `1152x640` frames** (`29/29` sampled frames non-black, `max_byte` up to `250`)!
   - Visually verified via PNG conversion: **crisp full-color Halo 3 retail splash screen (`3`, Microsoft legal text, ESRB Mature 17+ Notice)** (`frame_0040`) and **animated Microsoft Game Studios intro movie** (`frame_0220`, `frame_0350`, `frame_0412`).
5. **Extended 45s capture (`build/frames_c6_menu`, 750 frames):**
   - Also rendered the **iconic glowing blue Bungie orb and logo** (`frame_0550`, `frame_0650`), `0` XPC errors, `0` `SIGILL` crashes, `0` `RECTLIST` skips.
   - Reached the exact `mainmenu.map` 3D transition at frame `749`, surfacing 3 clean Cycle 7 diagnostics (`cmd_copy_image`, `cmd_pack_depth_stencil`, and `cmd_convert_pwl` called inside an active render pass).

---

## Merged Feature Branches (`git merge --no-ff`, zero conflicts)

| Branch | Commits | Summary |
|---|---|---|
| `feat/metal-xpc-bda` | `e9b2388`, `e0c953d` | `rewrite_msl_bda_structs` for AMD RDNA1 `libAMDIL902.dylib`, recursive `compiler_mutex` serialization, descriptor validation/retry/diagnostics, Tier 2 `caps->buffer_device_address = 1`, `gpuAddress` split, and live buffer encoder residency (`useResources:count:usage:stages:`). |
| `feat/metal-xenos-rectlist` | `8d37856`, `c74d976` | Added all 15 Xenos vertex formats + IEEE-754 half/packed32 extrapolation + XY decode to `port/sdk/d3d/metal_rect_expand.h`; replaced `PORT_VK_PT_RECTLIST` skip stub in `tools/patch_vulkan_device_darwin.py` (19 anchors) with CPU expansion matching `helper_rect_gs` winding (indexed/non-indexed/endian-swapped/ring upload). |
| `feat/darwin-window-input` | `9c5ed0d`, `23feee4`, `6e6f04b` | Added SDL3 event callback, pixel/logical extent & resize/close handling, `HALO3_HEADLESS=1` guard, full keyboard/mouse/wheel/guide event forwarding in `window_darwin.c`, and gamepad mutex hardening in `input_darwin.c`. |
| `feat/macho-c6-verify` | `08f7e71`, `63cd345` | Captured Cycle 5 baseline single-thread trace (`docs/R4_FRAME_TRACE_C6.md`, discovered headless SDL3 swallows `SIGTERM` + `SIGILL` at ~37s) and added `tests/run_frame_capture_c6.sh`. |
| `main` cleanup | `2c772ad` | Updated `tests/test_metal_backend.mm` for Tier 2 `BDA=1` on macOS 13+ and optimized `tests/run_frame_capture_c6.sh` PPM analyzer (fast zero check on all frames, detailed RGB/lum/unique stats on 16 evenly spaced frames). |

---

## Before vs. After Frame Capture Metrics

| Metric | Cycle 5 Baseline (`frames_c6_trace`) | Cycle 6 20s (`frames_c6`) | Cycle 6 45s (`frames_c6_menu`) |
|---|---|---|---|
| `XPC_ERROR_CONNECTION_INTERRUPTED` | `6` (100% of render PSOs) | **`0`** | **`0`** |
| Pipeline failures | `6` | **`0`** | **`0`** |
| `PORT_VK_PT_RECTLIST` skips | `1` (deduplicated) | **`0`** | **`0`** |
| `SIGILL` crash | Yes (~37s at `mainmenu` transition) | **`0`** | **`0`** |
| `caps.buffer_device_address` | `0` | **`1` (Tier 2)** | **`1` (Tier 2)** |
| Frames captured (`1152x640` P6) | `750` (all black) | `413` | `750` (dump cap) |
| Visual output | `(0, 0, 0)` black | **Halo 3 splash + MGS intro** | **Halo 3 splash + MGS + Bungie orb logo** |

---

## Verification Results on `main`

- **`bash tools/build_stage1_darwin.sh`**: `1211/1211 ready (0 failed)`, `0` stubs, linked `build/halo3` (`Mach-O 64-bit executable x86_64`) in 33s.
- **`bash tests/run_metal_backend_test.sh`**: **PASS** (`AMD Radeon Pro 5300M`, `BDA=1`, `allocations=4`, `immediate_submits=2`).
- **Worker test suites (pre-merge on identical code):**
  - `run_metal_render_test.sh`: **PASS** (`BDA=1`)
  - `run_metal_helpers_test.sh`: **PASS** (`11/11` helpers, binding remap, `alpha_test`)
  - `run_metal_edram_ops_test.sh`: **PASS** (all 6 EDRAM/PWL/gamma/resolve/depth ops)
  - `run_metal_swapchain_test.sh`: **PASS** (`metal_rect_expand.h` + `CAMetalLayer` 640x360)
  - `run_vulkan_device_darwin_check.sh`: **PASS** (19 anchors, negative anchor check)
  - `check_darwin_all_compile.sh`: **PASS** (**27/27** `-Wall -Wextra -Werror`)
  - `run_darwin_c2_tests.sh`: **PASS**
- **`bash -n tests/run_frame_capture_c6.sh`**: **SYNTAX_OK**
- **Cleanroom checks:**
  - `git ls-files local/ build/` → **`0`**
  - `../halo-3-recomp` dirty files → **`0`**
  - `../halo-3-reloaded` dirty files → **`0`**

---

## New Diagnostics Surfaced for Cycle 7

From `build/frames_c6_menu/boot.log` (at the `mainmenu.map` 3D transition near frame 749):
1. `metal: cmd_copy_image called inside render pass` (21 occurrences)
2. `metal: cmd_pack_depth_stencil called inside render pass` (1 occurrence) → `metal device: a depth resolve read through a 32-bit color header the device could not pack`
3. `metal: cmd_convert_pwl called inside render pass` (1 occurrence) → `metal device: a logical target view between gamma and linear 8_8_8_8 the device cannot convert`
4. Headless SDL3 swallows `SIGTERM` (`kill -TERM` leaves the process alive until `SIGKILL`).
5. `HALO3_DUMP_FRAMES` appears to cap at `750` frames (we need an env/skip option or longer live capture to reach the 3D `mainmenu.map` scene past the intro videos).
