/*
 * Clean-room C++17 runtime loader for `.h3msl` (v1) companion MSL 3.0 shader packs.
 * Compiles cleanly under `-std=c++17 -Wall -Wextra -Werror -fno-exceptions -fno-rtti`
 * and links against `-lz`.
 */

#include "shader_pack_msl.h"

#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

static_assert(offsetof(s_h3msl_file_header, magic) == 0x00, "header.magic offset");
static_assert(offsetof(s_h3msl_file_header, version) == 0x04, "header.version offset");
static_assert(offsetof(s_h3msl_file_header, header_size) == 0x08, "header.header_size offset");
static_assert(offsetof(s_h3msl_file_header, file_size) == 0x0C, "header.file_size offset");
static_assert(offsetof(s_h3msl_file_header, source_abi_version) == 0x10, "header.source_abi_version offset");
static_assert(offsetof(s_h3msl_file_header, module_count) == 0x14, "header.module_count offset");
static_assert(offsetof(s_h3msl_file_header, module_offset) == 0x18, "header.module_offset offset");
static_assert(offsetof(s_h3msl_file_header, translated_count) == 0x1C, "header.translated_count offset");
static_assert(offsetof(s_h3msl_file_header, skipped_count) == 0x20, "header.skipped_count offset");
static_assert(offsetof(s_h3msl_file_header, binding_count) == 0x24, "header.binding_count offset");
static_assert(offsetof(s_h3msl_file_header, binding_offset) == 0x28, "header.binding_offset offset");
static_assert(offsetof(s_h3msl_file_header, blob_size) == 0x2C, "header.blob_size offset");
static_assert(offsetof(s_h3msl_file_header, blob_offset) == 0x30, "header.blob_offset offset");
static_assert(offsetof(s_h3msl_file_header, table_crc32) == 0x34, "header.table_crc32 offset");
static_assert(offsetof(s_h3msl_file_header, pack_table_crc32) == 0x38, "header.pack_table_crc32 offset");
static_assert(offsetof(s_h3msl_file_header, reserved) == 0x3C, "header.reserved offset");

static_assert(offsetof(s_h3msl_file_module, blob_offset) == 0x00, "module.blob_offset offset");
static_assert(offsetof(s_h3msl_file_module, compressed_size) == 0x04, "module.compressed_size offset");
static_assert(offsetof(s_h3msl_file_module, msl_size) == 0x08, "module.msl_size offset");
static_assert(offsetof(s_h3msl_file_module, msl_crc32) == 0x0C, "module.msl_crc32 offset");
static_assert(offsetof(s_h3msl_file_module, stage) == 0x10, "module.stage offset");
static_assert(offsetof(s_h3msl_file_module, flags) == 0x11, "module.flags offset");
static_assert(offsetof(s_h3msl_file_module, binding_count) == 0x12, "module.binding_count offset");
static_assert(offsetof(s_h3msl_file_module, first_binding) == 0x14, "module.first_binding offset");
static_assert(offsetof(s_h3msl_file_module, spirv_hash_lo) == 0x18, "module.spirv_hash_lo offset");
static_assert(offsetof(s_h3msl_file_module, spirv_hash_hi) == 0x1C, "module.spirv_hash_hi offset");

static_assert(offsetof(s_h3msl_file_binding, kind) == 0x00, "binding.kind offset");
static_assert(offsetof(s_h3msl_file_binding, msl_slot) == 0x01, "binding.msl_slot offset");
static_assert(offsetof(s_h3msl_file_binding, abi_slot) == 0x02, "binding.abi_slot offset");
static_assert(offsetof(s_h3msl_file_binding, subtype) == 0x03, "binding.subtype offset");
static_assert(offsetof(s_h3msl_file_binding, spirv_set) == 0x04, "binding.spirv_set offset");
static_assert(offsetof(s_h3msl_file_binding, spirv_binding) == 0x06, "binding.spirv_binding offset");

struct s_shader_pack_msl {
    uint8_t *raw_data;
    size_t raw_size;
    s_h3msl_file_header header;
    const s_h3msl_file_module *modules;
    s_shader_pack_msl_binding *bindings;
    const uint8_t *blob;
};

