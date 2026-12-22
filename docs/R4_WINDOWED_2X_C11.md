# R4 Windowed 2x (`2304x1280`) Playtest & Clean Archive Seed — Cycle 11

**Date:** 2026-12-19  
**Worktree / Branch:** `worktrees/c11-windowed-2x-clean` (`feat/c11-windowed-2x-clean`)  
**Tested Binary:** Prebuilt `build/halo3` (`main` @ `8410e7b`, Cycle 10 wrap-up)  
**Harness:** [`tests/run_windowed_verify_c9.sh`](../tests/run_windowed_verify_c9.sh)  
**Target Hardware:** Intel Core i9-9980HK (`x86_64`, 16 threads), 32 GiB RAM, AMD Radeon Pro 5300M (4 GB VRAM, Metal 3.0, `MTLArgumentBuffersTier2`), macOS `26.7.3`

---

## 1. Summary & Outcome

- **Windowed `2304x1280` (`RES_SCALE=2`) Cocoa `CAMetalLayer` + 48 kHz SDL3 Audio:** **VERIFIED (`PASS`)** across a 60-second cold archive-seeding run (`28/28` complete frames, `27/28` non-zero, `RENDERED_RES=2304x1280`, `window 1152x640`, `audio_sdl3: 1`, `SIGTERM_EXIT=clean`, `0` crashes/exceptions/XPC errors).
- **Fresh `metal_pso.metallib` Seeding:** Starting from an isolated fresh `HOME` (`$PWD/build/tmp_c11_win_home`), `build/halo3` seeded `metal_pso.metallib` at **`1,012,272` bytes** (`pipeline_cache_metal.bin`: `1,012,288` bytes) in the 60s cold run, and a 15s warm reload loaded the `1,012,272`-byte archive cleanly and expanded it to **`6,266,288` bytes** (`pipeline_cache_metal.bin`: `6,266,304` bytes).
- **Open Finding — `serializeToURL error: 2` Persists Even With Fresh `HOME`:** Despite the Cycle 10 `rpd.vertexFunction != nil && rpd.fragmentFunction != nil` guard in `port/sdk/d3d/metal_backend.mm` and a completely fresh `HOME`, `com.apple.gpuarchiver` (`amdgpu_gfx1012`) still emitted **2** `serializeToURL error` warnings (`expecting 'fragment' stage`) during intermediate archive flushes in both the 60s cold run and the 15s warm reload (detailed in Section 4).

---

## 2. Harness Changes (`tests/run_windowed_verify_c9.sh`)

Updated [`tests/run_windowed_verify_c9.sh`](../tests/run_windowed_verify_c9.sh) minimally to support and enforce Cycle 10/11 `RES_SCALE` defaults:

- Added `RES_SCALE="${RES_SCALE:-2}"` with validation (`1 | 2 | 3`) and `EXPECTED_RES="$((1152 * RES_SCALE))x$((640 * RES_SCALE))"` (`2304x1280` for `RES_SCALE=2`).
- Passed `HALO3_RES_SCALE=$RES_SCALE` into the launched `halo3` environment.
- Tracked per-frame PPM dimensions (`RENDERED_RES`, `EXPECTED_RES`, `RES_VERIFIED`), failing if `dump_frames` is enabled and `RENDERED_RES != EXPECTED_RES`.
- Added `serializeToURL error` count reporting to the `Boot Log Summary` output.

---

## 3. Verification Runs & Metrics

### 3.1 Commands Executed (from `/Users/ibm/projects/halo3/halo-3-macos`)

