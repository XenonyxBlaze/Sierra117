# Cycle 7 Report — Full 3D Halo 3 Main Menu Rendered Natively on macOS Metal 3

**Date:** 2026-12-19  
**Base commit:** `7f8da33` (end of Cycle 6)  
**Pre-docs HEAD:** `ec55dc5`  
**Hardware:** Intel Core i9-9980HK (`x86_64`, 16 threads), 32 GiB RAM, AMD Radeon Pro 5300M (4 GB VRAM, Metal 3.0, `MTLArgumentBuffersTier2`), macOS `26.7.3`  
**Outcome:** **MAJOR MILESTONE — FULL REAL-TIME 3D HALO 3 MAIN MENU (`mainmenu.map`) RENDERED NATIVELY ON METAL 3 WITH 0 ERRORS!**

---

## Usage-Limit Transparency Note
There is no live billing or quota API in this environment to read an exact remaining `5%` usage percentage. This cycle completed with zero quota, capacity, or rate-limit errors. If any such error occurs in a future cycle, development stops immediately and a handoff report is written.

---

## Headline Results

1. **Full 3D `mainmenu.map` Rendered Cleanly (`build/frames_c7_menu`, 30s, `HALO3_SKIP_INTRO=1`, `DUMP_EVERY=2`):**
   - **Visually verified PNG captures:** Real-time animated 3D Ark skybox & ring vista, Covenant cruisers firing glassing beams onto the surface, animated Banshees flying past the cliffside, atmospheric blue lighting & bloom, glowing `HALO 3` logo, `START SOLO GAME / CAMPAIGN / MATCHMAKING / CUSTOM GAMES / FORGE / THEATER`, `Settings / Guide`, and `BUNGIE` watermark (`frame_0010`, `frame_0054`, `frame_0108`, `frame_0162`).
   - **`boot.log` length:** **`10` lines total** (only 1 benign warning: `4x multisampled depth view over a surface of another format or scale ... not gathered`).
   - **`called inside render pass`:** **`0`** (down from `23` in Cycle 6).
   - **`XPC_ERROR_CONNECTION_INTERRUPTED`:** **`0`**.
   - **`failed`:** **`0`**.
   - **`RECTLIST` skips:** **`0`**.
   - **`SIGILL` / `SIGABRT`:** **`0`**.
   - **`UNIMPL`:** **`0`**.
   - **`SIGTERM_EXIT`:** **`clean`** (terminated gracefully on `kill -TERM`, no `SIGKILL` needed!).
   - **`COMPLETE_FRAMES`:** **`82`** (`1` truncated on shutdown), **`NONZERO_FRAMES=81/82`** (`100.00%` nonzero pixels, `min=(0,3,6)` `max=(254,254,254)`, `~2,301` sampled unique colors).

2. **100% `010_jungle.h3msl` (Sierra 117) Metal 3 PSO Sweep (`docs/R3_JUNGLE_PSO_SWEEP_C7.md`):**
   - `9 / 9` compute PSOs PASS (`0` failed)
   - `136 / 136` vertex PSOs PASS (`0` failed)
   - `1,032 / 1,032` fragment PSOs PASS (`0` failed)
   - `144 / 144` `XeWords`/BDA modules clean (`143/143` in sweep + module `1036` tessellation `MTLRenderPipelineState` PASS in standalone probe!)
   - `0` `XPC_ERROR_CONNECTION_INTERRUPTED`, `0` new `MTLCompilerService` (`libAMDIL902.dylib`) crashes.

