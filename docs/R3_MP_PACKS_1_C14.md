# R3 — Multiplayer Maps Batch 1 (`chill`, `construct`, `cyberdyne`, `deadlock`, `isolation`) MSL 3.0 Shader Sweep & Packs (Cycle 14)

**Date:** December 19, 2026  
**Worktree / Branch:** `worktrees/maps-mp-1` (`feat/maps-mp-1`)  
**Host:** macOS `26.7.3` (`x86_64`), `AMD Radeon Pro 5300M` (`MTLCreateSystemDefaultDevice`, `MTLLanguageVersion.version3_0`)  
**Sweep Script:** [`tools/sweep_map_shaders_msl.sh`](../tools/sweep_map_shaders_msl.sh) (`JOBS=4 bash tools/sweep_map_shaders_msl.sh --map "$M" --out "build/shader-sweep-$M"`)  
**Pack Builder:** [`tools/build_msl_shaderpack.py`](../tools/build_msl_shaderpack.py) (`python3 tools/build_msl_shaderpack.py "build/shader-sweep-$M" --reuse-msl "build/shader-sweep-$M/msl" --out "build/shader-sweep-$M/$M.h3msl"`)  
**Shared Inputs & Tools:**
- Maps directory: `/Users/ibm/projects/halo3/halo-3-macos/local/disc/maps/{chill,construct,cyberdyne,deadlock,isolation}.map`
- Executable: `/Users/ibm/projects/halo3/halo-3-macos/local/reference/default.pe` (`19,496,960` bytes, `14` embedded shader functions)
- Xenos SPIR-V Packer: `/Users/ibm/projects/halo3/halo-3-macos/build/tools/shaderpack --xenos` (ABI version `5`, `H3SP` v3)
- Translator: `/opt/local/bin/spirv-cross --msl --msl-version 30000`
- Compiler: `MTLDevice.makeLibrary(source:options:)` (`MTLLanguageVersion.version3_0`)

---

## 1. Batch Summary Table

All 5 multiplayer maps in Batch 1 extracted with **`0`** Xenos translation failures, translated to MSL 3.0 via `spirv-cross` for **`100%`** of non-Geometry modules, and compiled cleanly with **`0`** `MTLDevice.makeLibrary` failures (**`0` unexpected failures** across all `5,337` non-Geometry modules).

| Map | Map Size (B) | Retail Shaders (`vs` / `ps`) | Unique SPIR-V Modules | `VS` | `FS` | `CS` | `TCS` | `TES` | `GS` Skipped | `MTLDevice.makeLibrary` PASS / FAIL | Unexpected Failures | `XeWords` / BDA Modules | `.pack` Size (B) | `.h3msl` Size (B) | `.h3msl` Bindings |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `chill` | `97,280,000` | `2,226` (`237` / `1,989`) | `1,086` | `103` | `953` | `8` | `1` | `0` | `21` | `1,065` / `0` | `0` | `109` | `13,876,921` (`13.88 MB`) | `7,949,905` (`7.95 MB`) | `14,265` |
| `construct` | `102,268,928` | `2,274` (`246` / `2,028`) | `1,048` | `88` | `931` | `8` | `1` | `0` | `20` | `1,028` / `0` | `0` | `94` | `13,368,599` (`13.37 MB`) | `7,653,249` (`7.65 MB`) | `13,912` |
| `cyberdyne` | `100,671,488` | `2,328` (`261` / `2,067`) | `1,093` | `124` | `938` | `8` | `1` | `0` | `22` | `1,071` / `0` | `0` | `130` | `14,051,853` (`14.05 MB`) | `8,045,267` (`8.05 MB`) | `13,991` |
| `deadlock` | `109,391,872` | `2,450` (`297` / `2,153`) | `1,106` | `125` | `947` | `9` | `1` | `1` | `23` | `1,083` / `0` | `0` | `133` | `14,365,435` (`14.37 MB`) | `8,210,504` (`8.21 MB`) | `14,287` |
| `isolation` | `117,571,584` | `2,241` (`261` / `1,980`) | `1,112` | `124` | `957` | `8` | `1` | `0` | `22` | `1,090` / `0` | `0` | `130` | `14,371,504` (`14.37 MB`) | `8,230,072` (`8.23 MB`) | `14,425` |
| **Batch Total** | **`527,183,872`** | **`11,519`** (`1,302` / `10,217`) | **`5,445`** | **`564`** | **`4,726`** | **`41`** | **`5`** | **`1`** | **`108`** | **`5,337` / `0`** | **`0`** | **`596`** | **`70,034,312`** | **`40,088,997`** | **`70,880`** |

