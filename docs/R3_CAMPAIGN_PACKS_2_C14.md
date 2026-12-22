# R3 — Campaign Maps Batch 2 (`100_citadel`, `110_hc`, `120_halo`, `130_epilogue`) MSL 3.0 Sweep & `.h3msl` Pack Validation (Cycle 14)

**Date:** December 19, 2026  
**Worktree / Branch:** `worktrees/maps-campaign-2` (`feat/maps-campaign-2`)  
**Host:** macOS (`x86_64`), AMD Radeon Pro 5300M (`MTLCreateSystemDefaultDevice`)  
**Sweep Script:** [`tools/sweep_map_shaders_msl.sh`](../tools/sweep_map_shaders_msl.sh) (`JOBS=4 bash tools/sweep_map_shaders_msl.sh --map "$M" --out "build/shader-sweep-$M"`)  
**Pack Builder:** [`tools/build_msl_shaderpack.py`](../tools/build_msl_shaderpack.py) (`python3 tools/build_msl_shaderpack.py "build/shader-sweep-$M" --reuse-msl "build/shader-sweep-$M/msl" --out "build/shader-sweep-$M/$M.h3msl"`)  
**Shared Inputs:**
- Maps directory: `/Users/ibm/projects/halo3/halo-3-macos/local/disc/maps/{100_citadel,110_hc,120_halo,130_epilogue}.map`
- Executable: `/Users/ibm/projects/halo3/halo-3-macos/local/reference/default.pe` (`19,496,960` bytes, `14` embedded shader functions)
- Xenos SPIR-V Packer: `/Users/ibm/projects/halo3/halo-3-macos/build/tools/shaderpack --xenos` (ABI version `5`)
- Translator: `/opt/local/bin/spirv-cross --msl --msl-version 30000`
- Compiler: `MTLDevice.makeLibrary(source:options:)` with `MTLLanguageVersion.version3_0`

---

## 1. Cross-Map Summary (`4 / 4` Maps Clean, `0` Unexpected Failures)

All four late-campaign maps achieved **`100%` pass rates (`0` failures)** across both `spirv-cross --msl --msl-version 30000` and `MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`) on every non-Geometry module (`4,751 / 4,751` emitted MSL modules compiled cleanly on AMD Radeon Pro 5300M; `91` `rect_gs` Geometry helper modules skipped as expected).

| Map | Mission | `.map` Size (B) | Retail Shaders (`vs` / `ps`) | Unique SPIR-V Modules | Stage Breakdown (`VS` / `FS` / `CS` / `TCS` / `TES` / `GS` skipped) | `spirv-cross` PASS / FAIL | `MTLDevice.makeLibrary` PASS / FAIL | Unexpected Failures | `XeWords` / BDA Modules | `.pack` Size (B) | `.h3msl` Size (B) | `.h3msl` Bindings |
| --- | --- | ---: | ---: | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `100_citadel` | *The Covenant* | 506,966,016 | 3,366 (`276` / `3,090`) | 1,460 | `137` / `1,288` / `9` / `1` / `1` / `24` | 1,436 / 24 | 1,436 / 0 | **0** | 145 | 19,130,098 | 10,868,574 | 19,795 |
| `110_hc` | *Cortana* | 289,099,776 | 2,327 (`252` / `2,075`) | 1,105 | `116` / `955` / `9` / `1` / `1` / `23` | 1,082 / 23 | 1,082 / 0 | **0** | 124 | 14,191,329 | 8,112,507 | 14,282 |
| `120_halo` | *Halo* | 398,577,664 | 3,008 (`282` / `2,726`) | 1,298 | `115` / `1,152` / `8` / `1` / `0` / `22` | 1,276 / 22 | 1,276 / 0 | **0** | 121 | 16,794,773 | 9,561,393 | 17,391 |
| `130_epilogue` | *Epilogue* | 142,884,864 | 2,057 (`248` / `1,809`) | 979 | `114` / `834` / `8` / `1` / `0` / `22` | 957 / 22 | 957 / 0 | **0** | 120 | 12,238,247 | 7,005,510 | 12,208 |
| **Total** | **4 Campaign Maps** | **1,337,528,320** | **10,758** (`1,058` / `9,700`) | **4,842** | `482` / `4,229` / `34` / `4` / `2` / `91` | **4,751 / 91** | **4,751 / 0** | **0** | **510** | **62,354,447** | **35,547,984** | **63,676** |

