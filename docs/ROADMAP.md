# Phased Roadmap to Native Halo 3 Gameplay on macOS

Each phase has concrete deliverables and an objective exit gate before advancing.

---

## Phase 0 — Feasibility Spikes & Toolchain Setup *(Completed)*
**Goal:** Prove the three riskiest platform assumptions on this exact Intel `x86_64` + AMD Radeon Pro 5300M machine before porting any game code.

- **Deliverables:**
  - [x] `spikes/01_msabi_macho_spike.sh` — Multi-TU MS-ABI C++ (virtual tables, inline coalescing, LLP64 `sizeof(long)==4`, static constructor order) → LLVM IR COMDAT strip → Mach-O link with native Darwin C host.
  - [x] `spikes/02_metal_caps_probe.swift` — Full Metal 3 capability & VRAM inventory on Radeon Pro 5300M and Intel UHD 630.
  - [x] `spikes/03_mach_vm_alias_spike.c` — 4 GiB virtual window reservation + 3-view `mach_vm_remap` physical memory aliasing (`0xA0000000`, `0xC0000000`, `0xE0000000 + 0x1000`).
  - [x] Install/verify core Xcode/CMake/Ninja/Python tools and extract retail Halo 3 `.iso` into `local/disc/` (`default.xex` SHA-1 `927a8c49062a55179d84116e33f8a5a0b3db13c1` verified via `tools/xiso.py` + `tools/verify_disc.sh`).
  - [x] Install MacPorts dependencies (`SDL3`, `odin`, `spirv-cross`, `shaderc`, `MoltenVK`, `llvm-22`) and build native `xex2pe`, `datagen`, `stubgen`, `shaderpack`.
- **Exit Gate:** All 3 spikes pass with exit code `0`, and native tools + `SDL3` + `spirv-cross` build & run tests cleanly.

---

## Phase 1 — MS-ABI Mach-O Build System & Linker (`halo3_game` + `stubgen`) *(Complete)*
**Goal:** Compile all 1,097 `tu/*.cpp` units and `port/sdk/*/*.cpp` to Mach-O objects on macOS and complete the stage-1 link against stubbed runtime symbols.

- **Deliverables:**
  - [x] CMake toolchain file `cmake/toolchains/x86_64-apple-darwin.cmake`.
  - [x] Automated `tools/ms-macho-compile.sh` wrapper (LLP64 IR + `-femulated-tls` + COFF section rewrite + COMDAT strip → Mach-O `.o`) + `emutls_darwin.c` verified in `tests/test_emutls.sh`.
  - [x] Full 1,097-TU Mach-O compile sweep (`tools/sweep_all_tus.sh`): **1,097 / 1,097 passed** in 87.38s (`-P16`).
  - [x] `ms_libc_darwin64.map` + `libc_msabi_darwin.c` + `crt_darwin.c` + `entry_darwin.c`.
  - [x] `tools/stubgen_macho64.py` + native `datagen` + `xex2pe` (`local/reference/default.pe` extracted).
  - [x] Full `tools/build_stage1_darwin.sh` linking **1,211 / 1,211** objects (`game`: 1,093, `sdk`: 25, `extra`: 9, `runtime`: 69, `data`: 4, `gpu`: 10, `gpu_mm`: 1) into `build/halo3` (`Mach-O 64-bit executable x86_64`, `-lz`, `HALO3_HAS_HELPERS_MSL=1`, **0 stubs**).
- **Exit Gate:** `halo3` Mach-O executable links with **0 stubs** and `-Wl,-pagezero_size,0x10000`, boots cleanly into Halo 3, loads `mainmenu.pack` + `mainmenu.h3msl`, creates cache/save files under `$HOME/Library/Application Support/halo3`, and dumps `29` `1152x640` frames in 10s!

---

## Phase 2 — Darwin Kernel, Fibers, Memory, Storage & Audio (Headless Boot) *(Complete)*
**Goal:** Boot the native Halo 3 executable on macOS through initialization, `.map` loading/byte-swapping, and main-loop ticking without graphics (`null_device` / headless).

