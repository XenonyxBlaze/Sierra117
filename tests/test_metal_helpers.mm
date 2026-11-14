// Smoke test for precompiled helpers_msl.h compute pipelines, per-shader
// binding remap tables, and [[function_constant(0)]] (alpha_test_enable)
// specialization on Metal 3.

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include "metal_backend.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(cond, msg)                                                       \
    do {                                                                       \
        if (!(cond)) {                                                         \
            fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg));  \
            return 1;                                                          \
        }                                                                      \
    } while (0)

static void test_log(void *context, const char *text)
{
    (void)context;
    if (text != 0)
        fprintf(stdout, "[backend] %s", text);
}

static const char k_remap_compute_msl[] = R"(
#include <metal_stdlib>
using namespace metal;

kernel void add_const(device uint *out_buf [[buffer(0)]],
                      constant uint &add_val [[buffer(1)]],
                      uint tid [[thread_position_in_grid]])
{
    out_buf[tid] = out_buf[tid] + add_val;
}
)";

static const char k_remap_vs_msl[] = R"(
#include <metal_stdlib>
using namespace metal;

struct VsColor {
    float4 color;
};

struct VsVerts {
    float4 pos[3];
};

struct VsOut {
    float4 pos [[position]];
    float4 color;
};

vertex VsOut remap_vs(uint vid [[vertex_id]],
                      constant VsColor &vs_color [[buffer(0)]],
                      constant VsVerts &vs_verts [[buffer(1)]],
                      texture2d<float> vtex [[texture(0)]],
                      sampler vsamp [[sampler(0)]])
{
    VsOut out;
    out.pos = vs_verts.pos[vid];
    float4 tex_val = vtex.sample(vsamp, float2(0.5, 0.5), level(0.0));
    out.color = vs_color.color * tex_val;
    return out;
}
)";

static const char k_remap_fs_msl[] = R"(
#include <metal_stdlib>
using namespace metal;

constant bool alpha_test_enable_tmp [[function_constant(0)]];
constant bool alpha_test_enable = is_function_constant_defined(alpha_test_enable_tmp) ? alpha_test_enable_tmp : false;

struct FsTint {
    float4 tint;
};

struct FsParams {
    float alpha_threshold;
    float3 _pad;
};

struct VsOut {
    float4 pos [[position]];
    float4 color;
};

fragment float4 remap_fs(VsOut in [[stage_in]],
                         constant FsTint &fs_tint [[buffer(0)]],
                         constant FsParams &fs_params [[buffer(1)]],
                         texture2d<float> ftex [[texture(0)]],
                         sampler fsamp [[sampler(0)]])
{
    float4 sample_col = ftex.sample(fsamp, float2(0.5, 0.5), level(0.0));
    float4 out_col = in.color * fs_tint.tint * sample_col;
    if (alpha_test_enable && out_col.a < fs_params.alpha_threshold)
        discard_fragment();
    return out_col;
}
)";