```bash
# 1. 60s live windowed 2304x1280 run with isolated fresh HOME
rm -rf "$PWD/build/tmp_c11_win_home" && mkdir -p "$PWD/build/tmp_c11_win_home"
DURATION=60 HOME="$PWD/build/tmp_c11_win_home" OUT_DIR=build/frames_c11_win2x \
  bash /Users/ibm/projects/halo3/worktrees/c11-windowed-2x-clean/tests/run_windowed_verify_c9.sh

# 2. 15s warm reload check against the same seeded tmp_c11_win_home
DURATION=15 HOME="$PWD/build/tmp_c11_win_home" OUT_DIR=build/frames_c11_win2x_warm \
  bash /Users/ibm/projects/halo3/worktrees/c11-windowed-2x-clean/tests/run_windowed_verify_c9.sh
```

### 3.2 Frame & Log Summary

| Metric | 60s Cold Seed (`frames_c11_win2x`) | 15s Warm Reload (`frames_c11_win2x_warm`) | Target |
| --- | ---: | ---: | --- |
| `DURATION` | `60s` | `15s` | `60s` (seed) / `15s` (warm) |
| `RES_SCALE` | `2` | `2` | `2` |
| `RENDERED_RES` | `2304x1280` | `2304x1280` | `2304x1280` |
| `RES_VERIFIED` | `1` | `1` | `1` |
| `COMPLETE_FRAMES` (`truncated`) | `28` (`0`) | `19` (`0`) | `>= 1` (`0`) |
| `NONZERO_FRAMES` | `27/28` | `18/19` | `>= 1` |
| Logical `window` log | `window 1152x640` (`1`) | `window 1152x640` (`1`) | `window 1152x640` |
| `audio_sdl3` | `1` (`stereo at 48000 Hz`) | `1` (`stereo at 48000 Hz`) | `1` |
| `SIGTERM_EXIT` | `clean` | `clean` | `clean` |
| `NSInternalInconsistencyException` | `0` | `0` | `0` |
| `XPC_ERROR` | `0` | `0` | `0` |
| `SIGILL` / `SIGABRT` / `SIGSEGV` | `0` / `0` / `0` | `0` / `0` / `0` | `0` |
| `cannot open SDL3 Metal window` | `0` | `0` | `0` |
| `window surface creation failed` | `0` | `0` | `0` |
| `serializeToURL error` | **`2`** | **`2`** | `0` *(open finding)* |
| `metal_pso.metallib` (end of run) | `1,012,272` B | `6,266,288` B | non-empty |
| `pipeline_cache_metal.bin` (end of run) | `1,012,288` B | `6,266,304` B | non-empty |

### 3.3 PPM Pixel Statistics (`frames_c11_win2x`)

- `frame_0000.ppm`: `2304x1280 maxval=255 nonzero=0/2949120 (0.00%)`
- `frame_0140.ppm`: `2304x1280 maxval=255 nonzero=2871366/2949120 (97.36%) mean_lum=23.58`
- `frame_0270.ppm`: `2304x1280 maxval=255 nonzero=2852102/2949120 (96.71%) mean_lum=22.01`

*(Warm reload `frames_c11_win2x_warm`: `frame_0090.ppm` `2948953/2949120 (99.99%) mean_lum=38.71`, `frame_0180.ppm` `2949120/2949120 (100.00%) mean_lum=38.77`, with `metal: loaded binary archive (1012272 bytes)` logged on startup.)*

---

## 4. `serializeToURL error: 2` Diagnostic Finding

Even starting from a completely clean `HOME` (`tmp_c11_win_home`), `boot.log` recorded two `serializeToURL error` messages per run:

- **60s Cold Seed (`frames_c11_win2x/boot.log`):**
  1. `cannot pack '.../amdgpu_gfx1012': cannot write '.../default-3a8e0e.metallib': expecting 'fragment' stage in pipeline no. '47'` (during initial bulk flush before `pre-game lobby`)
  2. `cannot pack '.../amdgpu_gfx1012': cannot write '.../default-b5f205.metallib': expecting 'fragment' stage in pipeline no. '26'` (after entering `pre-game lobby`)
- **15s Warm Reload (`frames_c11_win2x_warm/boot.log`):**
  1. `loaded binary archive (1012272 bytes)` succeeded cleanly at init.
  2. `expecting 'fragment' stage in pipeline no. '32'`
  3. `expecting 'fragment' stage in pipeline no. '28'`