- **Deliverables:**
  - [x] `fibers_darwin.c`: `x86_64` naked-asm `port_fiber_swap` + `mmap` stacks + guard pages (verified in `tests/run_darwin_core_tests.sh`).
  - [x] `time_darwin.c`: 50 MHz `clock_gettime(CLOCK_MONOTONIC)` + `QOS_CLASS_USER_INTERACTIVE` pacing (verified).
  - [x] Core runtime/kernel files: `config_darwin.c`, `gpu_host_darwin.c`, `crash_darwin.c`, `vulkan_host_darwin.c`, `locale_darwin.c`, `futex_darwin.h` (`<os/os_sync_wait_on_address.h>`), `storage_darwin.c`, `minidump_darwin.c` (all verified).
  - [x] `audio_darwin.c` (SDL3 `AudioStream`) + `sdl3_window_darwin.{h,c}` (`CAMetalLayer` view) verified in `tests/run_darwin_c2_tests.sh`.
  - [x] `kernel_darwin.c` (2,221 LOC; `os_sync` futex + `mach_vm_remap` physical pool, 0-diff `PORT_MS_ABI` exports), `ms_printf_darwin.c`, `hd_font_darwin.c`, `zlib_heap.h`, and all 9 window/display/input/online/xam/xhv Darwin modules (**27/27** compiled `-Wall -Wextra -Werror`).
  - [x] Headless boot creates real `cache0/` + `cache1/` files and runs Metal 3 frame loop cleanly past 10s (`29` frames dumped).
  - [x] Verify steady 30/60 Hz tick loop & non-black rendered pixels in Cycle 6 (413 frames in 20s / 750 frames in 45s; Halo 3 splash, Microsoft Game Studios intro, and Bungie logo rendered in full color).
  - Optional: Bring up `halo-3-recomp` on macOS in parallel (1–2 week spike) as a visual/gameplay oracle.
- **Exit Gate:** Headless `halo3` loads `mainmenu.map` + `shared.map`, passes tag/resource validation, plays menu audio, and ticks steadily at 30/60 Hz with zero crashes.

---

## Phase 3 — Shader Translation (`shaderpack` → MSL) & Native Metal 3 Bring-Up *(Complete — Cycle 18)*
**Goal:** Render the Main Menu (`mainmenu.map`) and enter a playable Campaign / Custom Games map on the AMD Radeon Pro 5300M using `metal_backend.mm`.

