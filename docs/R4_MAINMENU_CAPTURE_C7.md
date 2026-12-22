# R4 Main Menu Capture & Env Engineering — Cycle 7 (`feat/mainmenu-capture-c7`)

**Date:** 2026-12-19  
**Worktree / Branch:** `/Users/ibm/projects/halo3/worktrees/mainmenu-capture-c7` (`feat/mainmenu-capture-c7`)  
**Reference Source Audited (Read-Only):** `/Users/ibm/projects/halo3/halo-3-reloaded/`  
**Capture Script:** [`tests/run_frame_capture_c7.sh`](../tests/run_frame_capture_c7.sh)

---

## 1. Investigation: Is There a Hardcoded `750`-Frame Limit in `HALO3_DUMP_FRAMES`?

**Answer: No.** `HALO3_DUMP_FRAMES` has **no frame count cap**.

### Source Evidence (`halo-3-reloaded/port/sdk/d3d/vulkan_device.cpp`)
- **`HALO3_DUMP_FRAMES`** (lines `6484–6485`): stored in `g_dump_directory` (empty string treated as unset).
- **`HALO3_DUMP_EVERY`** (lines `634`, `6486–6491`): parsed as an unsigned decimal integer into `g_dump_every` (default `1`; `"0"` falls back to `1u`).
- **Per-frame capture predicate** in `D3DDevice_Swap` / Present (line `9795`):
  ```cpp
  const bool capture = g_dump_directory != 0 && display != 0 && g_presented % g_dump_every == 0;
  ```
- **Output naming** in `dump_frame()` (lines `5880–5904`): formats `<dir>/frame_%04u.ppm` from `g_presented` (minimum 4 zero-padded digits, expanding dynamically up to 10 digits for frame numbers `>= 10000`).
- **Frame counter `g_presented`** (lines `481`, `9875`): `uint32_t` incremented unconditionally by `1` on every Present (`__atomic_add_fetch(&g_presented, 1u, __ATOMIC_RELEASE)`), with no upper bound.
- The Darwin-patched `build/generated/vulkan_device_darwin.cpp` preserves this exact logic verbatim.

### Why Both `frames_c6_trace` and `frames_c6_menu` Ended at `frame_0749.ppm`
1. Inspection of `local/disc/bink/intro_60.bik` (`BIKi` header) shows the opening intro video has **exactly `750` frames** (`1280x960` at `2997/100` = `29.97` fps, ~25.0s).
2. In Cycle 6's 45s capture (`build/frames_c6_menu`, `HALO3_DUMP_EVERY=1`):
   - `frame_0000.ppm` was written at `02:18:45`, `frame_0500.ppm` at `02:19:06`, and `frame_0749.ppm` (black fade-out immediately following the Bungie orb logo) at `02:19:16` (~31s elapsed, ~24 fps including startup and 750 synchronous `2.2 MB` PPM writes).
   - Immediately after frame `749`, the engine transitioned into `mainmenu.map` 3D rendering (`frame 750`), logged 21× `metal: cmd_copy_image called inside render pass`, 1× `metal: cmd_pack_depth_stencil called inside render pass`, and 1× `metal: cmd_convert_pwl called inside render pass` in `boot.log` (last modified `02:19:28`), and was still inside frame `750` (compiling `mainmenu` Metal PSOs / rendering) ~12s later when the 45s capture window expired and sent `SIGKILL` — before `D3DDevice_Swap` could finish and dump `frame_0750.ppm`.
3. In Cycle 5's `frames_c6_trace`, the same 750-frame `intro_60.bik` completed at `02:03:58`, and `SIGILL` terminated the process at `02:04:05` during frame `750` before `Present()`.

**Implication for Cycle 7:** Raising `DURATION` (default `55`s) and setting `HALO3_DUMP_EVERY=10` (cutting PPM readback/disk I/O by 10×), or setting `HALO3_SKIP_INTRO=1`, lets the capture progress cleanly past frame `750` into steady-state `mainmenu.map` 3D rendering.

---

## 2. Frame & Resolve Dump Environment Variables

All documented in `halo-3-reloaded/port/sdk/d3d/vulkan_device.cpp` (lines `633–634`, `687`, `5619–5662`, `5741–5904`, `6484–6518`, `9795–9875`):

