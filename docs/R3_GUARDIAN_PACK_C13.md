# R3 — `guardian.map` (Guardian — Multiplayer) 1,074-Module MSL 3.0 Shader Pack, Sweep & Live 2304x1280 Capture (Cycle 13)

**Date:** December 19, 2026  
**Worktree / Branch:** `worktrees/shaderpack-guardian` (`feat/shaderpack-guardian`)  
**Host:** macOS (`x86_64`), `AMD Radeon Pro 5300M` (`MTLCreateSystemDefaultDevice`, Metal 3.0, discrete, argbuf tier 2, rwTier 2, `BDA=1`, `BC=1`, `D24S8=1`)  
**Sweep Script:** [`tools/sweep_map_shaders_msl.sh`](../tools/sweep_map_shaders_msl.sh) (`bash tools/sweep_map_shaders_msl.sh --map guardian --out build/shader-sweep-guardian`)  
**Pack Builder:** [`tools/build_msl_shaderpack.py`](../tools/build_msl_shaderpack.py) (`python3 tools/build_msl_shaderpack.py build/shader-sweep-guardian --reuse-msl build/shader-sweep-guardian/msl --out build/shader-sweep-guardian/guardian.h3msl`)  
**Live Capture Harness:** [`tests/run_highres_verify_c10.sh`](../tests/run_highres_verify_c10.sh) (`MAP=guardian RES_SCALE=2 DURATION=35 DUMP_EVERY=10 OUT_DIR=build/frames_c13_guardian`)  
**Inputs:**
- Map: `/Users/ibm/projects/halo3/halo-3-macos/local/disc/maps/guardian.map` (`101,883,904` bytes)
- Executable: `/Users/ibm/projects/halo3/halo-3-macos/local/reference/default.pe` (`19,496,960` bytes, `14` embedded shader functions)
- Xenos SPIR-V Packer: `/Users/ibm/projects/halo3/halo-3-macos/build/tools/shaderpack --xenos` (ABI version `5`)
- Translator: `/opt/local/bin/spirv-cross --msl --msl-version 30000`
- Compiler: `MTLDevice.makeLibrary(source:options:)` with `MTLLanguageVersion.version3_0`

---

## 1. Sweep Pass / Fail Counts (All 1,074 Unique Modules)

`shaderpack --xenos` read `guardian.map` in `166.565ms`, translated `2,198` unique retail shaders (`vs 237`, `ps 1,961`; execution models `vertex 229`, `tessellation evaluation 0`, `fragment 1,961`, `compute 8`; plus `2` tessellation helpers and `21` rectangle-list geometry shaders) in `150.77ms` on 8 threads (`0` failed), and deduplicated + optimized (`spirv-opt -O`, `24.95s` on 8 threads) them into **`1,074` unique SPIR-V modules** (`61.71 MB -> 45.07 MB`, `27.0%` smaller; `110.7 MB` total SPIR-V across all shader references, `13.11 MB` compressed blob in `2.73s`).

- **SPIRV-Cross (`--msl --msl-version 30000`, 8 parallel workers):** **`1,053 / 1,074` passed**, **`21 / 1,074` failed** (`14.30s`)
- **`MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`, `AMD Radeon Pro 5300M`):** **`1,053 / 1,053` emitted modules passed**, **`0` failed** (`94.13s`)
- **Unexpected (non-Geometry) failures:** **`0`**

### Breakdown by SPIR-V Execution Model / Stage

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total Modules | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | 103 | 103 | 0 | 103 | 0 | `102` retail VS + `1` `tess_vs` helper (`1051`) |
| `Fragment` (`4`) | `fragment` | 941 | 941 | 0 | 941 | 0 | All retail PS modules (all `941` carry `[[function_constant(0)]]`) |
| `GLCompute` (`5`) | `kernel` | 8 | 8 | 0 | 8 | 0 | Memexport-only retail VS shaders (`869, 871, 887, 888, 908, 909, 913, 932`) |
| `TessellationControl` (`1`) | `kernel` | 1 | 1 | 0 | 1 | 0 | `tess_tcs` helper (`1052`) |
| `TessellationEvaluation` (`2`) | `vertex` (`[[patch]]`) | 0 | 0 | 0 | 0 | 0 | No tessellation-evaluation shaders in `guardian.map` |
| `Geometry` (`3`) | *(unsupported)* | 21 | 0 | 21 | — | — | `rect_gs` helpers (`1053..1073`) for `D3DPT_RECTLIST` |
| **Total** | | **1,074** | **1,053** | **21** | **1,053** | **0** | **`100%` of non-Geometry modules pass** |

### Geometry Shader Exclusion (`21 / 1,074`)
All `21` skipped modules are `rect_gs` (`1053..1073`, `OpExecutionModel Geometry`), which fail in `spirv-cross` with:
```text
SPIRV-Cross threw an exception: MSL cannot emit arrays-of-arrays in input and output variables.
```
Metal does not support Geometry Shaders; `D3DPT_RECTLIST` expansion is handled on the vertex path via `metal_rect_expand.h`.

---

## 2. Generated Pack & `.h3msl` Artifact Verification

Both git-ignored output packs exist under `/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep-guardian/`:

