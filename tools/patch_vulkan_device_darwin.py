#!/usr/bin/env python3
"""
Surgical anchor patcher that derives vulkan_device_darwin.cpp from
halo-3-reloaded/port/sdk/d3d/vulkan_device.cpp for the macOS Metal 3 backend.

Fails loudly if any anchor is missing or ambiguous. Never copies the 17k-LOC
upstream file into git.
"""

from __future__ import annotations

import argparse
import os
import sys
from pathlib import Path


ANCHORS: list[tuple[str, str, str]] = [
    (
        "apple_includes",
        '#include "gpu_backend.h"\n#include "gpu_fastpath.h"\n',
        '#include "gpu_backend.h"\n'
        '#ifdef __APPLE__\n'
        '#include "metal_backend.h"\n'
        '#include "metal_rect_expand.h"\n'
        '#if __has_include("shader_pack_msl.h")\n'
        '#include "shader_pack_msl.h"\n'
        '#else\n'
        '#include "../../shaders/shader_pack_msl.h"\n'
        '#endif\n'
        '#if __has_include("shader_pack_msl_bridge.h")\n'
        '#include "shader_pack_msl_bridge.h"\n'
        '#define HALO3_HAS_SHADER_PACK_MSL_BRIDGE 1\n'
        '#elif __has_include("../../shaders/shader_pack_msl_bridge.h")\n'
        '#include "../../shaders/shader_pack_msl_bridge.h"\n'
        '#define HALO3_HAS_SHADER_PACK_MSL_BRIDGE 1\n'
        '#endif\n'
        '#endif\n'
        '#include "gpu_fastpath.h"\n',
    ),
    (
        "xe_layout_call_once_initialized",
        "    xe_layout_call(op, gpu, args...);\n"
        "    initialized = valid && gpu->caps.kind == k_gpu_backend_vulkan;\n",
        "    xe_layout_call(op, gpu, args...);\n"
        "#ifdef __APPLE__\n"
        "    initialized = valid && (gpu->caps.kind == k_gpu_backend_vulkan || gpu->caps.kind == k_gpu_backend_metal);\n"
        "#else\n"
        "    initialized = valid && gpu->caps.kind == k_gpu_backend_vulkan;\n"
        "#endif\n",
    ),
    (
        "resolve_cropped_depth_msaa_backend",
        "bool resolve_cropped_depth(s_target_entry *source, s_gpu_image *destination, const int rect[4], uint32_t dest_x,\n"
        "                           uint32_t dest_y, uint32_t w, uint32_t h)\n"
        "{\n"
        "    if (g_gpu->caps.kind != k_gpu_backend_vulkan || source->msaa != 2u ||\n",
        "bool resolve_cropped_depth(s_target_entry *source, s_gpu_image *destination, const int rect[4], uint32_t dest_x,\n"
        "                           uint32_t dest_y, uint32_t w, uint32_t h)\n"
        "{\n"
        "#ifdef __APPLE__\n"
        "    if ((g_gpu->caps.kind != k_gpu_backend_vulkan && g_gpu->caps.kind != k_gpu_backend_metal) || source->msaa != 2u ||\n"
        "#else\n"
        "    if (g_gpu->caps.kind != k_gpu_backend_vulkan || source->msaa != 2u ||\n"
        "#endif\n",
    ),
    (
        "desired_swapchain_extent_cocoa",
        "    if (port_window_system() != PORT_WINDOW_SYSTEM_WAYLAND) {\n"
        "        *out_w = rw;\n"
        "        *out_h = rh;\n"
        "        return;\n"
        "    }\n",
        "#ifdef __APPLE__\n"
        "    if (port_window_system() != PORT_WINDOW_SYSTEM_WAYLAND &&\n"
        "        port_window_system() != (int)k_gpu_window_system_cocoa) {\n"
        "#else\n"
        "    if (port_window_system() != PORT_WINDOW_SYSTEM_WAYLAND) {\n"
        "#endif\n"
        "        *out_w = rw;\n"
        "        *out_h = rh;\n"
        "        return;\n"
        "    }\n",
    ),
    (
        "module_format_name_msl",
        "const char *module_format_name(uint32_t format)\n"
        "{\n"
        '    return format == SHADER_PACK_MODULE_FORMAT_DXIL ? "DXIL"\n'
        '         : format == SHADER_PACK_MODULE_FORMAT_SPIRV ? "SPIR-V" : "unknown";\n'
        "}\n",
        "const char *module_format_name(uint32_t format)\n"
        "{\n"
        '    return format == SHADER_PACK_MODULE_FORMAT_DXIL ? "DXIL"\n'
        '         : format == SHADER_PACK_MODULE_FORMAT_SPIRV ? "SPIR-V"\n'
        "#ifdef __APPLE__\n"
        '         : format == SHADER_PACK_MODULE_FORMAT_MSL ? "MSL"\n'
        "#endif\n"
        '         : "unknown";\n'
        "}\n",
    ),
    (
        "darwin_metal_shader_helpers",
        "    entry.shell_loop_mask = check_loops ? loop_mask : 0;\n"
        "    entry.shell_local_fetches = sampled & ~not_local;\n"
        "    return true;\n"
        "}\n"
        "#endif\n"
        "\n"
        "} // namespace\n",
        "    entry.shell_loop_mask = check_loops ? loop_mask : 0;\n"
        "    entry.shell_local_fetches = sampled & ~not_local;\n"
        "    return true;\n"
        "}\n"
        "#endif\n"
        "\n"
        "#ifdef __APPLE__\n"
        "t_list<gpu_shader> g_metal_module_shaders;\n"
        "#ifndef HALO3_HAS_SHADER_PACK_MSL_BRIDGE\n"
        "s_shader_pack_msl *g_metal_msl_pack;\n"
        "bool g_metal_msl_env_tried;\n"
        "#endif\n"
        "\n"
        "void darwin_metal_try_env()\n"
        "{\n"
        "#ifdef HALO3_HAS_SHADER_PACK_MSL_BRIDGE\n"
        "    (void)shader_pack_msl_bridge_try_env();\n"
        "#else\n"
        "    if (g_metal_msl_env_tried)\n"
        "        return;\n"
        "    g_metal_msl_env_tried = true;\n"
        '    const char *msl_path = getenv("HALO3_SHADER_PACK_MSL");\n'
        "    if (msl_path != 0 && msl_path[0] != '\\0') {\n"
        "        if (shader_pack_msl_load(msl_path, &g_metal_msl_pack) != 0) {\n"
        '            port_write_error("metal: failed to load HALO3_SHADER_PACK_MSL: ");\n'
        "            port_write_error(shader_pack_msl_last_error());\n"
        '            port_write_error("\\n");\n'
        "            g_metal_msl_pack = 0;\n"
        "        }\n"
        "    }\n"
        "#endif\n"
        "}\n"
        "\n"
        "gpu_shader darwin_metal_load_module(s_gpu_backend *gpu, uint32_t module_index)\n"
        "{\n"
        "    if (gpu == 0 || gpu->caps.kind != k_gpu_backend_metal)\n"
        "        return GPU_NULL_HANDLE;\n"
        "    static pthread_mutex_t s_metal_module_mtx = PTHREAD_MUTEX_INITIALIZER;\n"
        "    pthread_mutex_lock(&s_metal_module_mtx);\n"
        "    if (module_index < g_metal_module_shaders.count &&\n"
        "        g_metal_module_shaders.items[module_index] != GPU_NULL_HANDLE) {\n"
        "        gpu_shader cached = g_metal_module_shaders.items[module_index];\n"
        "        pthread_mutex_unlock(&s_metal_module_mtx);\n"
        "        return cached;\n"
        "    }\n"
        "    pthread_mutex_unlock(&s_metal_module_mtx);\n"
        "\n"
        "    gpu_shader shader = GPU_NULL_HANDLE;\n"
        "#ifdef HALO3_HAS_SHADER_PACK_MSL_BRIDGE\n"
        "    const char *msl_source = 0;\n"
        "    size_t msl_size = 0;\n"
        "    const struct s_metal_binding_entry *bindings = 0;\n"
        "    uint32_t binding_count = 0;\n"
        "    if (shader_pack_msl_bridge_get_module(module_index, &msl_source, &msl_size, 0, 0, &bindings, &binding_count) == 0 &&\n"
        "        msl_source != 0 && msl_size > 0u) {\n"
        '        shader = metal_shader_create_msl(gpu, msl_source, msl_size, "main0");\n'
        "        if (shader != GPU_NULL_HANDLE && bindings != 0 && binding_count > 0u)\n"
        "            metal_shader_set_bindings(shader, bindings, binding_count);\n"
        "    }\n"
        "#else\n"
        "    if (g_metal_msl_pack != 0) {\n"
        "        char *msl_source = 0;\n"
        "        size_t msl_size = 0;\n"
        "        if (shader_pack_msl_inflate(g_metal_msl_pack, module_index, &msl_source, &msl_size) == 0 &&\n"
        "            msl_source != 0 && msl_size > 0u) {\n"
        '            shader = metal_shader_create_msl(gpu, msl_source, msl_size, "main0");\n'
        "            shader_pack_msl_free(msl_source);\n"
        "            if (shader != GPU_NULL_HANDLE) {\n"
        "                uint32_t bcount = 0;\n"
        "                const s_shader_pack_msl_binding *raw =\n"
        "                    shader_pack_msl_bindings(g_metal_msl_pack, module_index, &bcount);\n"
        "                if (raw != 0 && bcount > 0u) {\n"
        "                    s_metal_binding_entry *entries =\n"
        "                        (s_metal_binding_entry *)calloc(bcount, sizeof(s_metal_binding_entry));\n"
        "                    if (entries != 0) {\n"
        "                        for (uint32_t i = 0; i < bcount; i++) {\n"
        "                            entries[i].set = (uint8_t)raw[i].set;\n"
        "                            entries[i].binding = raw[i].binding;\n"
        "                            entries[i].kind = raw[i].kind;\n"
        "                            entries[i].metal_index = raw[i].metal_index;\n"
        "                        }\n"
        "                        metal_shader_set_bindings(shader, entries, bcount);\n"
        "                        free(entries);\n"
        "                    }\n"
        "                }\n"
        "            }\n"
        "        }\n"
        "    }\n"
        "#endif\n"
        "    if (shader != GPU_NULL_HANDLE) {\n"
        "        pthread_mutex_lock(&s_metal_module_mtx);\n"
        "        if (module_index < g_metal_module_shaders.count &&\n"
        "            g_metal_module_shaders.items[module_index] != GPU_NULL_HANDLE) {\n"
        "            gpu_shader existing = g_metal_module_shaders.items[module_index];\n"
        "            pthread_mutex_unlock(&s_metal_module_mtx);\n"
        "            metal_shader_destroy(gpu, shader);\n"
        "            return existing;\n"
        "        }\n"
        "        while (g_metal_module_shaders.count <= module_index) {\n"
        "            gpu_shader *slot = g_metal_module_shaders.push();\n"
        "            if (slot == 0)\n"
        "                break;\n"
        "            *slot = GPU_NULL_HANDLE;\n"
        "        }\n"
        "        if (module_index < g_metal_module_shaders.count)\n"
        "            g_metal_module_shaders.items[module_index] = shader;\n"
        "        pthread_mutex_unlock(&s_metal_module_mtx);\n"
        "    }\n"
        "    return shader;\n"
        "}\n"
        "\n"
        "void darwin_metal_release_modules(s_gpu_backend *gpu)\n"
        "{\n"
        "    for (uint32_t i = 0; i < g_metal_module_shaders.count; i++) {\n"
        "        if (g_metal_module_shaders.items[i] != GPU_NULL_HANDLE) {\n"
        "            metal_shader_destroy(gpu, g_metal_module_shaders.items[i]);\n"
        "            g_metal_module_shaders.items[i] = GPU_NULL_HANDLE;\n"
        "        }\n"
        "    }\n"
        "    g_metal_module_shaders.release();\n"
        "#ifndef HALO3_HAS_SHADER_PACK_MSL_BRIDGE\n"
        "    if (g_metal_msl_pack != 0) {\n"
        "        shader_pack_msl_destroy(g_metal_msl_pack);\n"
        "        g_metal_msl_pack = 0;\n"
        "    }\n"
        "    g_metal_msl_env_tried = false;\n"
        "#endif\n"
        "}\n"
        "#endif\n"
        "\n"
        "} // namespace\n",
    ),
    (
        "startup_metal_pack_path",
        "        const char *path = gpu_backend_shader_pack(kind);\n"
        "        if (!path) {\n",
        "#ifdef __APPLE__\n"
        "        // For Metal, HALO3_SHADER_PACK_MSL is the companion .h3msl loaded by darwin_metal_try_env();\n"
        "        // g_pack still opens the H3SP metadata pack from HALO3_SHADER_PACK or default paths.\n"
        "        const char *path = kind == k_gpu_backend_metal ? 0 : gpu_backend_shader_pack(kind);\n"
        "#else\n"
        "        const char *path = gpu_backend_shader_pack(kind);\n"
        "#endif\n"
        "        if (!path) {\n",
    ),
    (
        "startup_metal_pack_fallback",
        '                if (!g_pack && !path && kind == k_gpu_backend_vulkan) {\n'
        '                    char installed[PORT_STORAGE_PATH];\n'
        '                    if (port_storage_data_file("shaders/halo3_shaders.pack", installed))\n'
        "                        g_pack = shader_pack_open(installed);\n"
        "                }\n",
        "#ifdef __APPLE__\n"
        "                if (!g_pack && !path && (kind == k_gpu_backend_vulkan || kind == k_gpu_backend_metal)) {\n"
        "#else\n"
        "                if (!g_pack && !path && kind == k_gpu_backend_vulkan) {\n"
        "#endif\n"
        "                    char installed[PORT_STORAGE_PATH];\n"
        '                    if (port_storage_data_file("shaders/halo3_shaders.pack", installed))\n'
        "                        g_pack = shader_pack_open(installed);\n"
        "                }\n",
    ),
    (
        "startup_metal_format_check",
        "            if (g_gpu->caps.shader_module_format != shader_pack_module_format(g_pack)) {\n"
        '                log_text("the shader pack holds ");\n',
        "#ifdef __APPLE__\n"
        "            const bool metal_companion_pack =\n"
        "                (g_gpu->caps.kind == k_gpu_backend_metal &&\n"
        "                 g_gpu->caps.shader_module_format == SHADER_PACK_MODULE_FORMAT_MSL &&\n"
        "                 shader_pack_module_format(g_pack) == SHADER_PACK_MODULE_FORMAT_SPIRV);\n"
        "            if (g_gpu->caps.shader_module_format != shader_pack_module_format(g_pack) && !metal_companion_pack) {\n"
        "#else\n"
        "            if (g_gpu->caps.shader_module_format != shader_pack_module_format(g_pack)) {\n"
        "#endif\n"
        '                log_text("the shader pack holds ");\n',
    ),
    (
        "startup_metal_try_env_and_v2_preload",
        "    g_log_name = g_gpu->caps.name;\n"
        '    if (!g_xenos && shader_pack_microcode_count(g_pack) == 0)\n'
        '        log_text("the shader pack has no microcode table: retail shaders will not resolve\\n");\n'
        '    if (g_xenos && shader_pack_xenos_count(g_pack) == 0)\n'
        '        log_text("the Xenos shader pack has no shaders: retail shaders will not resolve\\n");\n'
        "    // the pack's modules must all load on this device before anything draws with them (version 3: on first use, by\n"
        "    // gpu_pack_xenos_module; a module that does not load fails only the pipelines made with it)\n"
        "    const unsigned int modules = shader_pack_module_count(g_pack);\n"
        "    for (unsigned int i = 0; i < modules && !g_xenos; i++) {\n"
        "        if (gpu_pack_shader_module(g_gpu, g_pack, i, 0) == GPU_NULL_HANDLE)\n"
        '            return fail("shader pack", "a module did not load (see above)");\n'
        "    }\n",
        "    g_log_name = g_gpu->caps.name;\n"
        "#ifdef __APPLE__\n"
        "    if (g_gpu->caps.kind == k_gpu_backend_metal)\n"
        "        darwin_metal_try_env();\n"
        "#endif\n"
        '    if (!g_xenos && shader_pack_microcode_count(g_pack) == 0)\n'
        '        log_text("the shader pack has no microcode table: retail shaders will not resolve\\n");\n'
        '    if (g_xenos && shader_pack_xenos_count(g_pack) == 0)\n'
        '        log_text("the Xenos shader pack has no shaders: retail shaders will not resolve\\n");\n'
        "    // the pack's modules must all load on this device before anything draws with them (version 3: on first use, by\n"
        "    // gpu_pack_xenos_module; a module that does not load fails only the pipelines made with it)\n"
        "    const unsigned int modules = shader_pack_module_count(g_pack);\n"
        "    for (unsigned int i = 0; i < modules && !g_xenos; i++) {\n"
        "#ifdef __APPLE__\n"
        "        const gpu_shader mod = g_gpu->caps.kind == k_gpu_backend_metal\n"
        "                                   ? darwin_metal_load_module(g_gpu, i)\n"
        "                                   : gpu_pack_shader_module(g_gpu, g_pack, i, 0);\n"
        "        if (mod == GPU_NULL_HANDLE)\n"
        "#else\n"
        "        if (gpu_pack_shader_module(g_gpu, g_pack, i, 0) == GPU_NULL_HANDLE)\n"
        "#endif\n"
        '            return fail("shader pack", "a module did not load (see above)");\n'
        "    }\n",
    ),
    (
        "gpu_surface_create_cocoa",
        "        const gpu_result surface = gpu_surface_create(g_gpu, (uint32_t)port_window_system(), port_window_native_display(),\n"
        "                                                      (uintptr_t)port_window_native_window());\n",
        "#ifdef __APPLE__\n"
        "        const uint32_t ws = (uint32_t)port_window_system();\n"
        "        void *const native_display =\n"
        "            (g_gpu->caps.kind == k_gpu_backend_metal || ws == (uint32_t)k_gpu_window_system_cocoa)\n"
        "                ? 0\n"
        "                : port_window_native_display();\n"
        "        const gpu_result surface =\n"
        "            gpu_surface_create(g_gpu, ws, native_display, (uintptr_t)port_window_native_window());\n"
        "#else\n"
        "        const gpu_result surface = gpu_surface_create(g_gpu, (uint32_t)port_window_system(), port_window_native_display(),\n"
        "                                                      (uintptr_t)port_window_native_window());\n"
        "#endif\n",
    ),
    (
        "shutdown_release_metal_modules",
        "    if (g_back_buffer)\n"
        "        gpu_render_target_destroy(g_gpu, g_back_buffer);\n"
        "    gpu_pack_release(g_gpu);\n",
        "    if (g_back_buffer)\n"
        "        gpu_render_target_destroy(g_gpu, g_back_buffer);\n"
        "#ifdef __APPLE__\n"
        "    darwin_metal_release_modules(g_gpu);\n"
        "#endif\n"
        "    gpu_pack_release(g_gpu);\n",
    ),
    (
        "resize_swapchain_cocoa",
        "    if (g_window && !g_window_closed && !g_window_explicit_res &&\n"
        "        port_window_system() == PORT_WINDOW_SYSTEM_WAYLAND)\n"
        "        create_swapchain();\n",
        "    if (g_window && !g_window_closed && !g_window_explicit_res &&\n"
        "        (port_window_system() == PORT_WINDOW_SYSTEM_WAYLAND\n"
        "#ifdef __APPLE__\n"
        "         || port_window_system() == (int)k_gpu_window_system_cocoa\n"
        "#endif\n"
        "        ))\n"
        "        create_swapchain();\n",
    ),
    (
        "present_window_extent_cocoa",
        "        if (port_window_system() == PORT_WINDOW_SYSTEM_WAYLAND)\n"
        "            port_window_extent(0, 0, &win_revision);\n",
        "        if (port_window_system() == PORT_WINDOW_SYSTEM_WAYLAND\n"
        "#ifdef __APPLE__\n"
        "            || port_window_system() == (int)k_gpu_window_system_cocoa\n"
        "#endif\n"
        "        )\n"
        "            port_window_extent(0, 0, &win_revision);\n",
    ),
    (
        "xe_module_metal_loader",
        "gpu_shader xe_module(uint32_t module_index)\n"
        "{\n"
        "    prewarm_lock();\n"
        "    gpu_shader module = gpu_pack_xenos_module(g_gpu, g_pack, module_index);\n"
        "    prewarm_unlock();\n"
        "    return module;\n"
        "}\n",
        "gpu_shader xe_module(uint32_t module_index)\n"
        "{\n"
        "#ifdef __APPLE__\n"
        "    if (g_gpu->caps.kind == k_gpu_backend_metal)\n"
        "        return darwin_metal_load_module(g_gpu, module_index);\n"
        "#endif\n"
        "    prewarm_lock();\n"
        "    gpu_shader module = gpu_pack_xenos_module(g_gpu, g_pack, module_index);\n"
        "    prewarm_unlock();\n"
        "    return module;\n"
        "}\n",
    ),
    (
        "prewarm_start_module0_metal",
        "    // the pack's module table attached on this thread first (gpu_pack_xenos_module's first call)\n"
        "    gpu_pack_xenos_module(g_gpu, g_pack, 0);\n",
        "    // the pack's module table attached on this thread first (gpu_pack_xenos_module's first call)\n"
        "#ifdef __APPLE__\n"
        "    if (g_gpu->caps.kind == k_gpu_backend_metal)\n"
        "        darwin_metal_load_module(g_gpu, 0);\n"
        "    else\n"
        "        gpu_pack_xenos_module(g_gpu, g_pack, 0);\n"
        "#else\n"
        "    gpu_pack_xenos_module(g_gpu, g_pack, 0);\n"
        "#endif\n",
    ),
    (
        "xenos_draw_rectlist_helper",
        "    return t;\n"
        "}\n"
        "\n"
        "void xenos_draw(s_draw_geometry draw, uint64_t dirty_mask, uint32_t primitive_type, uint32_t start, uint32_t count, int base_vertex,\n"
        "                uint32_t indexed, s_shader_entry *vs_entry)\n",
        "    return t;\n"
        "}\n"
        "\n"
        "#ifdef __APPLE__\n"
        "inline uint32_t xe_rect_read_raw_index(const s_port_vk_indices &indices, const uint8_t *src, uint32_t i)\n"
        "{\n"
        "    if (indices.index_size == 2) {\n"
        "        uint16_t h;\n"
        "        memcpy(&h, src + (size_t)i * 2u, 2);\n"
        "        return indices.big_endian ? swap16(h) : h;\n"
        "    }\n"
        "    uint32_t v;\n"
        "    memcpy(&v, src + (size_t)i * 4u, 4);\n"
        "    return indices.big_endian ? swap32(v) : v;\n"
        "}\n"
        "\n"
        "inline void xe_rect_read_vertex_safe(const s_port_vk_stream &stream, const s_xenos_vertex_declaration *declaration,\n"
        "                                     uint32_t s, uint32_t vertex_index, uint8_t *dst)\n"
        "{\n"
        "    const uint32_t stride = stream.stride;\n"
        "    const uint64_t rel_off = (uint64_t)vertex_index * stride;\n"
        "    if (stream.size <= stream.offset || rel_off >= stream.size - stream.offset) {\n"
        "        memset(dst, 0, stride);\n"
        "        return;\n"
        "    }\n"
        "    const size_t avail = (size_t)(stream.size - stream.offset - rel_off);\n"
        "    const size_t copy_len = avail < stride ? avail : stride;\n"
        "    memcpy(dst, vertex_bytes(stream, s, (size_t)stream.offset + (size_t)rel_off), copy_len);\n"
        "    if (copy_len < stride)\n"
        "        memset(dst + copy_len, 0, stride - copy_len);\n"
        "    if (!stream.big_endian)\n"
        "        return;\n"
        "    for (uint32_t e = 0; e < declaration->element_count; e++) {\n"
        "        const s_xenos_d3d_vertex_element &el = declaration->elements[e];\n"
        "        if (el.stream != s)\n"
        "            continue;\n"
        "        const uint32_t el_size = vertex_element_size(el.type);\n"
        "        if (el_size == 0 || el.offset + el_size > copy_len)\n"
        "            continue;\n"
        "        bool dup = false;\n"
        "        for (uint32_t prev = 0; prev < e; prev++) {\n"
        "            const s_xenos_d3d_vertex_element &pe = declaration->elements[prev];\n"
        "            if (pe.stream == s && pe.offset == el.offset) {\n"
        "                dup = true;\n"
        "                break;\n"
        "            }\n"
        "        }\n"
        "        if (!dup)\n"
        "            port_geometry_swap_element(el.type, dst + el.offset);\n"
        "    }\n"
        "}\n"
        "\n"
        "bool xe_expand_rectlist_vertices(s_draw_geometry draw, const s_shader_pack_xenos &meta, s_shader_entry *vs_entry,\n"
        "                                 uint32_t start, uint32_t count, int base_vertex, uint32_t indexed,\n"
        "                                 xe_vertex_fetch *out, s_gpu_buffer *views[XE_D3D12_VERTEX_STREAMS],\n"
        "                                 uint32_t *out_vf_gen)\n"
        "{\n"
        "    const uint32_t rect_count = count / 3u;\n"
        "    if (rect_count == 0u)\n"
        "        return false;\n"
        "    memset(out, 0, sizeof(*out));\n"
        "    if (views != 0)\n"
        "        memset(views, 0, sizeof(s_gpu_buffer *) * XE_D3D12_VERTEX_STREAMS);\n"
        "    *out_vf_gen = 0;\n"
        "    if (meta.element_count == 0)\n"
        "        return true;\n"
        "    uint32_t decl_hash = 0;\n"
        "    const s_xenos_vertex_declaration *declaration = declaration_for(draw.declaration(), &decl_hash);\n"
        "    if (declaration == 0) {\n"
        '        report(meta.index ^ 0x6e6f6463u, "a rectangle list without a vertex declaration (skipped)", meta.name);\n'
        "        return false;\n"
        "    }\n"
        "    const s_port_vk_indices &indices = draw.indices();\n"
        "    const uint8_t *idx_src = 0;\n"
        "    if (indexed) {\n"
        "        if (indices.data == 0 || (indices.index_size != 2 && indices.index_size != 4)) {\n"
        '            report(0x69647872u, "an indexed rectangle list without a valid index buffer (skipped)");\n'
        "            return false;\n"
        "        }\n"
        "        if (((uint64_t)start + count) * indices.index_size > indices.size) {\n"
        '            report(0x69647872u, "an indexed draw reads past its index buffer (skipped)");\n'
        "            return false;\n"
        "        }\n"
        "        idx_src = index_bytes(indices, (size_t)start * indices.index_size);\n"
        "    }\n"
        "    auto rect_vertex_indices = [&](uint32_t r, uint32_t out_v[3]) -> bool {\n"
        "        if (!indexed) {\n"
        "            out_v[0] = start + 3u * r + 0u;\n"
        "            out_v[1] = start + 3u * r + 1u;\n"
        "            out_v[2] = start + 3u * r + 2u;\n"
        "            return true;\n"
        "        }\n"
        "        const bool restart_enable = draw->state.primitive_reset_enable != 0;\n"
        "        const uint32_t restart_val = indices.index_size == 2 ? 0xffffu : 0xffffffffu;\n"
        "        for (uint32_t c = 0; c < 3u; c++) {\n"
        "            const uint32_t raw = xe_rect_read_raw_index(indices, idx_src, 3u * r + c);\n"
        "            if (restart_enable && raw == restart_val)\n"
        "                return false;\n"
        "            const int64_t vi = (int64_t)base_vertex + (int64_t)raw;\n"
        "            if (vi < 0 || vi > 0xffffffffll)\n"
        "                return false;\n"
        "            out_v[c] = (uint32_t)vi;\n"
        "        }\n"
        "        return true;\n"
        "    };\n"
        "    uint32_t used_streams = 0;\n"
        "    uint8_t stream_to_slot[PORT_VK_MAX_STREAMS] = {};\n"
        "    uint32_t slot_to_stream[PORT_VK_MAX_STREAMS] = {};\n"
        "    uint32_t slot_count = 0;\n"
        "    if (meta.element_count > 31u)\n"
        '        report(meta.index ^ 0x656c3331u, "a vertex shader with more than 31 vertex elements (the rest read zeros)", meta.name);\n'
        "    const uint32_t elem_limit = meta.element_count < 31u ? meta.element_count : 31u;\n"
        "    for (uint32_t k = 0; k < elem_limit; k++) {\n"
        "        const s_shader_pack_file_xenos_element &want = meta.elements[k];\n"
        "        const s_xenos_d3d_vertex_element *el = find_element(declaration, want.usage, want.usage_index);\n"
        "        if (el == 0 || el->stream >= PORT_VK_MAX_STREAMS) {\n"
        "            report((meta.index * 131u + want.usage * 16u + want.usage_index) ^ 0x656c6d74u,\n"
        '                   "a vertex shader element the declaration has no element for (reads zeros)", meta.name);\n'
        "            continue;\n"
        "        }\n"
        "        if ((used_streams & (1u << el->stream)) == 0) {\n"
        "            used_streams |= 1u << el->stream;\n"
        "            stream_to_slot[el->stream] = (uint8_t)slot_count;\n"
        "            slot_to_stream[slot_count] = el->stream;\n"
        "            slot_count++;\n"
        "        }\n"
        "    }\n"
        "    for (uint32_t slot = 0; slot < slot_count; slot++) {\n"
        "        const uint32_t s = slot_to_stream[slot];\n"
        "        const s_port_vk_stream &stream = draw.stream(s);\n"
        "        if ((draw.stream_mask() & (1u << s)) == 0 || stream.data == 0 || stream.size <= stream.offset) {\n"
        "            report_stream(draw, vs_entry, s);\n"
        "            return false;\n"
        "        }\n"
        "        uint32_t export_off = 0;\n"
        "        if (xe_export_holding(stream.data, &export_off) != 0) {\n"
        '            report(0x72656333u, "a rectangle list reading memexport memory without CPU readback (skipped)", meta.name);\n'
        "            return false;\n"
        "        }\n"
        "    }\n"
        "    uint8_t stack_corners[256];\n"
        "    uint8_t *corners = rect_count <= 256u ? stack_corners : (uint8_t *)malloc(rect_count);\n"
        "    if (corners == 0)\n"
        "        return false;\n"
        "    const s_xenos_d3d_vertex_element *pos_el = find_element(declaration, k_xenos_declusage_position, 0);\n"
        "    bool can_decode_pos = false;\n"
        "    uint32_t pos_el_size = 0;\n"
        "    if (pos_el != 0 && pos_el->stream < PORT_VK_MAX_STREAMS) {\n"
        "        const s_port_vk_stream &ps_stream = draw.stream(pos_el->stream);\n"
        "        pos_el_size = vertex_element_size(pos_el->type);\n"
        "        float test_xy[2] = {};\n"
        "        uint8_t zero_test[16] = {};\n"
        "        if ((draw.stream_mask() & (1u << pos_el->stream)) != 0 && ps_stream.data != 0 &&\n"
        "            ps_stream.size > ps_stream.offset && pos_el_size > 0 && pos_el_size <= 16u &&\n"
        "            (ps_stream.stride == 0 || pos_el->offset + pos_el_size <= ps_stream.stride) &&\n"
        "            metal_rect_decode_xy(pos_el->type, zero_test, test_xy)) {\n"
        "            can_decode_pos = true;\n"
        "        }\n"
        "    }\n"
        "    for (uint32_t r = 0; r < rect_count; r++) {\n"
        "        corners[r] = 0u;\n"
        "        if (!can_decode_pos)\n"
        "            continue;\n"
        "        uint32_t v_idx[3];\n"
        "        if (!rect_vertex_indices(r, v_idx))\n"
        "            continue;\n"
        "        const s_port_vk_stream &ps_stream = draw.stream(pos_el->stream);\n"
        "        float xy[3][2] = {};\n"
        "        bool ok_pos = true;\n"
        "        for (uint32_t v = 0; v < 3u; v++) {\n"
        "            const uint64_t rel_off =\n"
        "                (ps_stream.stride == 0 ? 0ull : (uint64_t)v_idx[v] * ps_stream.stride) + pos_el->offset;\n"
        "            if (ps_stream.size <= ps_stream.offset || rel_off + pos_el_size > ps_stream.size - ps_stream.offset) {\n"
        "                ok_pos = false;\n"
        "                break;\n"
        "            }\n"
        "            uint8_t raw_pos[16];\n"
        "            memcpy(raw_pos, vertex_bytes(ps_stream, pos_el->stream, (size_t)ps_stream.offset + (size_t)rel_off),\n"
        "                   pos_el_size);\n"
        "            if (ps_stream.big_endian)\n"
        "                port_geometry_swap_element(pos_el->type, raw_pos);\n"
        "            if (!metal_rect_decode_xy(pos_el->type, raw_pos, xy[v])) {\n"
        "                ok_pos = false;\n"
        "                break;\n"
        "            }\n"
        "        }\n"
        "        if (ok_pos) {\n"
        "            uint32_t ia = 0u, ib = 1u, ic = 2u;\n"
        "            metal_rect_find_diagonal(xy[0], xy[1], xy[2], 2u, &ia, &ib, &ic);\n"
        "            corners[r] = (uint8_t)ic;\n"
        "        }\n"
        "    }\n"
        "    for (uint32_t slot = 0; slot < slot_count; slot++) {\n"
        "        const uint32_t s = slot_to_stream[slot];\n"
        "        const s_port_vk_stream &stream = draw.stream(s);\n"
        "        if (stream.stride == 0) {\n"
        "            const uint32_t avail = stream.size - stream.offset;\n"
        "            uint32_t copy_bytes = declaration->stream_size[s];\n"
        "            if (copy_bytes == 0 || copy_bytes > avail)\n"
        "                copy_bytes = avail;\n"
        "            const uint32_t padded = (copy_bytes + 3u) & ~3u;\n"
        "            const uint32_t alloc_bytes = padded < 16u ? 16u : padded;\n"
        "            uint32_t offset = 0;\n"
        "            uint8_t *dst = (uint8_t *)ring_alloc(alloc_bytes, 16, &offset);\n"
        "            uint8_t *tmp = dst != 0 ? rect_scratch(copy_bytes ? copy_bytes : 4u) : 0;\n"
        "            if (dst == 0 || tmp == 0) {\n"
        "                if (corners != stack_corners)\n"
        "                    free(corners);\n"
        "                return false;\n"
        "            }\n"
        "            memcpy(tmp, vertex_bytes(stream, s, stream.offset), copy_bytes);\n"
        "            if (stream.big_endian) {\n"
        "                for (uint32_t e = 0; e < declaration->element_count; e++) {\n"
        "                    const s_xenos_d3d_vertex_element &el = declaration->elements[e];\n"
        "                    const uint32_t el_size = vertex_element_size(el.type);\n"
        "                    if (el.stream != s || el_size == 0 || el.offset + el_size > copy_bytes)\n"
        "                        continue;\n"
        "                    bool dup = false;\n"
        "                    for (uint32_t prev = 0; prev < e; prev++) {\n"
        "                        if (declaration->elements[prev].stream == s && declaration->elements[prev].offset == el.offset) {\n"
        "                            dup = true;\n"
        "                            break;\n"
        "                        }\n"
        "                    }\n"
        "                    if (!dup)\n"
        "                        port_geometry_swap_element(el.type, tmp + el.offset);\n"
        "                }\n"
        "            }\n"
        "            copy_upload_bytes(dst, tmp, copy_bytes);\n"
        "            if (alloc_bytes > copy_bytes)\n"
        "                memset(dst + copy_bytes, 0, alloc_bytes - copy_bytes);\n"
        "            xe_location(g_xe_ring_address[gpu_frame_index(g_gpu)], offset, &out->stream[slot].address_lo,\n"
        "                        &out->stream[slot].address_hi);\n"
        "            out->stream[slot].size_bytes = alloc_bytes;\n"
        "            out->stream[slot].stride_endian = 0u;\n"
        "            if (views != 0)\n"
        "                views[slot] = ring_buffer();\n"
        "            continue;\n"
        "        }\n"
        "        const uint32_t stride = stream.stride;\n"
        "        const uint64_t raw_bytes64 = (uint64_t)rect_count * 6u * stride;\n"
        "        if (raw_bytes64 > k_ring_size - 16u) {\n"
        '            report(0x72696e67u, "the frame\'s upload ring is full (draw skipped)");\n'
        "            if (corners != stack_corners)\n"
        "                free(corners);\n"
        "            return false;\n"
        "        }\n"
        "        const uint32_t raw_bytes = (uint32_t)raw_bytes64;\n"
        "        const uint32_t padded = (raw_bytes + 3u) & ~3u;\n"
        "        const uint32_t alloc_bytes = padded < 16u ? 16u : padded;\n"
        "        uint32_t offset = 0;\n"
        "        uint8_t *dst = (uint8_t *)ring_alloc(alloc_bytes, 16, &offset);\n"
        "        uint8_t *quad = dst != 0 ? rect_scratch(4u * stride) : 0;\n"
        "        if (dst == 0 || quad == 0) {\n"
        "            if (corners != stack_corners)\n"
        "                free(corners);\n"
        "            return false;\n"
        "        }\n"
        "        for (uint32_t r = 0; r < rect_count; r++) {\n"
        "            uint8_t *dst_r = dst + (size_t)r * 6u * stride;\n"
        "            uint32_t v_idx[3];\n"
        "            if (!rect_vertex_indices(r, v_idx)) {\n"
        "                memset(dst_r, 0, (size_t)6u * stride);\n"
        "                continue;\n"
        "            }\n"
        "            const uint32_t ic = corners[r];\n"
        "            const uint32_t ia = (ic + 1u) % 3u;\n"
        "            const uint32_t ib = (ic + 2u) % 3u;\n"
        "            uint8_t *vc = quad + 0u * stride;\n"
        "            uint8_t *va = quad + 1u * stride;\n"
        "            uint8_t *vd = quad + 2u * stride;\n"
        "            uint8_t *vb = quad + 3u * stride;\n"
        "            xe_rect_read_vertex_safe(stream, declaration, s, v_idx[ic], vc);\n"
        "            xe_rect_read_vertex_safe(stream, declaration, s, v_idx[ia], va);\n"
        "            xe_rect_read_vertex_safe(stream, declaration, s, v_idx[ib], vb);\n"
        "            memcpy(vd, va, stride);\n"
        "            for (uint32_t e = 0; e < declaration->element_count; e++) {\n"
        "                const s_xenos_d3d_vertex_element &el = declaration->elements[e];\n"
        "                const uint32_t el_size = vertex_element_size(el.type);\n"
        "                if (el.stream != s || el_size == 0 || el.offset + el_size > stride)\n"
        "                    continue;\n"
        "                bool dup = false;\n"
        "                for (uint32_t prev = 0; prev < e; prev++) {\n"
        "                    if (declaration->elements[prev].stream == s && declaration->elements[prev].offset == el.offset) {\n"
        "                        dup = true;\n"
        "                        break;\n"
        "                    }\n"
        "                }\n"
        "                if (dup)\n"
        "                    continue;\n"
        "                if (!metal_rect_extrapolate_xenos_element(el.type, va + el.offset, vb + el.offset, vc + el.offset,\n"
        "                                                          vd + el.offset, el_size)) {\n"
        "                    report(el.type ^ 0x72656374u,\n"
        '                           "a rectangle list with an unsupported vertex element format (the fourth corner takes the first\'s)");\n'
        "                }\n"
        "            }\n"
        "            copy_upload_bytes(dst_r + 0u * stride, vc, stride);\n"
        "            copy_upload_bytes(dst_r + 1u * stride, va, stride);\n"
        "            copy_upload_bytes(dst_r + 2u * stride, vd, stride);\n"
        "            copy_upload_bytes(dst_r + 3u * stride, vc, stride);\n"
        "            copy_upload_bytes(dst_r + 4u * stride, vd, stride);\n"
        "            copy_upload_bytes(dst_r + 5u * stride, vb, stride);\n"
        "        }\n"
        "        if (alloc_bytes > raw_bytes)\n"
        "            memset(dst + raw_bytes, 0, alloc_bytes - raw_bytes);\n"
        "        g_converted_bytes[k_converted_rectangles] += (uint64_t)3u * rect_count * stride;\n"
        "        xe_location(g_xe_ring_address[gpu_frame_index(g_gpu)], offset, &out->stream[slot].address_lo,\n"
        "                    &out->stream[slot].address_hi);\n"
        "        out->stream[slot].size_bytes = alloc_bytes;\n"
        "        out->stream[slot].stride_endian = stride & 0xffffu;\n"
        "        if (views != 0)\n"
        "            views[slot] = ring_buffer();\n"
        "    }\n"
        "    if (corners != stack_corners)\n"
        "        free(corners);\n"
        "    for (uint32_t k = 0; k < elem_limit; k++) {\n"
        "        const s_shader_pack_file_xenos_element &want = meta.elements[k];\n"
        "        const s_xenos_d3d_vertex_element *el = find_element(declaration, want.usage, want.usage_index);\n"
        "        if (el == 0 || el->stream >= PORT_VK_MAX_STREAMS)\n"
        "            continue;\n"
        "        xe_vertex_element &e = out->element[k];\n"
        "        e.stream = stream_to_slot[el->stream];\n"
        "        e.offset_bytes = el->offset;\n"
        "        e.format = el->type & 0x3fu;\n"
        "        e.flags = xe_vertex_element_flags(el->type);\n"
        "        xe_vertex_unpack_fill(e.format, e.flags, &out->unpack[k], out->denominator[k]);\n"
        "    }\n"
        "    *out_vf_gen = xe_next_vertex_fetch_gen();\n"
        "    return true;\n"
        "}\n"
        "#endif\n"
        "\n"
        "void xenos_draw(s_draw_geometry draw, uint64_t dirty_mask, uint32_t primitive_type, uint32_t start, uint32_t count, int base_vertex,\n"
        "                uint32_t indexed, s_shader_entry *vs_entry)\n",
    ),
    (
        "xenos_draw_rectlist_no_geometry",
        "    uint32_t topology, kind = k_xe_pipeline_vertex, extra = 0;\n"
        "    bool quads = false, fan = false;\n"
        "    switch (primitive_type) {\n"
        "    case PORT_VK_PT_POINTLIST:\n"
        "        topology = k_gpu_topology_point_list;\n"
        "        // the point size comes from the shader (the Xenos falls back on PA_SU_POINT_SIZE, which the translator does not\n"
        "        // model): a vertex shader that writes none cannot draw points\n"
        "        if ((vs->flags & k_shader_pack_xenos_point_size) == 0) {\n"
        '            report(vs->index ^ 0x70746c73u, "a point list whose vertex shader writes no point size (skipped)",\n'
        "                   vs->name);\n"
        "            return;\n"
        "        }\n"
        "        // a backend whose rasterizer draws no sizable points (Direct3D 12) expands them in the pack's geometry shader\n"
        "        if (!g_gpu->caps.point_sprites) {\n"
        "            extra = shader_pack_xenos_point_gs(g_pack);\n"
        "            if (!g_gpu->caps.geometry || extra == SHADER_PACK_NOT_FOUND) {\n"
        '                report(0x70746773u, "a point list without its geometry shader (skipped)", vs->name);\n'
        "                return;\n"
        "            }\n"
        "            kind = k_xe_pipeline_points;\n"
        "        }\n"
        "        break;\n"
        "    case PORT_VK_PT_LINELIST: topology = k_gpu_topology_line_list; break;\n"
        "    case PORT_VK_PT_LINESTRIP: topology = k_gpu_topology_line_strip; break;\n"
        "    case PORT_VK_PT_TRIANGLELIST: topology = k_gpu_topology_triangle_list; break;\n"
        "    case PORT_VK_PT_TRIANGLEFAN:\n"
        "        // a backend without fans (Direct3D 12) draws the fan's triangles as a list (fan_indices)\n"
        "        fan = !g_gpu->caps.triangle_fans;\n"
        "        topology = fan ? k_gpu_topology_triangle_list : k_gpu_topology_triangle_fan;\n"
        "        break;\n"
        "    case PORT_VK_PT_TRIANGLESTRIP: topology = k_gpu_topology_triangle_strip; break;\n"
        "    case PORT_VK_PT_QUADLIST:\n"
        "        topology = k_gpu_topology_triangle_list;\n"
        "        quads = true;\n"
        "        break;\n"
        "    case PORT_VK_PT_RECTLIST:\n"
        "        topology = k_gpu_topology_triangle_list;\n"
        "        extra = shader_pack_xenos_rect_gs(g_pack, vs->vs_outputs);\n"
        "        if (!g_gpu->caps.geometry || extra == SHADER_PACK_NOT_FOUND) {\n"
        '            report(vs->vs_outputs ^ 0x72656374u, "a rectangle list without its geometry shader (skipped)", vs->name);\n'
        "            return;\n"
        "        }\n"
        "        kind = k_xe_pipeline_rectangles;\n"
        "        break;\n"
        "    default:\n"
        '        report(primitive_type * 0x9e37u + 3u, "a primitive type the renderer does not draw (skipped)");\n'
        "        return;\n"
        "    }\n",
        "    uint32_t topology, kind = k_xe_pipeline_vertex, extra = 0;\n"
        "    bool quads = false, fan = false, rects = false;\n"
        "    switch (primitive_type) {\n"
        "    case PORT_VK_PT_POINTLIST:\n"
        "        topology = k_gpu_topology_point_list;\n"
        "        // the point size comes from the shader (the Xenos falls back on PA_SU_POINT_SIZE, which the translator does not\n"
        "        // model): a vertex shader that writes none cannot draw points\n"
        "        if ((vs->flags & k_shader_pack_xenos_point_size) == 0) {\n"
        '            report(vs->index ^ 0x70746c73u, "a point list whose vertex shader writes no point size (skipped)",\n'
        "                   vs->name);\n"
        "            return;\n"
        "        }\n"
        "        // a backend whose rasterizer draws no sizable points (Direct3D 12) expands them in the pack's geometry shader\n"
        "        if (!g_gpu->caps.point_sprites) {\n"
        "            extra = shader_pack_xenos_point_gs(g_pack);\n"
        "            if (!g_gpu->caps.geometry || extra == SHADER_PACK_NOT_FOUND) {\n"
        '                report(0x70746773u, "a point list without its geometry shader (skipped)", vs->name);\n'
        "                return;\n"
        "            }\n"
        "            kind = k_xe_pipeline_points;\n"
        "        }\n"
        "        break;\n"
        "    case PORT_VK_PT_LINELIST: topology = k_gpu_topology_line_list; break;\n"
        "    case PORT_VK_PT_LINESTRIP: topology = k_gpu_topology_line_strip; break;\n"
        "    case PORT_VK_PT_TRIANGLELIST: topology = k_gpu_topology_triangle_list; break;\n"
        "    case PORT_VK_PT_TRIANGLEFAN:\n"
        "        // a backend without fans (Direct3D 12) draws the fan's triangles as a list (fan_indices)\n"
        "        fan = !g_gpu->caps.triangle_fans;\n"
        "        topology = fan ? k_gpu_topology_triangle_list : k_gpu_topology_triangle_fan;\n"
        "        break;\n"
        "    case PORT_VK_PT_TRIANGLESTRIP: topology = k_gpu_topology_triangle_strip; break;\n"
        "    case PORT_VK_PT_QUADLIST:\n"
        "        topology = k_gpu_topology_triangle_list;\n"
        "        quads = true;\n"
        "        break;\n"
        "    case PORT_VK_PT_RECTLIST:\n"
        "        topology = k_gpu_topology_triangle_list;\n"
        "#ifdef __APPLE__\n"
        "        if (!g_gpu->caps.geometry) {\n"
        "            extra = SHADER_PACK_NOT_FOUND;\n"
        "            kind = k_xe_pipeline_vertex;\n"
        "            rects = true;\n"
        "            break;\n"
        "        }\n"
        "#endif\n"
        "        extra = shader_pack_xenos_rect_gs(g_pack, vs->vs_outputs);\n"
        "        if (!g_gpu->caps.geometry || extra == SHADER_PACK_NOT_FOUND) {\n"
        '            report(vs->vs_outputs ^ 0x72656374u, "a rectangle list without its geometry shader (skipped)", vs->name);\n'
        "            return;\n"
        "        }\n"
        "        kind = k_xe_pipeline_rectangles;\n"
        "        break;\n"
        "    default:\n"
        '        report(primitive_type * 0x9e37u + 3u, "a primitive type the renderer does not draw (skipped)");\n'
        "        return;\n"
        "    }\n"
        "    if (rects && count < 3u)\n"
        "        return;\n",
    ),
    (
        "xenos_draw_rectlist_expand_and_submit",
        "    if (!xe_vertex_fetch_fill(draw, dirty_mask, *vs, &range, live.rows[k_xe_block_vertex_fetch], &vertex_fetch, g_vk ? 0 : stream_views, &vf_ptr,\n"
        "                              &vf_gen))\n"
        "        return;\n"
        "    s_data_binding index_binding = {};\n"
        "    uint32_t index_count = 0;\n"
        "    if (fan) {\n"
        "        if (!fan_indices(draw.indices(), indexed, start, count, indexed && draw->state.primitive_reset_enable,\n"
        "                         &index_binding, &index_count))\n"
        "            return;\n"
        "    } else if (indexed) {\n"
        "        if (!upload_indices(draw.indices(), start, count, quads, &index_binding, &index_count))\n"
        "            return;\n"
        "    } else if (quads) {\n"
        "        index_count = count / 4u * 6u;\n"
        "        uint32_t *dst = (uint32_t *)ring_alloc(index_count * 4u + 4u, 16, &index_binding.offset);\n"
        "        if (dst == 0)\n"
        "            return;\n"
        "        for (uint32_t q = 0; q < count / 4u; q++) {\n"
        "            const uint32_t b = start + 4u * q;\n"
        "            const uint32_t list[6] = { b, b + 1u, b + 2u, b, b + 2u, b + 3u };\n"
        "            memcpy(dst + 6u * q, list, sizeof(list));\n"
        "        }\n"
        "        index_binding.buffer = ring_buffer();\n"
        "    }\n"
        "    // Keep the snapshot authoritative until record_draw. A pipeline or binding\n"
        "    // failure must close the discarded pass so the next use restores the snapshot.\n"
        "    struct s_provisional_bloom {\n"
        "        s_target_entry *target = nullptr;\n"
        "        ~s_provisional_bloom() { if (target) end_pass(); }\n"
        "    } bloom;\n"
        "    if (primitive_type == PORT_VK_PT_RECTLIST && !indexed && !start && count == 3)\n"
        "        bloom.target = bloom_overwrite(draw, vs_entry, ps_entry, slots);\n"
        "    if (bloom.target)\n"
        "        end_pass();\n"
        "    if (!ensure_pass(touches_depth(draw->state), slots, written, &slots, bloom.target))\n"
        "        return;\n"
        "    auto &graphics = xe_pipe_fast_slot(live, topology, slots, restart);\n"
        "    if (!xe_graphics_pipeline(graphics, live, draw.packet, vs, ps, topology, restart, slots))\n"
        "        return;\n"
        "    // after the pass has begun (logical_written): a depth restore names the targets' content as this draw leaves it\n"
        "    if (!depth_only)\n"
        "        note_depth_restore(draw.packet);\n"
        "    [[clang::uninitialized]] xe_system sys_local;\n"
        "    const xe_system *sys_ptr = 0;\n"
        "    uint32_t sys_gen = 0;\n"
        "    if (draw->clip_plane_enable == 0 && primitive_type != PORT_VK_PT_POINTLIST &&\n"
        "        !g_gpu->caps.vertex_id_excludes_base_vertex) {\n"
        "        sys_ptr = xe_system_fill_cached(draw.packet, &sys_gen);\n"
        "    } else {\n"
        "        xe_system_fill(draw.packet, &sys_local);\n"
        "        // the Xenos rasterizes a point list as sprites: the pixel shader's param gen register carries their coordinates\n"
        "        // (PsParamGen zw, read as SPRITETEXCOORD: the loading screen's sparkles) and a negative y (io.odin)\n"
        "        if (primitive_type == PORT_VK_PT_POINTLIST)\n"
        "            sys_local.alpha_test[2] |= XE_SYS_FLAG_POINT_PRIMITIVE;\n"
        "        // gl_VertexIndex counts from the draw's vertex offset (indexed) or first vertex; Direct3D 12's SV_VertexID from 0\n"
        "        // (caps.vertex_id_excludes_base_vertex): the shaders add xe_system.vertex.x, so it carries them there (quads\n"
        "        // and fans drawn from the ring's index lists hold absolute vertex numbers already)\n"
        "        if (g_gpu->caps.vertex_id_excludes_base_vertex)\n"
        "            sys_local.vertex[0] += indexed ? (uint32_t)base_vertex : quads || fan ? 0u : start;\n"
        "        sys_ptr = &sys_local;\n"
        "    }\n"
        "    checkpoint_draw(draw, vs_entry, ps_entry, primitive_type, start, count, indexed);\n"
        "    if (!xe_bind(graphics.pipeline, draw.packet, sys_ptr, vs, ps, vf_ptr, g_vk ? 0 : stream_views, textures, live, vf_gen, sys_gen,\n"
        "                 linear_gamma_mask, &graphics))\n"
        "        return;\n"
        "    set_viewport_scissor(draw.packet);\n"
        "    if (indexed || quads || fan) {\n"
        "        draw_indexed_from(index_binding, index_count, indexed ? base_vertex : 0, 1, 0);\n"
        "    } else {\n"
        "        record_draw(count, 1, start, 0);\n"
        "        if (bloom.target) {\n"
        "            unlink_color_snapshot(bloom.target);\n"
        "            logical_written(bloom.target);\n"
        "            bloom.target = nullptr;\n"
        "        }\n"
        "    }\n",
        "#ifdef __APPLE__\n"
        "    if (rects) {\n"
        "        if (!xe_expand_rectlist_vertices(draw, *vs, vs_entry, start, count, base_vertex, indexed, &vertex_fetch,\n"
        "                                         g_vk ? 0 : stream_views, &vf_gen))\n"
        "            return;\n"
        "    } else\n"
        "#endif\n"
        "    if (!xe_vertex_fetch_fill(draw, dirty_mask, *vs, &range, live.rows[k_xe_block_vertex_fetch], &vertex_fetch, g_vk ? 0 : stream_views, &vf_ptr,\n"
        "                              &vf_gen))\n"
        "        return;\n"
        "    s_data_binding index_binding = {};\n"
        "    uint32_t index_count = 0;\n"
        "    if (rects) {\n"
        "        // Expanded into 6 sequential host-order vertices per rectangle in the ring; drawn non-indexed.\n"
        "    } else if (fan) {\n"
        "        if (!fan_indices(draw.indices(), indexed, start, count, indexed && draw->state.primitive_reset_enable,\n"
        "                         &index_binding, &index_count))\n"
        "            return;\n"
        "    } else if (indexed) {\n"
        "        if (!upload_indices(draw.indices(), start, count, quads, &index_binding, &index_count))\n"
        "            return;\n"
        "    } else if (quads) {\n"
        "        index_count = count / 4u * 6u;\n"
        "        uint32_t *dst = (uint32_t *)ring_alloc(index_count * 4u + 4u, 16, &index_binding.offset);\n"
        "        if (dst == 0)\n"
        "            return;\n"
        "        for (uint32_t q = 0; q < count / 4u; q++) {\n"
        "            const uint32_t b = start + 4u * q;\n"
        "            const uint32_t list[6] = { b, b + 1u, b + 2u, b, b + 2u, b + 3u };\n"
        "            memcpy(dst + 6u * q, list, sizeof(list));\n"
        "        }\n"
        "        index_binding.buffer = ring_buffer();\n"
        "    }\n"
        "    // Keep the snapshot authoritative until record_draw. A pipeline or binding\n"
        "    // failure must close the discarded pass so the next use restores the snapshot.\n"
        "    struct s_provisional_bloom {\n"
        "        s_target_entry *target = nullptr;\n"
        "        ~s_provisional_bloom() { if (target) end_pass(); }\n"
        "    } bloom;\n"
        "    if (primitive_type == PORT_VK_PT_RECTLIST && !indexed && !start && count == 3)\n"
        "        bloom.target = bloom_overwrite(draw, vs_entry, ps_entry, slots);\n"
        "    if (bloom.target)\n"
        "        end_pass();\n"
        "    if (!ensure_pass(touches_depth(draw->state), slots, written, &slots, bloom.target))\n"
        "        return;\n"
        "    auto &graphics = xe_pipe_fast_slot(live, topology, slots, restart);\n"
        "    if (!xe_graphics_pipeline(graphics, live, draw.packet, vs, ps, topology, restart, slots))\n"
        "        return;\n"
        "    // after the pass has begun (logical_written): a depth restore names the targets' content as this draw leaves it\n"
        "    if (!depth_only)\n"
        "        note_depth_restore(draw.packet);\n"
        "    [[clang::uninitialized]] xe_system sys_local;\n"
        "    const xe_system *sys_ptr = 0;\n"
        "    uint32_t sys_gen = 0;\n"
        "    if (draw->clip_plane_enable == 0 && primitive_type != PORT_VK_PT_POINTLIST &&\n"
        "        !g_gpu->caps.vertex_id_excludes_base_vertex) {\n"
        "        sys_ptr = xe_system_fill_cached(draw.packet, &sys_gen);\n"
        "    } else {\n"
        "        xe_system_fill(draw.packet, &sys_local);\n"
        "        // the Xenos rasterizes a point list as sprites: the pixel shader's param gen register carries their coordinates\n"
        "        // (PsParamGen zw, read as SPRITETEXCOORD: the loading screen's sparkles) and a negative y (io.odin)\n"
        "        if (primitive_type == PORT_VK_PT_POINTLIST)\n"
        "            sys_local.alpha_test[2] |= XE_SYS_FLAG_POINT_PRIMITIVE;\n"
        "        // gl_VertexIndex counts from the draw's vertex offset (indexed) or first vertex; Direct3D 12's SV_VertexID from 0\n"
        "        // (caps.vertex_id_excludes_base_vertex): the shaders add xe_system.vertex.x, so it carries them there (quads\n"
        "        // and fans drawn from the ring's index lists hold absolute vertex numbers already)\n"
        "        if (g_gpu->caps.vertex_id_excludes_base_vertex)\n"
        "            sys_local.vertex[0] += (indexed && !rects) ? (uint32_t)base_vertex : (quads || fan || rects) ? 0u : start;\n"
        "        sys_ptr = &sys_local;\n"
        "    }\n"
        "    checkpoint_draw(draw, vs_entry, ps_entry, primitive_type, start, count, indexed);\n"
        "    if (!xe_bind(graphics.pipeline, draw.packet, sys_ptr, vs, ps, vf_ptr, g_vk ? 0 : stream_views, textures, live, vf_gen, sys_gen,\n"
        "                 linear_gamma_mask, &graphics))\n"
        "        return;\n"
        "    set_viewport_scissor(draw.packet);\n"
        "    if (!rects && (indexed || quads || fan)) {\n"
        "        draw_indexed_from(index_binding, index_count, indexed ? base_vertex : 0, 1, 0);\n"
        "    } else {\n"
        "        record_draw(rects ? (count / 3u) * 6u : count, 1, rects ? 0u : start, 0);\n"
        "        if (bloom.target) {\n"
        "            unlink_color_snapshot(bloom.target);\n"
        "            logical_written(bloom.target);\n"
        "            bloom.target = nullptr;\n"
        "        }\n"
        "    }\n",
    ),
    (
        "target_res_scale_half_res",
        "    if (surface->width <= g_back_buffer_width / 4u && surface->height <= g_back_buffer_height / 4u)\n"
        "        return 1u;\n",
        "    if (surface->width <= g_back_buffer_width / 2u && surface->height <= g_back_buffer_height / 2u)\n"
        "        return 1u;\n",
    ),
    (
        "metal_pthread_include",
        "extern \"C\" PORT_MS_ABI unsigned int port_config_anisotropy(void);\n",
        "#ifdef __APPLE__\n#include <pthread.h>\n#endif\n"
        "extern \"C\" PORT_MS_ABI unsigned int port_config_anisotropy(void);\n",
    ),
    (
        "xe_pipeline_async_metal_monolithic",
        "    if (replay != 0) {\n"
        "        bool exports = ((vs->flags | (ps != 0 ? ps->flags : 0u)) & k_shader_pack_xenos_memexport) != 0;\n"
        "#ifdef HALO3_64BIT\n"
        "        exports |= g_export.base != 0;\n"
        "#endif\n"
        "        pipeline = xe_replay_take(replay, g_xe_libraries_on && g_xe_async && !exports, &pending, started);\n"
        "        if (pending)\n"
        "            return 0;\n"
        "    }\n"
        "    if (pipeline == 0) {\n"
        "        pipeline = g_xe_libraries_on ? xe_pipeline_link(kind, vs, ps, extra, state, &pending)\n"
        "                                    : xe_pipeline_monolithic(kind, vs->module_index,\n"
        "                                          ps != 0 ? ps->module_index : SHADER_PACK_NOT_FOUND, extra, state);\n"
        "        if (pending)\n"
        "            return 0; // HALO3_PIPELINE_ASYNC: skipped until its shader parts are compiled\n"
        "        pipeline_stats_end(started);\n"
        "    }\n",
        "    const bool exports = ((vs->flags | (ps != 0 ? ps->flags : 0u)) & k_shader_pack_xenos_memexport) != 0;\n"
        "    if (replay != 0) {\n"
        "        pipeline = xe_replay_take(replay, g_xe_async && !exports, &pending, started);\n"
        "        if (pending)\n"
        "            return 0;\n"
        "    }\n"
        "    if (pipeline == 0 && !g_xe_libraries_on && g_xe_async && !exports && g_gpu->caps.kind == k_gpu_backend_metal) {\n"
        "        struct s_async_mono { s_xe_pipeline_key key; uint32_t hash; uint32_t vs_mod; uint32_t ps_mod; "
        "uint32_t extra; uint32_t kind; s_gpu_graphics_state state; s_gpu_pipeline *pipeline; int status; uint32_t next; };\n"
        "        static pthread_mutex_t s_mono_mtx = PTHREAD_MUTEX_INITIALIZER;\n"
        "        static t_list<s_async_mono> s_mono_jobs;\n"
        "        static s_map s_mono_index;\n"
        "        static int s_mono_inflight = 0;\n"
        "        const uint32_t vs_mod = vs->module_index;\n"
        "        const uint32_t ps_mod = ps != 0 ? ps->module_index : SHADER_PACK_NOT_FOUND;\n"
        "        pthread_mutex_lock(&s_mono_mtx);\n"
        "        int found_idx = -1;\n"
        "        uint32_t mono_head = 0;\n"
        "        if (map_find(&s_mono_index, hash, &mono_head)) {\n"
        "            for (uint32_t i = mono_head; i != 0; i = s_mono_jobs.items[i - 1u].next) {\n"
        "                if (s_mono_jobs.items[i - 1u].hash == hash && memcmp(&s_mono_jobs.items[i - 1u].key, &key, sizeof(key)) == 0) {\n"
        "                    found_idx = (int)(i - 1u);\n"
        "                    break;\n"
        "                }\n"
        "            }\n"
        "        }\n"
        "        if (found_idx >= 0) {\n"
        "            if (s_mono_jobs.items[found_idx].status == 0) {\n"
        "                pthread_mutex_unlock(&s_mono_mtx);\n"
        "                if (g_prewarm.monitor) { prewarm_lock(); g_prewarm.deferred++; prewarm_unlock(); }\n"
        "                return 0;\n"
        "            }\n"
        "            pipeline = s_mono_jobs.items[found_idx].pipeline;\n"
        "            pthread_mutex_unlock(&s_mono_mtx);\n"
        "            if (pipeline == 0)\n"
        "                return 0;\n"
        "        } else if (s_mono_inflight < 6) {\n"
        "            if (s_async_mono *job = s_mono_jobs.push()) {\n"
        "                job->key = key; job->hash = hash; job->vs_mod = vs_mod; job->ps_mod = ps_mod;\n"
        "                job->extra = extra; job->kind = kind; job->state = state; job->pipeline = 0; job->status = 0; job->next = 0;\n"
        "                const uint32_t idx = s_mono_jobs.count - 1u;\n"
        "                if (uint32_t *slot = map_slot(&s_mono_index, hash, true)) {\n"
        "                    job->next = *slot;\n"
        "                    *slot = s_mono_jobs.count;\n"
        "                }\n"
        "                s_mono_inflight++;\n"
        "                pthread_mutex_unlock(&s_mono_mtx);\n"
        "                if (g_prewarm.monitor) { prewarm_lock(); g_prewarm.deferred++; prewarm_unlock(); }\n"
        "                pthread_t th;\n"
        "                struct s_arg { t_list<s_async_mono> *list; pthread_mutex_t *mtx; int *inflight; uint32_t idx; };\n"
        "                s_arg *arg = (s_arg *)malloc(sizeof(s_arg));\n"
        "                arg->list = &s_mono_jobs; arg->mtx = &s_mono_mtx; arg->inflight = &s_mono_inflight; arg->idx = idx;\n"
        "                if (pthread_create(&th, 0, [](void *p) -> void * {\n"
        "                    s_arg a = *(s_arg *)p; free(p);\n"
        "                    pthread_mutex_lock(a.mtx);\n"
        "                    s_async_mono item = a.list->items[a.idx];\n"
        "                    pthread_mutex_unlock(a.mtx);\n"
        "                    s_gpu_pipeline *built = xe_pipeline_monolithic(item.kind, item.vs_mod, item.ps_mod, item.extra, item.state);\n"
        "                    pthread_mutex_lock(a.mtx);\n"
        "                    a.list->items[a.idx].pipeline = built;\n"
        "                    a.list->items[a.idx].status = 1;\n"
        "                    (*a.inflight)--;\n"
        "                    pthread_mutex_unlock(a.mtx);\n"
        "                    return 0;\n"
        "                }, arg) == 0) {\n"
        "                    pthread_detach(th);\n"
        "                    return 0;\n"
        "                }\n"
        "                pthread_mutex_lock(&s_mono_mtx);\n"
        "                s_mono_inflight--;\n"
        "                pthread_mutex_unlock(&s_mono_mtx);\n"
        "                free(arg);\n"
        "            } else {\n"
        "                pthread_mutex_unlock(&s_mono_mtx);\n"
        "            }\n"
        "        } else {\n"
        "            pthread_mutex_unlock(&s_mono_mtx);\n"
        "            if (g_prewarm.monitor) { prewarm_lock(); g_prewarm.deferred++; prewarm_unlock(); }\n"
        "            return 0;\n"
        "        }\n"
        "    }\n"
        "    if (pipeline == 0) {\n"
        "        pipeline = g_xe_libraries_on ? xe_pipeline_link(kind, vs, ps, extra, state, &pending)\n"
        "                                    : xe_pipeline_monolithic(kind, vs->module_index,\n"
        "                                          ps != 0 ? ps->module_index : SHADER_PACK_NOT_FOUND, extra, state);\n"
        "        if (pending)\n"
        "            return 0; // HALO3_PIPELINE_ASYNC: skipped until its shader parts are compiled\n"
        "        pipeline_stats_end(started);\n"
        "    }\n",
    ),
    (
        "xe_memexport_concurrent_metal",
        "    if (!xe_vertex_fetch_fill(draw, dirty_mask, cs, &range, live->rows[k_xe_block_vertex_fetch], &vertex_fetch, g_vk ? 0 : stream_views,\n"
        "                              &vf_ptr, &vf_gen, g_vk ? &export_slots : 0))\n"
        "        return;\n"
        "    if (!g_xe_abi6 && !xe_texture_set(draw.packet, metas, 1, &textures, &linear_gamma_mask))\n"
        "        return;\n"
        "    end_pass();\n"
        "    if (!g_vk)\n"
        "        gpu_cmd_memory_barrier(g_gpu);\n"
        "    if (!xe_bind(pipeline, draw.packet, &sys, &cs, 0, vf_ptr, g_vk ? 0 : stream_views, textures, *live, vf_gen, 0,\n"
        "                 linear_gamma_mask, nullptr, g_vk ? sys.memexport : 0))\n"
        "        return;\n"
        "    if (g_vk) {\n"
        "        const uint32_t read_slots = export_slots & live->rows[k_xe_block_vertex_fetch].bits[0];\n"
        "        [[clang::uninitialized]] s_xe_memexport_sync sync;\n"
        "        sync.count = 0;\n"
        "        xe_memexport_sync_ranges(cs, (uint64_t)cs_entry->hash_hi << 32 | cs_entry->hash_lo, sys, *vf_ptr, read_slots, sync);\n"
        "        gpu_fp_dispatch_memexport(g_vk, (count + 63u) / 64u, sync.ranges, sync.count);\n"
        "    } else {\n"
        "        gpu_cmd_dispatch(g_gpu, (count + 63u) / 64u, 1, 1);\n"
        "        gpu_cmd_memory_barrier(g_gpu);\n"
        "    }\n",
        "    if (!xe_vertex_fetch_fill(draw, dirty_mask, cs, &range, live->rows[k_xe_block_vertex_fetch], &vertex_fetch, g_vk ? 0 : stream_views,\n"
        "                              &vf_ptr, &vf_gen, &export_slots))\n"
        "        return;\n"
        "    if (!g_xe_abi6 && !xe_texture_set(draw.packet, metas, 1, &textures, &linear_gamma_mask))\n"
        "        return;\n"
        "    end_pass();\n"
        "    if (!xe_bind(pipeline, draw.packet, &sys, &cs, 0, vf_ptr, g_vk ? 0 : stream_views, textures, *live, vf_gen, 0,\n"
        "                 linear_gamma_mask, nullptr, g_vk ? sys.memexport : 0))\n"
        "        return;\n"
        "    const uint32_t read_slots = export_slots & live->rows[k_xe_block_vertex_fetch].bits[0];\n"
        "    [[clang::uninitialized]] s_xe_memexport_sync sync;\n"
        "    sync.count = 0;\n"
        "    xe_memexport_sync_ranges(cs, (uint64_t)cs_entry->hash_hi << 32 | cs_entry->hash_lo, sys, *vf_ptr, read_slots, sync);\n"
        "    if (g_vk) {\n"
        "        gpu_fp_dispatch_memexport(g_vk, (count + 63u) / 64u, sync.ranges, sync.count);\n"
        "    } else {\n"
        "        struct s_wrange { uint64_t base, end; };\n"
        "        static s_wrange s_written[512];\n"
        "        static uint32_t s_written_count = 0u;\n"
        "        static uint32_t s_written_frame = ~0u;\n"
        "        if (s_written_frame != g_presented) { s_written_frame = g_presented; s_written_count = 0u; }\n"
        "        bool need_barrier = (read_slots != 0u && sync.count == 0u);\n"
        "        if (!need_barrier) {\n"
        "            for (uint32_t i = 0u; i < sync.count && !need_barrier; i++) {\n"
        "                if (sync.ranges[i].write) continue;\n"
        "                for (uint32_t j = 0u; j < s_written_count; j++) {\n"
        "                    if (sync.ranges[i].base < s_written[j].end && s_written[j].base < sync.ranges[i].end) {\n"
        "                        need_barrier = true;\n"
        "                        break;\n"
        "                    }\n"
        "                }\n"
        "            }\n"
        "        }\n"
        "        if (need_barrier) {\n"
        "            gpu_cmd_memory_barrier(g_gpu);\n"
        "            s_written_count = 0u;\n"
        "        }\n"
        "        for (uint32_t i = 0u; i < sync.count; i++) {\n"
        "            if (sync.ranges[i].write && s_written_count < 512u)\n"
        "                s_written[s_written_count++] = { sync.ranges[i].base, sync.ranges[i].end };\n"
        "        }\n"
        "        gpu_cmd_dispatch(g_gpu, (count + 63u) / 64u, 1, 1);\n"
        "    }\n",
    ),
    (
        "xe_pipeline_monolithic_metal_tess",
        "    if (kind == k_xe_pipeline_tessellated) {\n"
        "        const uint32_t tess_vs = shader_pack_xenos_helper(g_pack, 0), tess_tcs = shader_pack_xenos_helper(g_pack, 1);\n"
        "        if (tess_vs == SHADER_PACK_NOT_FOUND || tess_tcs == SHADER_PACK_NOT_FOUND)\n"
        "            return 0;\n"
        "        stages[n++] = { k_gpu_stage_vertex, xe_module(tess_vs), 0 };\n"
        "        stages[n++] = { k_gpu_stage_tess_control, xe_module(tess_tcs), 0 };\n"
        "        stages[n++] = { k_gpu_stage_tess_eval, xe_module(vs), 0 };\n"
        "    } else {\n",
        "#ifdef __APPLE__\n"
        "    if (kind == k_xe_pipeline_tessellated && g_gpu->caps.kind == k_gpu_backend_metal) {\n"
        "        stages[n++] = { k_gpu_stage_tess_eval, xe_module(vs), 0 };\n"
        "    } else\n"
        "#endif\n"
        "    if (kind == k_xe_pipeline_tessellated) {\n"
        "        const uint32_t tess_vs = shader_pack_xenos_helper(g_pack, 0), tess_tcs = shader_pack_xenos_helper(g_pack, 1);\n"
        "        if (tess_vs == SHADER_PACK_NOT_FOUND || tess_tcs == SHADER_PACK_NOT_FOUND)\n"
        "            return 0;\n"
        "        stages[n++] = { k_gpu_stage_vertex, xe_module(tess_vs), 0 };\n"
        "        stages[n++] = { k_gpu_stage_tess_control, xe_module(tess_tcs), 0 };\n"
        "        stages[n++] = { k_gpu_stage_tess_eval, xe_module(vs), 0 };\n"
        "    } else {\n",
    ),
    (
        "xe_pipeline_monolithic_skip_layout_lock_metal",
        "    s_xe_layout_lock lock(true);\n"
        "    return gpu_graphics_pipeline_create_stages(g_gpu, stages, n, g_xe_layout, &state, 3);\n",
        "    if (g_gpu->caps.kind == k_gpu_backend_metal)\n"
        "        return gpu_graphics_pipeline_create_stages(g_gpu, stages, n, g_xe_layout, &state, 3);\n"
        "    s_xe_layout_lock lock(true);\n"
        "    return gpu_graphics_pipeline_create_stages(g_gpu, stages, n, g_xe_layout, &state, 3);\n",
    ),
    (
        "xe_vertex_fetch_fill_views_1",
        "    if (meta.element_count == 0) {\n"
        "        if (!g_xe_device_addresses)\n"
        "            memset(views, 0, sizeof(s_gpu_buffer *) * XE_D3D12_VERTEX_STREAMS);\n",
        "    if (meta.element_count == 0) {\n"
        "        if (views != 0)\n"
        "            memset(views, 0, sizeof(s_gpu_buffer *) * XE_D3D12_VERTEX_STREAMS);\n",
    ),
    (
        "xe_vertex_fetch_fill_views_2",
        "        g_xe_last_vf_template = &cached;\n"
        "        if (!g_xe_device_addresses)\n"
        "            memcpy(views, cached.views, sizeof(cached.views));\n",
        "        g_xe_last_vf_template = &cached;\n"
        "        if (views != 0)\n"
        "            memcpy(views, cached.views, sizeof(cached.views));\n",
    ),
    (
        "xe_vertex_fetch_fill_views_3",
        "            if (!g_xe_device_addresses)\n"
        "                memset(tpl.views, 0, sizeof(tpl.views));\n"
        "            for (uint32_t slot = 0; slot < tpl.slot_count; ++slot)\n"
        "                if (!fill_slot(slot)) return false;\n"
        "            if (!g_xe_device_addresses)\n"
        "                memcpy(views, tpl.views, sizeof(tpl.views));\n",
        "            memset(tpl.views, 0, sizeof(tpl.views));\n"
        "            for (uint32_t slot = 0; slot < tpl.slot_count; ++slot)\n"
        "                if (!fill_slot(slot)) return false;\n"
        "            if (views != 0)\n"
        "                memcpy(views, tpl.views, sizeof(tpl.views));\n",
    ),
    (
        "xe_vertex_fetch_fill_views_4",
        "    if (declaration == 0) {\n"
        "        if (!g_xe_device_addresses)\n"
        "            memset(views, 0, sizeof(s_gpu_buffer *) * XE_D3D12_VERTEX_STREAMS);\n",
        "    if (declaration == 0) {\n"
        "        if (views != 0)\n"
        "            memset(views, 0, sizeof(s_gpu_buffer *) * XE_D3D12_VERTEX_STREAMS);\n",
    ),
    (
        "xe_vertex_fetch_fill_views_5",
        "    tpl.slot_count = slots;\n"
        "    if (!g_xe_device_addresses)\n"
        "        memcpy(views, tpl.views, sizeof(tpl.views));\n",
        "    tpl.slot_count = slots;\n"
        "    if (views != 0)\n"
        "        memcpy(views, tpl.views, sizeof(tpl.views));\n",
    ),
    (
        "xe_bind_bda_residency",
        "    if (memory_views) {\n"
        "        static s_gpu_buffer *const k_no_streams[XE_D3D12_VERTEX_STREAMS] = {};\n"
        "        static s_gpu_buffer *const k_no_exports[XE_D3D12_MEMEXPORT_BUFFERS] = {};\n"
        "        gpu_cmd_xenos_bind_memory(g_gpu, pipeline, vertex_fetch != 0 && stream_views != 0 ? stream_views : k_no_streams,\n"
        "                                  has_memexport ? export_views : k_no_exports);\n"
        "    }\n",
        "    if (memory_views || (g_xe_device_addresses && vertex_fetch != 0 && stream_views != 0)) {\n"
        "        static s_gpu_buffer *const k_no_streams[XE_D3D12_VERTEX_STREAMS] = {};\n"
        "        static s_gpu_buffer *const k_no_exports[XE_D3D12_MEMEXPORT_BUFFERS] = {};\n"
        "        gpu_cmd_xenos_bind_memory(g_gpu, pipeline, vertex_fetch != 0 && stream_views != 0 ? stream_views : k_no_streams,\n"
        "                                  (memory_views && has_memexport) ? export_views : k_no_exports);\n"
        "    }\n",
    ),
    (
        "evict_stale_gpu_resources_fast",
        "    const uint32_t rate = configured_frame_rate();\n"
        "    uint32_t idle_frames = (rate != 0u ? rate : 120u) * 45u;\n"
        "    if (idle_frames < 2700u)\n"
        "        idle_frames = 2700u;\n"
        "    if (idle_frames > 10800u)\n"
        "        idle_frames = 10800u;\n"
        "    const uint32_t now = g_presented;\n"
        "    if (now < idle_frames)\n"
        "        return;\n\n"
        "    constexpr uint32_t k_scan_budget = 64u;\n"
        "    constexpr uint32_t k_evict_cap = 8u;\n",
        "    (void)configured_frame_rate();\n"
        "    const uint32_t idle_frames = 300u;\n"
        "    const uint32_t now = g_presented;\n"
        "    if (now < idle_frames)\n"
        "        return;\n\n"
        "    constexpr uint32_t k_scan_budget = 256u;\n"
        "    constexpr uint32_t k_evict_cap = 64u;\n",
    ),
    (
        "xenos_evict_stale_buffers_fast",
        "    constexpr uint32_t k_scan_budget = 64u;\n"
        "    constexpr uint32_t k_evict_cap = 8u;\n"
        "    if (g_xe_buf_evict_cursor >= g_xe_buffers.count)\n",
        "    constexpr uint32_t k_scan_budget = 256u;\n"
        "    constexpr uint32_t k_evict_cap = 64u;\n"
        "    if (g_xe_buf_evict_cursor >= g_xe_buffers.count)\n",
    ),
]