- **Deliverables:**
  - [x] `shaderpack` MSL pipeline (`SPIRV-Cross`): **11/11** helper shaders, **583/583** non-GS `mainmenu.map` shaders, and **1,179/1,179** non-GS `010_jungle.map` shaders validated; `shader_pack_msl.{h,cpp}` + `shader_pack_msl_bridge.{h,cpp}` verified (`010_jungle` tessellation module `1036` fixed).
  - [x] `metal_backend.mm` implementing `gpu_backend.h`: frame ring, command buffers, dynamic render passes, `CAMetalLayer` swapchain, `[[function_constant(0)]]` alpha test, `(set, binding)` remap, and **all 6/6 EDRAM/PWL/gamma/resolve/depth compute helper ops** verified on AMD Radeon Pro 5300M.
  - [x] `D3DPT_RECTLIST` expansion + Tier 2 `MTLBuffer.gpuAddress` (BDA) + AMD RDNA1 `libAMDIL902.dylib` `rewrite_msl_bda_structs` XPC crash fix (Cycle 6 — **0 XPC errors, 0 pipeline failures, 0 `RECTLIST` skips**; crisp retail splash, Microsoft Game Studios, and Bungie intro frames verified).
  - [x] Fix mid-render-pass `cmd_copy_image` / `cmd_pack_depth_stencil` / `cmd_convert_pwl`, headless `SIGTERM`, and packed 16-bit texture fallback; **full real-time 3D `mainmenu.map` rendered cleanly on Metal 3** (Cycle 7 — `10` log lines, `0` XPC, `0` mid-pass, `0` crashes, `NONZERO_FRAMES=81/82`, `010_jungle.h3msl` PSO sweep **100% PASS**).
  - [x] Boot `010_jungle.map` (Sierra 117), live interactive SDL3 window playtest (`CAMPAIGN LOBBY` nav + Cocoa window), standalone Metal 3 water tessellation (`1036`), and atomic `MTLBinaryArchive` PSO cache (Cycle 8).
  - [x] Fix Cocoa Thread-0 `CFRunLoop` + `dispatch_sync_f` SDL3 window/input, headless audio mute, `libusb-1.0` PowerA/Xbox GIP XInput, Metal 3 water tessellation (`caps->tessellation = 1`), and render **full 3D playable Sierra 117 (`010_jungle.map`)** + **60s live windowed verification** (Cycle 9 — `NONZERO_FRAMES=20/21` on `010_jungle`, `132/139` windowed, `0` XPC/crashes).
  - [x] Guard `MTLBinaryArchive` against `vertexFunction == nil` tessellation PSOs, implement Metal 3 `MTLVisibilityResultModeCounting` occlusion queries, fix sampler `lodMaxClamp`, and default `HALO3_RES_SCALE=2` (`2304x1280`) with Retina HiDPI `CAMetalLayer` extents (Cycle 10 — `2304x1280` Sierra 117 verified with `0` occlusion/XPC/crash errors).
  - [x] Verified 60s live windowed `2304x1280` (`RES_SCALE=2`) playtest, `+3.884s` (`1.39x`) clean `MTLBinaryArchive` speedup, `27.75 fps` `010_jungle.map` pacing, and dual-GPU **Intel UHD 630** fallback (`HALO3_METAL_DEVICE_INDEX`, Gen9 occlusion pair & archive guard) (Cycle 11).
  - [x] Valhalla (`riverworld.map`) `1,104/1,104` & *Arrival* (`005_intro.map`) `859/859` MSL 3.0 shader packs, live **`2304x1280` Valhalla gameplay**, and `rpd_eligible_for_binary_archive` depth/zero-color guard (Cycle 12).
  - [x] Verified *Arrival* (`005_intro.map`) 3D cutscene/training (`56/57` frames), *Crow's Nest* (`020_base.map`, `1,358/1,358` MSL PASS, `7/8` warm frames), and *Guardian* (`guardian.map`, `1,053/1,053` MSL PASS, `23/24` frames) at `2304x1280` with `0` XPC/occlusion/crash errors (Cycle 13).
  - [x] Translated & validated **all `23 / 23` playable retail Halo 3 maps** (`mainmenu`, all 10 Campaign maps `005_intro`..`130_epilogue`, all 12 MP maps `chill`..`zanzibar`) into `.pack` + `.h3msl` (`24,844 / 24,844` non-geometry MSL 3.0 modules passed `MTLDevice.makeLibrary`, **`0` failures**) (Cycle 14).
  - [x] Unified **all-23-maps `64.58 MB` pack** (`halo3_shaders.{pack,h3msl}`, `2,872/2,872` MSL PASS, saving `472 MB`), bare `./build/halo3` auto-discovery (`entry_darwin.c`), and seamless `mainmenu` → `CAMPAIGN LOBBY` → `005_intro` (*Arrival*) transition at `2304x1280` (`112/114` frames, `0` crashes) (Cycle 15).
  - [x] macOS `.app` bundle / launcher (`tools/package_macos_app.sh`), 4 GB VRAM stress test (`100_citadel` / `050_floodvoi`), and `mainmenu` → `CUSTOM GAMES` (`zanzibar`) transition (Cycle 16).
  - [x] Post-spawn ~32s `SIGSEGV` diagnosis (`0x000000000e2ee999`), interactive keyboard/mouse + CoreAudio playtest, and `.dmg` distribution packaging (Cycle 17).
  - [x] **Phase 3 Hard Boundary (Cycle 18):** Eliminated `MTLBinaryArchive` `serializeToURL` errors (`0`), bundled pre-warmed Campaign PSO cache (`Halo3.app` `109M` / `.dmg` `84M`), added 16 MiB deferred upload ring + triple buffering (`29.70 FPS` `intro_60.bik`, `28.09–30.0 FPS` `mainmenu`, `21.03–27.8 FPS` `010_jungle`), and verified un-skipped *Arrival* (`005_intro`) cutscene (`55` letterboxed frames, `0` errors).
  - [x] `window_darwin.c` / `display_darwin.c` via SDL3 `CAMetalLayer` presentation (verified in `tests/run_metal_swapchain_test.sh`).
- **Exit Gate (Hard Boundary):** Smooth, playable real-time Campaign (`mainmenu` → *Arrival* `005_intro` → *Sierra 117* `010_jungle`) with synchronized Bink/CoreAudio, textured 3D cutscenes & gameplay, and responsive KB/mouse input. No further non-Campaign features are added to Phase 3.

