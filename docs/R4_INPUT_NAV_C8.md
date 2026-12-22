# R4 Scripted Input Navigation & Window Smoke Test — Cycle 8 (`feat/darwin-input-script-test`)

**Date:** 2026-12-19  
**Worktree / Branch:** `/Users/ibm/projects/halo3/worktrees/darwin-input-script-test` (`feat/darwin-input-script-test`)  
**Reference Input Source Audited (Read-Only):** `/Users/ibm/projects/halo3/halo-3-reloaded/port/sdk/input/keyboard_mouse.c`  
**Shared Binary & Assets Tested (Read-Only):** `/Users/ibm/projects/halo3/halo-3-macos/build/halo3`, `local/disc`, `build/shader-sweep/mainmenu.{pack,h3msl}`  
**Automated Harness:** [`tests/run_menu_nav_c8.sh`](../tests/run_menu_nav_c8.sh)

---

## 1. `HALO3_INPUT_SCRIPT` Syntax & Semantics (`keyboard_mouse.c`)

Audited `halo-3-reloaded/port/sdk/input/keyboard_mouse.c` (lines `527–869`, `1040–1190`):

- **Controller script entries:** `HALO3_INPUT_SCRIPT="<ms>:<key>[@<controller>][:<hold ms>],..."` (up to `PORT_INPUT_SCRIPT_MAX = 64` entries; default hold `150` ms).
- **Important key mapping distinction (`k_script_layout[]`, lines `848–869`):**
  - `space` → `PORT_XINPUT_A` (Xbox **A** button)
  - `up`, `down`, `left`, `right` → `PORT_XINPUT_DPAD_UP/DOWN/LEFT/RIGHT`
  - `return` (`enter`) → `PORT_XINPUT_START`
  - `backspace` / `escape` → `PORT_XINPUT_B`
  - `e` → `PORT_XINPUT_X`, `1` → `PORT_XINPUT_Y`, `q` → `LB`, `f` / `v` → `RB`, `tab` / `f1` → `Back`, `g` / `lt` → `LT`, `rt` → `RT`
  - `w`, `a`, `s`, `d` → **Left Thumbstick** (`thumb_lx = axis(a, d)`, `thumb_ly = axis(s, w)`); bare `a` moves the left stick left rather than pressing Xbox A.
- **Hold duration & menu repeat (`keyboard_mouse.c` line `546`):** Halo 3 menus auto-repeat directional holds past ~150 ms. Using `:80` (`down:80`) produces a single step (`START SOLO GAME` → `CAMPAIGN`), whereas `:200` (`down:200`) triggered a double step (`START SOLO GAME` → `MATCHMAKING`).
- **Window / Guide / KBM entries:** `<ms>:<what>=<value>` (`key=`, `text=`, `move=`, `click=`, `rclick=`, `wheelup=`, `wheeldown=`, `kbm=`, `mouse=`, up to `PORT_INPUT_SCRIPT_WINDOW_MAX = 64`).
- **Clock origin (`g_script.start`):** Initialized via `GetTickCount()` on the first `port_input_keyboard_state()` call (~1–2 s after launch, before `mainmenu.map` shader precompile completes ~15–20 s later). Script timestamps around `21500–30000` ms therefore land after the main menu is visible, enabling before/after visual verification in a single headless capture.
- **Input trace (`HALO3_KBM_TRACE=1`):** Prints `input: controller 0 actions: keyboard {} controller {...}` state transitions to stderr.

---

## 2. Headless `HALO3_INPUT_SCRIPT` Main Menu Navigation Proof

### A. Before / After-Down / Campaign Lobby Capture (`27000:down:80,29500:space:100`, 42 s)