namespace {

const char *g_last_error = "";

int fail_err(const char *msg)
{
    g_last_error = msg;
    return -1;
}

uint32_t compute_crc32(const uint8_t *data, size_t size)
{
    uLong crc = crc32(0L, Z_NULL, 0);
    size_t offset = 0;
    while (offset < size) {
        size_t remaining = size - offset;
        uInt chunk = (remaining > static_cast<size_t>(UINT_MAX))
                         ? UINT_MAX
                         : static_cast<uInt>(remaining);
        crc = crc32(crc, data + offset, chunk);
        offset += chunk;
    }
    return static_cast<uint32_t>(crc & 0xFFFFFFFFu);
}

int validate_and_init(s_shader_pack_msl *pack)
{
    if (pack->raw_size < H3MSL_HEADER_SIZE)
        return fail_err("h3msl: file smaller than 64-byte header");

    memcpy(&pack->header, pack->raw_data, sizeof(s_h3msl_file_header));
    const s_h3msl_file_header &h = pack->header;

    if (h.magic != H3MSL_MAGIC)
        return fail_err("h3msl: bad magic (expected 'H3MS')");
    if (h.version != H3MSL_PACK_VERSION)
        return fail_err("h3msl: unsupported pack version");
    if (h.header_size != H3MSL_HEADER_SIZE)
        return fail_err("h3msl: unexpected header_size");
    if (static_cast<uint64_t>(h.file_size) != static_cast<uint64_t>(pack->raw_size))
        return fail_err("h3msl: file_size mismatch");
    if (h.reserved != 0u)
        return fail_err("h3msl: non-zero reserved header field");

    if (h.module_offset != h.header_size || (h.module_offset & 3u) != 0u ||
        (h.binding_offset & 3u) != 0u || (h.blob_offset & 3u) != 0u) {
        return fail_err("h3msl: unaligned or unexpected table offsets");
    }

    const uint64_t mod_end =
        static_cast<uint64_t>(h.module_offset) +
        static_cast<uint64_t>(h.module_count) * H3MSL_MODULE_SIZE;
    if (mod_end > h.binding_offset)
        return fail_err("h3msl: module table overflows binding_offset");

    const uint64_t bind_end =
        static_cast<uint64_t>(h.binding_offset) +
        static_cast<uint64_t>(h.binding_count) * H3MSL_BINDING_SIZE;
    if (bind_end > h.blob_offset)
        return fail_err("h3msl: binding table overflows blob_offset");

    const uint64_t blob_end =
        static_cast<uint64_t>(h.blob_offset) + static_cast<uint64_t>(h.blob_size);
    if (blob_end != static_cast<uint64_t>(h.file_size))
        return fail_err("h3msl: blob_offset + blob_size != file_size");

    const size_t crc_len = static_cast<size_t>(h.blob_offset - h.header_size);
    const uint32_t actual_table_crc = compute_crc32(pack->raw_data + h.header_size, crc_len);
    if (actual_table_crc != h.table_crc32)
        return fail_err("h3msl: table_crc32 mismatch");

    pack->modules = reinterpret_cast<const s_h3msl_file_module *>(pack->raw_data + h.module_offset);
    pack->blob = pack->raw_data + h.blob_offset;

    uint32_t obs_translated = 0;
    uint32_t obs_skipped = 0;
    for (uint32_t i = 0; i < h.module_count; ++i) {
        const s_h3msl_file_module &m = pack->modules[i];
        if ((m.flags & H3MSL_MOD_FLAG_TRANSLATED) != 0u) {
            ++obs_translated;
            if (m.compressed_size == 0u || m.msl_size == 0u)
                return fail_err("h3msl: translated module has zero size");
            const uint64_t payload_end =
                static_cast<uint64_t>(m.blob_offset) + static_cast<uint64_t>(m.compressed_size);
            if (payload_end > h.blob_size)
                return fail_err("h3msl: module blob range out of bounds");
            const uint64_t bind_slice_end =
                static_cast<uint64_t>(m.first_binding) + static_cast<uint64_t>(m.binding_count);
            if (bind_slice_end > h.binding_count)
                return fail_err("h3msl: module binding slice out of bounds");
        } else {
            ++obs_skipped;
            if (m.compressed_size != 0u || m.msl_size != 0u || m.binding_count != 0u)
                return fail_err("h3msl: skipped module has non-zero payload or bindings");
        }
    }

    if (obs_translated != h.translated_count || obs_skipped != h.skipped_count ||
        obs_translated + obs_skipped != h.module_count) {
        return fail_err("h3msl: translated/skipped counts disagree with header");
    }

    if (h.binding_count > 0u) {
        pack->bindings = static_cast<s_shader_pack_msl_binding *>(
            calloc(h.binding_count, sizeof(s_shader_pack_msl_binding)));
        if (!pack->bindings)
            return fail_err("h3msl: out of memory allocating binding table");

        const s_h3msl_file_binding *file_bindings =
            reinterpret_cast<const s_h3msl_file_binding *>(pack->raw_data + h.binding_offset);
        for (uint32_t i = 0; i < h.binding_count; ++i) {
            const s_h3msl_file_binding &fb = file_bindings[i];
            if (fb.kind > H3MSL_BIND_KIND_SAMPLER)
                return fail_err("h3msl: invalid binding kind");
            pack->bindings[i].set = fb.spirv_set;
            pack->bindings[i].binding = fb.spirv_binding;
            pack->bindings[i].metal_index = fb.msl_slot;
            pack->bindings[i].kind = fb.kind;
            pack->bindings[i].abi_slot = fb.abi_slot;
            pack->bindings[i].subtype = fb.subtype;
        }
    }

    return 0;
}

} // namespace

