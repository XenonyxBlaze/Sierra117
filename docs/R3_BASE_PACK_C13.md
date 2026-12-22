# R3 — `020_base.map` (*Crow's Nest*) 1,381-Module MSL 3.0 Shader Pack & Live `2304x1280` Capture (Cycle 13)

**Date:** December 19, 2026  
**Worktree / Branch:** `worktrees/shaderpack-020-base` (`feat/shaderpack-020-base`)  
**Host:** macOS (`x86_64`), AMD Radeon Pro 5300M (`MTLCreateSystemDefaultDevice`)  
**Sweep Script:** [`tools/sweep_map_shaders_msl.sh`](../tools/sweep_map_shaders_msl.sh) (`bash tools/sweep_map_shaders_msl.sh --map 020_base --out build/shader-sweep-020_base`)  
**Pack Builder:** [`tools/build_msl_shaderpack.py`](../tools/build_msl_shaderpack.py) (`python3 tools/build_msl_shaderpack.py build/shader-sweep-020_base --reuse-msl build/shader-sweep-020_base/msl --out build/shader-sweep-020_base/020_base.h3msl`)  
**Inputs:**
- Map: `/Users/ibm/projects/halo3/halo-3-macos/local/disc/maps/020_base.map` (`419,053,568` bytes, Mission 3: *Crow's Nest*)
- Executable: `/Users/ibm/projects/halo3/halo-3-macos/local/reference/default.pe` (`19,496,960` bytes, `14` embedded shader functions)
- Xenos SPIR-V Packer: `/Users/ibm/projects/halo3/halo-3-macos/build/tools/shaderpack --xenos` (ABI version `5`)
- Translator: `/opt/local/bin/spirv-cross --msl --msl-version 30000`
- Compiler: `MTLDevice.makeLibrary(source:options:)` with `MTLLanguageVersion.version3_0`

---

## 1. SPIR-V Extraction & MSL 3.0 Validation Sweep (`1,381` Unique Modules)

`shaderpack --xenos` read `020_base.map` in `411.882 ms`, translated `3,495` unique retail shaders (`vs 285`, `ps 3,210`; execution models `vertex 275`, `tessellation evaluation 1`, `fragment 3,210`, `compute 9`; plus `2` tessellation helpers and `23` rectangle-list geometry shaders) in `166.955 ms` on `8` threads (`0` failed), and deduplicated + optimized (`spirv-opt -O`, `30.84 s` on `8` threads) them into **`1,381` unique SPIR-V modules** (`84.88 MB -> 61.70 MB`, `27.3%` smaller; `187.6 MB` total pre-dedup SPIR-V).

- **`020_base.pack` (`H3SP` v3, ABI v5):** `18,620,203` bytes (`18.62 MB`), `header_size=104`, `1,381` modules, `17,924,535`-byte (`17.92 MB`) compressed blob (`blob_offset=695,668`, `3.94 s`), `table_crc32=0xff2b42f4`, `xenos_count=3,495`, `tex_count=14,487`, `el_count=1,320`, `def_count=18,264`, `stream_count=58`, `tess_vs=1356`, `tess_tcs=1357`, `rect_count=23`.
- **SPIRV-Cross (`--msl --msl-version 30000`, `8` parallel workers):** **`1,358 / 1,381` passed**, **`23 / 1,381` failed** (`18.65 s`).
- **`MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`, AMD Radeon Pro 5300M):** **`1,358 / 1,358` emitted modules passed**, **`0` failed** (`123.37 s`).
- **Unexpected (non-Geometry) failures:** **`0`**.