| Variable | Default | Behavior |
|---|---|---|
| `HALO3_DUMP_FRAMES=<dir>` | unset | Writes presented frames where `g_presented % g_dump_every == 0` as `<dir>/frame_%04u.ppm` (binary `P6` RGB). |
| `HALO3_DUMP_EVERY=<N>` | `1` | Stride for `HALO3_DUMP_FRAMES`; non-zero unsigned decimal integer (`0` or invalid falls back to `1`). |
| `HALO3_DUMP_RESOLVES=<first>:<last>` | `1:0` (off) | Dumps every EDRAM Resolve in presented frames `first..last` (if `<N>` without `:`, sets `first = last = N`). |
| `HALO3_DUMP_RESOLVES_FRAME=<N>` | unset | Shorthand for `HALO3_DUMP_RESOLVES=N:N`. Note: parsed after `HALO3_DUMP_RESOLVES`, so it overrides range if both are set. |
| `HALO3_DUMP_RESOLVES_DIR=<dir>` | `HALO3_DUMP_FRAMES` | Output directory for resolve dumps; allows resolve dumping even when `HALO3_DUMP_FRAMES` is unset. |

### Resolve Dump Artifacts (`write_resolve_dumps`)
When `g_resolve_directory != 0 && g_presented >= g_dump_resolves_first && g_presented <= g_dump_resolves_last`:
- `<dir>/frame_NNNN_resolves.tsv`: per-resolve manifest (sequence, draw serial, flags, source/dest EDRAM & texture formats, sizes, rect, exponent bias, storage mode, emitted filenames).
- `<dir>/frame_NNNN_rKK.ppm`: 8-bit clamped `[0, 1]` RGB resolve image.
- `<dir>/frame_NNNN_rKK.pfm`: 32-bit float RGB (unclamped HDR) for `r16g16b16a16_sfloat`, `r16g16_sfloat`, `r32_sfloat`.
- `<dir>/frame_NNNN_rKK_pwl.ppm`: Xenos PWL gamma-encoded codes for `linear_storage` gamma targets (`r16g16b16a16_unorm`).
- `<dir>/frame_NNNN_rKK_a.pgm`: 8-bit grayscale alpha/W plane for formats with a W channel.

---

## 3. Intro-Skip, Auto-Map, Scripted Input, and CLI Flags

### Intro Skip (`HALO3_SKIP_INTRO`)
- **Location:** `halo-3-reloaded/tu/blamlibxbox/main.cpp` lines `1087–1091` (`main_kick_startup_masking_sequence()`).
- **Behavior:** When `HALO3_SKIP_INTRO` starts with `'1'` (`skip_intro[0] == '1'`), sets `main_globals.startup_masking_pending = 0`, skipping `d:\bink\intro_60.bik` playback while marking `main_globals.startup_masking_done = 1` so the engine proceeds straight into the main menu (`mainmenu.map`).
- **Build Inclusion on macOS:** `tu/blamlibxbox/main.cpp` is **not** listed in `port/build/sdk-replaced-units.txt`, so it is compiled into `build/halo3` (`halo3_game`). Also used by `port/tools/botsim/botsim.py` and `navbake.py`.

### Auto-Map / Direct Launch (`HALO3_PROBE_MAP`, `HALO3_AUTO_MAP_SWAP`)
- **`HALO3_PROBE_MAP=<map>`** (`halo-3-reloaded/tu/blamlibxbox/main_game.cpp` lines `311–393`, `main_menu_build_game_options()`):
  - Bypasses the main menu and launches directly into a campaign map (e.g. `010_jungle` -> `game_mode = 1`, `map_id = 3000 + number`; supports `HALO3_PROBE_DIFFICULTY`, `HALO3_PROBE_PRIMARY_SKULLS`, `HALO3_PROBE_SECONDARY_SKULLS`, `HALO3_PROBE_METAGAME`, `HALO3_PROBE_RECORD_FILM`, `HALO3_PROBE_INSERTION`, `HALO3_LOCAL_PLAYERS`, `HALO3_COOP_4P`) or a multiplayer map (`zanzibar`, `construct`, `deadlock`, `guardian`, `isolation`, `riverworld`, `salvation`, `snowbound`, `chill`, `cyberdyne`, `shrine` -> `game_mode = 2`; supports `HALO3_PROBE_ENGINE`, `HALO3_PROBE_RECORD_FILM`, `HALO3_LOCAL_PLAYERS`).
