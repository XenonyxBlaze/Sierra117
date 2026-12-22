# R4 Interactive KB/Mouse & Audio Verification — Cycle 17 (`feat/interactive-kb-mouse-playtest`)

**Date:** 2026-12-19  
**Worktree / Branch:** `worktrees/interactive-kb-mouse-playtest` (`feat/interactive-kb-mouse-playtest`)  
**Automated Harness:** [`tests/run_kb_mouse_audio_c17.sh`](../tests/run_kb_mouse_audio_c17.sh)  
**Shared Binary & Assets Tested (Read-Only):** `/Users/ibm/projects/halo3/halo-3-macos/build/halo3`, `local/disc`, `build/shader-sweep-all/halo3_shaders.{pack,h3msl}`  
**Isolated Test Home:** `/Users/ibm/projects/halo3/halo-3-macos/build/tmp_c17_kbmouse_home` (`HALO3_METAL_ARCHIVE="$HOME/kbmouse.metallib"`)

---

## 1. Executive Summary

- **Interactive KB/Mouse Wiring Audit & Live Playtest (`PASS`):** Audited `port/sdk/runtime/sdl3_window_darwin.c`, `port/sdk/runtime/sdl3_window_darwin.h`, `port/sdk/runtime/window_darwin.c`, `port/sdk/runtime/input_darwin.c`, and upstream `halo-3-reloaded` input/guest files (`port_input.h`, `kbm_bindings.h`, `kbm_bindings.c`, `kbm_context.c`, `keyboard_mouse.c`, `xam.c`, `input_abstraction.cpp`). Verified `SDL_SetWindowRelativeMouseMode` focus/guide capture, raw mouse look scaling (`0.022°/count`), and `WASD` / action / UI bindings in a live `2304x1280` `mainmenu -> CUSTOM GAMES -> zanzibar.map` playtest (`54.62%` pre-look vs. post-look frame delta, `65.96%` post-look vs. pause-menu delta, all `11/11` KBM trace checks passing, `0` XPC/signal errors, `SIGTERM_EXIT=clean`).
- **CoreAudio / SDL3 Audio & Bink Sync Audit & Probe (`PASS`):** Audited `port/sdk/audio/audio_darwin.c` *(located under `port/sdk/audio/`, not `port/sdk/runtime/`)* alongside `audio_output.c`, `xaudio_engine.cpp`, `bink_read.cpp`, `bink_xaudio.cpp`, and `bink_xaudio_voice.cpp`. Verified both the headless `null` sink (`48000 Hz` wall-clock paced) and a live non-headless `HALO3_HEADLESS=0 HALO3_WINDOW=1` probe (`port: audio: output sdl3, stereo at 48000 Hz`, `audio: bus ... v=0 ... peak=-10.1 rms=-28.1`, `bink: open d:\bink\intro_60.bik ... tracks 3 sounds 3`, `bink: sound started at 577 ms`, `drop-outs 0`, `SIGTERM_EXIT=clean`).

---

## 2. Source Code Audit Findings

### 2.1 Windowing, Focus Grab/Release & Mouse Look Path
1. **Main-Thread Cocoa / SDL3 Lifecycle (`port/sdk/runtime/sdl3_window_darwin.c`, `sdl3_window_darwin.h`):**
   - `sdl3_window_create_internal()` and `port_sdl3_window_poll()` dispatch synchronously to the AppKit main thread via `sdl3_run_on_main_sync()` (`dispatch_sync_f(dispatch_get_main_queue(), ...)` when off-main).
   - `SDL_WINDOW_METAL | SDL_WINDOW_HIGH_PIXEL_DENSITY` configures the `CAMetalLayer` backing scale (`2.0` on Retina, giving `1152x640` logical window vs. `2304x1280` drawable pixels at `HALO3_RES_SCALE=2`). `sdl3_refresh_extent()` tracks both `logical_width/height` (matching SDL mouse coordinates) and pixel `width/height`.
   - `SDL_EVENT_WINDOW_FOCUS_GAINED` / `SDL_EVENT_WINDOW_FOCUS_LOST` atomically update `win->focused` before invoking `win->event_cb` (`darwin_on_sdl_event` in `window_darwin.c`).
