# R3 — Unified All-Maps Retail Shader Pack & MSL 3.0 Validation (Cycle 15)

**Date:** December 19, 2026  
**Worktree / Branch:** `worktrees/unified-allmaps-pack` (`feat/unified-allmaps-pack`)  
**Host:** macOS (`x86_64`), `AMD Radeon Pro 5300M` (`MTLCreateSystemDefaultDevice`, `MTLLanguageVersion.version3_0`)  
**Builder Script:** [`tools/build_allmaps_msl_pack.sh`](../tools/build_allmaps_msl_pack.sh) (`JOBS=16`)  
**Companion Pack Builder:** [`tools/build_msl_shaderpack.py`](../tools/build_msl_shaderpack.py) (`--reuse-msl`)  
**Shared Inputs (read-only):**
- Maps dir: `/Users/ibm/projects/halo3/halo-3-macos/local/disc/maps/` (`25` `.map` files: `mainmenu`, `005_intro`..`130_epilogue`, `chill`..`zanzibar`, `campaign`, `shared`)
- Executable: `/Users/ibm/projects/halo3/halo-3-macos/local/reference/default.pe` (`19,496,960` bytes, `14` embedded shader functions)
- Xenos SPIR-V Packer: `/Users/ibm/projects/halo3/halo-3-macos/build/tools/shaderpack --all --xenos --xenos-abi 5`
- Translator: `/opt/local/bin/spirv-cross --msl --msl-version 30000`
- Compiler: `MTLDevice.makeLibrary(source:options:)` (`MTLLanguageVersion.version3_0`)

---

## 1. Executive Summary

Running `tools/build_allmaps_msl_pack.sh` (`-j 16`) across all `25` retail `.map` files and `default.pe` produced a single cross-map deduplicated **`halo3_shaders.pack`** (`41.34 MB`) and companion **`halo3_shaders.h3msl`** (`23.24 MB`) under `/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep-all/`:

- **Cross-map retail shaders:** **`8,341`** unique retail Xenos shaders (`vs 309`, `ps 8,032`) translated on `16` threads in `586.23 ms` (`0` failed).
- **Cross-map unique SPIR-V modules:** **`2,896`** (`189.83 MB -> 136.72 MB` after `spirv-opt -O`, `28.0%` smaller, `35.14 s` on `16` threads; `448.2 MB` total SPIR-V across all shader references).
- **MSL 3.0 Validation (`AMD Radeon Pro 5300M`):** **`2,872 / 2,872`** non-Geometry modules passed both `spirv-cross --msl --msl-version 30000` and `MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`), with **`0` unexpected failures**. The `24` skipped modules are `D3DPT_RECTLIST` `OpExecutionModel Geometry` (`rect_gs`) helpers, which Metal does not use.
- **Disk Savings vs. 23 Individual Packs:** Combined unified size is **`64,575,265` bytes (`64.58 MB`)** vs. **`536,614,609` bytes (`536.61 MB`)** across the `23` per-map `.pack` + `.h3msl` pairs — saving **`472,039,344` bytes (`472.04 MB`, `87.97%`)**.

---

## 2. Command & Pipeline Timings

```bash
cd /Users/ibm/projects/halo3/halo-3-macos
bash /Users/ibm/projects/halo3/worktrees/unified-allmaps-pack/tools/build_allmaps_msl_pack.sh
```

| Stage | Tool / Command | Elapsed |
| --- | --- | ---: |
| 1. Map read, Xenos -> SPIR-V, `spirv-opt -O`, `.pack` write | `shaderpack --all --xenos --xenos-abi 5 -j 16` | `47.51 s` (`4.67 s` map read, `0.59 s` translate, `35.14 s` `spirv-opt -O`, `4.45 s` zlib) |
| 2. Parallel SPIR-V -> MSL 3.0 | `spirv-cross --msl --msl-version 30000` (`xargs -P 16`) | `27.76 s` |
| 3. Parallel Metal compilation | `MTLDevice.makeLibrary` (`MTLLanguageVersion.version3_0`) | `295.65 s` |
| 4. Companion `.h3msl` pack + CRC/zlib verify | `tools/build_msl_shaderpack.py --reuse-msl -j 16` | `37.46 s` |

---

## 3. Stage Breakdown & Validation Results

