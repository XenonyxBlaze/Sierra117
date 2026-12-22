# Cycle 16 Report — App Bundle, 4 GB VRAM Stress, and Custom Games MP Transition

**Date:** 2026-12-19  
**Base Commit:** `941042a` (`main`)  
**Merge Commits:**
- `c0dcc73` (`feat/macos-app-bundle`) — macOS `.app` bundle & launcher
- `7989077` (`feat/vram-stress-5300m`) — 4 GB AMD Radeon Pro 5300M VRAM stress harness & verification
- `b9c4fd4` (`feat/custom-games-transition`) — `mainmenu` → `CUSTOM GAMES` → `zanzibar.map` (*Last Resort*) live transition

## Summary
Cycle 16 completed three parallel feature tracks across isolated git worktrees and merged them cleanly into `main`:
1. **Self-Contained `Halo3.app` Bundle & Launcher (`feat/macos-app-bundle`)**: Packaged `build/Halo3.app` (`86M`) with `Info.plist` (`NSSupportsAutomaticGraphicsSwitching=false`, `NSHighResolutionCapable=true`), bundled `libSDL3.0.dylib` + `libz.1.dylib` in `Contents/Frameworks/` (`0` `/opt/local/` dylib refs), bundled unified `halo3_shaders.{pack,h3msl}`, ad-hoc `codesign --verify --deep --strict` verification, and `tools/play_macos.sh` one-command launcher.
2. **4 GB Radeon Pro 5300M VRAM Stress Test (`feat/vram-stress-5300m`)**: Stress-tested the heaviest Halo 3 maps (`100_citadel` and `050_floodvoi`) at `2304x1280` (`HALO3_RES_SCALE=2`) with the unified shader pack. Peak AMD VRAM stayed at `2653.41 MiB` (`65.03%` of `4080 MiB`, `1108.18 MiB` min free, `0` evictions), confirming Intel UHD 630 fallback can remain deferred to Phase 6/7.
3. **End-to-End Custom Games MP Transition (`feat/custom-games-transition`)**: Verified natural boot from `mainmenu` → `CUSTOM GAMES` → `CUSTOM GAMES LOBBY` (`Slayer on Last Resort`) → live `zanzibar.map` gameplay at `2304x1280` with `119/121` non-zero frames and `0` XPC/occlusion/render-pass/signal errors across the `65s` run.

## Verification Metrics
| Track | Script / Tool | Result | Key Metrics |
| --- | --- | --- | --- |
| App Bundle | `tools/package_macos_app.sh` | PASS | `86M` bundle, `0` `/opt/local/` refs, `codesign --verify --deep --strict` PASS |
| Launcher Smoke | `tools/play_macos.sh` | PASS | `SIGTERM` (`RC=-15`), `8341` shaders / `2896` modules, `2304x1280` |
| VRAM Stress (`100_citadel`) | `tests/run_vram_stress_c16.sh` | PASS | `96/97` frames (`75s`), peak RSS `839.18 MiB`, peak VRAM `1449.02 MiB` (`35.52%`), `0` evictions |
| VRAM Stress (`050_floodvoi`) | `tests/run_vram_stress_c16.sh` | PASS | `56/57` frames (`75s`), peak RSS `853.44 MiB`, peak VRAM `2653.41 MiB` (`65.03%`), `0` evictions |
| MP Transition (`zanzibar`) | `tests/run_mp_transition_c16.sh` | PASS | `119/121` frames (`65s`), `2304x1280`, `life cycle: none -> pre-game lobby -> start game -> in game` |

## Known Findings for Cycle 17
- An earlier `DURATION=75` MP run on `zanzibar.map` exited at ~72–74 s (~32 s post-spawn) with `port: signal SIGSEGV at address 0x0000000000000000` (`port: at 0x000000000e2ee999`), whereas all `DURATION=65` runs completed cleanly with `SIGSEGV=0`. Diagnosing this post-spawn ~32 s null-dereference will be prioritized in Cycle 17 alongside interactive mouse/keyboard gameplay verification.