def apply_patches(src_text: str) -> str:
    text = src_text
    for name, target, replacement in ANCHORS:
        count = text.count(target)
        if count == 0:
            raise RuntimeError(f"PATCH ERROR: missing anchor '{name}'")
        if count != 1:
            raise RuntimeError(f"PATCH ERROR: anchor '{name}' matched {count} times (expected 1)")
        text = text.replace(target, replacement, 1)
    banner = "// GENERATED by tools/patch_vulkan_device_darwin.py — do not edit or commit.\n"
    return banner + text


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        description="Apply surgical Darwin/Metal 3 anchor patches to vulkan_device.cpp."
    )
    parser.add_argument("in_vulkan_device", help="Path to upstream vulkan_device.cpp")
    parser.add_argument("out_vulkan_device_darwin", help="Output path for vulkan_device_darwin.cpp")
    args = parser.parse_args(argv)

    in_path = Path(args.in_vulkan_device)
    out_path = Path(args.out_vulkan_device_darwin)

    if not in_path.is_file():
        print(f"ERROR: input file not found: {in_path}", file=sys.stderr)
        return 2

    src_text = in_path.read_text(encoding="utf-8")
    patched = apply_patches(src_text)

    out_path.parent.mkdir(parents=True, exist_ok=True)
    if out_path.is_file() and out_path.read_text(encoding="utf-8") == patched:
        print(f"patch_vulkan_device_darwin.py: {out_path} already up to date ({len(ANCHORS)} anchors)")
        return 0

    out_path.write_text(patched, encoding="utf-8")
    print(f"patch_vulkan_device_darwin.py: applied {len(ANCHORS)} anchors -> {out_path}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
