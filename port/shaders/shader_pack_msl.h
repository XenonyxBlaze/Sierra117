#ifndef PORT_SHADERS_SHADER_PACK_MSL_H
#define PORT_SHADERS_SHADER_PACK_MSL_H

/*
 * Clean-room C++17 runtime loader for `.h3msl` (v1) companion MSL 3.0 shader packs.
 * Format specification: docs/R3_MSL_PACK_FORMAT.md
 * Offline builder:      tools/build_msl_shaderpack.py
 */

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define H3MSL_MAGIC         0x534D3348u /* 'H3MS' little-endian */
#define H3MSL_PACK_VERSION  1u
#define H3MSL_HEADER_SIZE   64u
#define H3MSL_MODULE_SIZE   32u
#define H3MSL_BINDING_SIZE  8u

enum e_h3msl_stage {
    H3MSL_STAGE_VERTEX       = 0,
    H3MSL_STAGE_FRAGMENT     = 1,
    H3MSL_STAGE_COMPUTE      = 2,
    H3MSL_STAGE_TESS_CONTROL = 3,
    H3MSL_STAGE_TESS_EVAL    = 4,
    H3MSL_STAGE_GEOMETRY     = 5,
    H3MSL_STAGE_UNKNOWN      = 0xFF
};

enum e_h3msl_module_flags {
    H3MSL_MOD_FLAG_TRANSLATED     = 1u << 0,
    H3MSL_MOD_FLAG_ALPHA_TEST_FC0 = 1u << 1,
    H3MSL_MOD_FLAG_USES_BDA       = 1u << 2
};

enum e_h3msl_binding_kind {
    H3MSL_BIND_KIND_BUFFER  = 0, /* [[buffer(N)]] */
    H3MSL_BIND_KIND_TEXTURE = 1, /* [[texture(N)]] */
    H3MSL_BIND_KIND_SAMPLER = 2  /* [[sampler(N)]] */
};

enum e_h3msl_buffer_subtype {
    H3MSL_BUF_XE_SYSTEM           = 0,
    H3MSL_BUF_XE_FLOAT_VS         = 1,
    H3MSL_BUF_XE_FLOAT_PS         = 2,
    H3MSL_BUF_XE_BOOL_LOOP        = 3,
    H3MSL_BUF_XE_FETCH            = 4,
    H3MSL_BUF_XE_VERTEX_FETCH     = 5,
    H3MSL_BUF_SPV_TESS_LEVEL      = 6,
    H3MSL_BUF_SPV_INDIRECT_PARAMS = 7,
    H3MSL_BUF_UNKNOWN             = 0xFF
};

enum e_h3msl_texture_subtype {
    H3MSL_TEX_2D      = 0,
    H3MSL_TEX_3D      = 1,
    H3MSL_TEX_CUBE    = 2,
    H3MSL_TEX_STACKED = 3
};

/* ---- On-disk binary structures (little-endian) ---- */

struct s_h3msl_file_header {
    uint32_t magic;              /* H3MSL_MAGIC */
    uint32_t version;            /* H3MSL_PACK_VERSION */
    uint32_t header_size;        /* H3MSL_HEADER_SIZE (64) */
    uint32_t file_size;          /* Total .h3msl file size in bytes */
    uint32_t source_abi_version; /* Source XE_ABI_VERSION (e.g. 5) */
    uint32_t module_count;       /* Total module slots (matches .pack v3) */
    uint32_t module_offset;      /* Byte offset to s_h3msl_file_module[module_count] */
    uint32_t translated_count;   /* Modules with H3MSL_MOD_FLAG_TRANSLATED */
    uint32_t skipped_count;      /* Untranslatable stub modules */
    uint32_t binding_count;      /* Total s_h3msl_file_binding entries */
    uint32_t binding_offset;     /* Byte offset to s_h3msl_file_binding[binding_count] */
    uint32_t blob_size;          /* Total compressed blob size in bytes */
    uint32_t blob_offset;        /* Byte offset to zlib streams (4-byte aligned) */
    uint32_t table_crc32;        /* IEEE CRC-32 of data[header_size .. blob_offset) */
    uint32_t pack_table_crc32;   /* Source .pack v3 table_crc32, or 0 */
    uint32_t reserved;           /* 0 */
};

struct s_h3msl_file_module {
    uint32_t blob_offset;     /* Relative to header.blob_offset */
    uint32_t compressed_size; /* Zlib stream length (0 if skipped) */
    uint32_t msl_size;        /* Uncompressed UTF-8 MSL length (0 if skipped) */
    uint32_t msl_crc32;       /* IEEE CRC-32 of uncompressed MSL (0 if skipped) */
    uint8_t  stage;           /* e_h3msl_stage */
    uint8_t  flags;           /* H3MSL_MOD_FLAG_* bitmask */
    uint16_t binding_count;   /* Number of bindings for this module */
    uint32_t first_binding;   /* Starting index in binding table */
    uint32_t spirv_hash_lo;   /* Low 32 bits of 64-bit FNV-1a of source SPIR-V */
    uint32_t spirv_hash_hi;   /* High 32 bits of 64-bit FNV-1a of source SPIR-V */
};

