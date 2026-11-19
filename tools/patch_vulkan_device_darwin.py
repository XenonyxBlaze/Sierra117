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
        "    if (module_index < g_metal_module_shaders.count &&\n"
        "        g_metal_module_shaders.items[module_index] != GPU_NULL_HANDLE)\n"
        "        return g_metal_module_shaders.items[module_index];\n"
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
        "        while (g_metal_module_shaders.count <= module_index) {\n"
        "            gpu_shader *slot = g_metal_module_shaders.push();\n"
        "            if (slot == 0)\n"
        "                break;\n"
        "            *slot = GPU_NULL_HANDLE;\n"
        "        }\n"
        "        if (module_index < g_metal_module_shaders.count)\n"
        "            g_metal_module_shaders.items[module_index] = shader;\n"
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
        "    prewarm_lock();\n"
        "#ifdef __APPLE__\n"
        "    gpu_shader module = g_gpu->caps.kind == k_gpu_backend_metal\n"
        "                            ? darwin_metal_load_module(g_gpu, module_index)\n"
        "                            : gpu_pack_xenos_module(g_gpu, g_pack, module_index);\n"
        "#else\n"
        "    gpu_shader module = gpu_pack_xenos_module(g_gpu, g_pack, module_index);\n"
        "#endif\n"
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
        "xenos_draw_rectlist_no_geometry",
        "    case PORT_VK_PT_RECTLIST:\n"
        "        topology = k_gpu_topology_triangle_list;\n"
        "        extra = shader_pack_xenos_rect_gs(g_pack, vs->vs_outputs);\n"
        "        if (!g_gpu->caps.geometry || extra == SHADER_PACK_NOT_FOUND) {\n"
        '            report(vs->vs_outputs ^ 0x72656374u, "a rectangle list without its geometry shader (skipped)", vs->name);\n'
        "            return;\n"
        "        }\n"
        "        kind = k_xe_pipeline_rectangles;\n"
        "        break;\n",
        "    case PORT_VK_PT_RECTLIST:\n"
        "        topology = k_gpu_topology_triangle_list;\n"
        "        extra = shader_pack_xenos_rect_gs(g_pack, vs->vs_outputs);\n"
        "#ifdef __APPLE__\n"
        "        if (!g_gpu->caps.geometry) {\n"
        '            report(0x4d524543ull,\n'
        '                   "PORT_VK_PT_RECTLIST without caps.geometry (skipped; CPU/VS expansion seam via metal_rect_expand.h)",\n'
        "                   vs->name);\n"
        "            return;\n"
        "        }\n"
        "        if (extra == SHADER_PACK_NOT_FOUND) {\n"
        '            report(vs->vs_outputs ^ 0x72656374u, "a rectangle list without its geometry shader (skipped)", vs->name);\n'
        "            return;\n"
        "        }\n"
        "#else\n"
        "        if (!g_gpu->caps.geometry || extra == SHADER_PACK_NOT_FOUND) {\n"
        '            report(vs->vs_outputs ^ 0x72656374u, "a rectangle list without its geometry shader (skipped)", vs->name);\n'
        "            return;\n"
        "        }\n"
        "#endif\n"
        "        kind = k_xe_pipeline_rectangles;\n"
        "        break;\n",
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