- **Configuration:** `HALO3_HEADLESS=1`, `HALO3_RENDERER=metal`, `HALO3_VULKAN=1`, `HALO3_SKIP_INTRO=1`, `HALO3_KBM_TRACE=1`, `HALO3_DUMP_EVERY=5`, `HALO3_INPUT_SCRIPT="27000:down:80,29500:space:100"`.
- **Exit & Frame Counts:** `SIGTERM_EXIT=clean`, `COMPLETE_FRAMES=40` (`frame_0000.ppm`..`frame_0195.ppm`, `0` truncated), `NONZERO_FRAMES=39/40`.
- **Trace Log (`boot.log`):**
  - `input: controller 0 actions: keyboard {} controller {20} preset: ...` (D-Pad Down)
  - `input: controller 0 actions: keyboard {} controller {jump accept skip_cinematic} preset: ...` (Xbox A via `space`)
  - `port: life cycle: none -> pre-game lobby`
  - `0` errors (`called inside render pass: 0`, `XPC_ERROR: 0`, `SIGILL: 0`, `SIGSEGV: 0`).
- **Visual Frame Verification (converted to PNG via `sips -s format png` and inspected):**
  1. **Before input (`frame_0080.png`, `frame_0120.png`):** Main Menu rendered with `START SOLO GAME` highlighted in orange.
  2. **After `27000:down:80` (`frame_0170.png`, `frame_0190.png`):** Highlight bar moved 1 step down to `CAMPAIGN` (`frame_0085.ppm`–`frame_0090.ppm` showed ~8% transition delta).
  3. **After `29500:space:100` (`frame_0195.png`):** Transitioned (`38.7%` frame jump; `UI_PANEL_DELTA=77.27%` vs `frame_0050`) into **`CAMPAIGN LOBBY`** (`NETWORK: LOCAL`, `MISSION: ARRIVAL`, `DIFFICULTY: HEROIC`, `START GAME`, `Campaign Options`, `Player 1`).

### B. Automated Verification Harness (`tests/run_menu_nav_c8.sh`)

- Runs `build/halo3` headlessly with `HALO3_SKIP_INTRO=1`, `HALO3_KBM_TRACE=1`, and `HALO3_INPUT_SCRIPT="18000:down:80,20000:space:100"` (or `--analyze-only` on an existing capture directory).
- Parses all complete P6 `.ppm` files, computes left-panel (`x < 520`) and full-frame pixel deltas against an early settled nonzero baseline frame, and asserts:
  1. Both D-Pad (`20|21|22|23`) and `accept` scripted controller transitions appear in `boot.log`.
  2. Either `port: life cycle: none -> pre-game lobby` occurred or `UI_PANEL_DELTA >= 10%`.
  3. Zero fatal log hits (`called inside render pass`, `XPC_ERROR`, `SIGILL`, `SIGSEGV`).
- **Observed Pass Results:**
  - `21500:down:80,23500:space:100` (`38s` run, `89` complete frames, `87/89` nonzero): `BASELINE_FRAME=frame_0020.ppm`, `FINAL_FRAME=frame_0440.ppm`, `UI_PANEL_DELTA=61.27%`, `FULL_FRAME_DELTA=54.41%`, `MAX_STEP_UI_DELTA=50.88% (frame_0075.ppm -> frame_0085.ppm)`, `LOG_TRACE dpad=1 accept=1 lobby=1`, `PASS`.
  - Default `42s` run (`18000:down:80,20000:space:100`): `SIGTERM_EXIT=clean`, `COMPLETE_FRAMES=113 (truncated=0)`, `NONZERO_FRAMES=112/113`, `BASELINE_FRAME=frame_0020.ppm`, `FINAL_FRAME=frame_0560.ppm`, `LOG_TRACE dpad=1 accept=1 lobby=1 fatal=0`, `PASS`.