### Common Notes Across All 5 Maps
- **Geometry Shader Exclusion:** Every `spirv-cross` failure (`20`–`23` per map, `108` total) is a `rect_gs` helper module (`OpExecutionModel Geometry`) for `D3DPT_RECTLIST`, failing as expected with:
  ```text
  SPIRV-Cross threw an exception: MSL cannot emit arrays-of-arrays in input and output variables.
  ```
  Metal does not support Geometry Shaders; `D3DPT_RECTLIST` expansion is handled on the vertex path.
- **Alpha-Test Function Constant:** `100%` of `Fragment` modules in every map carry `MOD_FLAG_ALPHA_TEST_FC0` (`[[function_constant(0)]]`).
- **Peak Resource Usage:** In every map, the highest buffer-binding module binds `5` buffers (first `GLCompute` particle-update module), and the highest texture/sampler/total-binding module binds `17` textures, `15` samplers, and `36` total bindings.
- **Verification:** Each `.h3msl` artifact was built and checksum-verified by `tools/build_msl_shaderpack.py` (`magic='H3MS'`, `version=1`, `abi=5`, `pack_table_crc32` matching the companion `.pack` `table_crc32`). All `.pack` and `.h3msl` outputs reside in git-ignored `/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep-<map>/`.

---

## 2. Per-Map Details

### 2.1 `chill.map` (Narrows)
- **Map File:** `local/disc/maps/chill.map` (`97,280,000` bytes)
- **Xenos Extraction & Optimization:** Read in `185.101 ms`; translated `2,226` unique retail shaders (`vs 237`, `ps 1,989`; execution models: `vertex 229`, `tessellation evaluation 0`, `fragment 1,989`, `compute 8`; `+ 2` tessellation helpers, `21` `rect_gs`) in `271.500 ms` on `4` threads (`0` failed). Deduplicated + optimized (`spirv-opt -O`, `51.47 s` on `4` threads) into **`1,086` unique SPIR-V modules** (`63.33 MB -> 46.22 MB`, `27.0%` smaller; `113.3 MB` total pre-dedup SPIR-V).
- **MSL 3.0 Sweep (`spirv-cross` `23.40 s`, `MTLDevice.makeLibrary` `118.69 s`):**
  - `Vertex` (`0`): `103` total, `103` `spirv-cross` PASS, `103` `MTLDevice.makeLibrary` PASS (`0` FAIL) — `102` retail VS + `tess_vs` (`1063`)
  - `Fragment` (`4`): `953` total, `953` `spirv-cross` PASS, `953` `MTLDevice.makeLibrary` PASS (`0` FAIL) — all `953` carry `MOD_FLAG_ALPHA_TEST_FC0`
  - `GLCompute` (`5`): `8` total, `8` `spirv-cross` PASS, `8` `MTLDevice.makeLibrary` PASS (`0` FAIL) — modules `875, 877, 893, 894, 914, 915, 919, 938`
  - `TessellationControl` (`1`): `1` total, `1` `spirv-cross` PASS, `1` `MTLDevice.makeLibrary` PASS (`0` FAIL) — `tess_tcs` (`1064`)
  - `TessellationEvaluation` (`2`): `0`
  - `Geometry` (`3`, skipped): `21` total (`0` PASS, `21` FAIL) — `rect_gs` slots `1065..1085`
  - **Unexpected failures:** **`0`** (`1,065 / 1,065` emitted modules compiled)
