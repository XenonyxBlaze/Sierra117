# R3 — `.h3msl` Companion MSL Shader Pack Binary Format (v1)

**Generator:** [`tools/build_msl_shaderpack.py`](../tools/build_msl_shaderpack.py)  
**Companion To:** `s_shader_pack_file_header_v3` (`SHADER_PACK_VERSION_XENOS = 3`, `'H3SP'`) in `halo-3-reloaded/port/shaders/shader_pack.h`  
**Register ABI:** `xenos_spirv_abi.h` (`XE_ABI_VERSION = 5`)

---

## 1. Design Goals

1. **1:1 Module ID Indexing:** Every entry `i` in `[0, module_count)` corresponds directly to module index `i` of the companion `.pack` v3 file (or `<work>/modules/<i>.spv`). Untranslatable modules (such as `D3DPT_RECTLIST` `OpExecutionModel Geometry` modules) occupy a zero-size stub slot (`compressed_size = 0`, `msl_size = 0`, `flags & H3MSL_MOD_FLAG_TRANSLATED == 0`) so module indices remain identical across `.pack` and `.h3msl`.
2. **Zlib-Compressed MSL 3.0 Source Strings:** Each translated module's UTF-8 Metal Shading Language 3.0 source (`spirv-cross --msl --msl-version 30000`) is compressed with RFC 1950 zlib (level 9) and checksummed with IEEE 802.3 CRC-32, matching `shader_pack.cpp`'s `z_inflate*` and `crc32` infrastructure.
3. **Zero-Parse Runtime Binding Table:** Because `spirv-cross` compacts `[[buffer(N)]]`, `[[texture(N)]]`, and `[[sampler(N)]]` indices per module in SPIR-V `OpVariable` order, each module records its exact `(kind, msl_slot, abi_slot, subtype, spirv_set, spirv_binding)` slice in the binding table so `metal_backend.mm` can bind resources directly without parsing MSL source text or invoking `MTLRenderPipelineReflection`.

---

## 2. File Layout (Little-Endian, 4-Byte Aligned)

```text
+--------------------------------------------------+  offset 0
| s_h3msl_file_header (64 bytes)                   |
+--------------------------------------------------+  module_offset (64)
| s_h3msl_file_module[module_count] (32 B each)    |
+--------------------------------------------------+  binding_offset (4-byte aligned)
| s_h3msl_file_binding[binding_count] (8 B each)   |
+--------------------------------------------------+  blob_offset (4-byte aligned)
| zlib (RFC 1950) compressed MSL UTF-8 streams     |
+--------------------------------------------------+  file_size
```

`table_crc32` covers the exact byte range `[header_size, blob_offset)` (all metadata tables between the fixed header and the compressed blob).

---

## 3. Binary Structures

### 3.1 `s_h3msl_file_header` (64 bytes)

| Offset | Type | Field | Description |
| ---: | --- | --- | --- |
| `0x00` | `uint32_t` | `magic` | `0x534D3348u` (`'H3MS'` in little-endian bytes `H 3 M S`) |
| `0x04` | `uint32_t` | `version` | `1u` (`H3MSL_PACK_VERSION`) |
| `0x08` | `uint32_t` | `header_size` | `64u` (`sizeof(s_h3msl_file_header)`) |
| `0x0C` | `uint32_t` | `file_size` | Total `.h3msl` file size in bytes |
| `0x10` | `uint32_t` | `source_abi_version` | Source `XE_ABI_VERSION` (`5` for ABI v5, `0` if unknown) |
| `0x14` | `uint32_t` | `module_count` | Total module slots (matches `.pack` v3 `module_count`) |
| `0x18` | `uint32_t` | `module_offset` | Byte offset to `s_h3msl_file_module[module_count]` |
| `0x1C` | `uint32_t` | `translated_count` | Number of modules with `H3MSL_MOD_FLAG_TRANSLATED` set |
| `0x20` | `uint32_t` | `skipped_count` | Number of untranslatable stub modules (`module_count - translated_count`) |
| `0x24` | `uint32_t` | `binding_count` | Total `s_h3msl_file_binding` records across all modules |
| `0x28` | `uint32_t` | `binding_offset` | Byte offset to `s_h3msl_file_binding[binding_count]` |
| `0x2C` | `uint32_t` | `blob_size` | Total size of compressed blob in bytes |
| `0x30` | `uint32_t` | `blob_offset` | Byte offset to start of zlib streams (4-byte aligned) |
| `0x34` | `uint32_t` | `table_crc32` | IEEE CRC-32 of `data[header_size .. blob_offset)` |
| `0x38` | `uint32_t` | `pack_table_crc32` | Source `.pack` v3 `table_crc32` if built from/alongside `.pack`, else `0` |
| `0x3C` | `uint32_t` | `reserved` | `0` |