2. **Relative Mouse Mode & Cursor Grab/Release (`port/sdk/runtime/window_darwin.c`):**
   - `darwin_sync_cursor_and_text()` (`lines 181–207`) computes `want_capture = focused && !g_dw.guide && port_input_mouse_capture()`. In `keyboard_mouse.c:374`, `port_input_mouse_capture()` is true whenever `!g_ui_cursor && !guide_showing() && !port_xam_ui_showing() && (HALO3_MOUSE_CAPTURE=1 || port_input_mouse_raw())` (and `raw_mouse` defaults to `1`).
   - Whenever `want_capture != g_dw.capture_applied`, `darwin_cursor_text_on_main()` executes on the main thread and calls `SDL_SetWindowRelativeMouseMode(ctx->sdl_win, ctx->capture != 0)`.
   - On `SDL_EVENT_WINDOW_FOCUS_LOST` (`lines 483–486`), `darwin_release_all_inputs()` calls `port_input_release_all()`, clears `keys_down`/`keys_held_over`/fractional accumulators, notifies the Guide, and calls `darwin_sync_cursor_and_text()` which immediately releases relative mouse mode (`capture = 0`).
   - On `SDL_EVENT_WINDOW_FOCUS_GAINED` or mouse-down while focused outside the Guide/menus, `darwin_sync_cursor_and_text()` re-engages relative mouse mode (`capture = 1`).
3. **Raw Mouse Delta Scaling & Guest Injection (`window_darwin.c` → `keyboard_mouse.c` → `input_abstraction.cpp`):**
   - `SDL_EVENT_MOUSE_MOTION` (`window_darwin.c:380–414`) ignores `SDL_TOUCH_MOUSEID` and unfocused events, updates `port_input_mouse_position(mx, my, lw, lh)` for UI menus/Guide, and extracts `ev->motion.xrel` / `ev->motion.yrel`:
     - When `port_input_mouse_raw()` is active (default), it calls `port_input_mouse_raw_motion(dx, dy)`, which accumulates counts in fixed-point `1/256` units (`PORT_RAW_MOUSE_FRACTION = 256.0`, retaining fractional remainder in `g_raw_residual_x/y` with zero drift).
     - When `raw_mouse` is disabled, `window_darwin.c` accumulates fractional deltas in `g_dw.motion_frac_x/y` and calls `port_input_mouse_motion(ix, iy)`, which maps to right-stick deflection (`HALO3_MOUSE_SENSITIVITY`, default `900` stick units/pixel) in `port_input_kbm_state::look_x/look_y`.
   - In `keyboard_mouse.c:473–524`, `port_input_mouse_look()` drains `g_raw_dx/y` (or falls back to `g_mouse_dx/y` when `g_raw_source == 0`, which is the path exercised by `HALO3_INPUT_SCRIPT` `mouse=<dx>x<dy>` entries), drops mouse motion if `stick_looking != 0`, applies `mouse_look_scale()` (base `mouse_sensitivity`, optional `mouse_acceleration`, `mouse_zoom_sensitivity` when scoped, `mouse_vehicle_sensitivity` in vehicles), and converts counts to radians at **`0.022°/count`** (`scale * 0.022f * 0.017453292f`), applying `invert_mouse_y`.
   - `tu/blamlibxbox/input_abstraction.cpp:562–574` calls `port_input_mouse_look()`, sets `g_camera_mouse.{yaw, pitch}`, `g_camera_mouse_moved = true`, and `input->raw_look = true`, while `player_control.cpp:1294` disables controller aim-assist magnetism when `port_input_mouse_aiming()` is true.

### 2.2 Keyboard & Mouse Bindings Table & Guest Wiring Audit
- **Host → Guest Routing:**
  - `window_darwin.c:54–101` (`key_of_sdl_scancode`) translates macOS `SDL_Scancode` values to `enum e_port_key`, and `SDL_EVENT_MOUSE_BUTTON_*` translates `SDL_BUTTON_LEFT/MIDDLE/RIGHT/X1/X2` to `e_port_mouse_button` (`k_port_mouse_left..5`).
  - `keyboard_mouse.c` builds `g_layout[PORT_KBM_CODE_COUNT]` via `port_kbm_build_layout(role, weapon_context, &g_bindings, ...)` (`kbm_context.c`):
    - **Gameplay (`role` = `k_kbm_gameplay` / `vehicle` / `forge_player`):** Actions flow through `port_input_keyboard_actions(0, &keys)` (`port_input_kbm_state::down`, `hold`, `move_x`, `move_y`) into `input_abstraction_update_keyboard()` (`input_abstraction.cpp:379–381`) and `input->throttle` (`lines 525–529`), independent of the controller button preset.
    - **UI / Menus / Pause / Scoreboard (`XINPUT_STATE`):** `PORT_KBM_ROLE_CONTROLLER` entries (`Scoreboard` → `PORT_XINPUT_BACK`, `Pause` → `PORT_XINPUT_START`) and menu navigation bindings (`fixed[]` in `kbm_context.c`) are written into `out->buttons` by `port_input_keyboard_state()` and merged with any hardware gamepad in `xam.c:607–627` (`XamInputGetState`).

