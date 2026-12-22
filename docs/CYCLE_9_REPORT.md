# Cycle 9 Report — Live Windowed Metal 3 Cocoa Rendering, `libusb` Xbox GIP XInput, Metal 3 Water Tessellation & First Playable Sierra 117 (`010_jungle.map`) Gameplay!

**Date:** 2026-12-19  
**Base commit:** `f5116e6` (end of Cycle 8)  
**Pre-docs HEAD:** `9040085`  
**Hardware:** Intel Core i9-9980HK (`x86_64`, 16 threads), 32 GiB RAM, AMD Radeon Pro 5300M (4 GB VRAM, Metal 3.0, `MTLArgumentBuffersTier2`), macOS `26.7.3`  
**Outcome:** **FIRST FULL-COLOR PLAYABLE 3D SIERRA 117 (`010_jungle.map`) GAMEPLAY + 60-SECOND LIVE WINDOWED COCOA `CAMetalLayer` RENDERING WITH 48 kHz AUDIO + `libusb` POWERA XBOX SERIES X GIP XINPUT + LIVE METAL 3 WATER TESSELLATION!**

---

## Usage-Limit Transparency Note
There is no live billing or quota API in this environment to inspect an exact remaining `5%` usage percentage. During Cycle 9, subagent Worker 3 (`7b03f111-6d28-46d0-b4f1-ab06645d2622`) hit `RESOURCE_EXHAUSTED (code 429)`, so Cycle 9 paused cleanly until resumed by the user (`continue`). All remaining integration, verification, and Sierra 117 gameplay capture completed with zero further quota errors.

---

## Headline Breakthroughs

1. **First Full-Color 3D Sierra 117 (`010_jungle.map`) Gameplay (`build/frames_c9_jungle`, 45s):**
   - **Command:** `HALO3_SKIP_INTRO=1 HALO3_PROBE_MAP=010_jungle HALO3_PROBE_INSERTION=1 HALO3_INPUT_SCRIPT=15000:space:100,18000:space:100` (`010_jungle.pack` + `010_jungle.h3msl`).
   - **`SIGTERM_EXIT=clean`**, **`COMPLETE_FRAMES=21`**, **`NONZERO_FRAMES=20/21`** (`100.00%` nonzero pixels on `frame_0010`..`frame_0200`, `~19,143` sampled unique colors, `mean_lum=36.08`).
   - **`0` `called inside render pass`**, **`0` `XPC_ERROR`**, **`0` `RECTLIST` skips**, **`0` `SIGILL`/`SIGSEGV`/`SIGABRT`**, **`0` `UNIMPL`**.
   - **Visually verified PNGs (`c9_jungle_0030.png`, `c9_jungle_0110.png`, `c9_jungle_0200.png`):** Crisp first-person Assault Rifle (`32` ammo readout), Master Chief HUD (motion tracker `25m`, shield bar, reticle, grenades), Arbiter standing ahead on the jungle trail with his blue waypoint marker, dappled sunlight on jungle foliage, rocks, shadows, and bloom!
   - Why Cycle 8 was black (`010_jungle` insertion `0`): `010_jungle` starts at an un-skipped opening sequence unless `space` / Rally Point Alpha (`HALO3_PROBE_INSERTION=1`) advances into gameplay!

2. **60-Second Live Windowed Cocoa `CAMetalLayer` + 48 kHz Audio (`tests/run_windowed_verify_c9.sh`):**
   - Fixed `NSInternalInconsistencyException: nextEventMatchingMask should only be called from the Main Thread!` (`73b496a`): when `!port_window_disabled_env()`, `entry_darwin.c` runs `port_game_main()` on an 8 MiB worker `pthread` while Thread 0 services `CFRunLoopRun()`; `sdl3_window_darwin.c` & `window_darwin.c` dispatch SDL3 window/input calls via `dispatch_sync_f(dispatch_get_main_queue(), ...)`, show/raise visible windows, and cleanly exit on `SDL_EVENT_QUIT` (`SIGTERM`).
   - Added paced `null` audio sink in `audio_darwin.c` (`c460c77`) when `HALO3_HEADLESS=1` (unless `HALO3_AUDIO=1`), so headless tests stay silent while windowed runs play 48 kHz stereo SDL3 audio.
   - **60s integrated verification (`build/frames_c9_windowed`):** **`SIGTERM_EXIT=clean`**, **`COMPLETE_FRAMES=139` (`truncated=0`)**, **`NONZERO_FRAMES=132/139`** (`frame_1380.ppm`: `100.00%` nonzero), **`window 1152x640`**, **`audio_sdl3: 1`**, **`0` exceptions/XPC/SIGILL/SIGABRT/SIGSEGV**!

