# Cycle 10 Report — Sharp High-Res (`2304x1280`) Native Rendering, Metal 3 Occlusion Queries & Sampler LOD Fixes

**Date:** 2026-12-19  
**Base commit:** `0055732` (end of Cycle 9)  
**Pre-docs HEAD:** `d4a9f0f`  
**Hardware:** Intel Core i9-9980HK (`x86_64`, 16 threads), 32 GiB RAM, AMD Radeon Pro 5300M (4 GB VRAM, Metal 3.0, `MTLArgumentBuffersTier2`), macOS `26.7.3`  
**Outcome:** **Razor-sharp `2304x1280` (`RES_SCALE=2`) default native rendering, full Metal 3 occlusion queries (`occlusion: 0`), sampler `lodMaxClamp` + `MTLBinaryArchive` vertex-stage guard, and verified `2304x1280` Sierra 117 visuals!**

---

## Usage-Limit Transparency Note
There is no live billing or quota API in this environment to inspect an exact remaining `5%` usage percentage. This cycle completed cleanly with zero quota, capacity, or rate-limit errors.

---

## Headline Results

1. **Crisp High-Resolution `2304x1280` (`RES_SCALE=2`) Default (`0055414`, `e6b56b6`):**
   - Identified why Cycle 9 looked pixelated/low-def: `port_config_init()` left `HALO3_RES_SCALE` at `"1"` (`1152x640`, native Xbox 360 640p) stretched across Retina HiDPI displays.
   - Updated `entry_darwin.c` (`port_early_initialize`) to default `HALO3_RES_SCALE="2"` (`2304x1280`, 4x pixel count) whenever unset in both environment and `halo3.ini` `[display]`, while preserving explicit overrides (`HALO3_RES_SCALE=1/3`, `HALO3_RESOLUTION=1920x1080`, or `halo3.ini`).
   - Hardened `sdl3_window_darwin.c` Retina extent fallbacks (`SDL_GetWindowPixelDensity`) and `SDL_EVENT_WINDOW_DISPLAY_CHANGED` / `DISPLAY_SCALE_CHANGED` handling.

2. **Full Metal 3 Occlusion Queries & Sampler/Archive Fixes (`4ff6874`, `b735701`, `14225e3`, `e09de85`):**
   - Implemented `op_occlusion_begin` / `op_occlusion_end` / `op_occlusion_result` using per-frame `MTLResourceStorageModeShared` visibility result buffers (`MTLVisibilityResultModeCounting`), suspend/resume across `end_active_encoder` / `reopen_render_pass`, and completion-serial ring caching.
   - Fixed `op_sampler_create` (`lodMaxClamp` + `maxAnisotropy` rounding) and guarded `MTLBinaryArchive` PSO insertion with `rpd.vertexFunction != nil && rpd.fragmentFunction != nil`.
   - Verified `run_metal_backend_test.sh` **PASS** (both default & `MTL_DEBUG_LAYER=1`): `visible=722, occluded=0, prepass=722, cached=722`.

3. **Verified `2304x1280` Sierra 117 Capture & Cold vs. Warm PSO Benchmark (`tests/run_highres_verify_c10.sh`):**
   - **Cold (`HALO3_PIPELINE_CACHE=0`):** `2304x1280` (`RES_VERIFIED=1`), `64/65` non-zero frames, `FIRST_NONZERO_LATENCY_S=7.511s`, `SIGTERM_EXIT=clean`, **`0` `failed`, `0` `XPC_ERROR`, `0` `occlusion`, `0` crashes**.
   - **Warm (`metal_pso.metallib`):** `2304x1280` (`RES_VERIFIED=1`), `62/63` non-zero frames, `FIRST_NONZERO_LATENCY_S=10.376s`, `0` `occlusion`, `0` `XPC_ERROR`.
   - Visually verified `c10_jungle_2304x1280_0170.png` and `c10_jungle_2304x1280_0580.png`: razor-sharp `32`/`352`/`25m` HUD, crisp Assault Rifle edges, sunlit foliage, and rock detail.
   - Per user instructions, map generation lists and USB controller setup were left untouched in Cycle 10.

---

## Merged Feature Branches (`git merge --no-ff`, zero conflicts)

| Branch | Commits | Summary |
|---|---|---|
| `feat/metal-archive-occlusion` | `4ff6874`, `b735701`, `14225e3`, `e09de85` | `MTLBinaryArchive` `vertexFunction != nil` guard, `lodMaxClamp` + `maxAnisotropy` fix, Metal 3 `MTLVisibilityResultModeCounting` occlusion queries + tests. |
| `feat/darwin-highres-config` | `0055414`, `e6b56b6` | Default `HALO3_RES_SCALE=2` (`2304x1280`) across `halo3.ini`/env precedence + Retina HiDPI `CAMetalLayer` backing scale refresh. |
| `feat/c10-highres-verify` | `a7d68f9`, `0b353f5` | `tests/run_highres_verify_c10.sh` (`--benchmark-cache`) + `docs/R4_HIGHRES_BENCH_C10.md`. |

---

## Build & Cleanroom Verification (`main` @ `d4a9f0f`)
- `bash tools/build_stage1_darwin.sh`: **`1211/1211 ready (0 failed)`**, **`0` stubs**.
- `bash tests/run_metal_backend_test.sh`: **PASS**.
- `MAP=010_jungle RES_SCALE=2 DURATION=40 bash tests/run_highres_verify_c10.sh --benchmark-cache`: **PASS** (`RES_VERIFIED=1`, `2304x1280`).
- Cleanroom: `git ls-files local/ build/` = **`0`**, `halo-3-recomp` dirty = **`0`**, `halo-3-reloaded` dirty = **`0`**.