> [!NOTE]
> All `91` `spirv-cross` failures across the four maps are `OpExecutionModel Geometry` (`rect_gs`) helper shaders for `D3DPT_RECTLIST`, each failing with `SPIRV-Cross threw an exception: MSL cannot emit arrays-of-arrays in input and output variables.` Metal does not support Geometry Shaders; `D3DPT_RECTLIST` expansion is handled on the vertex path. Notice also that `120_halo` and `130_epilogue` contain `0` retail `TessellationEvaluation` (`shaders\water`) modules (hence `8` compute shaders instead of `9` and `0` `TES` modules), while still emitting the `tess_vs` and `tess_tcs` helper pair (`2` helpers total).

---

## 2. Per-Map Details

### 2.1 `100_citadel.map` (*The Covenant*)

- **Input:** `/Users/ibm/projects/halo3/halo-3-macos/local/disc/maps/100_citadel.map` (`506,966,016` bytes)
- **Extraction & Optimization (`shaderpack --xenos`, `JOBS=4`):**
  - Map read: `522.262 ms`
  - Retail shaders translated: `3,366` unique retail shaders (`vs 276`, `ps 3,090`; execution models `vertex 266`, `tessellation evaluation 1`, `fragment 3,090`, `compute 9`; plus `2` tessellation helpers and `24` rectangle-list geometry shaders) in `285.993 ms` (`0` failed)
  - Deduplication + `spirv-opt -O`: `1,460` unique SPIR-V modules, `87.09 MB -> 63.49 MB` (`27.1%` smaller) in `1m5.03s` (`175.8 MB` total pre-dedup SPIR-V)
- **Validation Sweep (`JOBS=4`):**
  - `spirv-cross --msl --msl-version 30000`: `1,436 / 1,460` passed, `24 / 1,460` failed (`29.41 s`)
  - `MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`, AMD Radeon Pro 5300M): **`1,436 / 1,436` passed, `0` failed** (`158.18 s`)
  - Unexpected (non-Geometry) failures: **`0`**

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | 137 | 137 | 0 | 137 | 0 | `136` retail VS + `tess_vs` (`1434`) |
| `Fragment` (`4`) | `fragment` | 1,288 | 1,288 | 0 | 1,288 | 0 | All carry `[[function_constant(0)]]` |
| `GLCompute` (`5`) | `kernel` | 9 | 9 | 0 | 9 | 0 | Modules `1226, 1228, 1244, 1245, 1265, 1266, 1270, 1289, 1352` |
| `TessellationControl` (`1`) | `kernel` | 1 | 1 | 0 | 1 | 0 | `tess_tcs` (`1435`, `1,285` B MSL, `2` bindings) |
| `TessellationEvaluation` (`2`) | `vertex` (`[[patch]]`) | 1 | 1 | 0 | 1 | 0 | `shaders\water` (`1350`, `128,775` B MSL, `12` bindings, `flags=0x5`) |
| `Geometry` (`3`) | *(unsupported)* | 24 | 0 | 24 | — | — | `rect_gs` (`1436..1459`) |
| **Total** | | **1,460** | **1,436** | **24** | **1,436** | **0** | **`100%` non-Geometry pass** |

- **`.pack` (`H3SP` v3, ABI v5):** `build/shader-sweep-100_citadel/100_citadel.pack`, **`19,130,098` bytes** (`19.13 MB`), `header_size=104`, `1,460` modules, `18,463,222`-byte compressed blob (`blob_offset=666,876`, `8.58 s`), `table_crc32=0x6390e527`, `xenos_count=3,366`, `tex_count=14,372`, `el_count=1,221`, `def_count=17,144`, `stream_count=58`, `tess_vs=1434`, `tess_tcs=1435`, `rect_count=24`.
- **`.h3msl` (`H3MS` v1, ABI v5):** `build/shader-sweep-100_citadel/100_citadel.h3msl`, **`10,868,574` bytes** (`10.87 MB`), `header_size=64`, `module_offset=64`, `binding_offset=46,784`, `blob_offset=205,144`, `10,663,430`-byte zlib blob (`53,006,792` B uncompressed MSL, `79.88%` compression), `table_crc32=0x9629ad03`, `pack_table_crc32=0x6390e527`.
  - **Modules:** `1,460` total (`1,436` translated, `24` skipped `1436..1459`).
  - **Bindings:** **`19,795`** total (`5,463` buffers, `7,318` textures, `7,014` samplers). Peak per-module resources: `5` buffers (mod `464`, `shaders\cortana`), `18` textures & `16` samplers / `38` total bindings (mod `1359`, `shaders\shader_templates\_7_2_0_2_1_2_0_3_1_0`).
  - **`XeWords*` / BDA (`H3MSL_MOD_FLAG_USES_BDA`):** **`145`** total (`134` `vertex`, `9` `compute`, `1` `tess_eval` [`1350`, `shaders\water`], `1` `fragment` [`1304`, `rasterizer\shaders\screenshot_memexport`, stream `c5`, `flags=0x7`, `14,063` B MSL, `7` bindings]).
  - **Alpha-test `function_constant(0)` (`H3MSL_MOD_FLAG_ALPHA_TEST_FC0`):** `1,288 / 1,288` `fragment` modules.