1. **`guardian.pack` (`H3SP` v3, ABI v5):**
   - File size: **`13,539,579` bytes** (`13.54 MB`), `header_size = 104`, `table_crc32 = 0x830bb24f`
   - Modules: **`1,074`** (`tess_vs = 1051`, `tess_tcs = 1052`, `rect_count = 21`)
   - Pack tables: `xenos_count = 2,198`, `tex_count = 8,897`, `el_count = 991`, `def_count = 10,872`, `stream_count = 56`, `str_size = 18,396`
   - Compressed SPIR-V blob: **`13,106,039` bytes** (`13.11 MB`, `blob_offset = 433,540`)

2. **`guardian.h3msl` (`H3MS` v1, ABI v5, verified by `build_msl_shaderpack.py`):**
   - File size: **`7,761,806` bytes** (`7.76 MB`), `header_size = 64`, `module_offset = 64`, `binding_offset = 34,432`, `blob_offset = 146,328`
   - Uncompressed MSL: **`37,831,966` bytes** (`37.83 MB`) -> zlib blob: **`7,615,478` bytes** (`7.62 MB`)
   - Checksums: `table_crc32 = 0x528d2eea`, `pack_table_crc32 = 0x830bb24f`
   - Modules: **`1,074`** total (`1,053` translated, `21` `rect_gs` skipped at slots `1053..1073`)
   - Stage breakdown: `vertex=103`, `fragment=941`, `compute=8`, `tess_control=1`, `geometry=21` (`tess_eval=0`)
   - Bindings: **`13,987`** total (`3,941` buffer, `5,127` texture, `4,919` sampler)
   - `MOD_FLAG_ALPHA_TEST_FC0` (`[[function_constant(0)]]`): **`941`** modules (all `941` `fragment` modules)
   - Peak per-module resources:
     - Buffers: **`5`** (module `869`, `rasterizer\shaders\particle_update`)
     - Textures / Samplers / Total bindings: **`17`** textures, **`15`** samplers, **`36`** total bindings (module `744`, `shaders\shader_templates\_3_2_0_1_1_2_7_0_0_1`)

### `XeWords` / Buffer Device Address (BDA) Modules

Confirmed by `MOD_FLAG_USES_BDA` in `guardian.h3msl`:
- **Total `XeWords` / BDA modules:** **`109 / 1,053`** translated modules
  - `vertex`: **`100`**
  - `compute`: **`8`** (all 8 memexport compute shaders)
  - `fragment`: **`1`** (module `947`, `rasterizer\shaders\screenshot_memexport`, stream `c5`)

---

## 3. Live `2304x1280` (`RES_SCALE=2`) Headless Capture Verification

Executed a `35s` live capture on `guardian.map` using an isolated `HOME="$PWD/build/tmp_c13_guardian_home"` and `METAL_ARCHIVE="$PWD/build/tmp_c13_guardian_home/guardian.metallib"`:

```bash
cd /Users/ibm/projects/halo3/halo-3-macos
mkdir -p "$PWD/build/tmp_c13_guardian_home"
HOME="$PWD/build/tmp_c13_guardian_home" \
METAL_ARCHIVE="$PWD/build/tmp_c13_guardian_home/guardian.metallib" \
MAP=guardian RES_SCALE=2 DURATION=35 DUMP_EVERY=10 OUT_DIR=build/frames_c13_guardian \
bash tests/run_highres_verify_c10.sh
```

### Capture Metrics (`build/frames_c13_guardian/summary.json` & `timing.env`)

| Metric | Value | Notes |
| --- | --- | --- |
| Elapsed / Exit | `35.198s`, `EARLY_EXIT=0`, `SIGTERM_EXIT=clean` | Clean SIGTERM shutdown |
| Rendered Resolution | `2304x1280` (`RES_VERIFIED=1`) | Back buffer `1152x640` rendered at `2x` (`RES_SCALE=2`) |
| Complete Frames | `24` (`frame_0000.ppm` .. `frame_0230.ppm`, `0` truncated) | `DUMP_EVERY=10` |
| Non-zero Frames | `23 / 24` (`frame_0010.ppm` .. `frame_0230.ppm`) | `frame_0000.ppm` is pre-render black; `100.00%` nonzero pixels from `frame_0010.ppm` onward |
| First Non-zero Latency | `26.051s` (`frame_0010.ppm`) | Cold PSO compile (`loaded binary archive: 0`) |
| Luminance Progression | `mean_lum=26.23` (`frame_0010.ppm`) -> `44.47` (`frame_0230.ppm`) | `unique=~10988` -> `~19154` (sampled 1/45) |
| Runtime Health | `SIGILL=0`, `SIGSEGV=0`, `SIGABRT=0`, `UNIMPL=0`, `XPC_ERROR=0`, `called inside render pass=0`, `occlusion=0` | `11/11` helper compute pipelines precompiled |
| Binary Archive | `guardian.metallib` written (`2,807,600` bytes) | Log noted 1 `serializeToURL error` (`missing 'vertex' stage in pipeline no. '53'`) |

### Visual Inspection (`frame_0150.ppm` & `frame_0230.ppm`)
Converted `frame_0150.ppm` and `frame_0230.ppm` to PNG and inspected both directly:
- Both frames render crisp `2304x1280` live in-game Guardian multiplayer spawn geometry: detailed Forerunner interior stonework/trim, recessed overhead lights with specular floor/wall highlights, and an archway opening onto the exterior jungle canopy and skybox.
- The Assault Rifle first-person viewmodel (`32` ammo counter) and full HUD (motion tracker `25m`, top-center shield bar, grenade slots, `64` reserve ammo, and match clock ticking `7:42` in `frame_0150` to `7:39` in `frame_0230`) render cleanly without corruption or geometry artifacts.
