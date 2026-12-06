// Headless smoke test for the Metal 3 GPU backend (port/sdk/d3d/metal_backend.mm).

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include "metal_backend.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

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

static void restore_env(const char *name, const char *saved_value, bool had_value)
{
    if (had_value)
        setenv(name, saved_value, 1);
    else
        unsetenv(name);
}

static int test_binary_archive_persistence(void)
{
    if (@available(macOS 11.0, *)) {
        static const char k_comp_msl[] =
            "#include <metal_stdlib>\n"
            "using namespace metal;\n"
            "kernel void archive_add1(device uint *buf [[buffer(0)]], uint tid [[thread_position_in_grid]]) {\n"
            "    buf[tid] = buf[tid] + 1u;\n"
            "}\n";
        static const char k_gfx_msl[] =
            "#include <metal_stdlib>\n"
            "using namespace metal;\n"
            "struct VsOut { float4 pos [[position]]; };\n"
            "vertex VsOut archive_vs(uint vid [[vertex_id]]) {\n"
            "    VsOut o;\n"
            "    o.pos = float4(vid == 0 ? 0.0 : 1.0, vid == 2 ? 1.0 : 0.0, 0.0, 1.0);\n"
            "    return o;\n"
            "}\n"
            "fragment float4 archive_fs() { return float4(0.25, 0.5, 0.75, 1.0); }\n";

        const char *old_archive = getenv("HALO3_METAL_ARCHIVE");
        const bool had_archive = (old_archive != 0);
        std::string saved_archive = had_archive ? old_archive : "";

        const char *old_cache = getenv("HALO3_PIPELINE_CACHE");
        const bool had_cache = (old_cache != 0);
        std::string saved_cache = had_cache ? old_cache : "";

        NSString *nsPath = [NSTemporaryDirectory()
            stringByAppendingPathComponent:[NSString stringWithFormat:@"halo3_pso_archive_test_%d.metallib",
                                                                      (int)getpid()]];
        const char *archivePath = nsPath.UTF8String;
        std::string tmpSibling = std::string(archivePath) + ".tmp." + std::to_string((unsigned long)getpid());
        unlink(archivePath);
        unlink(tmpSibling.c_str());

        auto cleanup = [&]() {
            unlink(archivePath);
            unlink(tmpSibling.c_str());
            restore_env("HALO3_METAL_ARCHIVE", saved_archive.c_str(), had_archive);
            restore_env("HALO3_PIPELINE_CACHE", saved_cache.c_str(), had_cache);
        };

        auto compile_sample_psos = [](s_gpu_backend *gpu) -> bool {
            gpu_shader csh = metal_shader_create_msl(gpu, k_comp_msl, sizeof(k_comp_msl) - 1u, "archive_add1");
            if (csh == GPU_NULL_HANDLE)
                return false;
            s_metal_bind_layout_entry entry = { 0u, k_gpu_binding_storage_buffer, k_gpu_stage_compute, 1u };
            gpu_bind_layout bl = metal_bind_layout_create(gpu, &entry, 1u);
            gpu_pipeline_layout pl = metal_pipeline_layout_create(gpu, &bl, 1u);
            s_gpu_pipeline *cpipe = metal_compute_pipeline_create(gpu, csh, "archive_add1", pl, 32u, 1u, 1u);
            if (cpipe == 0)
                return false;

            gpu_shader gsh = metal_shader_create_msl(gpu, k_gfx_msl, sizeof(k_gfx_msl) - 1u, 0);
            if (gsh == GPU_NULL_HANDLE)
                return false;
            s_gpu_shader_stage stages[2] = {};
            stages[0].stage = k_gpu_stage_vertex;
            stages[0].module = gsh;
            stages[0].entry = "archive_vs";
            stages[1].stage = k_gpu_stage_fragment;
            stages[1].module = gsh;
            stages[1].entry = "archive_fs";

            s_gpu_graphics_state state = {};
            state.topology = k_gpu_topology_triangle_list;
            state.cull_mode = k_gpu_cull_none;
            state.front_face = k_gpu_front_face_clockwise;
            state.sample_count = 1u;
            state.color_attachment_count = 1u;
            state.color_formats[0] = k_gpu_format_r8g8b8a8_unorm;
            state.blend[0].write_mask = GPU_COLOR_WRITE_ALL;

            s_gpu_pipeline *gpipe = gpu_graphics_pipeline_create_stages(gpu, stages, 2u, GPU_NULL_HANDLE, &state, 0u);
            if (gpipe == 0)
                return false;

            gpu_pipeline_destroy(gpu, gpipe);
            metal_shader_destroy(gpu, gsh);
            gpu_pipeline_destroy(gpu, cpipe);
            metal_pipeline_layout_destroy(gpu, pl);
            metal_bind_layout_destroy(gpu, bl);
            metal_shader_destroy(gpu, csh);
            return true;
        };

        // 1. Fresh archive -> compile PSOs -> periodic frame-end flush -> gpu_get_pipeline_cache -> destroy
        setenv("HALO3_METAL_ARCHIVE", archivePath, 1);
        setenv("HALO3_PIPELINE_CACHE", "1", 1);

        s_gpu_backend_create_info info = {};
        info.application_name = "halo3_metal_archive_test";
        info.window_system = k_gpu_window_system_none;
        info.frames_in_flight = 2;
        info.device_index = -1;
        info.log = test_log;

        s_gpu_backend *gpu1 = 0;
        if (metal_gpu_backend_create(&info, &gpu1) != k_gpu_ok || gpu1 == 0) {
            cleanup();
            CHECK(false, "archive test gpu1 create failed");
        }
        if (!compile_sample_psos(gpu1)) {
            gpu_backend_destroy(gpu1);
            cleanup();
            CHECK(false, "archive test gpu1 PSO compile failed");
        }

        // Verify periodic frame-end persistence writes the archive before destroy (SIGTERM resilience)
        for (uint32_t f = 0u; f < 30u; f++) {
            if (gpu_frame_begin(gpu1) != k_gpu_ok || gpu_frame_end(gpu1, 0u) != k_gpu_ok) {
                gpu_backend_destroy(gpu1);
                cleanup();
                CHECK(false, "archive test frame cycle failed");
            }
        }
        CHECK(gpu_wait_idle(gpu1) == k_gpu_ok, "gpu1 wait_idle succeeded");

        struct stat st1 = {};
        if (stat(archivePath, &st1) != 0 || st1.st_size <= 0) {
            gpu_backend_destroy(gpu1);
            cleanup();
            CHECK(false, "periodic frame-end flush wrote non-empty .metallib before destroy");
        }
        if (stat(tmpSibling.c_str(), &st1) == 0) {
            gpu_backend_destroy(gpu1);
            cleanup();
            CHECK(false, "no leftover .tmp archive file after atomic rename");
        }

        size_t cache_size = 0;
        CHECK(gpu_get_pipeline_cache(gpu1, 0, &cache_size) == k_gpu_ok && cache_size > 0u,
              "gpu_get_pipeline_cache returned non-zero size");
        void *cache_blob = malloc(cache_size);
        CHECK(cache_blob != 0, "malloc cache_blob succeeded");
        size_t read_size = cache_size;
        CHECK(gpu_get_pipeline_cache(gpu1, cache_blob, &read_size) == k_gpu_ok && read_size == cache_size,
              "gpu_get_pipeline_cache read full blob");
        gpu_backend_destroy(gpu1);

        // Verify persisted .metallib opens cleanly via MTLBinaryArchiveDescriptor
        id<MTLDevice> dev = nil;
        for (id<MTLDevice> candidate in MTLCopyAllDevices()) {
            if (!candidate.isLowPower && !candidate.isHeadless) {
                dev = candidate;
                break;
            }
        }
        if (dev == nil)
            dev = MTLCreateSystemDefaultDevice();
        CHECK(dev != nil, "MTLDevice selection succeeded");
        MTLBinaryArchiveDescriptor *bad = [[MTLBinaryArchiveDescriptor alloc] init];
        bad.url = [NSURL fileURLWithPath:nsPath];
        NSError *archErr = nil;
        id<MTLBinaryArchive> loaded = [dev newBinaryArchiveWithDescriptor:bad error:&archErr];
        if (loaded == nil || archErr != nil) {
            free(cache_blob);
            cleanup();
            CHECK(false, "persisted .metallib opens cleanly via MTLBinaryArchive");
        }

        // 2. Reload persisted .metallib from HALO3_METAL_ARCHIVE on a new backend instance,
        //    add another PSO, and verify consecutive flushes + gpu_get_pipeline_cache calls succeed
        s_gpu_backend *gpu2 = 0;
        if (metal_gpu_backend_create(&info, &gpu2) != k_gpu_ok || gpu2 == 0) {
            free(cache_blob);
            cleanup();
            CHECK(false, "archive test gpu2 create failed");
        }
        if (!compile_sample_psos(gpu2)) {
            gpu_backend_destroy(gpu2);
            free(cache_blob);
            cleanup();
            CHECK(false, "archive test gpu2 PSO compile failed");
        }
        for (uint32_t f = 0u; f < 30u; f++) {
            CHECK(gpu_frame_begin(gpu2) == k_gpu_ok && gpu_frame_end(gpu2, 0u) == k_gpu_ok,
                  "gpu2 frame cycle 1 succeeded");
        }
        static const char k_comp2_msl[] =
            "#include <metal_stdlib>\n"
            "using namespace metal;\n"
            "kernel void archive_mul3(device uint *buf [[buffer(0)]], uint tid [[thread_position_in_grid]]) {\n"
            "    buf[tid] = buf[tid] * 3u;\n"
            "}\n";
        gpu_shader csh2 = metal_shader_create_msl(gpu2, k_comp2_msl, sizeof(k_comp2_msl) - 1u, "archive_mul3");
        CHECK(csh2 != GPU_NULL_HANDLE, "gpu2 second compute shader compiled");
        s_metal_bind_layout_entry entry2 = { 0u, k_gpu_binding_storage_buffer, k_gpu_stage_compute, 1u };
        gpu_bind_layout bl2 = metal_bind_layout_create(gpu2, &entry2, 1u);
        gpu_pipeline_layout pl2 = metal_pipeline_layout_create(gpu2, &bl2, 1u);
        s_gpu_pipeline *cpipe2 = metal_compute_pipeline_create(gpu2, csh2, "archive_mul3", pl2, 32u, 1u, 1u);
        CHECK(cpipe2 != 0, "gpu2 second compute PSO compiled");
        gpu_pipeline_destroy(gpu2, cpipe2);
        metal_pipeline_layout_destroy(gpu2, pl2);
        metal_bind_layout_destroy(gpu2, bl2);
        metal_shader_destroy(gpu2, csh2);

        for (uint32_t f = 0u; f < 30u; f++) {
            CHECK(gpu_frame_begin(gpu2) == k_gpu_ok && gpu_frame_end(gpu2, 0u) == k_gpu_ok,
                  "gpu2 frame cycle 2 succeeded");
        }
        size_t cache_size2 = 0;
        CHECK(gpu_get_pipeline_cache(gpu2, 0, &cache_size2) == k_gpu_ok && cache_size2 >= cache_size,
              "gpu2 second gpu_get_pipeline_cache succeeded");
        gpu_backend_destroy(gpu2);

        // 3. Load from info.pipeline_cache_data blob
        s_gpu_backend_create_info mem_info = info;
        mem_info.pipeline_cache_data = cache_blob;
        mem_info.pipeline_cache_size = (uint32_t)cache_size;
        setenv("HALO3_PIPELINE_CACHE", "0", 1);
        s_gpu_backend *gpu3 = 0;
        if (metal_gpu_backend_create(&mem_info, &gpu3) != k_gpu_ok || gpu3 == 0) {
            free(cache_blob);
            cleanup();
            CHECK(false, "archive test gpu3 memory cache create failed");
        }
        if (!compile_sample_psos(gpu3)) {
            gpu_backend_destroy(gpu3);
            free(cache_blob);
            cleanup();
            CHECK(false, "archive test gpu3 PSO compile failed");
        }
        gpu_backend_destroy(gpu3);
        free(cache_blob);

        // 4. Corrupt archive recovery: corrupt file is ignored and replaced cleanly on destroy
        setenv("HALO3_PIPELINE_CACHE", "1", 1);
        FILE *cf = fopen(archivePath, "wb");
        CHECK(cf != 0, "open corrupt archive file");
        const char corrupt_bytes[] = "CORRUPT_NOT_A_METALLIB_ARCHIVE";
        fwrite(corrupt_bytes, 1, sizeof(corrupt_bytes), cf);
        fclose(cf);

        s_gpu_backend *gpu4 = 0;
        if (metal_gpu_backend_create(&info, &gpu4) != k_gpu_ok || gpu4 == 0) {
            cleanup();
            CHECK(false, "corrupt archive falls back to fresh archive cleanly");
        }
        if (!compile_sample_psos(gpu4)) {
            gpu_backend_destroy(gpu4);
            cleanup();
            CHECK(false, "gpu4 PSO compile after corrupt recovery failed");
        }
        gpu_backend_destroy(gpu4);

        archErr = nil;
        id<MTLBinaryArchive> repaired = [dev newBinaryArchiveWithDescriptor:bad error:&archErr];
        if (repaired == nil || archErr != nil) {
            cleanup();
            CHECK(false, "corrupt archive replaced cleanly with valid .metallib");
        }

        // 5. HALO3_PIPELINE_CACHE=0 disables disk read and write
        unlink(archivePath);
        setenv("HALO3_PIPELINE_CACHE", "0", 1);
        s_gpu_backend *gpu5 = 0;
        if (metal_gpu_backend_create(&info, &gpu5) != k_gpu_ok || gpu5 == 0) {
            cleanup();
            CHECK(false, "gpu5 create with HALO3_PIPELINE_CACHE=0 failed");
        }
        if (!compile_sample_psos(gpu5)) {
            gpu_backend_destroy(gpu5);
            cleanup();
            CHECK(false, "gpu5 PSO compile failed");
        }
        gpu_backend_destroy(gpu5);

        struct stat st5 = {};
        if (stat(archivePath, &st5) == 0) {
            cleanup();
            CHECK(false, "HALO3_PIPELINE_CACHE=0 did not write archive to disk");
        }

        cleanup();
        printf("PASS: MTLBinaryArchive persistence (flush, reload, corrupt recovery, HALO3_PIPELINE_CACHE=0) verified (%zu bytes)\n",
               cache_size);
    }
    return 0;
}