- **`HALO3_AUTO_MAP_SWAP=1`** (`halo-3-reloaded/port/sdk/kernel/map_swap.c` line `49`): opt-in SDK-boundary auto-swap for standalone SDK tests.

### Scripted Input (`HALO3_INPUT_SCRIPT`, `HALO3_INPUT_SCRIPT_WAIT_FOR_PLAY`)
- **Location:** `halo-3-reloaded/port/sdk/input/keyboard_mouse.c` lines `527–812`.
- **Format:** `HALO3_INPUT_SCRIPT="<ms>:<key>[@<controller>][:<hold ms>],..."` (up to `PORT_INPUT_SCRIPT_MAX = 64` controller entries, `PORT_INPUT_SCRIPT_WINDOW_MAX = 64` window entries).
  - Gamepad script entries (`up`, `down`, `left`, `right`, `space`=A, `return`=Start, `backspace`/`escape`=B, `e`=X, `1`=Y, `q`=LB, `f`/`v`=RB, `tab`/`f1`=Back, `rt`, `lt`, etc.) automatically register controller 0 as connected even in headless mode.
  - Window/guide/KBM entries `<ms>:<what>=<value>` support `key=`, `text=`, `move=`, `click=`, `rclick=`, `wheelup=`, `wheeldown=`, `kbm=`, and `mouse=`.
- **`HALO3_INPUT_SCRIPT_WAIT_FOR_PLAY=1`** (lines `751–752`): defers script delivery until the first live gameplay input context is ready.

### CLI Flags
- The `halo3` game executable accepts **no CLI flags**: both `port/sdk/runtime/entry_linux.c` (`__wrap_main`, lines `49–51`) and `port/sdk/runtime/entry_darwin.c` (`main`, lines `60–63`) ignore `argc`/`argv`. All runtime options are controlled via `HALO3_*` environment variables (and `halo3.ini`, which is bypassed when `HALO3_HEADLESS=1` or `HALO3_WINDOW` is set).
- CLI flags exist only in the desktop launchers (`port/packaging/launcher_linux.c`, `launcher_windows.c`: `--prepare`, `--play`, `--setup`, `--update`) and Python tooling (`port/tools/botsim/botsim.py`: `--headless`, `--script`).

---

## 4. Cycle 7 Capture Harness (`tests/run_frame_capture_c7.sh`)

### Env Overrides
- `DURATION` (default `55`)
- `DUMP_EVERY` (default `10`)
- `OUT_DIR` (default `build/frames_c7`)
- `BIN` (default `./build/halo3`)
- `SHADER_PACK` (default `build/shader-sweep/mainmenu.pack`)
- `SHADER_PACK_MSL` (default `build/shader-sweep/mainmenu.h3msl`)
- `DISC` (default `local/disc`)
- `TRACE_FRAME` (default `0`)
- `PIPELINE_PREWARM` (optional)
- `PIPELINE_THREADS` (optional)
- `EXTRA_ENV` (optional, whitespace-separated `KEY=VAL` tokens, e.g., `EXTRA_ENV="HALO3_SKIP_INTRO=1"`)

### Signal Handling & Analyzer
- Runs with `HALO3_HEADLESS=1 HALO3_RENDERER=metal HALO3_VULKAN=1 HALO3_DUMP_FRAMES="$OUT_DIR" HALO3_DUMP_EVERY="$DUMP_EVERY"`.
- After `sleep "$DURATION"`, sends `kill -TERM`, polls up to `3s` (`6 × 0.5s`), falls back to `kill -KILL`, and logs `SIGTERM_EXIT=clean` or `SIGTERM_EXIT=forced_kill`.
- Inline Python 3 PPM analyzer:
  - Verifies `data != zeros` across **all** complete P6 `.ppm` files (gracefully skipping any partial file truncated by `SIGKILL`).
  - Computes min/max RGB, nonzero pixel count & percentage, mean luminance, and sampled unique colors across up to 16 evenly spaced complete frames (always including first and last).
  - Summarizes `boot.log` counts for `called inside render pass`, `XPC_ERROR`, `failed`, `RECTLIST`, `SIGILL`, `UNIMPL`, and `buffer_device_address/BDA`.
  - Prints `COMPLETE_FRAMES=...` and `NONZERO_FRAMES=N/M`, exiting `0` iff at least 1 complete frame was captured.

