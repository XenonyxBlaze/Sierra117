# Cycle 17 Report — Post-Spawn SIGSEGV Fix, KB/Mouse + CoreAudio Playtest, and DMG Distribution

**Date:** 2026-12-19  
**Base Commit:** `3443daa` (`main`)  
**Merge Commits:**
- `855dbbf` (`feat/post-spawn-sigsegv-fix`) — MS-ABI cross-call fix & 90s long-run stability verification
- `2dc7022` (`feat/interactive-kb-mouse-playtest`) — Keyboard/mouse + CoreAudio + Bink sync verification
- `d34b6db` (`feat/dmg-distribution`) — Compressed UDZO `.dmg` packaging & mount verification

## Summary
1. **Post-Spawn ~32s `SIGSEGV` Root Cause & Fix (`feat/post-spawn-sigsegv-fix`):**
   - Diagnosed the `0x0000000000000000` fault in `_port_join_subpath` (`port_storage_data_file` ← `bot_play_log_on` in `mp_bots.cpp:6163`): MS-ABI guest/SDK code passed `host_path` in `%rdx` while SysV `storage.c` read `%rsi` (`NULL`) because `storage.h:31` lacked `PORT_MS_ABI`.
   - Audited all 552 cross-ABI symbols and bridged both `_port_storage_data_file` and `_port_live_user_signed_in` cleanly in `port/sdk/runtime/ms_libc_darwin64.map` + `port/sdk/runtime/port_msabi_darwin.c` (zero edits to sibling repos).
   - Rebuilt `build/halo3` (`1212/1212` ready, `0` stubs) and verified `90s` sustained `2304x1280` gameplay (`51.9s` post-spawn on `zanzibar.map`, `59.8s` post-spawn on `005_intro`) with `SIGSEGV=0` and `SIGTERM_EXIT=clean`.
2. **Interactive Keyboard/Mouse, CoreAudio & Bink Verification (`feat/interactive-kb-mouse-playtest`):**
   - Audited `sdl3_window_darwin.c`, `window_darwin.c`, `keyboard_mouse.c`, `input_abstraction.cpp`, `kbm_bindings.{h,c}`, `port/sdk/audio/audio_darwin.c`, and `bink_{read,xaudio}.cpp`.
   - Verified non-headless CoreAudio output (`port: audio: output sdl3, stereo at 48000 Hz`) and `intro_60.bik` A/V sync (`drop-outs 0`, `3 tracks`) over `12s`.
   - Verified `11/11` keyboard/mouse controls in `zanzibar.map` (`HALO3_KBM_TRACE=1`) with `54.62%` / `63.92%` frame delta on mouse look + `WASD` movement and crisp `2304x1280` pause menu / HUD rendering.
3. **macOS `.dmg` Distribution (`feat/dmg-distribution`):**
   - Added `tools/package_dmg.sh` and rebuilt `build/Halo3.app` (`86M`) + `build/Halo3-macOS-x86_64.dmg` (`72M` / `75,795,414` bytes, UDZO) with the Cycle 17 fixed binary, `/Applications` symlink, and `README_MACOS.txt`.
   - Verified `hdiutil verify` (`VALID`), read-only mount `codesign --verify --deep --strict` (`PASS`), `0` `/opt/local/` dylib refs, and bundled unified shaders (`halo3_shaders.{pack,h3msl}`).

## Verification Metrics
| Track | Script | Result | Key Metrics |
| --- | --- | --- | --- |
| Darwin C2 Unit Tests | `tests/run_darwin_c2_tests.sh` | PASS | `ALL DARWIN C2 TESTS PASSED` |
| Long-Run MP (`zanzibar`) | `tests/run_longrun_c17.sh` | PASS | `90.026s` (`51.906s` post-spawn), `150/151` frames, `SIGSEGV=0` |
| Long-Run Campaign (`005_intro`) | `tests/run_longrun_c17.sh` | PASS | `90.057s` (`59.832s` post-spawn), `89/91` frames, `SIGSEGV=0` |
| CoreAudio + Bink Probe | `tests/run_kb_mouse_audio_c17.sh` | PASS | `sdl3 48000 Hz`, `intro_60.bik` `drop-outs 0`, `XPC_ERROR=0` |
| KB/Mouse Gameplay (`zanzibar`) | `tests/run_kb_mouse_audio_c17.sh` | PASS | `11/11` KBM checks, `54.62%` look delta, `82/84` frames (`2304x1280`) |
| DMG Package & Mount | `tools/package_dmg.sh` | PASS | `72M` UDZO, `hdiutil verify` VALID, mounted `codesign` PASS |