---

### 2.2 `110_hc.map` (*Cortana*)

- **Input:** `/Users/ibm/projects/halo3/halo-3-macos/local/disc/maps/110_hc.map` (`289,099,776` bytes)
- **Extraction & Optimization (`shaderpack --xenos`, `JOBS=4`):**
  - Map read: `463.329 ms`
  - Retail shaders translated: `2,327` unique retail shaders (`vs 252`, `ps 2,075`; execution models `vertex 242`, `tessellation evaluation 1`, `fragment 2,075`, `compute 9`; plus `2` tessellation helpers and `23` rectangle-list geometry shaders) in `299.475 ms` (`0` failed)
  - Deduplication + `spirv-opt -O`: `1,105` unique SPIR-V modules, `64.59 MB -> 47.26 MB` (`26.8%` smaller) in `44.40 s` (`120.6 MB` total pre-dedup SPIR-V)
- **Validation Sweep (`JOBS=4`):**
  - `spirv-cross --msl --msl-version 30000`: `1,082 / 1,105` passed, `23 / 1,105` failed (`20.64 s`)
  - `MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`, AMD Radeon Pro 5300M): **`1,082 / 1,082` passed, `0` failed** (`37.92 s`)
  - Unexpected (non-Geometry) failures: **`0`**

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | 116 | 116 | 0 | 116 | 0 | `115` retail VS + `tess_vs` (`1080`) |
| `Fragment` (`4`) | `fragment` | 955 | 955 | 0 | 955 | 0 | All carry `[[function_constant(0)]]` |
| `GLCompute` (`5`) | `kernel` | 9 | 9 | 0 | 9 | 0 | Modules `884, 886, 902, 903, 923, 924, 928, 947, 1014` |
| `TessellationControl` (`1`) | `kernel` | 1 | 1 | 0 | 1 | 0 | `tess_tcs` (`1081`, `1,285` B MSL, `2` bindings) |
| `TessellationEvaluation` (`2`) | `vertex` (`[[patch]]`) | 1 | 1 | 0 | 1 | 0 | `shaders\water` (`1012`, `128,775` B MSL, `12` bindings, `flags=0x5`) |
| `Geometry` (`3`) | *(unsupported)* | 23 | 0 | 23 | — | — | `rect_gs` (`1082..1104`) |
| **Total** | | **1,105** | **1,082** | **23** | **1,082** | **0** | **`100%` non-Geometry pass** |

- **`.pack` (`H3SP` v3, ABI v5):** `build/shader-sweep-110_hc/110_hc.pack`, **`14,191,329` bytes** (`14.19 MB`), `header_size=104`, `1,105` modules, `13,732,749`-byte compressed blob (`blob_offset=458,580`, `5.26 s`), `table_crc32=0xdc7d173a`, `xenos_count=2,327`, `tex_count=9,385`, `el_count=1,106`, `def_count=11,524`, `stream_count=58`, `tess_vs=1080`, `tess_tcs=1081`, `rect_count=23`.
- **`.h3msl` (`H3MS` v1, ABI v5):** `build/shader-sweep-110_hc/110_hc.h3msl`, **`8,112,507` bytes** (`8.11 MB`), `header_size=64`, `module_offset=64`, `binding_offset=35,424`, `blob_offset=149,680`, `7,962,827`-byte zlib blob (`39,692,723` B uncompressed MSL, `79.94%` compression), `table_crc32=0x2d063aae`, `pack_table_crc32=0xdc7d173a`.
  - **Modules:** `1,105` total (`1,082` translated, `23` skipped `1082..1104`).
  - **Bindings:** **`14,282`** total (`4,064` buffers, `5,216` textures, `5,002` samplers). Peak per-module resources: `5` buffers (mod `722`, `shaders\cortana`), `16` textures & `14` samplers / `34` total bindings (mod `552`, `shaders\shader_templates\_3_2_0_1_1_2_0_0_0_1`).
  - **`XeWords*` / BDA (`H3MSL_MOD_FLAG_USES_BDA`):** **`124`** total (`113` `vertex`, `9` `compute`, `1` `tess_eval` [`1012`, `shaders\water`], `1` `fragment` [`962`, `rasterizer\shaders\screenshot_memexport`, stream `c5`, `flags=0x7`, `14,063` B MSL, `7` bindings]).
  - **Alpha-test `function_constant(0)` (`H3MSL_MOD_FLAG_ALPHA_TEST_FC0`):** `955 / 955` `fragment` modules.

