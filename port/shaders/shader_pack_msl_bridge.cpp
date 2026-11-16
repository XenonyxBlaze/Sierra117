/*
 * Thread-safe singleton runtime cache bridging `.h3msl` MSL shader packs
 * to `s_metal_binding_entry` tables for Metal backend consumption.
 * Compiles cleanly under `-std=c++17 -Wall -Wextra -Werror -fno-exceptions -fno-rtti`.
 */

#include "shader_pack_msl_bridge.h"

#include "metal_backend.h"
#include "shader_pack_msl.h"

#include <pthread.h>
#include <stdlib.h>
#include <string.h>

static_assert(static_cast<uint32_t>(H3MSL_BIND_KIND_BUFFER) == static_cast<uint32_t>(k_metal_binding_buffer),
              "buffer binding kind mismatch");
static_assert(static_cast<uint32_t>(H3MSL_BIND_KIND_TEXTURE) == static_cast<uint32_t>(k_metal_binding_texture),
              "texture binding kind mismatch");
static_assert(static_cast<uint32_t>(H3MSL_BIND_KIND_SAMPLER) == static_cast<uint32_t>(k_metal_binding_sampler),
              "sampler binding kind mismatch");

namespace {

struct s_cached_msl_module {
    bool populated;
    char *msl;
    size_t msl_size;
    uint32_t stage;
    uint32_t has_alpha_test;
    s_metal_binding_entry *bindings;
    uint32_t binding_count;
};

struct s_bridge_state {
    pthread_mutex_t mutex;
    s_shader_pack_msl *pack;
    s_cached_msl_module *cache;
    uint32_t module_count;
};

s_bridge_state g_bridge = {
    PTHREAD_MUTEX_INITIALIZER,
    nullptr,
    nullptr,
    0u,
};

struct s_mutex_lock {
    pthread_mutex_t *m;
    explicit s_mutex_lock(pthread_mutex_t *mtx) : m(mtx) { pthread_mutex_lock(m); }
    ~s_mutex_lock() { pthread_mutex_unlock(m); }
    s_mutex_lock(const s_mutex_lock &) = delete;
    s_mutex_lock &operator=(const s_mutex_lock &) = delete;
};

void close_locked()
{
    if (g_bridge.cache) {
        for (uint32_t i = 0; i < g_bridge.module_count; ++i) {
            shader_pack_msl_free(g_bridge.cache[i].msl);
            free(g_bridge.cache[i].bindings);
        }
        free(g_bridge.cache);
        g_bridge.cache = nullptr;
    }
    g_bridge.module_count = 0u;
    if (g_bridge.pack) {
        shader_pack_msl_destroy(g_bridge.pack);
        g_bridge.pack = nullptr;
    }
}

uint8_t convert_binding_kind(uint8_t h3msl_kind)
{
    switch (h3msl_kind) {
    case H3MSL_BIND_KIND_BUFFER:
        return static_cast<uint8_t>(k_metal_binding_buffer);
    case H3MSL_BIND_KIND_TEXTURE:
        return static_cast<uint8_t>(k_metal_binding_texture);
    case H3MSL_BIND_KIND_SAMPLER:
        return static_cast<uint8_t>(k_metal_binding_sampler);
    default:
        return static_cast<uint8_t>(k_metal_binding_buffer);
    }
}

void write_outputs(const s_cached_msl_module &entry,
                   const char **out_msl,
                   size_t *out_size,
                   uint32_t *out_stage,
                   uint32_t *out_has_alpha_test,
                   const s_metal_binding_entry **out_bindings,
                   uint32_t *out_binding_count)
{
    if (out_msl)
        *out_msl = entry.msl;
    if (out_size)
        *out_size = entry.msl_size;
    if (out_stage)
        *out_stage = entry.stage;
    if (out_has_alpha_test)
        *out_has_alpha_test = entry.has_alpha_test;
    if (out_bindings)
        *out_bindings = entry.bindings;
    if (out_binding_count)
        *out_binding_count = entry.binding_count;
}

} // namespace