- **`XeWords` / BDA (`MOD_FLAG_USES_BDA`):** **`109 / 1,065`** (`vertex: 100`, `compute: 8`, `fragment: 1` at module `953`)
- **Generated Packs (`build/shader-sweep-chill/`):**
  - `chill.pack` (`H3SP` v3, ABI v5): **`13,876,921` bytes** (`13.88 MB`), `header_size=104`, `blob_offset=440,460`, `blob_size=13,436,461` bytes (`13.44 MB` in `6.13 s`), `table_crc32=0xf26dd710`, `xenos_count=2,226`, `tex_count=9,040`, `el_count=991`, `def_count=11,080`, `stream_count=56`, `str_size=18,616`, `tess_vs=1063`, `tess_tcs=1064`, `rect_count=21`
  - `chill.h3msl` (`H3MS` v1, ABI v5): **`7,949,905` bytes** (`7.95 MB`), `header_size=64`, `module_offset=64`, `binding_offset=34,816`, `blob_offset=148,936`, uncompressed MSL `38,809,751` bytes (`38.81 MB`) -> zlib blob `7,800,969` bytes (`7.80 MB`), `table_crc32=0x187afd59`, `pack_table_crc32=0xf26dd710`
  - Bindings: **`14,265`** total (`3,989` buffers, `5,248` textures, `5,028` samplers); peaks: `5` buffers (mod `875`), `17` textures / `15` samplers / `36` total bindings (mod `748`)

### 2.2 `construct.map` (Construct)
- **Map File:** `local/disc/maps/construct.map` (`102,268,928` bytes)
- **Xenos Extraction & Optimization:** Read in `182.830 ms`; translated `2,274` unique retail shaders (`vs 246`, `ps 2,028`; execution models: `vertex 238`, `tessellation evaluation 0`, `fragment 2,028`, `compute 8`; `+ 2` tessellation helpers, `20` `rect_gs`) in `265.634 ms` on `4` threads (`0` failed). Deduplicated + optimized (`spirv-opt -O`, `37.10 s` on `4` threads) into **`1,048` unique SPIR-V modules** (`61.04 MB -> 44.45 MB`, `27.2%` smaller; `116.1 MB` total pre-dedup SPIR-V).
- **MSL 3.0 Sweep (`spirv-cross` `19.92 s`, `MTLDevice.makeLibrary` `119.62 s`):**
  - `Vertex` (`0`): `88` total, `88` `spirv-cross` PASS, `88` `MTLDevice.makeLibrary` PASS (`0` FAIL) — `87` retail VS + `tess_vs` (`1026`)
  - `Fragment` (`4`): `931` total, `931` `spirv-cross` PASS, `931` `MTLDevice.makeLibrary` PASS (`0` FAIL) — all `931` carry `MOD_FLAG_ALPHA_TEST_FC0`
  - `GLCompute` (`5`): `8` total, `8` `spirv-cross` PASS, `8` `MTLDevice.makeLibrary` PASS (`0` FAIL) — modules `882, 884, 900, 901, 921, 922, 926, 945`
  - `TessellationControl` (`1`): `1` total, `1` `spirv-cross` PASS, `1` `MTLDevice.makeLibrary` PASS (`0` FAIL) — `tess_tcs` (`1027`)
  - `TessellationEvaluation` (`2`): `0`
  - `Geometry` (`3`, skipped): `20` total (`0` PASS, `20` FAIL) — `rect_gs` slots `1028..1047`
  - **Unexpected failures:** **`0`** (`1,028 / 1,028` emitted modules compiled)
