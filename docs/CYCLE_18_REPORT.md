# Cycle 18 Report — Phase 3 Exit Gate (Campaign Smoothness, PSO Pre-Warm & Un-Skipped *Arrival*)

**Date:** 2026-12-21  
**Base Commit:** `1529758` (`main`)  
**Merge Commits:**
- `640c1c8` (`feat/pso-prewarm-no-stutter`) — `MTLBinaryArchive` zero-error flush fix, RPD deduplication, `.dN` delta shards, and pre-warmed `Halo3.app` archive seeding
- `37701c6` (`feat/frame-pacing-av-sync`) — 16 MiB deferred upload staging ring, triple-buffered frame ring (`frames_in_flight = 3`), and Metal GPU timestamps
- `f6a369a` (`feat/arrival-live-cutscene`) — Un-skipped `mainmenu` → `CAMPAIGN LOBBY` → `005_intro` (*Arrival*) live cutscene verification

## Summary
Cycle 18 closed the **Phase 3 Hard Boundary** focused on smooth, playable native **Campaign**:
1. **Zero-Error `MTLBinaryArchive` & Pre-Warmed Campaign PSO Cache (`feat/pso-prewarm-no-stutter`):**
   - Fixed the root cause of `serializeToURL error` (`expecting 'fragment' stage` / `missing 'vertex' stage`): re-serializing a disk-loaded or previously-serialized `MTLBinaryArchive` triggered `com.apple.gpuarchiver` stage-mismatch failures. Replaced with single-shot fresh archive serialization, structural RPD/CPD deduplication, and read-only base + `.dN` delta shard archives (`0` `serializeToURL` errors, `0` failed).
   - Added `tools/prewarm_pso_cache.sh` (`010_jungle`, `005_intro`, `mainmenu` → `14M` + `5.3M` + `3.1M` `.metallib` shards with `0` errors) and updated `tools/package_macos_app.sh` + `entry_darwin.c` to bundle and auto-seed the pre-warmed Campaign PSO cache on first launch.
2. **Frame Pacing & A/V Sync (`feat/frame-pacing-av-sync`):**
   - Replaced synchronous `[cb waitUntilCompleted]` texture/buffer upload stalls in `metal_backend.mm` with a deferred per-frame `upload_cb` + 16 MiB staging ring, and enabled triple-buffering (`frames_in_flight = 3`, `CAMetalLayer.maximumDrawableCount = 3`).
   - Combined `main` verification (`tests/run_av_pacing_c18.sh`, pre-warmed archive) **PASSED**:
     - `intro_60.bik`: `29.70 FPS`, `0` sync stalls, `1,914` batched uploads, `drop-outs=0`.
     - `mainmenu`: `28.09 FPS` steady (`30.0 FPS` steady windows), `0` sync stalls.
     - `010_jungle` (`2304x1280`): `21.03 FPS` steady (`27.3–27.8 FPS` in non-flush windows), `0` XPC/signal errors.
3. **Un-Skipped *Arrival* (`005_intro`) Live Cutscene (`feat/arrival-live-cutscene`):**
   - Verified with `tests/run_arrival_live_c18.sh` (`DURATION=150`, `2304x1280`, no `Space` skip after `START GAME`): visible `CAMPAIGN LOBBY` countdown (`"The game starts in 1 seconds."`), natural progression through `010la_jungle_intro_01` into textured, letterboxed `010la_jungle_intro_02` (`55` cinematic frames, `0` `serializeToURL`/XPC/signal errors).
4. **Updated Packaging:** Repackaged `build/Halo3.app` (`109M`) and `build/Halo3-macOS-x86_64.dmg` (`84M` UDZO, `codesign --verify --deep --strict` PASS, `0` `/opt/local/` dylib refs) with the Cycle 18 binary and pre-warmed Campaign PSO archives.