extern "C" {

const char *shader_pack_msl_last_error(void)
{
    return g_last_error;
}

int shader_pack_msl_load_memory(const void *data, size_t size, s_shader_pack_msl **out)
{
    if (!out)
        return fail_err("h3msl: null out pointer");
    *out = nullptr;

    if (!data || size < H3MSL_HEADER_SIZE)
        return fail_err("h3msl: null or truncated memory buffer");

    s_shader_pack_msl *pack = static_cast<s_shader_pack_msl *>(calloc(1, sizeof(s_shader_pack_msl)));
    if (!pack)
        return fail_err("h3msl: out of memory");

    pack->raw_data = static_cast<uint8_t *>(malloc(size));
    if (!pack->raw_data) {
        free(pack);
        return fail_err("h3msl: out of memory copying pack");
    }
    memcpy(pack->raw_data, data, size);
    pack->raw_size = size;

    if (validate_and_init(pack) != 0) {
        shader_pack_msl_destroy(pack);
        return -1;
    }

    *out = pack;
    return 0;
}

int shader_pack_msl_load(const char *path, s_shader_pack_msl **out)
{
    if (!out)
        return fail_err("h3msl: null out pointer");
    *out = nullptr;

    if (!path || path[0] == '\0')
        return fail_err("h3msl: null or empty path");

    FILE *fp = fopen(path, "rb");
    if (!fp)
        return fail_err("h3msl: failed to open file");

    if (fseeko(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        return fail_err("h3msl: failed to seek end of file");
    }
    off_t fsize = ftello(fp);
    if (fsize < static_cast<off_t>(H3MSL_HEADER_SIZE)) {
        fclose(fp);
        return fail_err("h3msl: file smaller than header or ftello failed");
    }
    if (fseeko(fp, 0, SEEK_SET) != 0) {
        fclose(fp);
        return fail_err("h3msl: failed to seek start of file");
    }

    const size_t size = static_cast<size_t>(fsize);
    s_shader_pack_msl *pack = static_cast<s_shader_pack_msl *>(calloc(1, sizeof(s_shader_pack_msl)));
    if (!pack) {
        fclose(fp);
        return fail_err("h3msl: out of memory");
    }

    pack->raw_data = static_cast<uint8_t *>(malloc(size));
    if (!pack->raw_data) {
        fclose(fp);
        free(pack);
        return fail_err("h3msl: out of memory reading file");
    }
    pack->raw_size = size;

    size_t total_read = 0;
    while (total_read < size) {
        size_t n = fread(pack->raw_data + total_read, 1, size - total_read, fp);
        if (n == 0) {
            fclose(fp);
            shader_pack_msl_destroy(pack);
            return fail_err("h3msl: short read");
        }
        total_read += n;
    }
    fclose(fp);

    if (validate_and_init(pack) != 0) {
        shader_pack_msl_destroy(pack);
        return -1;
    }

    *out = pack;
    return 0;
}

void shader_pack_msl_destroy(s_shader_pack_msl *pack)
{
    if (!pack)
        return;
    free(pack->bindings);
    free(pack->raw_data);
    free(pack);
}

uint32_t shader_pack_msl_module_count(const s_shader_pack_msl *pack)
{
    return pack ? pack->header.module_count : 0u;
}

uint32_t shader_pack_msl_translated_count(const s_shader_pack_msl *pack)
{
    return pack ? pack->header.translated_count : 0u;
}

uint32_t shader_pack_msl_skipped_count(const s_shader_pack_msl *pack)
{
    return pack ? pack->header.skipped_count : 0u;
}

uint32_t shader_pack_msl_abi_version(const s_shader_pack_msl *pack)
{
    return pack ? pack->header.source_abi_version : 0u;
}

uint32_t shader_pack_msl_table_crc32(const s_shader_pack_msl *pack)
{
    return pack ? pack->header.table_crc32 : 0u;
}

uint32_t shader_pack_msl_pack_table_crc32(const s_shader_pack_msl *pack)
{
    return pack ? pack->header.pack_table_crc32 : 0u;
}

int shader_pack_msl_module_info(const s_shader_pack_msl *pack, uint32_t module_index,
                                struct s_shader_pack_msl_module_info *out)
{
    if (!pack || !out)
        return fail_err("h3msl: null argument to module_info");
    if (module_index >= pack->header.module_count)
        return fail_err("h3msl: module_index out of range");

    const s_h3msl_file_module &m = pack->modules[module_index];
    memset(out, 0, sizeof(*out));
    out->module_index = module_index;
    out->stage = m.stage;
    out->flags = m.flags;
    out->translated = (m.flags & H3MSL_MOD_FLAG_TRANSLATED) != 0u ? 1u : 0u;
    out->has_alpha_test = (m.flags & H3MSL_MOD_FLAG_ALPHA_TEST_FC0) != 0u ? 1u : 0u;
    out->uses_bda = (m.flags & H3MSL_MOD_FLAG_USES_BDA) != 0u ? 1u : 0u;
    out->binding_count = m.binding_count;
    out->binding_offset = m.first_binding;
    out->msl_size = m.msl_size;
    out->compressed_size = m.compressed_size;
    out->msl_crc32 = m.msl_crc32;
    out->spirv_hash_lo = m.spirv_hash_lo;
    out->spirv_hash_hi = m.spirv_hash_hi;
    return 0;
}

int shader_pack_msl_inflate(const s_shader_pack_msl *pack, uint32_t module_index,
                            char **out_buf, size_t *out_size)
{
    if (out_buf)
        *out_buf = nullptr;
    if (out_size)
        *out_size = 0;

    if (!pack || !out_buf || !out_size)
        return fail_err("h3msl: null argument to inflate");
    if (module_index >= pack->header.module_count)
        return fail_err("h3msl: module_index out of range");

    const s_h3msl_file_module &m = pack->modules[module_index];
    if ((m.flags & H3MSL_MOD_FLAG_TRANSLATED) == 0u || m.compressed_size == 0u || m.msl_size == 0u)
        return fail_err("h3msl: module is skipped (not translated)");

    const size_t out_cap = static_cast<size_t>(m.msl_size);
    char *buf = static_cast<char *>(malloc(out_cap + 1u));
    if (!buf)
        return fail_err("h3msl: out of memory allocating MSL buffer");

    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    strm.next_in = const_cast<Bytef *>(reinterpret_cast<const Bytef *>(pack->blob + m.blob_offset));
    strm.avail_in = static_cast<uInt>(m.compressed_size);
    strm.next_out = reinterpret_cast<Bytef *>(buf);
    strm.avail_out = static_cast<uInt>(m.msl_size);

    int zret = inflateInit(&strm);
    if (zret != Z_OK) {
        free(buf);
        return fail_err("h3msl: inflateInit failed");
    }

    zret = inflate(&strm, Z_FINISH);
    const uLong total_out = strm.total_out;
    inflateEnd(&strm);

    if (zret != Z_STREAM_END || total_out != static_cast<uLong>(m.msl_size)) {
        free(buf);
        return fail_err("h3msl: zlib inflate failed or size mismatch");
    }

    const uint32_t actual_crc = compute_crc32(reinterpret_cast<const uint8_t *>(buf), out_cap);
    if (actual_crc != m.msl_crc32) {
        free(buf);
        return fail_err("h3msl: inflated MSL CRC-32 mismatch");
    }

    buf[out_cap] = '\0';
    *out_buf = buf;
    *out_size = out_cap;
    return 0;
}

void shader_pack_msl_free(void *buf)
{
    free(buf);
}

const struct s_shader_pack_msl_binding *shader_pack_msl_bindings(const s_shader_pack_msl *pack,
                                                                 uint32_t module_index,
                                                                 uint32_t *out_count)
{
    if (out_count)
        *out_count = 0u;
    if (!pack || module_index >= pack->header.module_count)
        return nullptr;

    const s_h3msl_file_module &m = pack->modules[module_index];
    if (m.binding_count == 0u || !pack->bindings)
        return nullptr;

    if (out_count)
        *out_count = m.binding_count;
    return &pack->bindings[m.first_binding];
}

} // extern "C"