| Requested Control | Default KBM Binding (`kbm_bindings.h` `modern` / `classic`) | Guest Action / `XINPUT_STATE` Target | Audit Notes (`kbm_bindings.h` vs. `k_script_layout[]`) |
|---|---|---|---|
| **Mouse Look** | Raw pointer `xrel`/`yrel` (`mouse=<dx>x<dy>`) | `s_game_input_state::raw_look` + `g_camera_mouse.{yaw,pitch}` | `0.022°/count` at `1.0` sens; `SDL_SetWindowRelativeMouseMode` enabled when focused & not in UI/Guide |
| **`W` / `A` / `S` / `D`** | `w`, `a`, `s`, `d` (`MOVE_FORWARD/LEFT/BACK/RIGHT`) | `move_x`, `move_y` → `input->throttle.{i,j}` (play); `PORT_XINPUT_DPAD_*` (menus) | Verified in `kbm_bindings.h:89–92`, `kbm_context.c:43–50` |
| **`Space`** | `space` (`JUMP`) | `PORT_HALO_JUMP \| ACCEPT \| SKIP_CINEMATIC \| RISE` (play); `PORT_XINPUT_A` (menus) | Verified (`kbm_bindings.c:150–152`) |
| **`Ctrl` / `C` (Crouch)** | `lctrl` (`CROUCH`); *`c` unbound in KBM gameplay* | `PORT_HALO_CROUCH \| DESCEND` | **Audit note:** `kbm_bindings.h:94` binds `lctrl` (`ctrl`/`control` alias) for `CROUCH` in both Modern and Classic presets; `c` is only bound to `PORT_XINPUT_LEFT_THUMB` in gamepad-script `k_script_layout[]` (`keyboard_mouse.c:857`) and `PORT_XINPUT_Y` in Theater (`kbm_context.c:78`) |
| **`R` (Reload)** | `r` (`RELOAD`) | `PORT_HALO_ACTION_RELOAD` (`PORT_KBM_ROLE_TAP`) | Tap-only role so `R` reloads without triggering hold-to-enter-vehicle (`e` = `ACTION`) |
| **`LMB` (Fire)** | `mouse_left` (`FIRE`) | `PORT_HALO_FIRE` | Also drives `PORT_XINPUT_A` in Forge edit/monitor (`kbm_context.c:53`) |
| **`RMB` / `G` (Grenade)** | Modern: `g`=`THROW_GRENADE`, `mouse_right`=`ZOOM` / `FIRE_LEFT`; Classic: `mouse_right`=`THROW_GRENADE`, `g`=`SWITCH_GRENADE` | `PORT_HALO_THROW_GRENADE` / `PORT_HALO_ZOOM` / `PORT_HALO_FIRE_LEFT` | **Audit note:** Default preset is `MCC Modern` (`g` throws grenade, `RMB` zooms or fires left dual-wield weapon); switching to `MCC Classic` puts `THROW_GRENADE` on `RMB` |
| **`F` / `V` (Melee)** | `f`=`MELEE`, `v`=`FLASHLIGHT` | `PORT_HALO_MELEE \| MELEE_FIRE \| CANCEL` (`f`); `PORT_HALO_FLASHLIGHT` (`v`) | **Audit note:** In KBM presets `f` is Melee and `v` is Flashlight (`kbm_bindings.h:98,105`); both `f` and `v` map to `PORT_XINPUT_RIGHT_SHOULDER` only in gamepad-script `k_script_layout[]` (`keyboard_mouse.c:855–856`) |
| **`Tab` (Scoreboard)** | `tab` (`SCOREBOARD`) | `PORT_XINPUT_BACK` (`0x0020`, `PORT_KBM_ROLE_CONTROLLER`) | Verified (`kbm_bindings.c:181`, `boot.log` `controller buttons 0x20`) |
| **`Esc` (Pause)** | `escape` (`PAUSE`, fixed) | `PORT_XINPUT_START` (`0x0010` in play/main_menu), `PORT_XINPUT_B` (in menus/guide) | Cannot be rebound (`port_kbm_action_fixed`); verified `kbm: play -> kbm: menus` |

