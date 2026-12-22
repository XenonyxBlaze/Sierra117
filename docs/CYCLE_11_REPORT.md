# Cycle 11 Report — Windowed `2304x1280` Playtest, Clean `MTLBinaryArchive` Benchmark & Intel UHD Graphics 630 Fallback

**Date:** 2026-12-19  
**Base commit:** `8410e7b` (end of Cycle 10)  
**Pre-docs HEAD:** `3fef0b3`  
**Hardware:** Intel Core i9-9980HK (`x86_64`, 16 threads), 32 GiB RAM, AMD Radeon Pro 5300M (4 GB VRAM, `rwTier=2`, `D24S8=1`) & Intel UHD Graphics 630 (1.5 GB shared VRAM, `rwTier=1`, `D24S8=0`), macOS `26.7.3`  
**Outcome:** **Razor-sharp 60s live windowed `2304x1280` playtest verified, `+3.884s` (`1.39x`) clean `MTLBinaryArchive` startup speedup + `27.75 fps` at `2304x1280` on `010_jungle.map`, and full dual-GPU verification (`Intel UHD 630` + `AMD Radeon Pro 5300M`)!**

---

## Usage-Limit Transparency Note
There is no live billing or quota API in this environment to inspect an exact remaining `5%` usage percentage. This cycle completed cleanly with zero quota, capacity, or rate-limit errors.

---

## Headline Results

1. **60-Second Live Windowed `2304x1280` (`RES_SCALE=2`) Playtest (`docs/R4_WINDOWED_2X_C11.md`):**
   - Verified `tests/run_windowed_verify_c9.sh` (`DURATION=60`, `RES_SCALE=2`, isolated fresh `HOME`):
     - `RENDERED_RES=2304x1280` (`EXPECTED_RES=2304x1280`, `RES_VERIFIED=1`), logical `window 1152x640`, `audio_sdl3: 1` (`48000 Hz stereo`).
     - `COMPLETE_FRAMES=28` (`NONZERO_FRAMES=27/28`), `SIGTERM_EXIT=clean`, `0` exceptions/`XPC_ERROR`/`SIGILL`/`SIGABRT`/`SIGSEGV`.
     - Warm reload (`15s`): loaded `1,012,272` B `metal_pso.metallib` cleanly, grew to `6,266,288` B, `NONZERO_FRAMES=18/19`.
   - Visually verified `2304x1280` PNGs (`c11_win2x_frame_0010.png`, `0140.png`, `0270.png`): crisp Main Menu, `SELECT MISSION` (`ARRIVAL`), and `SELECT DIFFICULTY` (`HEROIC`) typography and artwork.

2. **Clean `MTLBinaryArchive` Speedup & `2304x1280` Frame Pacing (`docs/R4_PERF_ARCHIVE_C11.md`):**
   - **Cold (`HALO3_PIPELINE_CACHE=0`):** `13.843s` first non-zero frame (`51/52` frames, `2304x1280`, `failed=0`, `0` XPC/occlusion).
   - **Clean Seeded Warm (`clean_c11.metallib`):** `9.959s` (`+3.884s` / **`1.39x`**, **`+28.1%`** faster than cold!).
   - **`2304x1280` `010_jungle.map` pacing (`DUMP_EVERY=100`):** **`25.56 fps`** steady-state (`frame_0100..0700`) and **`27.75 fps`** sustained (`frame_0200..0700`), host RSS **`658.9 MiB`** (`2.0%` of 32 GiB RAM).
   - Isolated remaining diagnostic: even from a 100% clean archive, `com.apple.gpuarchiver` logs 2–4 `serializeToURL error` lines (`expecting 'fragment' stage` / `missing 'vertex' stage`) for depth-only/zero-color-write PSOs despite `rpd.fragmentFunction != nil` — non-fatal, `metal_pso.metallib` still persists cleanly, ready for a color-attachment guard in Cycle 12.

3. **Dual-GPU Support & Intel UHD Graphics 630 Driver Fixes (`2f1cae1`, `6332d89`):**
   - Added `HALO3_METAL_DEVICE_INDEX` / `HALO3_GPU_DEVICE_INDEX` (index, `integrated`/`lowpower`, `discrete`, substring match) and `rwTier` logging in `metal_backend.mm`.
   - Fixed two real Intel Gen9 Metal driver bugs on `Intel(R) UHD Graphics 630`:
     - **Occlusion queries:** Intel writes `-PS_DEPTH_COUNT` at `Counting` begin without adding on `Disabled`, yielding `0` samples. Added `intel_visibility_counter_pair` (`start_slot - end_slot` across scratch slot `4095`).
     - **`MTLBinaryArchive` shrink:** Guarded `persist_binary_archive_locked` against `is_intel_gpu` shrinking a larger preloaded archive on incremental flushes.
   - Verified `bash tests/run_intel_fallback_test.sh` **PASS** on **both**:
     - `[0] Intel(R) UHD Graphics 630` (`rwTier=1`, `D24S8=0 -> Depth32Float_Stencil8`): `test_metal_backend` (occlusion `visible=722, occluded=0, prepass=722, cached=722`, `D24S8` fallback, `87952`-B archive), `test_metal_render`, `test_metal_edram_ops` (`11/11` helpers, all 6 ops).
     - `[1] AMD Radeon Pro 5300M` (`rwTier=2`, `D24S8=1 -> Depth24Unorm_Stencil8`): `run_metal_backend_test.sh`, `run_metal_render_test.sh`, `run_metal_edram_ops_test.sh`, `run_metal_water_tess_test.sh`.

---

## Merged Feature Branches (`git merge --no-ff`, zero conflicts)
| Branch | Commits | Summary |
|---|---|---|
| `feat/c11-windowed-2x-clean` | `57a697d`, `57e533f` | Verified 60s `2304x1280` (`RES_SCALE=2`) live windowed playtest + `SELECT MISSION`/`DIFFICULTY` PNGs. |
| `feat/metal-intel-fallback` | `2f1cae1`, `6332d89` | `HALO3_METAL_DEVICE_INDEX`, Intel Gen9 occlusion pair + archive shrink fixes, `tests/run_intel_fallback_test.sh`. |
| `feat/c11-bench-audit` | `86008dc` | Clean `metal_pso.metallib` `+3.884s` (`1.39x`) benchmark + `27.75 fps` `2304x1280` `010_jungle` pacing (`docs/R4_PERF_ARCHIVE_C11.md`). |

## Build & Cleanroom (`main` @ `3fef0b3`)
- `bash tools/build_stage1_darwin.sh`: **`1211/1211 ready (0 failed)`**, **`0` stubs**.
- `bash tests/run_intel_fallback_test.sh`: **PASS** (Intel UHD 630 + AMD Radeon Pro 5300M).
- Cleanroom: `git ls-files local/ build/` = **`0`**, `halo-3-recomp` dirty = **`0`**, `halo-3-reloaded` dirty = **`0`**.
