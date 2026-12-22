# R4 *Arrival* (`005_intro.map`) Opening Cutscene Trace & `2304x1280` Verification — Cycle 13 (`feat/intro-cutscene-c13`)

**Date:** 2026-12-19  
**Worktree / Branch:** `/Users/ibm/projects/halo3/worktrees/intro-cutscene-c13` (`feat/intro-cutscene-c13`)  
**Shared Binary & Assets Tested (Read-Only):**
- `/Users/ibm/projects/halo3/halo-3-macos/build/halo3` (`Mach-O 64-bit executable x86_64`)
- `/Users/ibm/projects/halo3/halo-3-macos/local/disc` (`maps/005_intro.map`: `145,350,656` B; `maps/info/005_intro.mapinfo`: `20,113` B; `bink/intro_60.bik`: `21,163,412` B)
- `/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep-005_intro/005_intro.pack` (`10,617,141` B, `883` modules) & `005_intro.h3msl` (`6,075,632` B, `859` translated MSL 3.0 modules)
- [`tests/run_highres_verify_c10.sh`](../tests/run_highres_verify_c10.sh)
**Code References Audited (Read-Only):**
- `/Users/ibm/projects/halo3/halo-3-reloaded/tu/blamlibxbox/main_game.cpp`
- `/Users/ibm/projects/halo3/halo-3-reloaded/tu/blamlibxbox/loading.cpp`
- `/Users/ibm/projects/halo3/halo-3-reloaded/tu/blamlibxbox/main.cpp`
- `/Users/ibm/projects/halo3/halo-3-reloaded/tu/blamlibxbox/cinematics.cpp`
- `/Users/ibm/projects/halo3/halo-3-reloaded/tu/blamlibxbox/hs_function.cpp`
- `/Users/ibm/projects/halo3/halo-3-reloaded/tu/blamlibxbox/player_effects.cpp`
- `/Users/ibm/projects/halo3/halo-3-reloaded/tu/graphicslibxbox/render_player_view.cpp`

---

## 1. Executive Summary

We investigated why Cycle 12's `HALO3_PROBE_MAP=005_intro` capture (`build/frames_c12_intro`, `45s`, `100` frames) produced `0/100` non-zero frames, and verified live **`2304x1280` (`RES_SCALE=2`) 3D cutscene & look-training rendering** on *Arrival* (`005_intro.map`):

1. **Root Cause of Black Frames (`0/100` in C12, `0/52` in 35s trace, `4/186` in 75s un-skipped capture):**
   - `HALO3_PROBE_MAP=005_intro` (`atol("005_intro") = 5` → `map_id = 3005` / `0xbbd`, `game_mode = 1`) **does** load `005_intro.map` cleanly (`1,718` translated shaders / `883` modules) and runs the full deferred/post-processing pipeline every frame.
   - However, without `skip_cinematic` input (`space` → `PORT_XINPUT_A`), `005_intro` remains paused/blacked-out in its opening `010la_jungle_intro_01` sequence (`cinematic_snap_to_black` / Cortana monologue): `HALO3_TRACE_FRAME=200` (`35s`) and `HALO3_TRACE_FRAME=600` (`75s`) both produced the exact same **`344`-line post-process-only trace** with **`0` 3D world/object/sky draws** between `trace clear (deferred)` and `trace resolve 0/1`, matching the un-skipped `010_jungle` insertion-0 signature from Cycle 8 (`docs/R4_JUNGLE_CAPTURE_C8.md`).
   - Unlike `010_jungle` (which has 3 insertion points including Rally Point Alpha), `005_intro.mapinfo` has **only insertion point `0`** (`Mission Start` — `"Brace for impact."`), so `HALO3_PROBE_INSERTION=1` has no Rally Point to jump to and remains black (`3/84` loading-bar frames, `344`-line trace at frame 100).
   - `HALO3_SKIP_INTRO=1` (`main.cpp:1087–1091`) only skips the startup splash movie `d:\bink\intro_60.bik` (`main_kick_startup_masking_sequence`), **not** `005_intro`'s in-map opening cinematic.

