# Cycle 20 Report — Phase 4 Exit Gate (11/11 Campaign Maps & Render-Scale Tuning)

**Date:** 2026-12-21  
**Base Commit:** `34dbd79` (`main`)  
**Merge Commits:**
- `feat/campaign-remaining-maps` — Verified remaining 4 Campaign maps (`030_outskirts`, `050_floodvoi`, `110_hc`, `130_epilogue`) at `2304x1280`
- `feat/render-scale-tuning` — Benchmarked `HALO3_RES_SCALE=1/2/3` FPS, GPU time, and 5300M VRAM
- `feat/prewarm-full-campaign` — Verified `Halo3.app` (`109M`) & `Halo3-macOS-x86_64.dmg` (`84M`) signatures & Phase 4 completion

## Summary
1. **Complete 11/11 Campaign Coverage (`feat/campaign-remaining-maps`):**
   - Verified `030_outskirts` (*Tsavo Highway*, `30/31` frames), `050_floodvoi` (*Floodgate*, `23/24` frames), `110_hc` (*Cortana*, `8/18` frames), and `130_epilogue` (*Epilogue*, `39/41` frames) at `2304x1280` with `0` XPC/`SIGSEGV`/`serializeToURL` errors.
   - Combined with Cycles 15/18/19, **all 11/11 Campaign maps** (`005_intro`..`130_epilogue`) are live-verified.
2. **Render-Scale & 4 GB VRAM Benchmark (`feat/render-scale-tuning`):**
   - Benchmarked `010_jungle` (`35s`, pre-warmed PSO archive, `HALO3_FRAME_STATS=60`, `0` errors):
     - `1x` (`1152x640`): `29.89 FPS` steady (`30.1` peak), `25.79 ms` GPU, `1431.8 MiB` VRAM (`35.1%`).
     - `2x` (`2304x1280`, default): `26.85 FPS` steady (`28.2` peak), `35.29 ms` GPU, `1769.6 MiB` VRAM (`43.4%`).
     - `3x` (`3456x1920`): `18.56 FPS` steady (`19.1` peak), `53.91 ms` GPU, `2036.9 MiB` VRAM (`49.9%`).
3. **Phase 4 Exit Gate & Packaging (`feat/prewarm-full-campaign`):**
   - Verified `codesign --verify --deep --strict build/Halo3.app` (`PASS`) and `hdiutil verify build/Halo3-macOS-x86_64.dmg` (`VALID`), closing **Phase 4**.