- **`XeWords` / BDA (`MOD_FLAG_USES_BDA`):** **`94 / 1,028`** (`vertex: 85`, `compute: 8`, `fragment: 1` at module `960`)
- **Generated Packs (`build/shader-sweep-construct/`):**
  - `construct.pack` (`H3SP` v3, ABI v5): **`13,368,599` bytes** (`13.37 MB`), `header_size=104`, `blob_offset=448,808`, `blob_size=12,919,791` bytes (`12.92 MB` in `4.54 s`), `table_crc32=0xc4aea54d`, `xenos_count=2,274`, `tex_count=9,210`, `el_count=1,057`, `def_count=11,348`, `stream_count=56`, `str_size=18,700`, `tess_vs=1026`, `tess_tcs=1027`, `rect_count=20`
  - `construct.h3msl` (`H3MS` v1, ABI v5): **`7,653,249` bytes** (`7.65 MB`), `header_size=64`, `module_offset=64`, `binding_offset=33,600`, `blob_offset=144,896`, uncompressed MSL `37,339,286` bytes (`37.34 MB`) -> zlib blob `7,508,353` bytes (`7.51 MB`), `table_crc32=0x8ecf1bc4`, `pack_table_crc32=0xc4aea54d`
  - Bindings: **`13,912`** total (`3,860` buffers, `5,132` textures, `4,920` samplers); peaks: `5` buffers (mod `882`), `17` textures / `15` samplers / `36` total bindings (mod `754`)

### 2.3 `cyberdyne.map` (The Pit)
- **Map File:** `local/disc/maps/cyberdyne.map` (`100,671,488` bytes)
- **Xenos Extraction & Optimization:** Read in `190.937 ms`; translated `2,328` unique retail shaders (`vs 261`, `ps 2,067`; execution models: `vertex 253`, `tessellation evaluation 0`, `fragment 2,067`, `compute 8`; `+ 2` tessellation helpers, `22` `rect_gs`) in `282.194 ms` on `4` threads (`0` failed). Deduplicated + optimized (`spirv-opt -O`, `42.38 s` on `4` threads) into **`1,093` unique SPIR-V modules** (`63.84 MB -> 46.78 MB`, `26.7%` smaller; `118.2 MB` total pre-dedup SPIR-V).
- **MSL 3.0 Sweep (`spirv-cross` `21.94 s`, `MTLDevice.makeLibrary` `20.68 s`):**
  - `Vertex` (`0`): `124` total, `124` `spirv-cross` PASS, `124` `MTLDevice.makeLibrary` PASS (`0` FAIL) — `123` retail VS + `tess_vs` (`1069`)
  - `Fragment` (`4`): `938` total, `938` `spirv-cross` PASS, `938` `MTLDevice.makeLibrary` PASS (`0` FAIL) — all `938` carry `MOD_FLAG_ALPHA_TEST_FC0`
  - `GLCompute` (`5`): `8` total, `8` `spirv-cross` PASS, `8` `MTLDevice.makeLibrary` PASS (`0` FAIL) — modules `890, 892, 908, 909, 929, 930, 934, 953`
  - `TessellationControl` (`1`): `1` total, `1` `spirv-cross` PASS, `1` `MTLDevice.makeLibrary` PASS (`0` FAIL) — `tess_tcs` (`1070`)
  - `TessellationEvaluation` (`2`): `0`
  - `Geometry` (`3`, skipped): `22` total (`0` PASS, `22` FAIL) — `rect_gs` slots `1071..1092`
  - **Unexpected failures:** **`0`** (`1,071 / 1,071` emitted modules compiled)
- **`XeWords` / BDA (`MOD_FLAG_USES_BDA`):** **`130 / 1,071`** (`vertex: 121`, `compute: 8`, `fragment: 1` at module `968`)
- **Generated Packs (`build/shader-sweep-cyberdyne/`):**
  - `cyberdyne.pack` (`H3SP` v3, ABI v5): **`14,051,853` bytes** (`14.05 MB`), `header_size=104`, `blob_offset=460,364`, `blob_size=13,591,489` bytes (`13.59 MB` in `5.47 s`), `table_crc32=0x154fcf73`, `xenos_count=2,328`, `tex_count=9,130`, `el_count=1,106`, `def_count=11,712`, `stream_count=56`, `str_size=18,764`, `tess_vs=1069`, `tess_tcs=1070`, `rect_count=22`
  - `cyberdyne.h3msl` (`H3MS` v1, ABI v5): **`8,045,267` bytes** (`8.05 MB`), `header_size=64`, `module_offset=64`, `binding_offset=35,040`, `blob_offset=146,968`, uncompressed MSL `39,278,464` bytes (`39.28 MB`) -> zlib blob `7,898,299` bytes (`7.90 MB`), `table_crc32=0xee09aa1d`, `pack_table_crc32=0x154fcf73`
  - Bindings: **`13,991`** total (`4,015` buffers, `5,097` textures, `4,879` samplers); peaks: `5` buffers (mod `890`), `17` textures / `15` samplers / `36` total bindings (mod `762`)