### Breakdown by SPIR-V Execution Model / Stage

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total Modules | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | 116 | 116 | 0 | 116 | 0 | `115` retail VS + `1` `tess_vs` helper (`1356`) |
| `Fragment` (`4`) | `fragment` | 1,231 | 1,231 | 0 | 1,231 | 0 | All retail PS modules (all `1,231` carry `[[function_constant(0)]]`) |
| `GLCompute` (`5`) | `kernel` | 9 | 9 | 0 | 9 | 0 | Memexport-only retail VS shaders (`1066, 1068, 1084, 1085, 1105, 1106, 1110, 1129, 1219`) |
| `TessellationControl` (`1`) | `kernel` | 1 | 1 | 0 | 1 | 0 | `tess_tcs` helper (`1357`) |
| `TessellationEvaluation` (`2`) | `vertex` (`[[patch]]`) | 1 | 1 | 0 | 1 | 0 | `shaders\water` (`1217`) |
| `Geometry` (`3`) | *(unsupported)* | 23 | 0 | 23 | — | — | `rect_gs` (`1358..1380`) for `D3DPT_RECTLIST` |
| **Total** | | **1,381** | **1,358** | **23** | **1,358** | **0** | **`100%` of non-Geometry modules pass** |

### Skipped `rect_gs` Geometry Shaders (`23 / 1,381`)

All `23` failures are the `rect_gs` helper modules (`1358..1380`, `OpExecutionModel Geometry`), which fail in `spirv-cross` with:
```text
SPIRV-Cross threw an exception: MSL cannot emit arrays-of-arrays in input and output variables.
```
Metal does not support Geometry Shaders; `D3DPT_RECTLIST` expansion is handled on the vertex path.

---

## 2. Companion `020_base.h3msl` Binary Pack Metrics

Built and verified via `tools/build_msl_shaderpack.py`:

| Metric | Value | Notes |
| --- | --- | --- |
| Output path | `build/shader-sweep-020_base/020_base.h3msl` | Git-ignored output directory |
| Format / ABI | Magic `'H3MS'` (`0x534d3348`), version `1`, ABI `v5` | `header_size=64`, `module_offset=64`, `binding_offset=44,256`, `blob_offset=195,440` |
| Checksums | `table_crc32=0xb1d8ffe6`, `pack_table_crc32=0xff2b42f4` | Verified against `020_base.pack` |
| Modules | `1,381` total (`1,358` translated, `23` skipped) | Skipped slots: `1358..1380` (`geometry`) |
| Total `.h3msl` size | `10,573,322` bytes (`10.57 MB`) | `10,377,882`-byte (`10.38 MB`) zlib blob |
| Uncompressed MSL size | `51,770,408` bytes (`51.77 MB`) | `79.95%` zlib compression ratio |
| Total bindings | `18,898` | `5,142` buffers, `7,036` textures, `6,720` samplers |
| Max per-module resources | `5` buffers (mod `362`), `17` textures & `15` samplers (mod `649`) | Within Metal discrete resource limits |
| `XeWords*` / BDA modules (`H3MSL_MOD_FLAG_USES_BDA`) | `124` total (`124 / 1,358`) | `113` `vertex`, `9` `compute`, `1` `tess_eval` (`1217`), `1` `fragment` (`1144`) |
| Alpha-test `function_constant(0)` (`H3MSL_MOD_FLAG_ALPHA_TEST_FC0`) | `1,231` total | `1,231 / 1,231` `fragment` modules |

### Notable Module Observations
- **Tessellation modules:** `tess_vs` (`1356`, `vertex`, `1,019` B MSL, `1` binding), `tess_tcs` (`1357`, `tess_control`, `1,285` B MSL, `2` bindings), and `shaders\water` (`1217`, `tess_eval`, `128,775` B MSL, `12` bindings, `flags=0x5` with `USES_BDA`).
- **Fragment memexport BDA (`1144`):** Module `1144` (`rasterizer\shaders\screenshot_memexport`, stream `c5`) is the sole `fragment` module carrying `H3MSL_MOD_FLAG_USES_BDA` (`flags=0x7`, `7` bindings, `14,063` B MSL).
- **Peak resource shaders:** Vertex module `362` (`shaders\cortana`) binds `5` buffers, `1` texture, and `1` sampler (`7` total bindings); fragment module `649` (`shaders\shader_templates\_0_2_0_1_1_2_5_0_0_1`) binds `4` buffers, `17` textures, and `15` samplers (`36` total bindings).

---

## 3. Live `2304x1280` (`RES_SCALE=2`) Capture Results