extern "C" {

int shader_pack_msl_bridge_open(const char *h3msl_path)
{
    if (!h3msl_path || h3msl_path[0] == '\0')
        return -1;

    s_mutex_lock guard(&g_bridge.mutex);

    s_shader_pack_msl *new_pack = nullptr;
    if (shader_pack_msl_load(h3msl_path, &new_pack) != 0 || !new_pack)
        return -1;

    const uint32_t mod_count = shader_pack_msl_module_count(new_pack);
    s_cached_msl_module *new_cache = nullptr;
    if (mod_count > 0u) {
        new_cache = static_cast<s_cached_msl_module *>(
            calloc(mod_count, sizeof(s_cached_msl_module)));
        if (!new_cache) {
            shader_pack_msl_destroy(new_pack);
            return -1;
        }
    }

    close_locked();
    g_bridge.pack = new_pack;
    g_bridge.cache = new_cache;
    g_bridge.module_count = mod_count;
    return 0;
}

int shader_pack_msl_bridge_try_env(void)
{
    const char *env_path = getenv("HALO3_SHADER_PACK_MSL");
    if (!env_path || env_path[0] == '\0') {
        s_mutex_lock guard(&g_bridge.mutex);
        return g_bridge.pack != nullptr ? 0 : -1;
    }
    return shader_pack_msl_bridge_open(env_path);
}

void shader_pack_msl_bridge_close(void)
{
    s_mutex_lock guard(&g_bridge.mutex);
    close_locked();
}

int shader_pack_msl_bridge_is_open(void)
{
    s_mutex_lock guard(&g_bridge.mutex);
    return g_bridge.pack != nullptr ? 1 : 0;
}

int shader_pack_msl_bridge_get_module(uint32_t module_index,
                                      const char **out_msl,
                                      size_t *out_size,
                                      uint32_t *out_stage,
                                      uint32_t *out_has_alpha_test,
                                      const struct s_metal_binding_entry **out_bindings,
                                      uint32_t *out_binding_count)
{
    if (out_msl)
        *out_msl = nullptr;
    if (out_size)
        *out_size = 0u;
    if (out_stage)
        *out_stage = 0u;
    if (out_has_alpha_test)
        *out_has_alpha_test = 0u;
    if (out_bindings)
        *out_bindings = nullptr;
    if (out_binding_count)
        *out_binding_count = 0u;

    s_mutex_lock guard(&g_bridge.mutex);

    if (!g_bridge.pack || !g_bridge.cache || module_index >= g_bridge.module_count)
        return -1;

    s_cached_msl_module &entry = g_bridge.cache[module_index];
    if (entry.populated) {
        write_outputs(entry, out_msl, out_size, out_stage, out_has_alpha_test,
                      out_bindings, out_binding_count);
        return 0;
    }

    s_shader_pack_msl_module_info info;
    memset(&info, 0, sizeof(info));
    if (shader_pack_msl_module_info(g_bridge.pack, module_index, &info) != 0 || !info.translated)
        return -1;

    char *msl_buf = nullptr;
    size_t msl_size = 0u;
    if (shader_pack_msl_inflate(g_bridge.pack, module_index, &msl_buf, &msl_size) != 0 || !msl_buf) {
        shader_pack_msl_free(msl_buf);
        return -1;
    }

    uint32_t src_bcount = 0u;
    const s_shader_pack_msl_binding *src_bindings =
        shader_pack_msl_bindings(g_bridge.pack, module_index, &src_bcount);

    s_metal_binding_entry *dst_bindings = nullptr;
    if (src_bcount > 0u) {
        if (!src_bindings) {
            shader_pack_msl_free(msl_buf);
            return -1;
        }
        dst_bindings = static_cast<s_metal_binding_entry *>(
            calloc(src_bcount, sizeof(s_metal_binding_entry)));
        if (!dst_bindings) {
            shader_pack_msl_free(msl_buf);
            return -1;
        }
        for (uint32_t i = 0; i < src_bcount; ++i) {
            const s_shader_pack_msl_binding &sb = src_bindings[i];
            dst_bindings[i].set = (sb.set > 0xFFu) ? 0xFFu : static_cast<uint8_t>(sb.set);
            dst_bindings[i].binding = sb.binding;
            dst_bindings[i].kind = convert_binding_kind(sb.kind);
            dst_bindings[i].metal_index = static_cast<uint16_t>(sb.metal_index);
        }
    }

    entry.populated = true;
    entry.msl = msl_buf;
    entry.msl_size = msl_size;
    entry.stage = static_cast<uint32_t>(info.stage);
    entry.has_alpha_test = static_cast<uint32_t>(info.has_alpha_test);
    entry.bindings = dst_bindings;
    entry.binding_count = src_bcount;

    write_outputs(entry, out_msl, out_size, out_stage, out_has_alpha_test,
                  out_bindings, out_binding_count);
    return 0;
}

} // extern "C"
