# Cycle 15 Report — Unified All-23-Maps Shader Pack, Auto-Discovery & End-to-End Campaign Transition!

**Date:** 2026-12-19  
**Base commit:** `e66e680` (end of Cycle 14)  
**Hardware:** Intel Core i9-9980HK (`x86_64`, 16 threads), 32 GiB RAM, AMD Radeon Pro 5300M (4 GB VRAM, Metal 3.0), macOS `26.7.3`  
**Outcome:** **Single unified `64.58 MB` all-23-maps shader pack (`2,872 / 2,872` MSL PASS, `0` failures), bare `./build/halo3` auto-discovery, and live seamless `mainmenu.map` → `CAMPAIGN LOBBY` → `005_intro.map` (*Arrival*) transition verified at `2304x1280`!**

---

## Headline Results

1. **Unified All-23-Maps MSL 3.0 Shader Pack (`tools/build_allmaps_msl_pack.sh`, `docs/R3_UNIFIED_ALLMAPS_C15.md`):**
   - `shaderpack --all --maps-dir local/disc/maps`: extracted `8,341` retail shaders (`vs 309`, `ps 8,032`) across all `25` `.map` files and deduplicated into `2,896` unique SPIR-V modules.
   - `spirv-cross` + `MTLDevice.makeLibrary`: **`2,872 / 2,872` non-geometry MSL 3.0 modules PASS (`0` failed)** (`24` `rect_gs` skipped).
   - Output: `halo3_shaders.pack` (`41.34 MB`) + `halo3_shaders.h3msl` (`23.24 MB`, `44,261` bindings) = **`64.58 MB`** total — saving **`472.04 MB` (`87.97%`)** vs. 23 individual map packs (`536.61 MB`) and eliminating runtime pack reloading across map transitions!

2. **Automatic Disc & Unified Pack Discovery (`entry_darwin.c`, `tests/run_unified_pack_test.sh`):**
   - `port_auto_discover_env()` probes `HALO3_DISC`, `HALO3_SHADER_PACK`, and `HALO3_SHADER_PACK_MSL` (preferring `./build/shader-sweep-all/halo3_shaders.{pack,h3msl}`, then `Application Support/halo3/shaders/`, then `mainmenu.{pack,h3msl}`, with side-by-side `.h3msl` matching for explicit packs).
   - Verified `run_unified_pack_test.sh` **PASS** (`8/8` scenarios), `check_darwin_all_compile.sh` **27/27 PASS**, `run_darwin_c2_tests.sh` **PASS**.

3. **Live End-to-End Campaign Transition (`tests/run_transition_verify_c15.sh`, `docs/R4_TRANSITION_VERIFY_C15.md`):**
   - Natural boot (no `HALO3_PROBE_MAP`, auto-discovered unified pack) at `2304x1280` (`RES_SCALE=2`):
     - `mainmenu.map` → `CAMPAIGN` → `CAMPAIGN LOBBY` (`life cycle: none -> pre-game lobby`, `c15_trans_0450.png`) → `START GAME` (`pre-game lobby -> start game` → `start game -> in game`) → `005_intro.map` (*Arrival* clearing, Sgt. Johnson, Marine Tech w/ red PDA, `"Use RS to look up"`, `c15_trans_0750/0980/1130.png`).
     - **`COMPLETE_FRAMES=114`**, **`NONZERO_FRAMES=112/114`**, **`RENDERED_RES=2304x1280`**, **`FIRST_NONZERO_LATENCY_S=5.492s`**, **`SIGTERM_EXIT=clean`**, **`0` `XPC_ERROR`**, **`0` `occlusion`**, **`0` crashes**.

---

## Merged Feature Branches (`git merge --no-ff`, zero conflicts)
| Branch | Commits | Summary |
|---|---|---|
| `feat/unified-allmaps-pack` | `7d6fd18`, `7bda87e` | `tools/build_allmaps_msl_pack.sh` + `2,872/2,872` unified pack (`64.58 MB`). |
| `feat/darwin-auto-shaderpack` | `b2bafda`, `fa2fe92` | `entry_darwin.c` auto-discovery + `tests/run_unified_pack_test.sh` (`8/8`). |
| `feat/c15-transition-verify` | `d9aed32`, `b486e8a` | `tests/run_transition_verify_c15.sh` + `docs/R4_TRANSITION_VERIFY_C15.md`. |