### 3.2 `s_h3msl_file_module` (32 bytes)

| Offset | Type | Field | Description |
| ---: | --- | --- | --- |
| `0x00` | `uint32_t` | `blob_offset` | Byte offset relative to `header.blob_offset` |
| `0x04` | `uint32_t` | `compressed_size` | Zlib stream length in bytes (`0` if skipped) |
| `0x08` | `uint32_t` | `msl_size` | Uncompressed UTF-8 MSL source length in bytes (`0` if skipped) |
| `0x0C` | `uint32_t` | `msl_crc32` | IEEE CRC-32 of uncompressed UTF-8 MSL source (`0` if skipped) |
| `0x10` | `uint8_t` | `stage` | `e_h3msl_stage`: `0=vertex`, `1=fragment`, `2=compute`, `3=tess_control`, `4=tess_eval`, `5=geometry`, `0xff=unknown` |
| `0x11` | `uint8_t` | `flags` | Bitmask: `bit 0` (`1`) = `translated`, `bit 1` (`2`) = `has_alpha_test_fc0`, `bit 2` (`4`) = `uses_bda` (`XeWords*`) |
| `0x12` | `uint16_t` | `binding_count` | Number of `s_h3msl_file_binding` entries for this module |
| `0x14` | `uint32_t` | `first_binding` | Starting index into the binding table |
| `0x18` | `uint32_t` | `spirv_hash_lo` | Low 32 bits of 64-bit FNV-1a hash of source SPIR-V module |
| `0x1C` | `uint32_t` | `spirv_hash_hi` | High 32 bits of 64-bit FNV-1a hash of source SPIR-V module |

### 3.3 `s_h3msl_file_binding` (8 bytes)

| Offset | Type | Field | Description |
| ---: | --- | --- | --- |
| `0x00` | `uint8_t` | `kind` | `0 = buffer ([[buffer(N)]])`, `1 = texture ([[texture(N)]])`, `2 = sampler ([[sampler(N)]])` |
| `0x01` | `uint8_t` | `msl_slot` | Compacted Metal slot index `N` |
| `0x02` | `uint8_t` | `abi_slot` | For `buffer`: `XE_BINDING_*` (`0..5`, or `0xFE`/`0xFF` for TCS helper buffers). For `texture`/`sampler`: Xenos fetch constant `0..31`. |
| `0x03` | `uint8_t` | `subtype` | For `buffer`: `0=XeSystem`, `1=XeFloatVS`, `2=XeFloatPS`, `3=XeBoolLoop`, `4=XeFetch`, `5=XeVertexFetch`, `6=spvTessLevel`, `7=spvIndirectParams`. For `texture`: `0=2D`, `1=3D`, `2=Cube`, `3=Stacked (2D array)`. For `sampler`: `XE_SAMPLER_*` variant (`0..5`). |
| `0x04` | `uint16_t` | `spirv_set` | Original SPIR-V descriptor set (`0` or `1`; `0xFFFF` for SPIRV-Cross synthetic TCS buffers) |
| `0x06` | `uint16_t` | `spirv_binding` | Original SPIR-V binding (`0..5` in set 0, `0..319` in set 1; `0xFFFF` for synthetic TCS buffers) |

---

## 4. Runtime Consumption Notes

- At load time, validate `magic`, `version == 1`, `header_size == 64`, `file_size`, table bounds (`4`-byte aligned), and `table_crc32`.
- Decompress module `i` on first use into a buffer of size `msl_size + 1` (appending `'\0'`), verify `crc32 == msl_crc32`, and pass to `[MTLDevice newLibraryWithSource:options:error:]` with `MTLLanguageVersion3_0`.
- For fragment shaders with `flags & H3MSL_MOD_FLAG_ALPHA_TEST_FC0`, specialize `function_constant(0)` (`alpha_test_enable`) via `MTLFunctionConstantValues`.
- Iterate `bindings[first_binding .. first_binding + binding_count)` to map each `XE_BINDING_*` / `tf{fetch}` resource to its compacted `[[buffer(N)]]`, `[[texture(N)]]`, and `[[sampler(N)]]` slot.