> [!NOTE]
> **Observed Main Menu Behavior:**
> 1. Halo 3 persists the last selected main-menu item / lobby in `$HOME/Library/Application Support/halo3/cache0/preferences.dat`, so repeat runs advance from the previously entered item (e.g., `CAMPAIGN` → `MATCHMAKING LOBBY`) while still exercising `down` + `space` → `pre-game lobby`.
> 2. Avoid overriding `HOME` to an empty temporary directory during short captures, as initializing the ~2 GB `cache0`/`cache1` partitions adds ~20 s before frame 0 renders.
> 3. Sitting idle on `mainmenu.map` past ~frame 95 without entering a lobby hit `port: signal SIGSEGV at address 0x0000000000000030` in late-input runs (`30000:down:80`, `27000:down:80` / `21500:down:80` when startup ran longer); firing `18000:down:80,20000:space:100` transitions into the lobby before frame ~95 and runs cleanly (`113` dumped frames through `frame_0560.ppm`, `0` crashes).

---

## 3. Non-Headless Window Smoke Test (`HALO3_HEADLESS=0`, `HALO3_WINDOW=1`)

Tested a 6-second non-headless launch against `/Users/ibm/projects/halo3/halo-3-macos/build/halo3` (with an isolated `HOME` to avoid `console.lock` contention):

- **Command:**
  `HOME="$PWD/build/tmp_home_c8" HALO3_HEADLESS=0 HALO3_WINDOW=1 HALO3_RENDERER=metal HALO3_VULKAN=1 HALO3_DISC=... HALO3_SHADER_PACK=... HALO3_SHADER_PACK_MSL=... HALO3_SKIP_INTRO=1 build/halo3` (`sleep 6`, `kill -TERM`, 3 s poll, `kill -KILL` fallback).
- **Result:** **`ALIVE_AT_6S=yes`**, **`KILL_MODE=forced_kill`**
- **Captured Window Log:**
  ```
  port: config: scripted or headless launch (HALO3_WINDOW set, or no display): no halo3.ini
  port: entering main()
  port: rasterizer: rendering at 1152x640 (native)
  metal: precompiled 11/11 helper compute pipelines
  metal: AMD Radeon Pro 5300M (Metal 3.0, discrete, argbuf tier 2, BDA=1, BC=1, D24S8=1)
  metal: no geometry shaders: rectangle lists are skipped with the Xenos shader pack
  metal: no tessellation shaders: tessellated water is skipped with the Xenos shader pack
  metal: up on AMD Radeon Pro 5300M (Metal 3.0), Xenos shader pack (version 3, ABI 5) 1115 translated shaders / 602 modules, back buffer 1152x640, window 1152x640
  port: console: new MAC address, kept in console.txt: e6:90:8e:c3:13:44
  port: audio: output sdl3, stereo at 48000 Hz
  ```
- **Findings:**
  1. **SDL3 Cocoa `CAMetalLayer` window & Metal swapchain creation succeeded** in this macOS session (`port_window_open()` and `gpu_surface_create()` / `create_swapchain()` succeeded with `, window 1152x640`, and neither `"window: cannot open SDL3 Metal window"` nor `"window surface creation failed"` occurred).
  2. **`SIGTERM` behavior (`forced_kill`):** Expected per `port/sdk/runtime/entry_darwin.c` lines `87–93`. When `HALO3_HEADLESS=0` and `HALO3_WINDOW=1`, `port_window_disabled_env()` returns `0`, so `SDL_HINT_NO_SIGNAL_HANDLERS` is left unset and SDL3 converts `SIGTERM` into an `SDL_EVENT_QUIT` event. During early startup/shader load before the main loop drains window events, `SIGTERM` does not exit within 3 s, requiring the `SIGKILL` fallback.

---

## 4. Darwin Regression Checks

- `bash tests/check_darwin_all_compile.sh`: **PASS** (`compiled 27 Darwin SDK C files with -Wall -Wextra -Werror`)
- `bash tests/run_darwin_c2_tests.sh`: **PASS** (`ALL DARWIN C2 TESTS PASSED`)
- `bash tests/run_menu_nav_c8.sh` (against shared `halo-3-macos` binary & assets): **PASS**