---

## Phase 4 — Rendering Parity, Performance & Campaign Completion *(Complete — Cycle 20)*
**Goal:** Achieve visual parity, graphical optimizations, and full Campaign stability across all maps on the Radeon Pro 5300M.

- **Deliverables:**
  - [x] EDRAM aliasing, depth/stencil resolves, 7e3 HDR conversion, PWL, cubemap, and bloom parity audited (`docs/R4_RENDERING_PARITY_C19.md`, Cycle 19).
  - [x] Campaign checkpoint save/reload persistence (`preferences.dat`, `profile_settings.bin`, `savegame0/1.bin`) and 5-map mid/late Campaign smoke sweep (`020_base`, `040_voi`, `070_waste`, `100_citadel`, `120_halo`) verified at `2304x1280` (Cycle 19).
  - [x] Remaining Campaign maps (`030_outskirts`, `050_floodvoi`, `110_hc`, `130_epilogue` — 11/11 total) + `1x`/`2x`/`3x` render-scale FPS/VRAM tuning (`docs/R4_RES_SCALE_C20.md`, Cycle 20).
  - [x] GPU/VRAM residency & ring-buffer tuning for 4 GB Radeon Pro 5300M (`1x` `35.1%`, `2x` `43.4%`, `3x` `49.9%` VRAM).
  - *(Deferred to Phase 6/7 unless 5300M VRAM stress fails)*: Intel UHD 630 fallback verification.
- **Exit Gate:** Full Campaign playthrough (*Arrival* → *Halo*) holds stable frame pacing at `2304x1280` (or configured scale) on the 5300M with visual parity and zero save/load regressions.

---

## Phase 4B — Live Windowed Campaign Playability Gate *(Complete — Cycle 24)*
**Goal:** Make live windowed `Halo3.app` (`HALO3_HEADLESS=0`) Campaign play smoothly with accurate lighting, working cutscenes, and seamless map-to-map transitions on this MacBook Pro before resuming Phase 5.

- **Deliverables:**
  - [x] Fix `halo3.ini` `3584x2240` trap and live windowed (`HALO3_HEADLESS=0`) frame pacing (`HALO3_VSYNC=0` → `24.7–27.4 FPS` `010_jungle`, `29.8–30.0 FPS` `mainmenu`) (Cycle 22).
  - [x] Eliminate remaining `005_intro` sync upload stalls (`0` sync uploads, `25.4–26.3 FPS` live windowed `005_intro`, `metal_backend.mm`, Cycle 23).
  - [x] Fix `decorator_default` / `decorator_no_wind` / `foliage` alpha-discard defect (`rewrite_msl_alpha_test` for AMD Metal `discard_fragment()` bug) and cutscene after-image / ghosting (`MTLLoadActionClear` for `k_gpu_discard_color` in `op_cmd_begin_rendering`), closing Phase 4B (Cycle 24).
  - [x] Verify live windowed `005_intro` (*Arrival*) → `010_jungle` (*Sierra 117*) level-to-level handoff (`tests/run_live_campaign_handoff_c22.sh` PASS, Cycle 22).
- **Exit Gate:** Real live windowed `Halo3.app` Campaign playthrough from Main Menu through *Arrival* into *Sierra 117* runs smoothly at playable FPS with working cutscenes, accurate lighting, and zero hangs.

---

## Phase 4C — Native 60 FPS Minimum & Heavy-Combat Stress Optimization *(Complete — Cycle 29)*
**Goal:** Eliminate gameplay/cutscene hitches and achieve **60+ FPS** in Campaign gameplay and heavy combat on the AMD Radeon Pro 5300M.