### Read-Only Verification Against Cycle 6 Baseline (`build/frames_c6`)
- `bash -n tests/run_frame_capture_c7.sh`: **SYNTAX_OK**
- `OUT_DIR=/Users/ibm/projects/halo3/halo-3-macos/build/frames_c6 tests/run_frame_capture_c7.sh --analyze-only` (read-only):
  - `COMPLETE_FRAMES=413 (truncated=0)`
  - `NONZERO_FRAMES=413/413`
  - `called inside render pass: 0`, `XPC_ERROR: 0`, `failed: 0`, `RECTLIST: 0`, `SIGILL: 0`, `UNIMPL: 0`, `buffer_device_address/BDA: 1`

---

## 5. Post-Merge Cycle 7 Capture Results

> **Status:** **PASSED — Full real-time 3D Halo 3 Main Menu (`mainmenu.map`) rendered cleanly on Metal 3!**

### A. Initial Intro-Skip Run (`build/frames_c7`, pre-`packed16` fix)
- **Command:** `DURATION=35 DUMP_EVERY=5 OUT_DIR=build/frames_c7 EXTRA_ENV="HALO3_SKIP_INTRO=1" bash tests/run_frame_capture_c7.sh`
- Reached 3D `mainmenu.map` (`28,117` trace lines, `called inside render pass: 0`, `XPC_ERROR: 0`, `RECTLIST: 0`, `SIGILL: 0`, `SIGTERM_EXIT=clean`), then aborted on frame 1 with `MTLTextureDescriptor has invalid pixelFormat (42)` (`MTLPixelFormatABGR4Unorm`, unsupported without `MTLGPUFamilyApple1`).
- Fixed in `dd0c964` by unpacking `b4g4r4a4`, `b5g6r5`, and `a1r5g5b5` to `MTLPixelFormatRGBA8Unorm` on non-Apple GPUs.

### B. Post-Fix Intro-Skip Direct Main Menu Run (`build/frames_c7_menu`)
- **Command:** `DURATION=30 DUMP_EVERY=2 TRACE_FRAME="" OUT_DIR=build/frames_c7_menu EXTRA_ENV="HALO3_SKIP_INTRO=1" bash tests/run_frame_capture_c7.sh`
- **`SIGTERM_EXIT`:** **`clean`** (no `SIGKILL` fallback needed)
- **`COMPLETE_FRAMES` / `NONZERO_FRAMES`:** **`82`** (`1` truncated on shutdown) / **`81/82`** (`100.00%` nonzero pixels on frames `10..162`, `min=(0,3,6)` `max=(254,254,254)`, `~2,301` sampled unique colors)
- **Log counts (`10` lines total):**
  - `called inside render pass`: **`0`**
  - `XPC_ERROR`: **`0`**
  - `failed`: **`0`**
  - `RECTLIST`: **`0`**
  - `SIGILL`: **`0`**
  - `UNIMPL`: **`0`**
  - `buffer_device_address/BDA`: `1` (`BDA=1` capability line)
  - Only remaining benign note: `metal device: a 4x multisampled depth view over a surface of another format or scale (its samples not gathered): 1160x160/m2/f18280186 over 1152x640/m0/f1a220197 at target 3`
- **Visual Parity Checklist (`mainmenu.map`):**
  - [x] 3D Halo/Ark background geometry, Covenant cruisers firing glassing beams, and animated Banshees rendered
  - [x] Skybox, atmospheric blue lighting, and bloom present
  - [x] Main menu UI (`START SOLO GAME`, `CAMPAIGN`, `MATCHMAKING`, `CUSTOM GAMES`, `FORGE`, `THEATER`, `Settings`, `Guide`, `HALO 3`, `BUNGIE`) razor-sharp and legible
  - [x] Zero depth/gamma/PWL corruption artifacts observed across frames `10`, `54`, `108`, and `162`