2. **Live `2304x1280` 3D Cutscene & Training Sequence Verified (`HALO3_INPUT_SCRIPT="15000:space:100,20000:space:100"`):**
   - Firing `space` (`{jump accept skip_cinematic}`) skips `010la_jungle_intro_01` (`cinematic_skip_stop`) and transitions directly into `010la_jungle_intro_02` (Chief's jungle crater) and `training : look_training` (Sergeant Johnson & the Marine Tech holding the red diagnostic PDA + `"Use RS to look up"` HUD prompt).
   - **65s `RES_SCALE=2` capture (`build/frames_c13_intro_space_65s`):** **`56/57` non-zero frames** (`frame_0010.ppm`..`frame_0560.ppm`, **`100.00%` nonzero pixels** from `frame_0040.ppm` onward, `~23,346` unique sampled colors, `mean_lum=42.23`, `FIRST_NONZERO_LATENCY_S=14.653s`), **`SIGTERM_EXIT=clean`**, **`0` `XPC_ERROR`**, **`0` `occlusion`**, **`0` `SIGILL`/`SIGSEGV`/`SIGABRT`**, **`0` `called inside render pass`**, **`0` `UNIMPL`**.
   - **`HALO3_TRACE_FRAME=40` (`50,582` log lines):** Confirmed **`1,868` draws, `9` clears, `28` resolves** on frame 40 (5 shadow-map passes, `800x800` prepass, `1152x640` G-buffer, foliage, decorators, particles, decals, HDR bloom, `final_composite`, and HUD).

---

## 2. Source Code Audit (`main_game.cpp`, `loading.cpp`, `main.cpp`, `cinematics.cpp`)

1. **Probe Map Resolution (`main_game.cpp:311–351`):**
   - `main_menu_build_game_options()` calls `long number = atol(probe_map)`. For `HALO3_PROBE_MAP=005_intro`, `atol("005_intro")` returns `5` (`> 0`), setting:
     - `options->game_mode = 1` (Campaign)
     - `options->campaign_id = (e_campaign_id)1`
     - `options->map_id = (e_map_id)(3000 + 5) = 3005` (`0xbbd`, matching `loading.cpp:61` default `0xbbd` and big-endian `3005` at offset `0x3c` in `005_intro.mapinfo`)
     - `options->scenario_path = "d:\\maps\\005_intro"`
     - `options->campaign_insertion_point = 0` (when `HALO3_PROBE_INSERTION` is unset; `levels_try_and_get_insertion()` is also unenumerated on direct probe boot per `main_game.cpp:310`).
   - `main_game.cpp:737` registers `{ "005_intro", { 0xec0000, 0x150bd22, 0x3346ef4 } }` for loading progress weights.

2. **Bink / Startup Masking vs. In-Map Cutscenes (`main.cpp:1081–1133`, `loading.cpp:101–180`):**
   - `main_kick_startup_masking_sequence()` (`main.cpp:1088–1099`) checks `getenv("HALO3_SKIP_INTRO")` (`'1'`) to suppress `d:\bink\intro_60.bik`. It has no effect on `005_intro.map`'s in-engine HaloScript cutscenes (`010la_jungle_intro_01` / `010la_jungle_intro_02`).
   - `local/disc/bink/` contains only `attract_1_60.bik`, `attract_2_60.bik`, `attract_3_60.bik`, `credits_60.bik`, and `intro_60.bik`; there is no `005_intro.bik`.
   - `loading_get_next_scenario_path()` (`loading.cpp:101–180`) pre-caches `levels\solo\005_intro\005_intro` (`type = 4`) when on the main menu with Campaign set to `0xbbd`, and `get_next_scenario_path()` (`loading.cpp:65–82`) advances `005_intro` (`3005`) to the next campaign map (`010_jungle`) when `005_intro` completes (`end_mission`).

3. **`005_intro.map` HaloScript & Black-Screen Fade Mechanism:**
   - Inspecting `005_intro.map`'s compiled script string table (`0x7d17600–0x7d18000`) shows `005_intro_insertion` → `010la_jungle_intro` → `010la_jungle_intro_01` (wrapped by `cinematic_skip_start` / `cinematic_skip_stop`, `cinematic_snap_to_black`, `fade_out`, `fade_in`, and Cortana dialogue `010la_010_cor`..`010la_060_cor`) followed by `010la_jungle_intro_02` (`insertion point : chief crater`) and `training : look_training` (`sq_training/johnson`, `sq_training/tech`, `0x0ve_look_training`, `pda_idle_mid`, `end_mission`).
   - Pressing `space` (`PORT_XINPUT_A`) triggers `player_control_action_test_cinematic_skip_evaluate` (`hs_function.cpp:11314`, action `25`), allowing `010la_jungle_intro_01`'s `cinematic_skip_start`/`cinematic_skip_stop` wrapper to exit the black opening and advance into `010la_jungle_intro_02` + `look_training`.

---

## 3. Isolated Experimental Matrix (`RES_SCALE=2`, `2304x1280`)

All runs used isolated `HOME="$PWD/build/tmp_c13_intro_home"` and `METAL_ARCHIVE="$PWD/build/tmp_c13_intro_home/intro.metallib"` under `/Users/ibm/projects/halo3/halo-3-macos` (`DUMP_EVERY=10`, `HEADLESS=1`, `PIPELINE_CACHE=1`).

| Run (`build/...`) | Configuration Overrides | Complete Frames | Non-Zero Frames | First Non-Zero / Latency | `HALO3_TRACE_FRAME` | Observed Outcome |
|---|---|---:|---:|---|---|---|
| `frames_c13_intro_trace` | `DURATION=35`, `TRACE_FRAME=200`, `SKIP_INTRO=1` (cold home) | 52 | **0 / 52** | `none` / `NA` | `200` (`344` log lines) | All black; `0` 3D draws, post-process pipeline only |
| `frames_c13_intro_75s` | `DURATION=75`, `TRACE_FRAME=600`, `SKIP_INTRO=1` | 186 | **4 / 186** | `frame_0010.ppm` / `3.914s` | `600` (`344` log lines) | `frame_0010`..`0040`: Campaign loading bar (`0.24%` px); `frame_0050`..`1850`: black, `0` 3D draws |
| `frames_c13_intro_ins1` | `DURATION=35`, `PROBE_INSERTION=1`, `TRACE_FRAME=100` | 84 | **3 / 84** | `frame_0010.ppm` / `3.725s` | `100` (`344` log lines) | Identical to `PROBE_INSERTION=0`: loading bar then black, `0` 3D draws |
| `frames_c13_intro_noskip` | `DURATION=25`, `SKIP_INTRO=0`, `TRACE_FRAME=200` | 53 | **3 / 53** | `frame_0010.ppm` / `1.657s` | `200` (`344` log lines) | `frame_0000` `(14,0,17)` + `frame_0010` `intro_60.bik` Halo 3 splash (`99.39%`) + `frame_0030` loading bar (`0.24%`), then black |
| `frames_c13_intro_space` | `DURATION=40`, `INPUT_SCRIPT=15000:space:100,20000:space:100`, `KBM_TRACE=1`, `TRACE_FRAME=400` | 13 | **12 / 13** | `frame_0010.ppm` / `34.511s` | `400` *(not reached; max frame `120`)* | Skipped `intro_01`; `frame_0010`..`0120` rendered Chief crater cutscene (`65.82%`–`66.10%` nonzero, `mean_lum=6.62`→`6.86`) |
| `frames_c13_intro_space_65s` | `DURATION=65`, `INPUT_SCRIPT=15000:space:100,20000:space:100`, `KBM_TRACE=1`, `TRACE_FRAME=40` | 57 | **56 / 57** | `frame_0010.ppm` / `14.653s` | `40` (`50,582` log lines) | **`100.00%` nonzero `2304x1280` 3D visuals** (`frame_0040`..`0560`, `mean_lum=19.77`→`42.23`, `1,868` draws) |

**Log Health Across All 6 Runs:**
- `XPC_ERROR`: **`0`** across all 6 runs
- `occlusion`: **`0`** across all 6 runs
- `called inside render pass`: **`0`** across all 6 runs
- `SIGILL` / `SIGSEGV` / `SIGABRT` / `UNIMPL`: **`0`** across all 6 runs
- `SIGTERM_EXIT`: **`clean`** across all 6 runs
- Non-fatal notes in `frames_c13_intro_space_65s/boot.log`:
  - `2` non-fatal texture-dimension dummy fallbacks on `shaders\water_templates\_0_1_1_1_2_0_2_1 fetch 1 (2D) of a cube texture (format 1a207f75 128x128x1)`.
  - `3` non-fatal `serializeToURL error` archive warnings (`expecting 'fragment' stage in pipeline no. '61'/'31'`, `missing 'vertex' stage in pipeline no. '48'`).

---

## 4. Draw / Clear / Resolve Trace Comparison

### A. Un-Skipped `005_intro` (`HALO3_TRACE_FRAME=200`, `frames_c13_intro_trace/boot.log`, `344` lines)

Between the deferred G-buffer clears (lines 26–27) and the G-buffer resolves (lines 28–30), **0 3D scene draws** are submitted:
1. Line 11–12: `clear` `576x320` (`r16g16b16a16_sfloat`), `draw` `pixel_copy` (`1200x640` `b8g8r8a8_unorm`).
2. Line 26–30: `clear` G-buffer (`rt0 1152x640 r16g16b16a16_unorm` sky-blue `(0.106,0.235,0.553)`, `rt1 a2b10g10r10_unorm` `(0.502,0.502,1.0)`, `ds d32_sfloat_s8_uint`) immediately followed by `resolve 0/1` with **no world, sky, or object draws**.
3. Line 31–344: Post-processing chain executes cleanly on the empty/black G-buffer: `displacement_motion_blur`, `downsample_4x4_block_bloom`, `downsample_4x4_block_bloom_ldr`, `downsample_4x4_gaussian` (×2), `exposure_downsample`, `blur_11_horizontal` (×2), `kernel_5` (×2), `bloom_add_alpha1`, `add`, `final_composite`, `copy_surface` (×4, sampling `1x1` textures), `player_emblem_screen`, and final `resolve 18` (`1152x640` `a2b10g10r10_unorm` / `/x2` `2304x1280`).

### B. Space-Skipped `005_intro` (`HALO3_TRACE_FRAME=40`, `frames_c13_intro_space_65s/boot.log`, `50,582` lines)

After `15000:space:100` (`controller {jump accept skip_cinematic}`), frame 40 emits **`1,868` draws, `9` clears, and `28` resolves**:
- Shadow/prepass clears & resolves: `800x800` (`r32g32_sfloat` + `b8g8r8a8_unorm`, `resolve 0..1`), `576x320` clear, `1152x640` G-buffer clear + resolves (`resolve 2..3`), and **5 shadow-map depth clears/resolves** (`1024x1024` / `664x664` `d32_sfloat_s8_uint`, `resolve 4`).
- Top PS shaders in the `1,868` draws: `shaders\shader_templates\_0_1_1_2_7_0_0_0_0_2` (`354`), `shaders\foliage_templates\_0_1_0` (`238`), `NULL` depth-only (`157`), `_1_2_0_0_0_0_0_0_0_0` (`155`), `_0_0_0_0_0_0_0_0_0_0` (`97`), `decorator_shaded` (`93`), `_0_0_1_0_0_0_0_0_0_2` (`90`), `_0_2_0_0_0_0_0_0_0_0` (`76`), `_0_1_1_0_3_0_0_0_0_2` (`64`), `particle_update` (`53`), `decorator_no_wind` (`32`), `decorator_default` (`31`), `shaders\particle_templates\*` (`47`), `shaders\decal_templates\_0_2_0_1_0_0` (`16`), followed by HDR bloom/composite (`resolve 8..20`) and final backbuffer resolve (`resolve 21`).

---

## 5. Visual Verification (`c13_intro_*.png` at `2304x1280`)

Converted representative non-zero frames to PNG via `sips -s format png` and inspected directly:

1. **`c13_intro_75s_0010.png` / `0040.png`** (`frames_c13_intro_75s/frame_0010.ppm`, `0040.ppm`): Crisp `2304x1280` Halo 3 Campaign Loading Progress Bar centered at the bottom on a black background (`7,036 / 2,949,120` = `0.24%` nonzero, `mean_lum=0.18`).
2. **`c13_intro_noskip_0010.png`** (`frames_c13_intro_noskip/frame_0010.ppm`): `intro_60.bik` startup splash showing the Halo 3 `3` ring logo, copyright notice, and ESRB `M` badge (`99.39%` nonzero, `mean_lum=12.74`).
3. **`c13_intro_space_0010.png`** (`frames_c13_intro_space/frame_0010.ppm`): Immediately post-`space` crater view (`010la_jungle_intro_02`), black letterbox bars top/bottom, jungle trees/vines/palms, and cyan waypoint marker (`65.82%` nonzero, `mean_lum=6.62`).
4. **`c13_intro_space65_0040.png`** (`frames_c13_intro_space_65s/frame_0040.ppm`): Fading in on **Sergeant Johnson** (left, green armor, cap, sidearm) and the **Marine Tech** (center, visor helmet, raising the glowing red diagnostic PDA), third Marine to the right, Chief's curved visor HUD outline (`100.00%` nonzero, `mean_lum=19.77`).
5. **`c13_intro_space65_0070.png`** (`frames_c13_intro_space_65s/frame_0070.ppm`): Full sunlit jungle canopy with dappled sunbeams, foliage, and crisp character detail (`100.00%` nonzero, `~17,925` unique colors, `mean_lum=33.28`).
6. **`c13_intro_space65_0110.png`, `0300.png`, `0560.png`** (`frames_c13_intro_space_65s/frame_0110.ppm`, `0300.ppm`, `0560.ppm`): Translucent blue Halo 3 training prompt banner **"Use RS to look up"** centered over Johnson and the Marine Tech (`100.00%` nonzero, `~23,346` unique colors, `mean_lum=42.23`).

---

## 6. Cleanroom & Worktree Status

- Shared `/Users/ibm/projects/halo3/halo-3-macos` tracked files: **unmodified** (`git status --short` clean).
- Worktree `/Users/ibm/projects/halo3/worktrees/intro-cutscene-c13` (`feat/intro-cutscene-c13`): only `docs/R4_INTRO_CUTSCENE_C13.md` added and committed.