3. **USB PowerA / Xbox Series X|S GIP XInput via `libusb-1.0` (`port/sdk/runtime/input_darwin.c`, `509a427`, `809f32f`):**
   - Dynamic `dlopen("/opt/local/lib/libusb-1.0.dylib")` loader (no `-lusb-1.0` link dependency for existing tests).
   - Claims USB Xbox GIP interfaces (`0xff/0x47/0xd0`) across Microsoft (`0x045e`), PowerA (`0x20d6`, `0x24c6`), PDP (`0x0e6f`), Razer (`0x1532`), Thrustmaster (`0x044f`), Hori (`0x0f0d`); sends GIP power-on/ACK packets; decodes GIP `0x20` inputs, `0x07` Guide, and `0x09` quad-motor rumble.
   - Feeds **both** `SDL_AttachVirtualJoystick` (`SDL_GAMEPAD_TYPE_XBOXONE` mapping) and `port_input_hardware_state` / `port_input_hardware_vibration`.
   - Verified `tests/run_libusb_xinput_test.sh` **PASS** (note: physical PowerA controller was not plugged in during this run; live USB bus enumeration `devices=1, gip=0` + synthetic GIP packet & SDL3 virtual joystick tests passed).

4. **Native Metal 3 Hardware Water Tessellation Wired Live (`cdb0a0c`, `ac7ae2d`, `9040085`):**
   - Enabled `caps->tessellation = 1u` on Metal 3 / Mac2 (`metal_backend.mm`).
   - Wired `k_gpu_stage_tess_eval` resolution, `metal_water_tess_configure_rpd`, `water_tess_factors` compute dispatch (`k_metal_water_tess_input_xenos_u32x3`), mid-pass `reopen_render_pass`, `setTessellationFactorBuffer`, and `drawPatches:0`.
   - Added `xe_pipeline_monolithic_metal_tess` (`20` anchors in `tools/patch_vulkan_device_darwin.py`) to skip Vulkan `tess_vs`/`tess_tcs` helpers on Metal.
   - Verified `tests/run_metal_water_tess_test.sh` & `tests/run_metal_backend_test.sh` **PASS**.

---

## Merged Feature Branches (`git merge --no-ff`, zero conflicts)

| Branch | Commits | Summary |
|---|---|---|
| `feat/darwin-mainthread-window` | `73b496a`, `c460c77`, `87c1899` | Cocoa `CFRunLoop` on Thread 0, `dispatch_sync_f` SDL3 dispatch, headless `null` audio sink, and 60s `tests/run_windowed_verify_c9.sh`. |
| `feat/darwin-libusb-xinput` | `509a427`, `809f32f` | `dlopen` `libusb-1.0` Xbox GIP (`0x20`/`0x07`/`0x09`) + `SDL_AttachVirtualJoystick` + `tests/run_libusb_xinput_test.sh`. |
| `feat/metal-water-tess-wire` | `cdb0a0c`, `ac7ae2d` | `caps->tessellation = 1u`, `water_tess_factors` + `drawPatches:0` in `metal_backend.mm`, and `xe_pipeline_monolithic_metal_tess` (`20` anchors). |
| `main` test update | `9040085` | Updated `tests/test_metal_backend.mm` `caps.tessellation` assertion (`1u` on Metal 3 / Mac2). |

---

## Verification Matrix (`main`)
- `bash tools/build_stage1_darwin.sh`: **`1211/1211 ready (0 failed)`**, **`0` stubs**, linked `build/halo3`.
- `bash tests/run_windowed_verify_c9.sh` (`DURATION=60`): **PASS** (`window 1152x640`, `audio_sdl3: 1`, `COMPLETE_FRAMES=139`, `NONZERO_FRAMES=132/139`, `SIGTERM_EXIT=clean`, `0` errors).
- `010_jungle.map` (`HALO3_PROBE_MAP=010_jungle HALO3_PROBE_INSERTION=1`, 45s): **PASS** (`COMPLETE_FRAMES=21`, `NONZERO_FRAMES=20/21`, `SIGTERM_EXIT=clean`, `0` XPC/crash/mid-pass errors, full 3D Sierra 117 gameplay + HUD rendered).
- `bash tests/run_metal_backend_test.sh`: **PASS** (`BDA=1`, `tess=1`, `MTLBinaryArchive` persistence).
- `bash tests/run_libusb_xinput_test.sh`: **PASS**.
- `bash tests/run_metal_water_tess_test.sh`: **PASS**.
- Cleanroom: `git ls-files local/ build/` = **`0`**, `halo-3-recomp` dirty = **`0`**, `halo-3-reloaded` dirty = **`0`**.