struct s_h3msl_file_binding {
    uint8_t  kind;          /* e_h3msl_binding_kind */
    uint8_t  msl_slot;      /* Compacted Metal slot index N */
    uint8_t  abi_slot;      /* XE_BINDING_* (0..5) or fetch constant (0..31) or 0xFE/0xFF */
    uint8_t  subtype;       /* Buffer/texture/sampler subtype */
    uint16_t spirv_set;     /* Original SPIR-V descriptor set (0, 1, or 0xFFFF) */
    uint16_t spirv_binding; /* Original SPIR-V binding (or 0xFFFF) */
};

#ifdef __cplusplus
static_assert(sizeof(s_h3msl_file_header) == H3MSL_HEADER_SIZE, "s_h3msl_file_header size");
static_assert(sizeof(s_h3msl_file_module) == H3MSL_MODULE_SIZE, "s_h3msl_file_module size");
static_assert(sizeof(s_h3msl_file_binding) == H3MSL_BINDING_SIZE, "s_h3msl_file_binding size");
#endif

/* ---- Runtime API ---- */

typedef struct s_shader_pack_msl s_shader_pack_msl;

struct s_shader_pack_msl_module_info {
    uint32_t module_index;
    uint8_t  stage;          /* e_h3msl_stage */
    uint8_t  flags;          /* H3MSL_MOD_FLAG_* bitmask */
    uint8_t  translated;     /* 1 if translated, 0 if skipped stub */
    uint8_t  has_alpha_test; /* 1 if H3MSL_MOD_FLAG_ALPHA_TEST_FC0 is set */
    uint8_t  uses_bda;       /* 1 if H3MSL_MOD_FLAG_USES_BDA is set */
    uint8_t  reserved[1];
    uint16_t binding_count;  /* Number of entries in binding table slice */
    uint32_t binding_offset; /* First index in binding table */
    uint32_t msl_size;       /* Uncompressed MSL UTF-8 length in bytes */
    uint32_t compressed_size;
    uint32_t msl_crc32;
    uint32_t spirv_hash_lo;
    uint32_t spirv_hash_hi;
};

struct s_shader_pack_msl_binding {
    uint16_t set;         /* Original SPIR-V descriptor set (0, 1, or 0xFFFF) */
    uint16_t binding;     /* Original SPIR-V binding (or 0xFFFF) */
    uint8_t  metal_index; /* Compacted Metal [[buffer(N)]], [[texture(N)]], or [[sampler(N)]] */
    uint8_t  kind;        /* e_h3msl_binding_kind */
    uint8_t  abi_slot;    /* XE_BINDING_* or Xenos fetch constant 0..31 */
    uint8_t  subtype;     /* Buffer/texture/sampler subtype */
};

/* Loads and validates a `.h3msl` pack from disk (magic, version, table bounds, table CRC-32).
 * Returns 0 on success and stores the handle in *out; returns < 0 on failure. */
int shader_pack_msl_load(const char *path, s_shader_pack_msl **out);

/* Loads and validates a `.h3msl` pack from an in-memory buffer (copied).
 * Returns 0 on success and stores the handle in *out; returns < 0 on failure. */
int shader_pack_msl_load_memory(const void *data, size_t size, s_shader_pack_msl **out);

/* Destroys a loaded shader pack (safe to pass NULL). */
void shader_pack_msl_destroy(s_shader_pack_msl *pack);

/* Returns the last error string for diagnostics (static storage). */
const char *shader_pack_msl_last_error(void);

/* Pack header summary queries. */
uint32_t shader_pack_msl_module_count(const s_shader_pack_msl *pack);
uint32_t shader_pack_msl_translated_count(const s_shader_pack_msl *pack);
uint32_t shader_pack_msl_skipped_count(const s_shader_pack_msl *pack);
uint32_t shader_pack_msl_abi_version(const s_shader_pack_msl *pack);
uint32_t shader_pack_msl_table_crc32(const s_shader_pack_msl *pack);
uint32_t shader_pack_msl_pack_table_crc32(const s_shader_pack_msl *pack);

/* Queries metadata for module_index in [0, module_count). Returns 0 on success, < 0 on error. */
int shader_pack_msl_module_info(const s_shader_pack_msl *pack, uint32_t module_index,
                                struct s_shader_pack_msl_module_info *out);

/* Inflates the zlib-compressed MSL 3.0 UTF-8 source for module_index and verifies its CRC-32.
 * Allocates a NUL-terminated buffer (*out_buf)[*out_size] == '\0' (caller frees with
 * shader_pack_msl_free or free()). Returns 0 on success, < 0 if skipped/invalid/corrupt. */
int shader_pack_msl_inflate(const s_shader_pack_msl *pack, uint32_t module_index,
                            char **out_buf, size_t *out_size);

/* Frees a buffer returned by shader_pack_msl_inflate (safe to pass NULL). */
void shader_pack_msl_free(void *buf);

/* Returns the compacted binding slice for module_index, writing its length to *out_count.
 * Returns NULL when the module has 0 bindings or on invalid arguments. */
const struct s_shader_pack_msl_binding *shader_pack_msl_bindings(const s_shader_pack_msl *pack,
                                                                 uint32_t module_index,
                                                                 uint32_t *out_count);

#ifdef __cplusplus
}
#endif

#endif /* PORT_SHADERS_SHADER_PACK_MSL_H */
