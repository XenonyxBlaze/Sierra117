// Offscreen Metal 3 compute and triangle render-pass verification test.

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

static const char k_compute_msl[] = R"(
#include <metal_stdlib>
using namespace metal;

kernel void double_u32(device uint *data [[buffer(0)]],
                       uint tid [[thread_position_in_grid]])
{
    data[tid] = data[tid] * 2u;
}
)";

static const char k_triangle_msl[] = R"(
#include <metal_stdlib>
using namespace metal;

struct VsOut {
    float4 pos [[position]];
};

vertex VsOut tri_vs(uint vid [[vertex_id]],
                    const device float4 *positions [[buffer(0)]])
{
    VsOut out;
    out.pos = positions[vid];
    return out;
}

fragment float4 tri_fs()
{
    return float4(1.0, 0.0, 0.0, 1.0);
}
)";

int main(void)
{
    @autoreleasepool {
        s_gpu_backend_create_info info = {};
        info.application_name = "halo3_metal_render_test";
        info.window_system = k_gpu_window_system_none;
        info.validation = 0;
        info.frames_in_flight = 2;
        info.device_index = -1; // discrete GPU first (AMD Radeon Pro 5300M)
        info.log = test_log;

        s_gpu_backend *gpu = 0;
        CHECK(metal_gpu_backend_create(&info, &gpu) == k_gpu_ok && gpu != 0,
              "metal_gpu_backend_create succeeded");

        const s_gpu_caps *caps = gpu_caps(gpu);
        CHECK(caps != 0 && caps->shader_module_format == SHADER_PACK_MODULE_FORMAT_MSL,
              "MSL shader module format reported");
        printf("Selected GPU: %s (Metal %u.%u)\n",
               caps->device_name, caps->api_major, caps->api_minor);

        // ---- 1. MSL Compute Shader: double 64 uint32_t values ----
        const uint32_t k_count = 64u;
        const uint32_t k_buf_bytes = k_count * sizeof(uint32_t);

        uint32_t input_vals[k_count];
        for (uint32_t i = 0u; i < k_count; i++)
            input_vals[i] = (i + 1u) * 3u;

        s_gpu_buffer *comp_gpu_buf = gpu_buffer_create(
            gpu, k_buf_bytes, k_gpu_buffer_storage | k_gpu_buffer_transfer_dst | k_gpu_buffer_transfer_src,
            k_gpu_memory_gpu);
        CHECK(comp_gpu_buf != 0, "compute private buffer created");
        CHECK(gpu_buffer_upload(gpu, comp_gpu_buf, 0u, input_vals, k_buf_bytes) == k_gpu_ok,
              "compute input uploaded");

        s_gpu_buffer *comp_readback = gpu_buffer_create(
            gpu, k_buf_bytes, k_gpu_buffer_transfer_dst, k_gpu_memory_readback);
        CHECK(comp_readback != 0, "compute readback buffer created");

        gpu_shader comp_shader = metal_shader_create_msl(
            gpu, k_compute_msl, sizeof(k_compute_msl) - 1u, "double_u32");
        CHECK(comp_shader != GPU_NULL_HANDLE, "compute MSL shader compiled");

        s_metal_bind_layout_entry comp_entry = { 0u, k_gpu_binding_storage_buffer, k_gpu_stage_compute, 1u };
        gpu_bind_layout comp_bind_layout = metal_bind_layout_create(gpu, &comp_entry, 1u);
        CHECK(comp_bind_layout != GPU_NULL_HANDLE, "compute bind layout created");

        gpu_pipeline_layout comp_pipe_layout = metal_pipeline_layout_create(gpu, &comp_bind_layout, 1u);
        CHECK(comp_pipe_layout != GPU_NULL_HANDLE, "compute pipeline layout created");

        s_gpu_pipeline *comp_pipe = metal_compute_pipeline_create(
            gpu, comp_shader, "double_u32", comp_pipe_layout, k_count, 1u, 1u);
        CHECK(comp_pipe != 0, "compute pipeline created");

        CHECK(gpu_frame_begin(gpu) == k_gpu_ok, "frame 0 begin succeeded");
        CHECK(gpu_frame_index(gpu) == 0u, "frame 0 index == 0");

        gpu_bind_group comp_bg = gpu_bind_group_allocate(gpu, comp_bind_layout, k_gpu_bind_frame);
        CHECK(comp_bg != GPU_NULL_HANDLE, "compute frame bind group allocated");
        gpu_bind_write_buffer(gpu, comp_bg, 0u, 0u, k_gpu_binding_storage_buffer, comp_gpu_buf, 0u, k_buf_bytes);

        gpu_cmd_bind_pipeline(gpu, comp_pipe);
        gpu_cmd_bind_group(gpu, comp_pipe, 0u, comp_bg);
        gpu_cmd_dispatch(gpu, 1u, 1u, 1u);
        gpu_cmd_copy_buffer(gpu, comp_gpu_buf, 0u, comp_readback, 0u, k_buf_bytes);

        CHECK(gpu_frame_end(gpu, 1u) == k_gpu_ok, "frame 0 end succeeded");

        const uint32_t *comp_out = (const uint32_t *)gpu_buffer_mapped(gpu, comp_readback);
        CHECK(comp_out != 0, "compute readback mapped");
        for (uint32_t i = 0u; i < k_count; i++) {
            const uint32_t expected = input_vals[i] * 2u;
            if (comp_out[i] != expected) {
                fprintf(stderr, "FAIL: compute[%u] = %u, expected %u\n", i, comp_out[i], expected);
                return 1;
            }
        }
        printf("Compute verification: %u uint32 elements doubled accurately (sample [0]=%u->%u, [63]=%u->%u)\n",
               k_count, input_vals[0], comp_out[0], input_vals[63], comp_out[63]);

        // ---- 2. Offscreen Render Pass: crimson triangle on 64x64 dark-blue RGBA8_UNORM ----
        const uint32_t k_width = 64u;
        const uint32_t k_height = 64u;
        const uint32_t k_pixel_bytes = k_width * k_height * 4u;

        s_gpu_image_desc rt_desc = {};
        rt_desc.view_type = k_gpu_view_2d;
        rt_desc.format = k_gpu_format_r8g8b8a8_unorm;
        rt_desc.width = k_width;
        rt_desc.height = k_height;
        rt_desc.depth = 1u;
        rt_desc.mip_levels = 1u;
        rt_desc.array_layers = 1u;
        rt_desc.usage = k_gpu_image_color_attachment | k_gpu_image_transfer_src | k_gpu_image_sampled;

        s_gpu_image *color_img = gpu_image_create(gpu, &rt_desc);
        CHECK(color_img != 0, "64x64 RGBA8_UNORM color attachment created");

        s_gpu_buffer *pixel_readback = gpu_buffer_create(
            gpu, k_pixel_bytes, k_gpu_buffer_transfer_dst, k_gpu_memory_readback);
        CHECK(pixel_readback != 0, "pixel readback buffer created");

        // Clockwise triangle centered at NDC (0,0), leaving corners dark blue
        const float tri_verts[3][4] = {
            {  0.0f,  0.6f, 0.0f, 1.0f },
            {  0.6f, -0.6f, 0.0f, 1.0f },
            { -0.6f, -0.6f, 0.0f, 1.0f },
        };
        s_gpu_buffer *vb = gpu_buffer_create(
            gpu, sizeof(tri_verts), k_gpu_buffer_vertex | k_gpu_buffer_transfer_dst, k_gpu_memory_upload);
        CHECK(vb != 0, "triangle vertex buffer created");
        memcpy(gpu_buffer_mapped(gpu, vb), tri_verts, sizeof(tri_verts));

        gpu_shader tri_shader = metal_shader_create_msl(
            gpu, k_triangle_msl, sizeof(k_triangle_msl) - 1u, 0);
        CHECK(tri_shader != GPU_NULL_HANDLE, "triangle MSL shaders compiled");

        s_gpu_shader_stage stages[2] = {};
        stages[0].stage = k_gpu_stage_vertex;
        stages[0].module = tri_shader;
        stages[0].entry = "tri_vs";
        stages[1].stage = k_gpu_stage_fragment;
        stages[1].module = tri_shader;
        stages[1].entry = "tri_fs";

        s_gpu_graphics_state gfx_state = {};
        gfx_state.topology = k_gpu_topology_triangle_list;
        gfx_state.cull_mode = k_gpu_cull_back;
        gfx_state.front_face = k_gpu_front_face_clockwise;
        gfx_state.sample_count = 1u;
        gfx_state.color_attachment_count = 1u;
        gfx_state.color_formats[0] = k_gpu_format_r8g8b8a8_unorm;
        gfx_state.blend[0].write_mask = GPU_COLOR_WRITE_ALL;

        s_gpu_pipeline *tri_pipe = gpu_graphics_pipeline_create_stages(
            gpu, stages, 2u, GPU_NULL_HANDLE, &gfx_state, 0u);
        CHECK(tri_pipe != 0, "triangle graphics pipeline created");

        // Sampler create/destroy smoke check
        s_gpu_sampler_desc samp_desc = {};
        samp_desc.mag_filter = k_gpu_filter_linear;
        samp_desc.min_filter = k_gpu_filter_linear;
        samp_desc.mipmap_mode = k_gpu_filter_nearest;
        samp_desc.max_lod = 1.0f;
        gpu_sampler smp = gpu_sampler_create(gpu, &samp_desc);
        CHECK(smp != GPU_NULL_HANDLE, "sampler created");
        gpu_sampler_destroy(gpu, smp);

        CHECK(gpu_frame_begin(gpu) == k_gpu_ok, "frame 1 begin succeeded");
        CHECK(gpu_frame_index(gpu) == 1u, "frame 1 index == 1");

        s_gpu_clear clear = {};
        clear.flags = k_gpu_clear_color;
        clear.color_mask = 1u;
        clear.color[0] = 0.0f;
        clear.color[1] = 0.0f;
        clear.color[2] = 0.25f;
        clear.color[3] = 1.0f;

        gpu_cmd_begin_rendering(gpu, &color_img, 1u, 0, &clear);
        CHECK(gpu_rendering(gpu, 0, 0) == 1, "gpu_rendering == 1 inside pass");
        gpu_cmd_set_viewport(gpu, 0.0f, 0.0f, (float)k_width, (float)k_height, 0.0f, 1.0f);
        gpu_cmd_set_scissor(gpu, 0, 0, k_width, k_height);
        gpu_cmd_bind_pipeline(gpu, tri_pipe);
        gpu_cmd_bind_vertex_buffer(gpu, 0u, vb, 0u, sizeof(float) * 4u);
        gpu_cmd_draw(gpu, 3u, 1u, 0u, 0u);
        gpu_cmd_end_rendering(gpu);
        CHECK(gpu_rendering(gpu, 0, 0) == 0, "gpu_rendering == 0 after end_rendering");

        gpu_cmd_copy_image_to_buffer(gpu, color_img, 0u, 0u, 0, 0, k_width, k_height, pixel_readback, 0u);

        CHECK(gpu_frame_end(gpu, 1u) == k_gpu_ok, "frame 1 end succeeded");

        const uint8_t *pixels = (const uint8_t *)gpu_buffer_mapped(gpu, pixel_readback);
        CHECK(pixels != 0, "pixel readback buffer mapped");

        const uint8_t *center = pixels + ((32u * k_width + 32u) * 4u);
        const uint8_t *corner = pixels + ((0u * k_width + 0u) * 4u);

        printf("Pixel verification: center(32,32)=(%u,%u,%u,%u) corner(0,0)=(%u,%u,%u,%u)\n",
               center[0], center[1], center[2], center[3],
               corner[0], corner[1], corner[2], corner[3]);

        CHECK(center[0] == 255u && center[1] == 0u && center[2] == 0u && center[3] == 255u,
              "center pixel is crimson (255, 0, 0, 255)");
        CHECK(corner[0] == 0u && corner[1] == 0u && (corner[2] == 63u || corner[2] == 64u) && corner[3] == 255u,
              "corner pixel is dark blue (0, 0, 64, 255)");

        // Cleanup
        gpu_pipeline_destroy(gpu, tri_pipe);
        metal_shader_destroy(gpu, tri_shader);
        gpu_buffer_destroy(gpu, vb);
        gpu_buffer_destroy(gpu, pixel_readback);
        gpu_image_destroy(gpu, color_img);

        gpu_pipeline_destroy(gpu, comp_pipe);
        metal_pipeline_layout_destroy(gpu, comp_pipe_layout);
        metal_bind_layout_destroy(gpu, comp_bind_layout);
        metal_shader_destroy(gpu, comp_shader);
        gpu_buffer_destroy(gpu, comp_readback);
        gpu_buffer_destroy(gpu, comp_gpu_buf);

        gpu_backend_destroy(gpu);
        printf("PASS: Metal 3 offscreen compute and triangle render pass test passed\n");
    }
    return 0;
}
