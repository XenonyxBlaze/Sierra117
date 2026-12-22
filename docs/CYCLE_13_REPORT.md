# Cycle 13 Report — *Arrival* (`005_intro`) 3D Cutscene, *Crow's Nest* (`020_base`) & *Guardian* (`guardian`) at `2304x1280`

**Date:** 2026-12-19  
**Base commit:** `48abf2e` (end of Cycle 12)  
**Pre-docs HEAD:** `e3f3c10`  
**Hardware:** Intel Core i9-9980HK (`x86_64`, 16 threads), 32 GiB RAM, AMD Radeon Pro 5300M (4 GB VRAM, Metal 3.0), macOS `26.7.3`  
**Outcome:** **All 3 tracks succeeded — *Arrival* (`005_intro`), *Crow's Nest* (`020_base`), and *Guardian* (`guardian`) all rendered full-color 3D visuals at `2304x1280` (`RES_SCALE=2`) with `0` shader failures, `0` XPC errors, `0` occlusion errors, and `0` crashes!**

---

## Headline Results

1. **Arrival (`005_intro.map`) Opening Cutscene & Training Verified (`docs/R4_INTRO_CUTSCENE_C13.md`):**
   - Root cause of Cycle 12's 45s black capture: `005_intro` opens with `010la_jungle_intro_01` (`cinematic_snap_to_black` during Cortana's opening monologue), keeping the G-buffer empty for `>75s` unless `space` (`skip_cinematic`) is pressed.
   - With `HALO3_INPUT_SCRIPT="15000:space:100,20000:space:100"` (`65s`, `2304x1280`): transitions into `010la_jungle_intro_02` (Chief crater, Sgt. Johnson, Marine Tech with glowing red PDA, sunlit canopy) and `look_training` (`"Use RS to look up"`), rendering **`56/57` non-zero frames** (`1,868` draws, `~23,346` sampled colors, `mean_lum=42.23`, `FIRST_NONZERO_LATENCY_S=14.653s`, `SIGTERM_EXIT=clean`, `0` XPC/occlusion/crash errors).

2. **Crow's Nest (`020_base.map`, Mission 3) Shader Pack & `2304x1280` Gameplay (`docs/R3_BASE_PACK_C13.md`):**
   - Validated **`1,358 / 1,358`** non-geometry MSL 3.0 modules via `MTLDevice.makeLibrary` (`0` failed; `3,495` retail shaders → `1,381` SPIR-V modules; `18,898` bindings in `10.57 MB` `020_base.h3msl`).
   - Warm `35s` `2304x1280` capture (`HALO3_PROBE_INSERTION=1`): **`7/8` non-zero frames**, `FIRST_NONZERO_LATENCY_S=32.485s`, `SIGTERM_EXIT=clean`, `0` XPC/occlusion/crash errors.
   - Visually verified `c13_base_0070.png`: Operations Center interior, UNSC bomb in cradle, `A4` scanline UNSC screens, Marines at consoles, green friendly reticle, yellow radar blips, volumetric lighting, and Assault Rifle `32` HUD.

3. **Guardian (`guardian.map`, Multiplayer) Shader Pack & `2304x1280` Gameplay (`docs/R3_GUARDIAN_PACK_C13.md`):**
   - Validated **`1,053 / 1,053`** non-geometry MSL 3.0 modules via `MTLDevice.makeLibrary` (`0` failed; `2,198` retail shaders → `1,074` SPIR-V modules; `13,987` bindings in `7.76 MB` `guardian.h3msl`).
   - Live `35s` `2304x1280` capture: **`23/24` non-zero frames**, `FIRST_NONZERO_LATENCY_S=26.051s`, `SIGTERM_EXIT=clean`, `0` XPC/occlusion/crash errors.
   - Visually verified `c13_guardian_0230.png`: Forerunner etched walls, teal jungle mist, lights, `7:39` Slayer clock, `2` grenades, `25m` radar, and Assault Rifle `32` HUD.

---

## Merged Feature Branches (`git merge --no-ff`, zero conflicts)
| Branch | Commit | Summary |
|---|---|---|
| `feat/intro-cutscene-c13` | `6e1e799` | Traced `005_intro` `cinematic_snap_to_black` + verified `56/57` non-zero `2304x1280` cutscene/training frames. |
| `feat/shaderpack-020-base` | `ccaf87f` | `020_base.map` (*Crow's Nest*) `1,358/1,358` MSL 3.0 pack + `2304x1280` capture. |
| `feat/shaderpack-guardian` | `8712423` | `guardian.map` (*Guardian*) `1,053/1,053` MSL 3.0 pack + `2304x1280` capture. |

## Cleanroom Status (`main` @ `e3f3c10`)
- `git ls-files local/ build/`: **`0`**; `halo-3-recomp` & `halo-3-reloaded` dirty files: **`0`**.