### 2.4 `deadlock.map` (High Ground)
- **Map File:** `local/disc/maps/deadlock.map` (`109,391,872` bytes)
- **Xenos Extraction & Optimization:** Read in `202.847 ms`; translated `2,450` unique retail shaders (`vs 297`, `ps 2,153`; execution models: `vertex 287`, `tessellation evaluation 1`, `fragment 2,153`, `compute 9`; `+ 2` tessellation helpers, `23` `rect_gs`) in `292.801 ms` on `4` threads (`0` failed). Deduplicated + optimized (`spirv-opt -O`, `43.37 s` on `4` threads) into **`1,106` unique SPIR-V modules** (`65.21 MB -> 47.80 MB`, `26.7%` smaller; `126.6 MB` total pre-dedup SPIR-V).
- **MSL 3.0 Sweep (`spirv-cross` `20.06 s`, `MTLDevice.makeLibrary` `15.36 s`):**
  - `Vertex` (`0`): `125` total, `125` `spirv-cross` PASS, `125` `MTLDevice.makeLibrary` PASS (`0` FAIL) — `124` retail VS + `tess_vs` (`1081`)
  - `Fragment` (`4`): `947` total, `947` `spirv-cross` PASS, `947` `MTLDevice.makeLibrary` PASS (`0` FAIL) — all `947` carry `MOD_FLAG_ALPHA_TEST_FC0`
  - `GLCompute` (`5`): `9` total, `9` `spirv-cross` PASS, `9` `MTLDevice.makeLibrary` PASS (`0` FAIL) — modules `895, 897, 913, 914, 934, 935, 939, 958, 1032`
  - `TessellationControl` (`1`): `1` total, `1` `spirv-cross` PASS, `1` `MTLDevice.makeLibrary` PASS (`0` FAIL) — `tess_tcs` (`1082`)
  - `TessellationEvaluation` (`2`): `1` total, `1` `spirv-cross` PASS, `1` `MTLDevice.makeLibrary` PASS (`0` FAIL) — module `1030` (water tessellation)
  - `Geometry` (`3`, skipped): `23` total (`0` PASS, `23` FAIL) — `rect_gs` slots `1083..1105`
  - **Unexpected failures:** **`0`** (`1,083 / 1,083` emitted modules compiled)
- **`XeWords` / BDA (`MOD_FLAG_USES_BDA`):** **`133 / 1,083`** (`vertex: 122`, `compute: 9`, `fragment: 1` at module `973`, `tess_eval: 1` at module `1030`)
- **Generated Packs (`build/shader-sweep-deadlock/`):**
  - `deadlock.pack` (`H3SP` v3, ABI v5): **`14,365,435` bytes** (`14.37 MB`), `header_size=104`, `blob_offset=484,228`, `blob_size=13,881,207` bytes (`13.88 MB` in `5.59 s`), `table_crc32=0x842a7b2e`, `xenos_count=2,450`, `tex_count=9,659`, `el_count=1,361`, `def_count=12,340`, `stream_count=58`, `str_size=19,284`, `tess_vs=1081`, `tess_tcs=1082`, `rect_count=23`
  - `deadlock.h3msl` (`H3MS` v1, ABI v5): **`8,210,504` bytes** (`8.21 MB`), `header_size=64`, `module_offset=64`, `binding_offset=35,456`, `blob_offset=149,752`, uncompressed MSL `40,128,714` bytes (`40.13 MB`) -> zlib blob `8,060,752` bytes (`8.06 MB`), `table_crc32=0xf6b2aca6`, `pack_table_crc32=0x842a7b2e`
  - Bindings: **`14,287`** total (`4,059` buffers, `5,225` textures, `5,003` samplers); peaks: `5` buffers (mod `895`), `17` textures / `15` samplers / `36` total bindings (mod `769`)