### 2.3 Gamepad / GIP Driver (`port/sdk/runtime/input_darwin.c`)
- Headless-safe via `input_headless()` (`HALO3_HEADLESS=1` short-circuits `ensure_sdl_gamepad()` and `gip_attach_vjoy_locked()`).
- Supports standard SDL3 gamepads plus dynamic `dlopen("libusb-1.0.dylib")` Xbox GIP USB interface scanning (`0xff / 0x47 / 0xd0`), background USB reader thread (`gip_reader_thread`), rumble (`GIP_CMD_RUMBLE`), and SDL3 Virtual Joystick bridging (`SDL_AttachVirtualJoystick`).

### 2.4 Audio Output (`port/sdk/audio/audio_darwin.c`) & Bink A/V Sync
1. **Headless vs. Non-Headless Path (`port/sdk/audio/audio_darwin.c:167–307`):**
   - `audio_headless_muted()` returns `1` only when `HALO3_HEADLESS=1` and `HALO3_AUDIO != 1`, selecting the `"null"` sink (`null_write` paces `48000 Hz` consumption against `CLOCK_MONOTONIC`).
   - When `HALO3_HEADLESS` is unset or `0` (or `HALO3_AUDIO=1`), `open_sdl()` calls `SDL_InitSubSystem(SDL_INIT_AUDIO)` (CoreAudio on macOS), opens `SDL_OpenAudioDeviceStream(SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec, 0, 0)` with `SDL_AUDIO_F32` at `48000 Hz` (`2` or `6` channels), calls `SDL_ResumeAudioStreamDevice()`, and paces `sdl_write()` to `~60 ms` queued bytes (`target_queued_bytes = 48000 * 60 / 1000 * frame_bytes`).
   - `audio_output.c` maintains a `4096`-frame (`85.3 ms`) lock-free SPSC ring drained by `drain_main()` with `QOS_CLASS_USER_INTERACTIVE` boost (`port_audio_thread_boost`).
2. **Bink Video/Audio Sync (`bink_read.cpp`, `bink_xaudio.cpp`, `bink_xaudio_voice.cpp`):**
   - `BinkOpen()` creates per-track `bink_audio` decoders and opens `IXAudioSourceVoice` looping `0.6 s` PCM rings via `bink_xaudio_voice_create()` (`16-bit`/`8-bit` PCM), registering `bink_sound_callback` on `RADCB_allocate_handler`.
   - `start_streaming()` submits the full looping ring buffer, starts the XAudio voice, and waits up to `1 s` for the play cursor to advance past one `50 ms` chunk before setting `b->sound_started = 1` and `b->sound_start_time`.
   - `BinkWait()` anchors video frame presentation against `bink->playback_start = b->sound_start_time`, keeping video frames synchronized to the audio clock.

---

## 3. Automated Verification Results (`tests/run_kb_mouse_audio_c17.sh`)

Executed from `/Users/ibm/projects/halo3/halo-3-macos` against prebuilt `./build/halo3`, `local/disc`, auto-discovered `./build/shader-sweep-all/halo3_shaders.{pack,h3msl}`, isolated `HOME="/Users/ibm/projects/halo3/halo-3-macos/build/tmp_c17_kbmouse_home"`, and `HALO3_METAL_ARCHIVE="$HOME/kbmouse.metallib"`:

### 3.1 Phase 1 — Non-Headless CoreAudio/SDL3 & Bink Sync Probe (`12s`, `HALO3_HEADLESS=0`, `HALO3_WINDOW=1`, `HALO3_SKIP_INTRO=0`)
| Metric / Check | Observed Output | Status |
|---|---|---|
| Window & Backbuffer | `window 1152x640`, `back buffer 1152x640 rendered at 2x (2304x1280)` | **PASS** |
| CoreAudio / SDL3 Audio Device | `port: audio: output sdl3, stereo at 48000 Hz` | **PASS** |
| XAudio Engine & Master Bus | `audio: start 0..149 v=151,153,154,155`; `audio: bus 9968 v=0 stage=-1 ch=6 fx=0 peak=-10.1 rms=-28.1` | **PASS** |
| Bink Open & Audio Sync | `bink: open d:\bink\intro_60.bik 1280x960 BIKi frames 750 rate 2997/100 tracks 3 sounds 3`; `bink: sound started at 577 ms, frame 2, 3 tracks`; `drop-outs 0` through `frame 241` | **PASS** |
| Error / Signal Counts | `XPC_ERROR=0`, `SIGILL=0`, `SIGSEGV=0`, `SIGABRT=0`, `NSInternalInconsistencyException=0`, `PROBE_SIGTERM_EXIT=clean` | **PASS** |

