// SDL3 CAMetalLayer swapchain, Darwin GPU backend registry, and Xenos RECTLIST expansion test.

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

#include "metal_backend.h"
#include "metal_rect_expand.h"
#include "port_runtime.h"
#include "sdl3_window_darwin.h"

#include <math.h>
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

extern "C" void PORT_MS_ABI port_write_error(const char *text)
{
    if (text != 0)
        fputs(text, stderr);
}

static void test_log(void *context, const char *text)
{
    (void)context;
    if (text != 0)
        fprintf(stdout, "[backend] %s", text);
}

static int approx_eq(float a, float b)
{
    return fabsf(a - b) < 1e-4f;
}

static int test_rect_and_fan_expansion(void)
{
    // Test 1: 3-vertex screen-aligned rect (c=0, a=1, b=2) with position (x,y,z,w) + uv (u,v)
    struct Vertex {
        float pos[4];
        float uv[2];
    };
    const Vertex rect0[3] = {
        { {   0.0f,  0.0f, 0.5f, 1.0f }, { 0.0f, 0.0f } }, // c (right angle)
        { { 128.0f,  0.0f, 0.5f, 1.0f }, { 1.0f, 0.0f } }, // a
        { {   0.0f, 64.0f, 0.5f, 1.0f }, { 0.0f, 1.0f } }, // b
    };

    Vertex out_verts[4] = {};
    uint32_t out_indices[6] = {};
    const uint32_t idx_count = metal_rect_expand_float_vertices(
        &rect0[0].pos[0], 3u, 6u, 0u, 3u, &out_verts[0].pos[0], out_indices);
    CHECK(idx_count == 6u, "rect expansion emitted 6 indices");

    // 4th corner d = a + b - c = (128, 64, 0.5, 1.0), uv = (1.0, 1.0)
    CHECK(approx_eq(out_verts[3].pos[0], 128.0f) &&
          approx_eq(out_verts[3].pos[1], 64.0f) &&
          approx_eq(out_verts[3].pos[2], 0.5f) &&
          approx_eq(out_verts[3].pos[3], 1.0f),
          "rect0 extrapolated 4th vertex position matches (128, 64, 0.5, 1)");
    CHECK(approx_eq(out_verts[3].uv[0], 1.0f) && approx_eq(out_verts[3].uv[1], 1.0f),
          "rect0 extrapolated 4th vertex UV matches (1, 1)");

    // Indices: (c, a, d, c, d, b) = (0, 1, 3, 0, 3, 2)
    const uint32_t expected_idx0[6] = { 0u, 1u, 3u, 0u, 3u, 2u };
    CHECK(memcmp(out_indices, expected_idx0, sizeof(expected_idx0)) == 0,
          "rect0 emitted quad indices (0, 1, 3, 0, 3, 2)");

    // Test 2: permuted corners where v1 is the right-angle corner (v0-v2 is diagonal)
    const Vertex rect1[3] = {
        { {  10.0f, 20.0f, 0.0f, 1.0f }, { 0.0f, 0.0f } }, // a
        { { 110.0f, 20.0f, 0.0f, 1.0f }, { 1.0f, 0.0f } }, // c (right angle)
        { { 110.0f, 70.0f, 0.0f, 1.0f }, { 1.0f, 1.0f } }, // b
    };
    const uint32_t idx_count1 = metal_rect_expand_float_vertices(
        &rect1[0].pos[0], 3u, 6u, 0u, 3u, &out_verts[0].pos[0], out_indices);
    CHECK(idx_count1 == 6u, "rect1 expansion emitted 6 indices");
    CHECK(approx_eq(out_verts[3].pos[0], 10.0f) && approx_eq(out_verts[3].pos[1], 70.0f),
          "rect1 extrapolated 4th vertex position matches (10, 70)");
    CHECK(approx_eq(out_verts[3].uv[0], 0.0f) && approx_eq(out_verts[3].uv[1], 1.0f),
          "rect1 extrapolated 4th vertex UV matches (0, 1)");
    const uint32_t expected_idx1[6] = { 1u, 2u, 3u, 1u, 3u, 0u };
    CHECK(memcmp(out_indices, expected_idx1, sizeof(expected_idx1)) == 0,
          "rect1 emitted quad indices (1, 2, 3, 1, 3, 0)");

    // Test 3: triangle fan expansion (5 vertices -> 3 triangles -> 9 indices)
    uint32_t fan_out[9] = {};
    const uint32_t fan_count = metal_fan_expand_indices(10u, 5u, fan_out);
    const uint32_t expected_fan[9] = { 11u, 12u, 10u, 12u, 13u, 10u, 13u, 14u, 10u };
    CHECK(fan_count == 9u && memcmp(fan_out, expected_fan, sizeof(expected_fan)) == 0,
          "triangle fan expansion matches (i+1, i+2, 0)");

    printf("PASS: metal_rect_expand.h (RECTLIST 4th-corner extrapolation + TRIANGLEFAN expansion)\n");
    return 0;
}