### 2.5 `isolation.map` (Isolation)
- **Map File:** `local/disc/maps/isolation.map` (`117,571,584` bytes)
- **Xenos Extraction & Optimization:** Read in `200.478 ms`; translated `2,241` unique retail shaders (`vs 261`, `ps 1,980`; execution models: `vertex 253`, `tessellation evaluation 0`, `fragment 1,980`, `compute 8`; `+ 2` tessellation helpers, `22` `rect_gs`) in `265.478 ms` on `4` threads (`0` failed). Deduplicated + optimized (`spirv-opt -O`, `38.62 s` on `4` threads) into **`1,112` unique SPIR-V modules** (`65.49 MB -> 47.95 MB`, `26.8%` smaller; `114.6 MB` total pre-dedup SPIR-V).
- **MSL 3.0 Sweep (`spirv-cross` `20.69 s`, `MTLDevice.makeLibrary` `118.44 s`):**
  - `Vertex` (`0`): `124` total, `124` `spirv-cross` PASS, `124` `MTLDevice.makeLibrary` PASS (`0` FAIL) — `123` retail VS + `tess_vs` (`1088`)
  - `Fragment` (`4`): `957` total, `957` `spirv-cross` PASS, `957` `MTLDevice.makeLibrary` PASS (`0` FAIL) — all `957` carry `MOD_FLAG_ALPHA_TEST_FC0`
  - `GLCompute` (`5`): `8` total, `8` `spirv-cross` PASS, `8` `MTLDevice.makeLibrary` PASS (`0` FAIL) — modules `899, 901, 917, 918, 938, 939, 943, 962`
  - `TessellationControl` (`1`): `1` total, `1` `spirv-cross` PASS, `1` `MTLDevice.makeLibrary` PASS (`0` FAIL) — `tess_tcs` (`1089`)
  - `TessellationEvaluation` (`2`): `0`
  - `Geometry` (`3`, skipped): `22` total (`0` PASS, `22` FAIL) — `rect_gs` slots `1090..1111`
  - **Unexpected failures:** **`0`** (`1,090 / 1,090` emitted modules compiled)
- **`XeWords` / BDA (`MOD_FLAG_USES_BDA`):** **`130 / 1,090`** (`vertex: 121`, `compute: 8`, `fragment: 1` at module `977`)
- **Generated Packs (`build/shader-sweep-isolation/`):**
  - `isolation.pack` (`H3SP` v3, ABI v5): **`14,371,504` bytes** (`14.37 MB`), `header_size=104`, `blob_offset=443,316`, `blob_size=13,928,188` bytes (`13.93 MB` in `5.07 s`), `table_crc32=0x3af3efc1`, `xenos_count=2,241`, `tex_count=9,066`, `el_count=1,106`, `def_count=11,120`, `stream_count=56`, `str_size=18,576`, `tess_vs=1088`, `tess_tcs=1089`, `rect_count=22`
  - `isolation.h3msl` (`H3MS` v1, ABI v5): **`8,230,072` bytes** (`8.23 MB`), `header_size=64`, `module_offset=64`, `binding_offset=35,648`, `blob_offset=151,048`, uncompressed MSL `40,220,998` bytes (`40.22 MB`) -> zlib blob `8,079,024` bytes (`8.08 MB`), `table_crc32=0x7ec93ebe`, `pack_table_crc32=0x3af3efc1`
  - Bindings: **`14,425`** total (`4,087` buffers, `5,281` textures, `5,057` samplers); peaks: `5` buffers (mod `899`), `17` textures / `15` samplers / `36` total bindings (mod `772`)