- **Deliverables:**
  - [x] Reproducible heavy-combat stress test (`tests/run_heavy_combat_stress_c26.sh`) covering `050_floodvoi` (`144.6 FPS` steady, `248.7 FPS` peak, `0` PSO stalls > 2 ms) and `010_jungle`.
  - [x] Zero-sync upload ring (`metal_backend.mm`), per-pass BDA residency, lock-free async PSO compilation + `s_metal_render_enc_cache` (`enc_cache`), and `1x` (`1152x640`) + 5-tap CAS upscaling default (Cycles 26–28).
  - [x] Prewarmed all remaining campaign maps (`020_base`..`130_epilogue`) into `metal_pso.metallib` + delta shards (`0` SEGV/XPC errors, Cycle 28).
  - [x] Eliminated 3–13.3 s render-thread freezes caused by `xe_module()` holding `prewarm_lock()` (`g_prewarm.monitor`) and `xe_pipeline_monolithic()` holding `s_xe_layout_lock` during background `s_mono_jobs` MSL compilation (Cycle 29).
  - [x] Verified **65.0 FPS median** (`max 118.3 FPS`, `0` multi-second freezes across 76.2 min / ~295,000 frames) in continuous live playthrough from *Arrival* through *The Ark*, plus in-game PNG screenshot capture (`F12` + mappable controller button, Cycle 30).
- **Exit Gate:** Real live windowed Campaign holds 60+ FPS median with zero multi-second freezes across heavy combat and map transitions.

---

## Phase 4D — Full Campaign Completion & VFX/Cutscene Polish *(Active — Next)*
**Goal:** Complete full Campaign playthrough (*The Ark* → *Epilogue*) and fix remaining shader/VFX/cutscene visual glitches identified during playtesting.

- **Deliverables:**
  - [ ] Capture in-game screenshots (`F12` / controller `Share` or `Back + D-Pad Down`) of remaining visual issues.
  - [ ] Fix **Bubble Shield** interior refraction/fill (currently renders as outline circle only).
  - [ ] Fix **blood splatter** graphical blobs and **smoke/particle** visual glitches.
  - [ ] Fix **Floodgate (`050_floodvoi`)** ending cutscene missing ground texture during Mombasa glassing.
  - [ ] Complete live Campaign playthrough through *The Ark* (`070_waste`), *The Covenant* (`100_citadel`), *Cortana* (`110_hc`), *Halo* (`120_halo`), and *Epilogue* (`130_epilogue`).
- **Exit Gate:** Full Campaign (*Arrival* → *Epilogue*) completes cleanly with visual parity on VFX and cutscenes.

---

## Phase 5 — Multiplayer, Guide UI, Voice & Polish *(Deferred behind Phase 4C 60 FPS Gate)*
**Goal:** Enable Custom Games, System Link / Online multiplayer, Guide UI, and full controller/voice parity on macOS.

- **Deliverables:**
  - [x] 6-map MP smoke sweep (`riverworld`, `guardian`, `construct`, `deadlock`, `snowbound`, `zanzibar` at `2304x1280`) and `lan_darwin.c` System Link socket verification (Cycle 21).
  - [x] `guide_darwin.c` Xbox Guide toggle & `MCC Modern`/`Classic` KBM preset switching (`tests/run_guide_presets_c21.sh`, Cycle 21).
  - [ ] Remaining 5 MP maps (`chill`, `cyberdyne`, `isolation`, `salvation`, `shrine`), `live_darwin.c`/`xhv_capture_darwin.c` audit, and controller/haptics check (Cycle 22).
- **Exit Gate:** Cross-platform System Link / Custom Games matches work seamlessly with Guide UI and full controller/audio support.

---

## Phase 6 — Packaging & Future Apple Silicon (`arm64`) Path *(x86_64 Packaging Complete; arm64 Future)*
**Goal:** Distribute clean macOS builds and prepare the architecture for Apple Silicon.

- **Deliverables:**
  - [x] Signed/ad-hoc `.app` bundle + `.dmg` packaging scripts (`tools/package_macos_app.sh`, `tools/package_dmg.sh`) bundling `Halo3.app` (`libz`, `libSDL3`, `libusb-1.0`, shader packs, prewarmed `metal_pso.metallib`) and `Halo3-macOS-x86_64.dmg`.
  - [ ] **Apple Silicon (`arm64`) prep:** Replace `x86_64` SSE intrinsics in `port/sdk/vmx` with NEON (`SIMDe` or native NEON), replace `port_fiber_swap` `x86_64` asm with `arm64` callee-saved register swap (`x19–x28`, `d8–d15`, `sp`, `lr`), and verify `arm64` MS-ABI vs AAPCS64 (note: `clang` supports `aarch64-pc-windows-msvc` / `ms_abi` or switching `tu/` entirely to native `arm64` AAPCS64 once MS-ABI struct layout dependencies are audited).