| SPIR-V `OpExecutionModel` | MSL Entry Kind | Total Modules | `spirv-cross` PASS | `spirv-cross` FAIL | `MTLDevice.makeLibrary` PASS | `MTLDevice.makeLibrary` FAIL | Notes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | --- |
| `Vertex` (`0`) | `vertex` | `137` | `137` | `0` | `137` | `0` | `136` retail VS + `tess_vs` (`2870`) |
| `Fragment` (`4`) | `fragment` | `2,724` | `2,724` | `0` | `2,724` | `0` | All `2,724` carry `[[function_constant(0)]]` (`ALPHA_TEST_FC0`) |
| `GLCompute` (`5`) | `kernel` | `9` | `9` | `0` | `9` | `0` | Modules `663, 665, 681, 682, 702, 703, 707, 726, 786` |
| `TessellationControl` (`1`) | `kernel` | `1` | `1` | `0` | `1` | `0` | `tess_tcs` (`2871`) |
| `TessellationEvaluation` (`2`) | `vertex` (`[[patch]]`) | `1` | `1` | `0` | `1` | `0` | Module `784` (`128,775` B MSL, `12` bindings, `MOD_FLAG_USES_BDA`) |
| `Geometry` (`3`) | *(skipped)* | `24` | `0` | `24` | — | — | `rect_gs` (`2872..2895`) |
| **Total** | | **`2,896`** | **`2,872`** | **`24`** | **`2,872`** | **`0`** | **`0` unexpected failures** |

All `24` `spirv-cross` failures are `OpExecutionModel Geometry` (`rect_gs`) modules failing with:
```text
SPIRV-Cross threw an exception: MSL cannot emit arrays-of-arrays in input and output variables.
```
Metal does not support Geometry Shaders; `D3DPT_RECTLIST` quad expansion is handled on the vertex path.

---

## 4. Artifact Metadata & Binding Breakdown

### 4.1 `halo3_shaders.pack` (`H3SP` v3, ABI `v5`)
- **Path:** `/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep-all/halo3_shaders.pack`
- **File size:** **`41,339,345` bytes** (`41.34 MB`), `header_size=104`, `module_offset=104`, `blob_offset=1,647,332`
- **Compressed SPIR-V blob:** `39,692,013` bytes (`39.69 MB`), `table_crc32=0xa0be720d`
- **Header counts:** `module_count=2,896`, `xenos_count=8,341`, `tex_count=37,258`, `el_count=1,435`, `def_count=43,800`, `stream_count=58`, `str_size=46,068`, `tess_vs=2870`, `tess_tcs=2871`, `rect_count=24`

### 4.2 `halo3_shaders.h3msl` (`H3MS` v1, ABI `v5`)
- **Path:** `/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep-all/halo3_shaders.h3msl`
- **File size:** **`23,235,920` bytes** (`23.24 MB`), `header_size=64`, `module_offset=64`, `binding_offset=92,736`, `blob_offset=446,824`
- **MSL payload:** `113,654,676` bytes (`113.65 MB`) uncompressed UTF-8 MSL -> `22,789,096` bytes (`22.79 MB`) zlib blob
- **CRCs:** `table_crc32=0xa1aaf7e0`, `pack_table_crc32=0xa0be720d` (matches `halo3_shaders.pack`)
- **Modules:** `2,896` total (`2,872` translated, `24` skipped)
- **Bindings:** **`44,261`** total (`11,092` buffer, `16,964` texture, `16,205` sampler)
  - Max per-module: `5` buffers (mod `460`), `18` textures / `16` samplers / `38` total bindings (mod `1928`)
- **Module flags:**
  - `MOD_FLAG_USES_BDA` (`XeWords`): **`145`** modules (`134` `vertex`, `9` `compute`, `1` `tess_eval` [`784`], `1` `fragment` [`741`, `7` bindings, `14,063` B MSL])
  - `MOD_FLAG_ALPHA_TEST_FC0`: **`2,724`** modules (`2,724 / 2,724` `fragment`)

---

## 5. Cross-Map Deduplication & Disk Savings vs. 23 Individual Packs

Comparing the unified all-maps pack against the sum of all `23` individual per-map packs built under `/Users/ibm/projects/halo3/halo-3-macos/build/shader-sweep*` (`mainmenu`, `005_intro`..`130_epilogue`, `chill`..`zanzibar`):

| Metric | Sum of 23 Individual Packs | Unified All-Maps Pack | Reduction / Savings |
| --- | ---: | ---: | ---: |
| Retail shader entries (`xenos_count`) | `58,253` | `8,341` | `-49,912` (`85.68%` fewer) |
| SPIR-V modules (`module_count`) | `26,356` | `2,896` | `-23,460` (`89.01%` fewer) |
| Translated MSL 3.0 modules | `25,844` | `2,872` | `-22,972` (`88.89%` fewer) |
| `.h3msl` binding entries | `346,103` | `44,261` | `-301,842` (`87.21%` fewer) |
| `.pack` size | `341,595,511` B (`341.60 MB`) | `41,339,345` B (`41.34 MB`) | **`300,256,166` B (`300.26 MB`, `87.90%`)** |
| `.h3msl` size | `195,019,098` B (`195.02 MB`) | `23,235,920` B (`23.24 MB`) | **`171,783,178` B (`171.78 MB`, `88.09%`)** |
| **Combined (`.pack` + `.h3msl`)** | **`536,614,609` B (`536.61 MB`)** | **`64,575,265` B (`64.58 MB`)** | **`472,039,344` B (`472.04 MB`, `87.97%`)** |