Both runs used `./build/halo3` via [`tests/run_highres_verify_c10.sh`](../tests/run_highres_verify_c10.sh) with isolated `HOME="$PWD/build/tmp_c13_base_home"` and `METAL_ARCHIVE="$PWD/build/tmp_c13_base_home/base.metallib"`, `MAP=020_base`, `RES_SCALE=2` (`2304x1280`), `DURATION=35`, `DUMP_EVERY=10`, and `EXTRA_ENV="HALO3_SKIP_INTRO=1 HALO3_PROBE_MAP=020_base HALO3_PROBE_INSERTION=1 HALO3_INPUT_SCRIPT=15000:space:100,18000:space:100"`.

| Pass | Output Dir | Archive State (`base.metallib`) | `ELAPSED_S` | `COMPLETE_FRAMES` (`truncated`) | `NONZERO_FRAMES` | `RENDERED_RES` | `FIRST_NONZERO_FRAME` | `FIRST_NONZERO_LATENCY_S` | `SIGTERM_EXIT` |
| --- | --- | --- | ---: | ---: | ---: | --- | --- | ---: | --- |
| **Cold Seed** | `build/frames_c13_base` | `0` B -> `6,014,864` B | `35.128s` | `1` (`0`) | `0/1` | `2304x1280` | `none` | `NA` | `clean` |
| **Warm Follow-up** | `build/frames_c13_base_warm` | Loaded `6,014,864` B -> `2,208,368` B | `35.126s` | `8` (`0`) | `7/8` | `2304x1280` | `frame_0010.ppm` | `32.485s` | `clean` |

### Cold Seed (`build/frames_c13_base`)
- **Behavior:** `halo3` loaded `3,495` translated shaders / `1,381` modules (`H3SP` v3, ABI `5`) at `2304x1280` on the AMD Radeon Pro 5300M, dumped `frame_0000.ppm` (all-zero), and spent the `35.128s` cold window loading the `419 MB` map and compiling/archiving PSOs (`base.metallib` grew to `6,014,864` bytes) before reaching frame `10`.
- **`boot.log` (`12` lines):** `XPC_ERROR=0`, `occlusion=0`, `SIGILL=0`, `SIGSEGV=0`, `SIGABRT=0`, `called inside render pass=0`, `UNIMPL=0`, `binary archive=2`, `serializeToURL error=2` (`expecting 'fragment' stage` in pipelines `43` and `58`), `1` dummy texture dimension fallback (`shaders\water_templates\_0_0_1_1_1_0_0_1`), `SIGTERM_EXIT=clean`.

### Warm Follow-up (`build/frames_c13_base_warm`)
- **Behavior:** Reusing the seeded `6,014,864`-byte `base.metallib`, `020_base.map` reached `frame_0010.ppm` in `32.485s` and produced **`7` consecutive full-screen nonzero `2304x1280` frames** (`frame_0010.ppm` .. `frame_0070.ppm`), each with `2,949,120 / 2,949,120` (`100.00%`) nonzero pixels and `mean_lum` between `27.45` and `29.31`.
- **`boot.log` (`13` lines):** `loaded binary archive (6014864 bytes)`, `XPC_ERROR=0`, `occlusion=0`, `SIGILL=0`, `SIGSEGV=0`, `SIGABRT=0`, `called inside render pass=0`, `UNIMPL=0`, `binary archive=4`, `serializeToURL error=3` (`expecting 'fragment' stage` in pipelines `98` and `58`; `missing 'vertex' stage` in pipeline `36`), `1` dummy texture dimension fallback (`shaders\water_templates\_0_0_1_1_1_0_0_1`), `SIGTERM_EXIT=clean`.
- **Visual inspection (`c13_base_0050.png`, `c13_base_0070.png`):** Verified full-color `2304x1280` *Crow's Nest* (`HALO3_PROBE_INSERTION=1`) operations center interior: UNSC bomb in steel cradle over illuminated floor grates, UNSC personnel at perimeter consoles, `A4` UNSC wall monitors with scanlines, volumetric overhead lighting, first-person MA5C Assault Rifle (`32` ammo readout), green targeting reticle, `25m` motion tracker, and blue Halo 3 HUD.