int main(void)
{
    @autoreleasepool {
        s_gpu_backend_create_info info = {};
        info.application_name = "halo3_metal_smoke_test";
        info.window_system = k_gpu_window_system_none;
        info.validation = 0;
        info.frames_in_flight = 2;
        info.device_index = -1; // auto-select discrete GPU first
        info.log = test_log;

        s_gpu_backend *gpu = 0;
        gpu_result res = metal_gpu_backend_create(&info, &gpu);
        CHECK(res == k_gpu_ok && gpu != 0, "metal_gpu_backend_create succeeded");

        const s_gpu_caps *caps = gpu_caps(gpu);
        CHECK(caps != 0, "gpu_caps non-null");
        CHECK(caps->kind == k_gpu_backend_metal, "caps.kind == k_gpu_backend_metal");
        // Tier 2 Metal devices on macOS 13+ advertise BDA via MTLBuffer.gpuAddress;
        // Tier 1 / older macOS keeps it disabled (0).
        CHECK(caps->buffer_device_address == 0u || caps->buffer_device_address == 1u,
              "caps.buffer_device_address is boolean (0 or 1)");
#if defined(__APPLE__)
        if (@available(macOS 13.0, *)) {
            CHECK(caps->buffer_device_address == 1u, "caps.buffer_device_address == 1 on macOS 13+ Tier 2");
        }
#endif
        CHECK(caps->vertex_id_excludes_base_vertex == 0u, "caps.vertex_id_excludes_base_vertex == 0");
        CHECK(caps->point_sprites == 1u, "caps.point_sprites == 1");
        CHECK(caps->triangle_fans == 0u, "caps.triangle_fans == 0");
        CHECK(caps->geometry == 0u, "caps.geometry == 0");
        CHECK(caps->tessellation == 0u || caps->tessellation == 1u,
              "caps.tessellation is boolean (0 or 1)");
#if defined(__APPLE__)
        if (@available(macOS 11.0, *)) {
            if ([MTLCreateSystemDefaultDevice() supportsFamily:MTLGPUFamilyMetal3] ||
                [MTLCreateSystemDefaultDevice() supportsFamily:MTLGPUFamilyMac2]) {
                CHECK(caps->tessellation == 1u, "caps.tessellation == 1 on Metal 3 / Mac2");
            }
        }
#endif
        CHECK(caps->pipeline_library == 0u, "caps.pipeline_library == 0");

        printf("Selected GPU: %s\n", caps->device_name);
        printf("s_gpu_caps:\n");
        printf("  kind=%u name=%s api=%s %u.%u shader_fmt=0x%08x\n",
               caps->kind, caps->name, caps->api_name, caps->api_major, caps->api_minor,
               caps->shader_module_format);
        printf("  frames_in_flight=%u uniform_align=%u depth_fmt=%u\n",
               caps->frames_in_flight, caps->uniform_offset_alignment, caps->depth_stencil_format);
        printf("  bda=%u vtx_id_excl=%u point_sprites=%u tri_fans=%u clip_dist=%u geom=%u tess=%u\n",
               caps->buffer_device_address, caps->vertex_id_excludes_base_vertex,
               caps->point_sprites, caps->triangle_fans, caps->clip_distance,
               caps->geometry, caps->tessellation);
        printf("  full_idx=%u mirror_clamp=%u pipe_lib=%u fast_link=%u\n",
               caps->full_draw_index, caps->sampler_mirror_clamp_to_edge,
               caps->pipeline_library, caps->pipeline_library_fast_link);
        printf("  max_samplers=%u max_images=%u max_ubos=%u max_dyn_ubos=%u max_bind_groups=%u\n",
               caps->max_stage_samplers, caps->max_stage_sampled_images,
               caps->max_stage_uniform_buffers, caps->max_dynamic_uniform_buffers,
               caps->max_bind_groups);

        CHECK(gpu_wait_idle(gpu) == k_gpu_ok, "gpu_wait_idle succeeded");

        // Verify key pixel format translations
        CHECK(metal_pixel_format_from_gpu(gpu, k_gpu_format_r8g8b8a8_unorm) == MTLPixelFormatRGBA8Unorm,
              "RGBA8Unorm format mapping");
        CHECK(metal_pixel_format_from_gpu(gpu, k_gpu_format_b8g8r8a8_unorm) == MTLPixelFormatBGRA8Unorm,
              "BGRA8Unorm format mapping");
        CHECK(metal_pixel_format_from_gpu(gpu, k_gpu_format_a2b10g10r10_unorm) == MTLPixelFormatRGB10A2Unorm,
              "RGB10A2Unorm format mapping");
        CHECK(metal_pixel_format_from_gpu(gpu, k_gpu_format_bc1_rgba_unorm) == MTLPixelFormatBC1_RGBA,
              "BC1 format mapping");
        CHECK(metal_pixel_format_from_gpu(gpu, k_gpu_format_d32_sfloat_s8_uint) == MTLPixelFormatDepth32Float_Stencil8,
              "D32FS8 format mapping");
        CHECK(metal_pixel_format_from_gpu(gpu, k_gpu_format_d24_unorm_s8_uint) != MTLPixelFormatInvalid,
              "D24S8 format mapping (native or D32FS8 fallback)");

        // 1. Host-visible buffer: create -> map -> write -> read -> unmap/invalidate -> destroy
        const uint32_t buf_size = 4096u;
        s_gpu_buffer *shared_buf = gpu_buffer_create(
            gpu, buf_size, k_gpu_buffer_uniform | k_gpu_buffer_transfer_src, k_gpu_memory_upload);
        CHECK(shared_buf != 0, "host-visible s_gpu_buffer created");

        uint32_t *mapped = (uint32_t *)gpu_buffer_mapped(gpu, shared_buf);
        CHECK(mapped != 0, "host-visible buffer is mapped");

        const uint32_t count = buf_size / sizeof(uint32_t);
        for (uint32_t i = 0; i < count; i++)
            mapped[i] = 0xA5000000u ^ (i * 2654435761u);

        gpu_buffer_invalidate(gpu, shared_buf);

        uint32_t readback[1024];
        CHECK(gpu_buffer_download(gpu, shared_buf, 0, readback, buf_size) == k_gpu_ok,
              "host-visible buffer download succeeded");
        for (uint32_t i = 0; i < count; i++)
            CHECK(readback[i] == (0xA5000000u ^ (i * 2654435761u)), "host-visible buffer readback match");

        uint32_t addr_lo = 1u, addr_hi = 1u;
        gpu_buffer_device_address(gpu, shared_buf, &addr_lo, &addr_hi);
        if (caps->buffer_device_address) {
            CHECK((addr_lo | addr_hi) != 0u, "device_address returns non-zero GPU address when bda==1");
        } else {
            CHECK(addr_lo == 0u && addr_hi == 0u, "device_address returns (0, 0) when bda==0");
        }

        gpu_buffer_destroy(gpu, shared_buf);

        // 2. Private GPU buffer: create -> upload -> download -> destroy
        const uint32_t priv_size = 256u;
        s_gpu_buffer *priv_buf = gpu_buffer_create(
            gpu, priv_size, k_gpu_buffer_storage | k_gpu_buffer_transfer_dst | k_gpu_buffer_transfer_src,
            k_gpu_memory_gpu);
        CHECK(priv_buf != 0, "private s_gpu_buffer created");
        CHECK(gpu_buffer_mapped(gpu, priv_buf) == 0, "private buffer has NULL mapping");

        uint8_t src_bytes[priv_size];
        uint8_t dst_bytes[priv_size];
        for (uint32_t i = 0; i < priv_size; i++)
            src_bytes[i] = (uint8_t)(i ^ 0x5Au);
        memset(dst_bytes, 0, sizeof(dst_bytes));

        CHECK(gpu_buffer_upload(gpu, priv_buf, 0, src_bytes, priv_size) == k_gpu_ok,
              "private buffer upload succeeded");
        CHECK(gpu_buffer_download(gpu, priv_buf, 0, dst_bytes, priv_size) == k_gpu_ok,
              "private buffer download succeeded");
        CHECK(memcmp(src_bytes, dst_bytes, priv_size) == 0, "private buffer roundtrip match");
        gpu_buffer_destroy(gpu, priv_buf);

        // 3. 2D RGBA8 s_gpu_image + texture views
        s_gpu_image_desc rgba_desc = {};
        rgba_desc.view_type = k_gpu_view_2d;
        rgba_desc.format = k_gpu_format_r8g8b8a8_unorm;
        rgba_desc.width = 256;
        rgba_desc.height = 256;
        rgba_desc.depth = 1;
        rgba_desc.mip_levels = 1;
        rgba_desc.array_layers = 1;
        rgba_desc.usage = k_gpu_image_sampled | k_gpu_image_color_attachment;

        s_gpu_image *rgba_img = gpu_image_create(gpu, &rgba_desc);
        CHECK(rgba_img != 0, "2D RGBA8 s_gpu_image created");

        s_gpu_image_desc out_desc = {};
        gpu_image_get_desc(gpu, rgba_img, &out_desc);
        CHECK(out_desc.width == 256 && out_desc.height == 256, "RGBA8 image desc matches");

        CHECK(gpu_image_view(gpu, rgba_img) != GPU_NULL_HANDLE, "RGBA8 image_view valid");
        CHECK(gpu_image_sampled_view(gpu, rgba_img) != GPU_NULL_HANDLE, "RGBA8 sampled_view valid");
        CHECK(gpu_image_array_view(gpu, rgba_img) != GPU_NULL_HANDLE, "RGBA8 array_view valid");

        const uint32_t swz_bgra = GPU_SWIZZLE(k_gpu_swizzle_b, k_gpu_swizzle_g, k_gpu_swizzle_r, k_gpu_swizzle_one);
        CHECK(gpu_image_swizzled_view(gpu, rgba_img, swz_bgra) != GPU_NULL_HANDLE, "RGBA8 swizzled_view valid");
        CHECK(gpu_image_swizzled_view(gpu, rgba_img, GPU_SWIZZLE(k_gpu_swizzle_r, k_gpu_swizzle_r, k_gpu_swizzle_r, k_gpu_swizzle_one)) == GPU_NULL_HANDLE,
              "second distinct swizzled_view refused");
        gpu_image_destroy(gpu, rgba_img);

        // 4. 4x4 BC1 s_gpu_image
        s_gpu_image_desc bc1_desc = {};
        bc1_desc.view_type = k_gpu_view_2d;
        bc1_desc.format = k_gpu_format_bc1_rgba_unorm;
        bc1_desc.width = 4;
        bc1_desc.height = 4;
        bc1_desc.depth = 1;
        bc1_desc.mip_levels = 1;
        bc1_desc.array_layers = 1;
        bc1_desc.usage = k_gpu_image_sampled | k_gpu_image_transfer_dst;

        s_gpu_image *bc1_img = gpu_image_create(gpu, &bc1_desc);
        CHECK(bc1_img != 0, "4x4 BC1 s_gpu_image created");
        CHECK(gpu_image_view(gpu, bc1_img) != GPU_NULL_HANDLE, "BC1 image_view valid");
        gpu_image_destroy(gpu, bc1_img);

        // 5. Verify frame ring lifecycle works cleanly
        CHECK(gpu_frame_begin(gpu) == k_gpu_ok, "frame_begin returns k_gpu_ok");
        CHECK(gpu_frame_wait(gpu, gpu_frame_index(gpu)) == k_gpu_not_ready,
              "frame_wait on recording slot returns k_gpu_not_ready");
        CHECK(gpu_frame_end(gpu, 1) == k_gpu_ok, "frame_end returns k_gpu_ok");
        CHECK(gpu_frame_wait(gpu, gpu_frame_index(gpu)) == k_gpu_ok,
              "frame_wait after frame_end returns k_gpu_ok");

        s_gpu_stats stats = {};
        gpu_get_stats(gpu, &stats);
        printf("Stats: allocations=%u immediate_submits=%u\n",
               stats.memory_allocations, stats.immediate_submits);
        CHECK(stats.memory_allocations == 4u, "4 allocations recorded");
        CHECK(stats.immediate_submits == 2u, "2 immediate submits recorded");

        gpu_backend_destroy(gpu);

        if (test_binary_archive_persistence() != 0)
            return 1;

        printf("PASS: Metal 3 backend smoke test completed cleanly\n");
    }
    return 0;
}