---

### 2.3 `120_halo.map` (*Halo*)

- **Input:** `/Users/ibm/projects/halo3/halo-3-macos/local/disc/maps/120_halo.map` (`398,577,664` bytes)
- **Extraction & Optimization (`shaderpack --xenos`, `JOBS=4`):**
  - Map read: `575.03 ms`
  - Retail shaders translated: `3,008` unique retail shaders (`vs 282`, `ps 2,726`; execution models `vertex 274`, `tessellation evaluation 0`, `fragment 2,726`, `compute 8`; plus `2` tessellation helpers and `22` rectangle-list geometry shaders) in `362.846 ms` (`0` failed)
  - Deduplication + `spirv-opt -O`: `1,298` unique SPIR-V modules, `76.52 MB -> 55.70 MB` (`27.2%` smaller) in `49.42 s` (`157.2 MB` total pre-dedup SPIR-V)
- **Validation Sweep (`JOBS=4`):**
  - `spirv-cross --msl --msl-version 30000`: `1,276 / 1,298` passed, `22 / 1,298` failed (`26.41 s`)
  - `MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`, AMD Radeon Pro 5300M): **`1,276 / 1,276` passed, `0` failed** (`51.26 s`)
  - Unexpected (non-Geometry) failures: **`0`**

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | 115 | 115 | 0 | 115 | 0 | `114` retail VS + `tess_vs` (`1274`) |
| `Fragment` (`4`) | `fragment` | 1,152 | 1,152 | 0 | 1,152 | 0 | All carry `[[function_constant(0)]]` |
| `GLCompute` (`5`) | `kernel` | 8 | 8 | 0 | 8 | 0 | Modules `1102, 1104, 1120, 1121, 1141, 1142, 1146, 1165` |
| `TessellationControl` (`1`) | `kernel` | 1 | 1 | 0 | 1 | 0 | `tess_tcs` (`1275`, `1,285` B MSL, `2` bindings) |
| `TessellationEvaluation` (`2`) | — | 0 | — | — | — | — | No `shaders\water` in `120_halo` |
| `Geometry` (`3`) | *(unsupported)* | 22 | 0 | 22 | — | — | `rect_gs` (`1276..1297`) |
| **Total** | | **1,298** | **1,276** | **22** | **1,276** | **0** | **`100%` non-Geometry pass** |

- **`.pack` (`H3SP` v3, ABI v5):** `build/shader-sweep-120_halo/120_halo.pack`, **`16,794,773` bytes** (`16.79 MB`), `header_size=104`, `1,298` modules, `16,199,677`-byte compressed blob (`blob_offset=595,096`, `6.09 s`), `table_crc32=0x42eb4ff1`, `xenos_count=3,008`, `tex_count=12,340`, `el_count=1,279`, `def_count=15,312`, `stream_count=56`, `tess_vs=1274`, `tess_tcs=1275`, `rect_count=22`.
- **`.h3msl` (`H3MS` v1, ABI v5):** `build/shader-sweep-120_halo/120_halo.h3msl`, **`9,561,393` bytes** (`9.56 MB`), `header_size=64`, `module_offset=64`, `binding_offset=41,600`, `blob_offset=180,728`, `9,380,665`-byte zlib blob (`46,630,144` B uncompressed MSL, `79.88%` compression), `table_crc32=0x4f96e9db`, `pack_table_crc32=0x42eb4ff1`.
  - **Modules:** `1,298` total (`1,276` translated, `22` skipped `1276..1297`).
  - **Bindings:** **`17,391`** total (`4,823` buffers, `6,418` textures, `6,150` samplers). Peak per-module resources: `5` buffers (mod `970`, `shaders\cortana`), `16` textures & `14` samplers / `34` total bindings (mod `606`, `shaders\shader_templates\_0_2_0_1_1_2_1_0_0_1`).
  - **`XeWords*` / BDA (`H3MSL_MOD_FLAG_USES_BDA`):** **`121`** total (`112` `vertex`, `8` `compute`, `1` `fragment` [`1180`, `rasterizer\shaders\screenshot_memexport`, stream `c5`, `flags=0x7`, `14,063` B MSL, `7` bindings]).
  - **Alpha-test `function_constant(0)` (`H3MSL_MOD_FLAG_ALPHA_TEST_FC0`):** `1,152 / 1,152` `fragment` modules.