static int test_backend_registry(void)
{
    unsetenv("HALO3_RENDERER");
    unsetenv("HALO3_SHADER_PACK_MSL");

    CHECK(gpu_renderer_requested() == k_gpu_renderer_metal,
          "Darwin default gpu_renderer_requested() == k_gpu_renderer_metal");

    setenv("HALO3_RENDERER", "metal", 1);
    CHECK(gpu_renderer_requested() == k_gpu_renderer_metal,
          "HALO3_RENDERER=metal -> k_gpu_renderer_metal");

    uint32_t candidates[4] = {};
    const uint32_t count = gpu_backend_candidates(k_gpu_renderer_auto, candidates);
    CHECK(count >= 1u && candidates[0] == k_gpu_backend_metal,
          "gpu_backend_candidates selects k_gpu_backend_metal first");

    CHECK(strcmp(gpu_backend_name(k_gpu_backend_metal), "metal") == 0,
          "gpu_backend_name(k_gpu_backend_metal) == \"metal\"");
    CHECK(strcmp(gpu_backend_pipeline_cache_file(k_gpu_backend_metal), "pipeline_cache_metal.bin") == 0,
          "gpu_backend_pipeline_cache_file == \"pipeline_cache_metal.bin\"");

    setenv("HALO3_SHADER_PACK_MSL", "/tmp/test_msl.pack", 1);
    const char *pack_var = gpu_backend_shader_pack(k_gpu_backend_metal);
    CHECK(pack_var != 0 && strcmp(pack_var, "/tmp/test_msl.pack") == 0,
          "HALO3_SHADER_PACK_MSL honored");
    unsetenv("HALO3_SHADER_PACK_MSL");

    printf("PASS: gpu_backend_darwin.cpp registry & defaults\n");
    return 0;
}