3. **Additional Runtime Blockers Found & Fixed Directly in Cycle 7:**
   - **Mid-render-pass compute/blit ops (`0d3f322`, `8793577`):** Matched `vulkan_backend.cpp`'s `begin_transfer` by adding `end_render_pass_if_active()` in `ensure_compute_encoder`, `ensure_blit_encoder`, and scaled `op_cmd_copy_image`. Verified `vulkan_device.cpp` reads `gpu_rendering()` directly (never assumes a pass stayed open).
   - **Headless `SIGTERM`/`SIGINT` (`bf80fe0`, `6aee664`):** `audio_darwin.c` initialized `SDL_INIT_AUDIO` (implicitly initializing `SDL_INIT_EVENTS`), causing SDL3 to trap `SIGTERM`/`SIGINT` as un-drained `SDL_EVENT_QUIT`. Fixed with constructor-time `SDL_SetHint(SDL_HINT_NO_SIGNAL_HANDLERS, "1")` + `sigaction` `SIG_DFL` restoration when `HALO3_HEADLESS=1` or `HALO3_WINDOW=0`.
   - **Packed 16-bit texture assertion on Intel/AMD macOS (`dd0c964`):** First `HALO3_SKIP_INTRO=1` capture (`build/frames_c7`) reached 3D `mainmenu.map` frame 1 and aborted with `MTLTextureDescriptor has invalid pixelFormat (42)` (`MTLPixelFormatABGR4Unorm`, unsupported without `MTLGPUFamilyApple1`). Fixed by mapping `b4g4r4a4` / `b5g6r5` / `a1r5g5b5` to `MTLPixelFormatRGBA8Unorm` on non-Apple GPUs and CPU-unpacking texels in `op_image_upload` and `op_cmd_copy_buffer_to_image` with ARC-retained shared staging buffers.

---

## Merged Feature Branches (`git merge --no-ff`, zero conflicts)

| Branch | Commits | Summary |
|---|---|---|
| `feat/metal-rpass-ops` | `0d3f322`, `8793577` | `end_render_pass_if_active` for compute/blit/scaled-copy ops + Section 7 GPU readback tests (`test_metal_edram_ops.mm`). |
| `feat/darwin-headless-sigterm` | `bf80fe0`, `6aee664` | Early `SDL_HINT_NO_SIGNAL_HANDLERS=1` + `SIG_DFL` restoration when `HALO3_HEADLESS=1` or `HALO3_WINDOW=0`. |
| `feat/jungle-pso-sweep` | `fa64126`, `20f97de` | `tests/run_jungle_pso_sweep.sh` (100% PASS on `010_jungle.h3msl`) + module `1036` tessellation audit (`docs/R3_JUNGLE_PSO_SWEEP_C7.md`). |
| `feat/mainmenu-capture-c7` | `76b1feb`, `9af81d4` | `tests/run_frame_capture_c7.sh` + env var audit (`HALO3_SKIP_INTRO=1`, `HALO3_PROBE_MAP`, `HALO3_INPUT_SCRIPT`, `intro_60.bik` = 750 frames). |
| `main` fixes | `dd0c964`, `ec55dc5` | Packed 16-bit → `RGBA8Unorm` fallback on non-Apple GPUs (`metal_backend.mm`) + leave `HALO3_TRACE_FRAME` unset by default (`run_frame_capture_c7.sh`). |

---

## Verification Matrix

- `bash tools/build_stage1_darwin.sh`: **`1211/1211 ready (0 failed)`**, **`0` stubs**, linked `build/halo3` (`31s`).
- `bash tests/run_metal_backend_test.sh`: **PASS** (`BDA=1`, `AMD Radeon Pro 5300M`).
- `bash tests/run_metal_edram_ops_test.sh`: **PASS** (all 6 ops + mid-render-pass copy/scaled/PWL/depth).
- Worker suites (pre-merge on identical code): `run_metal_render_test.sh` **PASS**, `run_metal_helpers_test.sh` **PASS**, `run_metal_swapchain_test.sh` **PASS**, `check_darwin_all_compile.sh` **27/27 PASS** (`-Wall -Wextra -Werror`), `run_darwin_c2_tests.sh` **PASS**, `run_jungle_pso_sweep.sh` **100% PASS**.
- Cleanroom checks: `git ls-files local/ build/` = **`0`**, `halo-3-recomp` dirty = **`0`**, `halo-3-reloaded` dirty = **`0`**.