---

### 2.4 `130_epilogue.map` (*Epilogue*)

- **Input:** `/Users/ibm/projects/halo3/halo-3-macos/local/disc/maps/130_epilogue.map` (`142,884,864` bytes)
- **Extraction & Optimization (`shaderpack --xenos`, `JOBS=4`):**
  - Map read: `274.718 ms`
  - Retail shaders translated: `2,057` unique retail shaders (`vs 248`, `ps 1,809`; execution models `vertex 240`, `tessellation evaluation 0`, `fragment 1,809`, `compute 8`; plus `2` tessellation helpers and `22` rectangle-list geometry shaders) in `281.428 ms` (`0` failed)
  - Deduplication + `spirv-opt -O`: `979` unique SPIR-V modules, `55.48 MB -> 40.70 MB` (`26.6%` smaller) in `38.68 s` (`104.7 MB` total pre-dedup SPIR-V)
- **Validation Sweep (`JOBS=4`):**
  - `spirv-cross --msl --msl-version 30000`: `957 / 979` passed, `22 / 979` failed (`16.67 s`)
  - `MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`, AMD Radeon Pro 5300M): **`957 / 957` passed, `0` failed** (`98.93 s`)
  - Unexpected (non-Geometry) failures: **`0`**

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | 114 | 114 | 0 | 114 | 0 | `113` retail VS + `tess_vs` (`955`) |
| `Fragment` (`4`) | `fragment` | 834 | 834 | 0 | 834 | 0 | All carry `[[function_constant(0)]]` |
| `GLCompute` (`5`) | `kernel` | 8 | 8 | 0 | 8 | 0 | Modules `756, 758, 774, 775, 795, 796, 800, 819` |
| `TessellationControl` (`1`) | `kernel` | 1 | 1 | 0 | 1 | 0 | `tess_tcs` (`956`, `1,285` B MSL, `2` bindings) |
| `TessellationEvaluation` (`2`) | — | 0 | — | — | — | — | No `shaders\water` in `130_epilogue` |
| `Geometry` (`3`) | *(unsupported)* | 22 | 0 | 22 | — | — | `rect_gs` (`957..978`) |
| **Total** | | **979** | **957** | **22** | **957** | **0** | **`100%` non-Geometry pass** |

- **`.pack` (`H3SP` v3, ABI v5):** `build/shader-sweep-130_epilogue/130_epilogue.pack`, **`12,238,247` bytes** (`12.24 MB`), `header_size=104`, `979` modules, `11,833,911`-byte compressed blob (`blob_offset=404,336`, `4.50 s`), `table_crc32=0x38a1acd0`, `xenos_count=2,057`, `tex_count=8,018`, `el_count=1,061`, `def_count=10,180`, `stream_count=56`, `tess_vs=955`, `tess_tcs=956`, `rect_count=22`.
- **`.h3msl` (`H3MS` v1, ABI v5):** `build/shader-sweep-130_epilogue/130_epilogue.h3msl`, **`7,005,510` bytes** (`7.01 MB`), `header_size=64`, `module_offset=64`, `binding_offset=31,392`, `blob_offset=129,056`, `6,876,454`-byte zlib blob (`34,259,810` B uncompressed MSL, `79.93%` compression), `table_crc32=0x6f7f6038`, `pack_table_crc32=0x38a1acd0`.
  - **Modules:** `979` total (`957` translated, `22` skipped `957..978`).
  - **Bindings:** **`12,208`** total (`3,568` buffers, `4,409` textures, `4,231` samplers). Peak per-module resources: `5` buffers (mod `367`, `shaders\cortana`), `17` textures & `15` samplers / `36` total bindings (mod `608`, `shaders\shader_templates\_0_2_0_1_1_2_5_0_0_1`).
  - **`XeWords*` / BDA (`H3MSL_MOD_FLAG_USES_BDA`):** **`120`** total (`111` `vertex`, `8` `compute`, `1` `fragment` [`834`, `rasterizer\shaders\screenshot_memexport`, stream `c5`, `flags=0x7`, `14,063` B MSL, `7` bindings]).
  - **Alpha-test `function_constant(0)` (`H3MSL_MOD_FLAG_ALPHA_TEST_FC0`):** `834 / 834` `fragment` modules.