**Root-cause observation (from read-only inspection of `port/sdk/d3d/metal_backend.mm`):**
- `create_render_pso_locked()` already guards `addRenderPipelineFunctionsWithDescriptor` with `rpd.vertexFunction != nil && rpd.fragmentFunction != nil` (`metal_backend.mm:2374`).
- However, `graphics_pipeline_create_stages()` (`metal_backend.mm:3446-3500`) leaves `colorAttachments[0..7].pixelFormat` at `MTLPixelFormatInvalid` for depth-only / zero-color-target passes (and/or pipelines with `write_mask == 0` or fragment shaders whose outputs are dead-code-eliminated). On AMD `amdgpu_gfx1012` (`com.apple.gpuarchiver`), Metal can compile a PSO without a fragment stage binary even when `rpd.fragmentFunction != nil`, causing `serializeToURL` to reject that batch (`expecting 'fragment' stage`).
- Notably, later flushes / shutdown serialization still succeeded and wrote valid `metal_pso.metallib` files (`1,012,272` B -> `6,266,288` B) that reloaded cleanly on the next boot.
- Because `build/halo3` and `port/sdk/` are read-only in this task's scope, fixing the depth-only / color-attachment archive guard in `metal_backend.mm` is left as a targeted follow-up for a backend commit.

---

## 5. Visual Observations (`2304x1280` PNG Inspection)

Converted `frame_0010.ppm`, `frame_0140.ppm`, and `frame_0270.ppm` from `build/frames_c11_win2x` to PNG in the session scratch directory (`c11_win2x_frame_0010.png`, `c11_win2x_frame_0140.png`, `c11_win2x_frame_0270.png`) and inspected all three via `read_file`:

1. **`frame_0010.ppm` (Main Menu, `2304x1280`):**
   - Razor-sharp `HALO 3` glowing title text, `BUNGIE` watermark, menu list (`START SOLO GAME`, `CAMPAIGN`, `MATCHMAKING`, `CUSTOM GAMES`, `FORGE`, `THEATER`), and bottom `[Esc] Settings  [Bksp] Guide` prompts with zero jagged edges or 640p pixelation.
   - Deep-blue Halo ring landscape, glowing moon/starlight, and UNSC ship silhouette render cleanly with smooth gradients and no corruption.
2. **`frame_0140.ppm` (`SELECT MISSION`, `2304x1280`):**
   - Crisp `SELECT MISSION` header, `ARRIVAL` highlight bar, Master Chief / Sgt. Johnson mission preview thumbnail, `"Brace for impact."` caption, `SOLO` / `CO-OP` panels, `[Enter] Select  [Esc] Back`, and smooth background Gaussian blur over the Campaign Lobby UI.
3. **`frame_0270.ppm` (`SELECT DIFFICULTY`, `2304x1280`):**
   - Crisp `SELECT DIFFICULTY` menu (`EASY`, `NORMAL`, `HEROIC`, `LEGENDARY`), detailed crossed-swords shield emblem artwork, fine background UI line-art, and readable flavor text (`"Fight against formidable foes that will truly test your skill and wits; this is the way Halo is meant to be played."`).

---

## 6. Cleanroom & Quota Transparency Note

- **Cleanroom:** Only `tests/run_windowed_verify_c9.sh` and `docs/R4_WINDOWED_2X_C11.md` were edited in `worktrees/c11-windowed-2x-clean`; `halo-3-macos` prebuilt binaries/assets, `halo-3-recomp`, and `halo-3-reloaded` were untouched, and no `local/`, `build/`, `.iso`, `.xex`, `.pe`, `.map`, `.pack`, `.h3msl`, or `.bik` files are tracked or staged.
- **Quota transparency:** No live billing or quota percentage API is available in this environment; all tasks in this verification completed cleanly without quota, capacity, or rate-limit errors.