### 3.2 Phase 2 — Headless `2304x1280` `zanzibar.map` KB/Mouse Playtest (`65s`, `RES_SCALE=2`)
| Metric / Check | Observed Output (`build/frames_c17_kbmouse/summary.json`) | Status |
|---|---|---|
| Frames & Resolution | `COMPLETE_FRAMES=84` (`truncated=0`), `NONZERO_FRAMES=82/84`, `RENDERED_RES=2304x1280` (`RES_VERIFIED=1`) | **PASS** |
| Spawn & Camera/Move Delta | `SPAWN_FRAME=frame_0640.ppm`, `PRE_LOOK_FRAME=frame_0660.ppm`, `POST_LOOK_FRAME=frame_0710.ppm`, **`PRE_VS_POST_LOOK_DELTA=54.62%`** | **PASS** |
| Pause Menu Delta | `FINAL_FRAME=frame_0830.ppm`, **`POST_VS_FINAL_DELTA=65.96%`** | **PASS** |
| KBM Trace (`HALO3_KBM_TRACE=1`) | `play_context`, `jump` (`space`), `crouch` (`lctrl`), `fire` (`mouse_left`), `reload` (`r`), `grenade` (`g`), `melee` (`f`), `zoom` (`mouse_right`), `flashlight` (`v`), `scoreboard_tab` (`0x20`), `pause_esc` (`0x10`) — **11/11** verified | **PASS** |
| Headless Null-Sink & XAudio | `port: audio: output null, stereo at 48000 Hz`, `audio: start` & `audio: bus` active | **PASS** |
| Error / Signal Counts & Exit | `XPC_ERROR=0`, `occlusion=0`, `SIGILL=0`, `SIGSEGV=0`, `SIGABRT=0`, `called inside render pass=0`, `UNIMPL=0`, `SIGTERM_EXIT=clean` | **PASS** |

### 3.3 Darwin SDK Compile & Unit Regression Checks
- `bash tests/check_darwin_all_compile.sh`: **PASS** (`compiled 27 Darwin SDK C files with -Wall -Wextra -Werror`)
- `bash tests/run_darwin_c2_tests.sh`: **PASS** (`ALL DARWIN C2 TESTS PASSED`, including `audio_darwin` & `sdl3_window_darwin`)
- `bash tests/run_libusb_xinput_test.sh`: **PASS** (`ALL LIBUSB XINPUT TESTS PASSED`)

---

## 4. Visual Screenshot Inspection (`2304x1280`)

Converted PPM captures to PNG via `sips -s format png` in `/Users/ibm/.gemini/antigravity/brain/28d31db3-f125-4e03-b15f-c2e5f55b2978/scratch/` and inspected with `read_file`:

1. **Cold-Archive Run (`frame_0820` → `frame_0870` → `frame_1040`):**
   - `c17_pre_look_0820.png`: Initial `zanzibar.map` (*Last Resort*) spawn facing the rotating turbine wheel and catwalk grating, Battle Rifle wall pickup on the left, `32/64` Assault Rifle, `2` frag grenades, `25m` motion tracker.
   - `c17_post_look_0870.png` (**`63.92%` pixel delta**): After `+2400x-250` raw mouse look (`~52.8°` yaw right, `~5.5°` pitch up) and `w:900` forward movement, the camera clearly rotated right toward the sunlit concrete sea-wall, stairs, and side doorway.
   - `c17_pause_1040.png`: After `escape:150`, crisp `2304x1280` In-Game Pause Menu (`GAME` / `SETTINGS`, `END GAME`, Last Resort thumbnail).
2. **Warm-Archive Final Run (`frame_0640` → `frame_0660` → `frame_0710`, `54.62%` delta):**
   - `c17_spawn_0640.png`: Alley spawn facing the concrete stairs and sea-wall (`32/64` AR, `2` frags).
   - `c17_pre_look_0660.png`: Spartan mid-reload (`r:120`) advancing toward the sea-wall (`w:900`).
   - `c17_post_look_0710.png`: Rotated and pressed right against the concrete wall with the Mark VI HUD visor (`MARK VI BIOS S43.3949782.01`) rendered cleanly at `2304x1280`.