int main(void)
{
    @autoreleasepool {
        s_gpu_backend_create_info info = {};
        info.application_name = "halo3_metal_helpers_test";
        info.window_system = k_gpu_window_system_none;
        info.validation = 0;
        info.frames_in_flight = 2;
        info.device_index = -1;
        info.log = test_log;

        s_gpu_backend *gpu = 0;
        CHECK(metal_gpu_backend_create(&info, &gpu) == k_gpu_ok && gpu != 0,
              "metal_gpu_backend_create succeeded");

        const s_gpu_caps *caps = gpu_caps(gpu);
        CHECK(caps != 0, "gpu_caps non-null");
        printf("Selected GPU: %s (Metal %u.%u)\n",
               caps->device_name, caps->api_major, caps->api_minor);

        // ---- 1. Verify all 11 helper compute pipelines compiled ----
        const uint32_t helper_count = metal_backend_helper_pipeline_count(gpu);
        printf("Helper compute pipelines compiled: %u / 11\n", helper_count);
        CHECK(helper_count == 11u, "all 11 helper compute pipelines compiled");

        // ---- 2. Test compute binding remap (Vulkan bindings 7 & 11 -> Metal buffer(0) & buffer(1)) ----
        const uint32_t k_elems = 16u;
        const uint32_t k_buf_bytes = k_elems * sizeof(uint32_t);
        uint32_t init_vals[k_elems];
        for (uint32_t i = 0u; i < k_elems; i++)
            init_vals[i] = i + 10u;

        s_gpu_buffer *cs_buf = gpu_buffer_create(
            gpu, k_buf_bytes, k_gpu_buffer_storage | k_gpu_buffer_transfer_dst | k_gpu_buffer_transfer_src,
            k_gpu_memory_gpu);
        CHECK(cs_buf != 0, "cs_buf created");
        CHECK(gpu_buffer_upload(gpu, cs_buf, 0u, init_vals, k_buf_bytes) == k_gpu_ok, "cs_buf uploaded");

        s_gpu_buffer *cs_readback = gpu_buffer_create(
            gpu, k_buf_bytes, k_gpu_buffer_transfer_dst, k_gpu_memory_readback);
        CHECK(cs_readback != 0, "cs_readback created");

        const uint32_t ubo_align = caps->uniform_offset_alignment;
        s_gpu_buffer *cs_ubo = gpu_buffer_create(
            gpu, ubo_align * 2u, k_gpu_buffer_uniform | k_gpu_buffer_transfer_dst, k_gpu_memory_upload);
        CHECK(cs_ubo != 0, "cs_ubo created");
        uint32_t *cs_ubo_ptr = (uint32_t *)gpu_buffer_mapped(gpu, cs_ubo);
        CHECK(cs_ubo_ptr != 0, "cs_ubo mapped");
        cs_ubo_ptr[0] = 0u;
        cs_ubo_ptr[ubo_align / sizeof(uint32_t)] = 42u;

        gpu_shader cs_sh = metal_shader_create_msl(
            gpu, k_remap_compute_msl, sizeof(k_remap_compute_msl) - 1u, "add_const");
        CHECK(cs_sh != GPU_NULL_HANDLE, "compute remap shader compiled");

        const s_metal_binding_entry cs_bindings[] = {
            { 0u, 7u, k_metal_binding_buffer, 0u },
            { 0u, 11u, k_metal_binding_buffer, 1u },
        };
        metal_shader_set_bindings(cs_sh, cs_bindings, 2u);

        const s_metal_bind_layout_entry cs_layout_entries[] = {
            { 3u, k_gpu_binding_uniform_buffer_dynamic, k_gpu_stage_compute, 1u },
            { 7u, k_gpu_binding_storage_buffer, k_gpu_stage_compute, 1u },
            { 11u, k_gpu_binding_uniform_buffer_dynamic, k_gpu_stage_compute, 1u },
        };
        gpu_bind_layout cs_bl = metal_bind_layout_create(gpu, cs_layout_entries, 3u);
        gpu_pipeline_layout cs_pl = metal_pipeline_layout_create(gpu, &cs_bl, 1u);
        s_gpu_pipeline *cs_pipe = metal_compute_pipeline_create(gpu, cs_sh, "add_const", cs_pl, k_elems, 1u, 1u);
        CHECK(cs_pipe != 0, "compute remap pipeline created");

        CHECK(gpu_frame_begin(gpu) == k_gpu_ok, "frame 0 begin");
        gpu_bind_group cs_bg = gpu_bind_group_allocate(gpu, cs_bl, k_gpu_bind_frame);
        gpu_bind_write_buffer(gpu, cs_bg, 3u, 0u, k_gpu_binding_uniform_buffer_dynamic, cs_ubo, 0u, 16u);
        gpu_bind_write_buffer(gpu, cs_bg, 7u, 0u, k_gpu_binding_storage_buffer, cs_buf, 0u, k_buf_bytes);
        gpu_bind_write_buffer(gpu, cs_bg, 11u, 0u, k_gpu_binding_uniform_buffer_dynamic, cs_ubo, 0u, 16u);

        const uint32_t cs_dyn_offsets[2] = { 0u, ubo_align };
        gpu_cmd_bind_pipeline(gpu, cs_pipe);
        gpu_cmd_bind_group_dynamic(gpu, cs_pipe, 0u, cs_bg, 2u, cs_dyn_offsets);
        gpu_cmd_dispatch(gpu, 1u, 1u, 1u);
        gpu_cmd_copy_buffer(gpu, cs_buf, 0u, cs_readback, 0u, k_buf_bytes);
        CHECK(gpu_frame_end(gpu, 1u) == k_gpu_ok, "frame 0 end");

        const uint32_t *cs_out = (const uint32_t *)gpu_buffer_mapped(gpu, cs_readback);
        CHECK(cs_out != 0, "cs_readback mapped");
        for (uint32_t i = 0u; i < k_elems; i++) {
            CHECK(cs_out[i] == init_vals[i] + 42u, "compute binding remap output matches");
        }
        printf("Compute binding remap verification: [0]=%u->%u, [15]=%u->%u\n",
               init_vals[0], cs_out[0], init_vals[15], cs_out[15]);

        // ---- 3. Test graphics binding remap + [[function_constant(0)]] specialization ----
        const uint32_t k_w = 64u;
        const uint32_t k_h = 64u;
        const uint32_t k_px_bytes = k_w * k_h * 4u;

        s_gpu_image_desc rt_desc = {};
        rt_desc.view_type = k_gpu_view_2d;
        rt_desc.format = k_gpu_format_r8g8b8a8_unorm;
        rt_desc.width = k_w;
        rt_desc.height = k_h;
        rt_desc.depth = 1u;
        rt_desc.mip_levels = 1u;
        rt_desc.array_layers = 1u;
        rt_desc.usage = k_gpu_image_color_attachment | k_gpu_image_transfer_src | k_gpu_image_sampled;
        s_gpu_image *rt = gpu_image_create(gpu, &rt_desc);
        CHECK(rt != 0, "render target created");

        // Create 1x1 textures for VS (set 1, binding 20 -> texture(0)) and FS (set 1, binding 4 -> texture(0))
        s_gpu_image_desc tex_desc = {};
        tex_desc.view_type = k_gpu_view_2d;
        tex_desc.format = k_gpu_format_r8g8b8a8_unorm;
        tex_desc.width = 1u;
        tex_desc.height = 1u;
        tex_desc.depth = 1u;
        tex_desc.mip_levels = 1u;
        tex_desc.array_layers = 1u;
        tex_desc.usage = k_gpu_image_sampled | k_gpu_image_transfer_dst;
        s_gpu_image *vs_tex = gpu_image_create(gpu, &tex_desc);
        s_gpu_image *fs_tex = gpu_image_create(gpu, &tex_desc);
        CHECK(vs_tex != 0 && fs_tex != 0, "1x1 textures created");

        const uint8_t white_px[4] = { 255u, 255u, 255u, 255u };
        const uint8_t green_px[4] = { 0u, 255u, 0u, 255u };
        s_gpu_image_region reg1x1 = { 0u, 0u, 1u, 1u, 1u, 1u, 0u, 4u, 4u };
        CHECK(gpu_image_upload(gpu, vs_tex, &reg1x1, 1u, white_px, 4u) == k_gpu_ok, "vs_tex uploaded");
        CHECK(gpu_image_upload(gpu, fs_tex, &reg1x1, 1u, green_px, 4u) == k_gpu_ok, "fs_tex uploaded");

        s_gpu_sampler_desc samp_desc = {};
        samp_desc.mag_filter = k_gpu_filter_nearest;
        samp_desc.min_filter = k_gpu_filter_nearest;
        samp_desc.mipmap_mode = k_gpu_filter_nearest;
        samp_desc.max_lod = 1.0f;
        gpu_sampler smp = gpu_sampler_create(gpu, &samp_desc);
        CHECK(smp != GPU_NULL_HANDLE, "sampler created");

        // Uniform ring buffer with 4 slots (set 0 bindings 0, 1, 2, 5)
        const uint32_t k_slot_bytes = ubo_align;
        s_gpu_buffer *gfx_ubo = gpu_buffer_create(
            gpu, k_slot_bytes * 6u, k_gpu_buffer_uniform | k_gpu_buffer_transfer_dst, k_gpu_memory_upload);
        CHECK(gfx_ubo != 0, "gfx_ubo created");
        uint8_t *ubo_base = (uint8_t *)gpu_buffer_mapped(gpu, gfx_ubo);
        CHECK(ubo_base != 0, "gfx_ubo mapped");

        // Slot 0: binding 0 (FS FsParams: alpha_threshold = 0.5)
        float *fs_params = (float *)(ubo_base + k_slot_bytes * 0u);
        fs_params[0] = 0.5f;

        // Slot 1: binding 1 (VS VsColor: white with alpha 1.0)
        float *vs_color = (float *)(ubo_base + k_slot_bytes * 1u);
        vs_color[0] = 1.0f;
        vs_color[1] = 1.0f;
        vs_color[2] = 1.0f;
        vs_color[3] = 1.0f;

        // Slot 2: binding 2 (FS FsTint: low alpha 0.25 -> discarded when alpha_test_enable == true)
        float *fs_tint_low = (float *)(ubo_base + k_slot_bytes * 2u);
        fs_tint_low[0] = 1.0f;
        fs_tint_low[1] = 1.0f;
        fs_tint_low[2] = 1.0f;
        fs_tint_low[3] = 0.25f;

        // Slot 3: binding 5 (VS VsVerts: clockwise centered triangle)
        float *vs_verts = (float *)(ubo_base + k_slot_bytes * 3u);
        const float tri[12] = {
             0.0f,  0.6f, 0.0f, 1.0f,
             0.6f, -0.6f, 0.0f, 1.0f,
            -0.6f, -0.6f, 0.0f, 1.0f,
        };
        memcpy(vs_verts, tri, sizeof(tri));

        // Slot 4: alternate FS FsTint with alpha 1.0 (passes alpha_test_enable == true)
        float *fs_tint_high = (float *)(ubo_base + k_slot_bytes * 4u);
        fs_tint_high[0] = 1.0f;
        fs_tint_high[1] = 1.0f;
        fs_tint_high[2] = 1.0f;
        fs_tint_high[3] = 1.0f;

        s_gpu_buffer *px_readback = gpu_buffer_create(
            gpu, k_px_bytes, k_gpu_buffer_transfer_dst, k_gpu_memory_readback);
        CHECK(px_readback != 0, "px_readback created");

        gpu_shader vs_sh = metal_shader_create_msl(gpu, k_remap_vs_msl, sizeof(k_remap_vs_msl) - 1u, "remap_vs");
        gpu_shader fs_sh = metal_shader_create_msl(gpu, k_remap_fs_msl, sizeof(k_remap_fs_msl) - 1u, "remap_fs");
        CHECK(vs_sh != GPU_NULL_HANDLE && fs_sh != GPU_NULL_HANDLE, "VS and FS remap shaders compiled");

        // Configure per-shader binding remap tables matching spirv-cross compaction:
        // VS uses set 0: {1->buf(0), 5->buf(1)}, set 1: {20->tex(0), 244->samp(0)}
        const s_metal_binding_entry vs_bindings[] = {
            { 0u, 1u, k_metal_binding_buffer, 0u },
            { 0u, 5u, k_metal_binding_buffer, 1u },
            { 1u, 20u, k_metal_binding_texture, 0u },
            { 1u, 244u, k_metal_binding_sampler, 0u },
        };
        metal_shader_set_bindings(vs_sh, vs_bindings, 4u);

        // FS uses set 0: {2->buf(0), 0->buf(1)}, set 1: {4->tex(0), 132->samp(0)}
        const s_metal_binding_entry fs_bindings[] = {
            { 0u, 2u, k_metal_binding_buffer, 0u },
            { 0u, 0u, k_metal_binding_buffer, 1u },
            { 1u, 4u, k_metal_binding_texture, 0u },
            { 1u, 132u, k_metal_binding_sampler, 0u },
        };
        metal_shader_set_bindings(fs_sh, fs_bindings, 4u);

        const s_metal_bind_layout_entry set0_entries[] = {
            { 0u, k_gpu_binding_uniform_buffer_dynamic, k_gpu_stage_all, 1u },
            { 1u, k_gpu_binding_uniform_buffer_dynamic, k_gpu_stage_all, 1u },
            { 2u, k_gpu_binding_uniform_buffer_dynamic, k_gpu_stage_all, 1u },
            { 5u, k_gpu_binding_uniform_buffer_dynamic, k_gpu_stage_all, 1u },
        };
        const s_metal_bind_layout_entry set1_entries[] = {
            { 4u, k_gpu_binding_sampled_image, k_gpu_stage_all, 1u },
            { 20u, k_gpu_binding_sampled_image, k_gpu_stage_all, 1u },
            { 132u, k_gpu_binding_sampler, k_gpu_stage_all, 1u },
            { 244u, k_gpu_binding_sampler, k_gpu_stage_all, 1u },
        };
        gpu_bind_layout bl0 = metal_bind_layout_create(gpu, set0_entries, 4u);
        gpu_bind_layout bl1 = metal_bind_layout_create(gpu, set1_entries, 4u);
        const gpu_bind_layout bls[2] = { bl0, bl1 };
        gpu_pipeline_layout gfx_pl = metal_pipeline_layout_create(gpu, bls, 2u);

        s_gpu_shader_stage stages[2] = {};
        stages[0].stage = k_gpu_stage_vertex;
        stages[0].module = vs_sh;
        stages[0].entry = "remap_vs";
        stages[1].stage = k_gpu_stage_fragment;
        stages[1].module = fs_sh;
        stages[1].entry = "remap_fs";

        s_gpu_graphics_state gfx_state = {};
        gfx_state.topology = k_gpu_topology_triangle_list;
        gfx_state.cull_mode = k_gpu_cull_back;
        gfx_state.front_face = k_gpu_front_face_clockwise;
        gfx_state.sample_count = 1u;
        gfx_state.color_attachment_count = 1u;
        gfx_state.color_formats[0] = k_gpu_format_r8g8b8a8_unorm;
        gfx_state.blend[0].write_mask = GPU_COLOR_WRITE_ALL;

        // Pipeline A: default alpha_test_enable = false (fragcoord_offset[0] == 0)
        s_gpu_pipeline *pipe_alpha_off = gpu_graphics_pipeline_create_stages(
            gpu, stages, 2u, gfx_pl, &gfx_state, 0u);
        CHECK(pipe_alpha_off != 0, "pipe_alpha_off (alpha_test=false) created");

        // Pipeline B: alpha_test_enable = true via state->fragcoord_offset[0] = 1
        s_gpu_graphics_state gfx_state_alpha = gfx_state;
        gfx_state_alpha.fragcoord_offset[0] = 1;
        s_gpu_pipeline *pipe_alpha_on = gpu_graphics_pipeline_create_stages(
            gpu, stages, 2u, gfx_pl, &gfx_state_alpha, 0u);
        CHECK(pipe_alpha_on != 0, "pipe_alpha_on (alpha_test=true) created");

        // Pipeline C: alpha_test_enable = true via explicit metal_graphics_pipeline_create helper
        s_gpu_pipeline *pipe_alpha_helper = metal_graphics_pipeline_create(
            gpu, stages, 2u, gfx_pl, &gfx_state, 0u, 1u);
        CHECK(pipe_alpha_helper != 0, "pipe_alpha_helper created");

        s_gpu_clear clear = {};
        clear.flags = k_gpu_clear_color;
        clear.color_mask = 1u;
        clear.color[0] = 0.0f;
        clear.color[1] = 0.0f;
        clear.color[2] = 0.25f;
        clear.color[3] = 1.0f;

        // Pass 1: alpha_test=false with alpha=0.25 -> should draw green (0, 255, 0, ~64)
        CHECK(gpu_frame_begin(gpu) == k_gpu_ok, "frame 1 begin");
        gpu_bind_group bg0 = gpu_bind_group_allocate(gpu, bl0, k_gpu_bind_frame);
        gpu_bind_write_buffer(gpu, bg0, 0u, 0u, k_gpu_binding_uniform_buffer_dynamic, gfx_ubo, 0u, 64u);
        gpu_bind_write_buffer(gpu, bg0, 1u, 0u, k_gpu_binding_uniform_buffer_dynamic, gfx_ubo, 0u, 64u);
        gpu_bind_write_buffer(gpu, bg0, 2u, 0u, k_gpu_binding_uniform_buffer_dynamic, gfx_ubo, 0u, 64u);
        gpu_bind_write_buffer(gpu, bg0, 5u, 0u, k_gpu_binding_uniform_buffer_dynamic, gfx_ubo, 0u, 64u);

        gpu_bind_group bg1 = gpu_bind_group_allocate(gpu, bl1, k_gpu_bind_frame);
        gpu_bind_write_image(gpu, bg1, 4u, 0u, k_gpu_binding_sampled_image, gpu_image_view(gpu, fs_tex));
        gpu_bind_write_image(gpu, bg1, 20u, 0u, k_gpu_binding_sampled_image, gpu_image_view(gpu, vs_tex));
        gpu_bind_write_sampler(gpu, bg1, 132u, 0u, smp);
        gpu_bind_write_sampler(gpu, bg1, 244u, 0u, smp);

        const uint32_t dyn_low[4] = {
            k_slot_bytes * 0u,
            k_slot_bytes * 1u,
            k_slot_bytes * 2u,
            k_slot_bytes * 3u,
        };

        gpu_cmd_begin_rendering(gpu, &rt, 1u, 0, &clear);
        gpu_cmd_set_viewport(gpu, 0.0f, 0.0f, (float)k_w, (float)k_h, 0.0f, 1.0f);
        gpu_cmd_set_scissor(gpu, 0, 0, k_w, k_h);
        gpu_cmd_bind_pipeline(gpu, pipe_alpha_off);
        gpu_cmd_bind_group_pair(gpu, pipe_alpha_off, bg0, 4u, dyn_low, bg1);
        gpu_cmd_draw(gpu, 3u, 1u, 0u, 0u);
        gpu_cmd_end_rendering(gpu);
        gpu_cmd_copy_image_to_buffer(gpu, rt, 0u, 0u, 0, 0, k_w, k_h, px_readback, 0u);
        CHECK(gpu_frame_end(gpu, 1u) == k_gpu_ok, "frame 1 end");

        const uint8_t *px1 = (const uint8_t *)gpu_buffer_mapped(gpu, px_readback);
        const uint8_t *c1 = px1 + ((32u * k_w + 32u) * 4u);
        printf("Alpha test OFF (alpha=0.25): center=(%u,%u,%u,%u)\n", c1[0], c1[1], c1[2], c1[3]);
        CHECK(c1[0] == 0u && c1[1] == 255u && c1[2] == 0u && (c1[3] == 63u || c1[3] == 64u),
              "alpha_test=false rendered green triangle without discarding");

        // Pass 2: alpha_test=true with alpha=0.25 -> should discard, leaving dark blue (0, 0, 64, 255)
        CHECK(gpu_frame_begin(gpu) == k_gpu_ok, "frame 2 begin");
        gpu_bind_group bg0_f2 = gpu_bind_group_allocate(gpu, bl0, k_gpu_bind_frame);
        gpu_bind_write_buffer(gpu, bg0_f2, 0u, 0u, k_gpu_binding_uniform_buffer_dynamic, gfx_ubo, 0u, 64u);
        gpu_bind_write_buffer(gpu, bg0_f2, 1u, 0u, k_gpu_binding_uniform_buffer_dynamic, gfx_ubo, 0u, 64u);
        gpu_bind_write_buffer(gpu, bg0_f2, 2u, 0u, k_gpu_binding_uniform_buffer_dynamic, gfx_ubo, 0u, 64u);
        gpu_bind_write_buffer(gpu, bg0_f2, 5u, 0u, k_gpu_binding_uniform_buffer_dynamic, gfx_ubo, 0u, 64u);

        gpu_bind_group bg1_f2 = gpu_bind_group_allocate(gpu, bl1, k_gpu_bind_frame);
        gpu_bind_write_image(gpu, bg1_f2, 4u, 0u, k_gpu_binding_sampled_image, gpu_image_view(gpu, fs_tex));
        gpu_bind_write_image(gpu, bg1_f2, 20u, 0u, k_gpu_binding_sampled_image, gpu_image_view(gpu, vs_tex));
        gpu_bind_write_sampler(gpu, bg1_f2, 132u, 0u, smp);
        gpu_bind_write_sampler(gpu, bg1_f2, 244u, 0u, smp);

        gpu_cmd_begin_rendering(gpu, &rt, 1u, 0, &clear);
        gpu_cmd_set_viewport(gpu, 0.0f, 0.0f, (float)k_w, (float)k_h, 0.0f, 1.0f);
        gpu_cmd_set_scissor(gpu, 0, 0, k_w, k_h);
        gpu_cmd_bind_pipeline(gpu, pipe_alpha_on);
        gpu_cmd_bind_group_pair(gpu, pipe_alpha_on, bg0_f2, 4u, dyn_low, bg1_f2);
        gpu_cmd_draw(gpu, 3u, 1u, 0u, 0u);
        gpu_cmd_end_rendering(gpu);
        gpu_cmd_copy_image_to_buffer(gpu, rt, 0u, 0u, 0, 0, k_w, k_h, px_readback, 0u);
        CHECK(gpu_frame_end(gpu, 1u) == k_gpu_ok, "frame 2 end");

        const uint8_t *px2 = (const uint8_t *)gpu_buffer_mapped(gpu, px_readback);
        const uint8_t *c2 = px2 + ((32u * k_w + 32u) * 4u);
        printf("Alpha test ON  (alpha=0.25): center=(%u,%u,%u,%u)\n", c2[0], c2[1], c2[2], c2[3]);
        CHECK(c2[0] == 0u && c2[1] == 0u && (c2[2] == 63u || c2[2] == 64u) && c2[3] == 255u,
              "alpha_test=true discarded low-alpha fragment");

        // Pass 3: pipe_alpha_helper (alpha_test=true) with alpha=1.0 -> passes alpha test, renders (0, 255, 0, 255)
        CHECK(gpu_frame_begin(gpu) == k_gpu_ok, "frame 3 begin");
        gpu_bind_group bg0_f3 = gpu_bind_group_allocate(gpu, bl0, k_gpu_bind_frame);
        gpu_bind_write_buffer(gpu, bg0_f3, 0u, 0u, k_gpu_binding_uniform_buffer_dynamic, gfx_ubo, 0u, 64u);
        gpu_bind_write_buffer(gpu, bg0_f3, 1u, 0u, k_gpu_binding_uniform_buffer_dynamic, gfx_ubo, 0u, 64u);
        gpu_bind_write_buffer(gpu, bg0_f3, 2u, 0u, k_gpu_binding_uniform_buffer_dynamic, gfx_ubo, 0u, 64u);
        gpu_bind_write_buffer(gpu, bg0_f3, 5u, 0u, k_gpu_binding_uniform_buffer_dynamic, gfx_ubo, 0u, 64u);

        gpu_bind_group bg1_f3 = gpu_bind_group_allocate(gpu, bl1, k_gpu_bind_frame);
        gpu_bind_write_image(gpu, bg1_f3, 4u, 0u, k_gpu_binding_sampled_image, gpu_image_view(gpu, fs_tex));
        gpu_bind_write_image(gpu, bg1_f3, 20u, 0u, k_gpu_binding_sampled_image, gpu_image_view(gpu, vs_tex));
        gpu_bind_write_sampler(gpu, bg1_f3, 132u, 0u, smp);
        gpu_bind_write_sampler(gpu, bg1_f3, 244u, 0u, smp);

        const uint32_t dyn_high[4] = {
            k_slot_bytes * 0u,
            k_slot_bytes * 1u,
            k_slot_bytes * 4u,
            k_slot_bytes * 3u,
        };

        gpu_cmd_begin_rendering(gpu, &rt, 1u, 0, &clear);
        gpu_cmd_set_viewport(gpu, 0.0f, 0.0f, (float)k_w, (float)k_h, 0.0f, 1.0f);
        gpu_cmd_set_scissor(gpu, 0, 0, k_w, k_h);
        gpu_cmd_bind_pipeline(gpu, pipe_alpha_helper);
        gpu_cmd_bind_group_pair(gpu, pipe_alpha_helper, bg0_f3, 4u, dyn_high, bg1_f3);
        gpu_cmd_draw(gpu, 3u, 1u, 0u, 0u);
        gpu_cmd_end_rendering(gpu);
        gpu_cmd_copy_image_to_buffer(gpu, rt, 0u, 0u, 0, 0, k_w, k_h, px_readback, 0u);
        CHECK(gpu_frame_end(gpu, 1u) == k_gpu_ok, "frame 3 end");

        const uint8_t *px3 = (const uint8_t *)gpu_buffer_mapped(gpu, px_readback);
        const uint8_t *c3 = px3 + ((32u * k_w + 32u) * 4u);
        printf("Alpha test ON  (alpha=1.00): center=(%u,%u,%u,%u)\n", c3[0], c3[1], c3[2], c3[3]);
        CHECK(c3[0] == 0u && c3[1] == 255u && c3[2] == 0u && c3[3] == 255u,
              "alpha_test=true passed high-alpha fragment");

        // Cleanup
        gpu_pipeline_destroy(gpu, pipe_alpha_helper);
        gpu_pipeline_destroy(gpu, pipe_alpha_on);
        gpu_pipeline_destroy(gpu, pipe_alpha_off);
        metal_pipeline_layout_destroy(gpu, gfx_pl);
        metal_bind_layout_destroy(gpu, bl1);
        metal_bind_layout_destroy(gpu, bl0);
        metal_shader_destroy(gpu, fs_sh);
        metal_shader_destroy(gpu, vs_sh);
        gpu_sampler_destroy(gpu, smp);
        gpu_image_destroy(gpu, fs_tex);
        gpu_image_destroy(gpu, vs_tex);
        gpu_image_destroy(gpu, rt);
        gpu_buffer_destroy(gpu, px_readback);
        gpu_buffer_destroy(gpu, gfx_ubo);

        gpu_pipeline_destroy(gpu, cs_pipe);
        metal_pipeline_layout_destroy(gpu, cs_pl);
        metal_bind_layout_destroy(gpu, cs_bl);
        metal_shader_destroy(gpu, cs_sh);
        gpu_buffer_destroy(gpu, cs_readback);
        gpu_buffer_destroy(gpu, cs_ubo);
        gpu_buffer_destroy(gpu, cs_buf);

        metal_gpu_backend_destroy(gpu);

        printf("PASS: Metal 3 helpers (11/11), binding remap, and alpha_test function constant test passed\n");
        return 0;
    }
}