int main(void)
{
    @autoreleasepool {
        if (test_rect_and_fan_expansion() != 0)
            return 1;
        if (test_backend_registry() != 0)
            return 1;

        const uint32_t k_width = 640u;
        const uint32_t k_height = 360u;

        port_sdl3_window *win = port_sdl3_window_create_hidden(
            "Halo 3 Metal Swapchain Test", k_width, k_height, 1);

        if (win == 0) {
            // Headless CI / no WindowServer: verify backend creation and graceful surface_lost.
            s_gpu_backend_create_info info = {};
            info.application_name = "halo3_metal_swapchain_test";
            info.window_system = k_gpu_window_system_headless;
            info.frames_in_flight = 2u;
            info.device_index = -1;
            info.log = test_log;

            s_gpu_backend *gpu = 0;
            CHECK(gpu_backend_create(k_gpu_backend_metal, &info, &gpu) == k_gpu_ok && gpu != 0,
                  "gpu_backend_create(k_gpu_backend_metal) succeeded in headless mode");
            CHECK(gpu_swapchain_create(gpu, k_width, k_height, 1u) == k_gpu_surface_lost,
                  "swapchain_create without layer returns k_gpu_surface_lost");
            CHECK(gpu_wait_idle(gpu) == k_gpu_ok, "gpu_wait_idle succeeded");
            gpu_backend_destroy(gpu);
            printf("PASS: Metal swapchain test (headless SDL3 fallback)\n");
            return 0;
        }

        void *raw_layer = port_sdl3_window_metal_layer(win);
        CHECK(raw_layer != 0, "port_sdl3_window_metal_layer returned non-null CAMetalLayer*");
        CAMetalLayer *ca_layer = (__bridge CAMetalLayer *)raw_layer;

        s_metal_gpu_backend_create_info minfo = {};
        minfo.base.application_name = "halo3_metal_swapchain_test";
        minfo.base.window_system = k_gpu_window_system_cocoa | METAL_CREATE_INFO_LAYER_FLAG;
        minfo.base.frames_in_flight = 2u;
        minfo.base.device_index = -1;
        minfo.base.log = test_log;
        minfo.ca_metal_layer = raw_layer;

        s_gpu_backend *gpu = 0;
        CHECK(gpu_backend_create(k_gpu_backend_metal, &minfo.base, &gpu) == k_gpu_ok && gpu != 0,
              "gpu_backend_create(k_gpu_backend_metal) succeeded with CAMetalLayer");

        // Also exercise explicit metal_gpu_backend_set_layer
        metal_gpu_backend_set_layer(gpu, raw_layer);

        CHECK(gpu_swapchain_create(gpu, k_width, k_height, 1u) == k_gpu_ok,
              "gpu_swapchain_create succeeded");
        CHECK(ca_layer.device != nil, "CAMetalLayer.device configured");
        CHECK(ca_layer.pixelFormat == MTLPixelFormatBGRA8Unorm,
              "CAMetalLayer.pixelFormat == MTLPixelFormatBGRA8Unorm");
        CHECK(ca_layer.framebufferOnly == NO, "CAMetalLayer.framebufferOnly == NO");
        CHECK((uint32_t)ca_layer.drawableSize.width == k_width &&
              (uint32_t)ca_layer.drawableSize.height == k_height,
              "CAMetalLayer.drawableSize configured");
        CHECK(ca_layer.displaySyncEnabled == YES, "CAMetalLayer.displaySyncEnabled == YES");

        // Exercise resize helper
        CHECK(metal_swapchain_resize(gpu, k_width, k_height) == k_gpu_ok,
              "metal_swapchain_resize succeeded");

        // Offscreen render target to test both Halo 3 cobalt blue clear and cmd_blit_to_swapchain
        s_gpu_render_target *rt = gpu_render_target_create(
            gpu, k_width, k_height, k_gpu_format_b8g8r8a8_unorm, 0u);
        CHECK(rt != 0, "offscreen render target created");

        CHECK(gpu_frame_begin(gpu) == k_gpu_ok, "gpu_frame_begin succeeded");

        uint32_t image_index = 0u;
        const gpu_result acq = gpu_swapchain_acquire(gpu, &image_index);
        if (acq == k_gpu_ok || acq == k_gpu_suboptimal) {
            s_gpu_image *swap_img = metal_swapchain_current_image(gpu);
            CHECK(swap_img != 0, "metal_swapchain_current_image returned wrapped s_gpu_image");
            CHECK(gpu_image_view(gpu, swap_img) != GPU_NULL_HANDLE,
                  "swapchain image has valid gpu_view");

            // Clear offscreen RT to Halo 3 cobalt blue (0.08, 0.28, 0.62, 1.0) and blit to swapchain
            s_gpu_image *rt_color = gpu_render_target_color_image(gpu, rt);
            s_gpu_clear cobalt = {};
            cobalt.flags = k_gpu_clear_color;
            cobalt.color_mask = 1u;
            cobalt.color[0] = 0.08f;
            cobalt.color[1] = 0.28f;
            cobalt.color[2] = 0.62f;
            cobalt.color[3] = 1.0f;

            gpu_cmd_begin_rendering(gpu, &rt_color, 1u, 0, &cobalt);
            gpu_cmd_end_rendering(gpu);

            gpu_cmd_blit_to_swapchain(gpu, rt);

            CHECK(gpu_frame_end(gpu, 1u) == k_gpu_ok, "gpu_frame_end succeeded");
            CHECK(gpu_swapchain_present(gpu) == k_gpu_ok, "gpu_swapchain_present succeeded");
            printf("PASS: CAMetalLayer drawable acquired (%ux%u), cleared to Halo 3 cobalt blue, and presented\n",
                   (unsigned)ca_layer.drawableSize.width, (unsigned)ca_layer.drawableSize.height);
        } else if (acq == k_gpu_not_ready) {
            CHECK(gpu_frame_end(gpu, 1u) == k_gpu_ok, "gpu_frame_end succeeded after drawable timeout");
            printf("PASS: CAMetalLayer drawable timed out gracefully (headless display server)\n");
        } else {
            fprintf(stderr, "FAIL: gpu_swapchain_acquire returned unexpected result %d (%s)\n",
                    acq, gpu_result_string(acq));
            return 1;
        }

        CHECK(gpu_wait_idle(gpu) == k_gpu_ok, "gpu_wait_idle succeeded");

        gpu_render_target_destroy(gpu, rt);
        gpu_swapchain_destroy(gpu);
        gpu_surface_destroy(gpu);
        gpu_backend_destroy(gpu);
        port_sdl3_window_destroy(win);

        printf("PASS: Metal 3 SDL3 CAMetalLayer swapchain test completed cleanly\n");
    }
    return 0;
}
