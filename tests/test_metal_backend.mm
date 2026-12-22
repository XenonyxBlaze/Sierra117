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

extern "C" void port_darwin_set_window_title_perf(const char *suffix)
{
    (void)suffix;
}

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

static id<MTLDevice> find_metal_device_by_name(const char *device_name)
{
    NSArray<id<MTLDevice>> *devices = MTLCopyAllDevices();
    if (device_name != 0 && device_name[0] != '\0') {
        for (id<MTLDevice> candidate in devices) {
            if (candidate.name != nil && strcmp(candidate.name.UTF8String, device_name) == 0)
                return candidate;
        }
    }
    for (id<MTLDevice> candidate in devices) {
        if (!candidate.isLowPower && !candidate.isHeadless)
            return candidate;
    }
    return MTLCreateSystemDefaultDevice();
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
        std::string shard1 = std::string(archivePath);
        if (shard1.size() > 9u && shard1.compare(shard1.size() - 9u, 9u, ".metallib") == 0)
            shard1 = shard1.substr(0u, shard1.size() - 9u) + ".d1.metallib";
        else
            shard1 += ".d1.metallib";
        unlink(archivePath);
        unlink(tmpSibling.c_str());
        unlink(shard1.c_str());

        auto cleanup = [&]() {
            unlink(archivePath);
            unlink(tmpSibling.c_str());
            unlink(shard1.c_str());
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
        // when HALO3_ARCHIVE_FRAME_FLUSH=1 is enabled.
        setenv("HALO3_ARCHIVE_FRAME_FLUSH", "1", 1);
        for (uint32_t f = 0u; f < 30u; f++) {
            if (gpu_frame_begin(gpu1) != k_gpu_ok || gpu_frame_end(gpu1, 0u) != k_gpu_ok) {
                unsetenv("HALO3_ARCHIVE_FRAME_FLUSH");
                gpu_backend_destroy(gpu1);
                cleanup();
                CHECK(false, "archive test frame cycle failed");
            }
        }
        unsetenv("HALO3_ARCHIVE_FRAME_FLUSH");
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
        std::string selected_name = gpu_caps(gpu1)->device_name;
        gpu_backend_destroy(gpu1);

        // Verify persisted .metallib opens cleanly via MTLBinaryArchiveDescriptor on the same device
        id<MTLDevice> dev = find_metal_device_by_name(selected_name.c_str());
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

struct s_archive_log_capture
{
    uint32_t serialize_error_count;
};

static void archive_capture_log(void *context, const char *text)
{
    if (text == 0)
        return;
    s_archive_log_capture *cap = (s_archive_log_capture *)context;
    if (cap != 0 &&
        (strstr(text, "serializeToURL error") != 0 || strstr(text, "serializeToURL failed") != 0)) {
        cap->serialize_error_count++;
    }
    fprintf(stdout, "[backend] %s", text);
}

static int test_binary_archive_depth_only_zero_errors(void)
{
    if (@available(macOS 11.0, *)) {
        static const char k_shaders_msl[] =
            "#include <metal_stdlib>\n"
            "using namespace metal;\n"
            "struct VsOut { float4 pos [[position]]; };\n"
            "vertex VsOut depth_only_vs(uint vid [[vertex_id]]) {\n"
            "    VsOut o;\n"
            "    o.pos = float4(vid == 0 ? 0.0 : 1.0, vid == 2 ? 1.0 : 0.0, 0.5, 1.0);\n"
            "    return o;\n"
            "}\n"
            "fragment void depth_only_fs() {}\n"
            "fragment float4 color_fs() { return float4(0.25, 0.5, 0.75, 1.0); }\n";

        const char *old_archive = getenv("HALO3_METAL_ARCHIVE");
        const bool had_archive = (old_archive != 0);
        std::string saved_archive = had_archive ? old_archive : "";

        const char *old_cache = getenv("HALO3_PIPELINE_CACHE");
        const bool had_cache = (old_cache != 0);
        std::string saved_cache = had_cache ? old_cache : "";

        NSString *nsPath = [NSTemporaryDirectory()
            stringByAppendingPathComponent:[NSString stringWithFormat:@"halo3_pso_depth_only_test_%d.metallib",
                                                                      (int)getpid()]];
        const char *archivePath = nsPath.UTF8String;
        std::string tmpSibling = std::string(archivePath) + ".tmp." + std::to_string((unsigned long)getpid());
        std::string shard1 = std::string(archivePath);
        if (shard1.size() > 9u && shard1.compare(shard1.size() - 9u, 9u, ".metallib") == 0)
            shard1 = shard1.substr(0u, shard1.size() - 9u) + ".d1.metallib";
        else
            shard1 += ".d1.metallib";
        unlink(archivePath);
        unlink(tmpSibling.c_str());
        unlink(shard1.c_str());

        auto cleanup = [&]() {
            unlink(archivePath);
            unlink(tmpSibling.c_str());
            unlink(shard1.c_str());
            restore_env("HALO3_METAL_ARCHIVE", saved_archive.c_str(), had_archive);
            restore_env("HALO3_PIPELINE_CACHE", saved_cache.c_str(), had_cache);
        };

        setenv("HALO3_METAL_ARCHIVE", archivePath, 1);
        setenv("HALO3_PIPELINE_CACHE", "1", 1);

        s_archive_log_capture cap = {};
        s_gpu_backend_create_info info = {};
        info.application_name = "halo3_metal_archive_depth_only_test";
        info.window_system = k_gpu_window_system_none;
        info.frames_in_flight = 2;
        info.device_index = -1;
        info.log = archive_capture_log;
        info.log_context = &cap;

        s_gpu_backend *gpu = 0;
        if (metal_gpu_backend_create(&info, &gpu) != k_gpu_ok || gpu == 0) {
            cleanup();
            CHECK(false, "depth-only archive test backend create failed");
        }

        gpu_shader sh = metal_shader_create_msl(gpu, k_shaders_msl, sizeof(k_shaders_msl) - 1u, 0);
        if (sh == GPU_NULL_HANDLE) {
            gpu_backend_destroy(gpu);
            cleanup();
            CHECK(false, "depth-only archive test shader create failed");
        }

        // 1) Eligible color render PSO so the archive has entries to serialize.
        s_gpu_shader_stage color_stages[2] = {};
        color_stages[0].stage = k_gpu_stage_vertex;
        color_stages[0].module = sh;
        color_stages[0].entry = "depth_only_vs";
        color_stages[1].stage = k_gpu_stage_fragment;
        color_stages[1].module = sh;
        color_stages[1].entry = "color_fs";

        s_gpu_graphics_state color_state = {};
        color_state.topology = k_gpu_topology_triangle_list;
        color_state.cull_mode = k_gpu_cull_none;
        color_state.front_face = k_gpu_front_face_clockwise;
        color_state.sample_count = 1u;
        color_state.color_attachment_count = 1u;
        color_state.color_formats[0] = k_gpu_format_r8g8b8a8_unorm;
        color_state.blend[0].write_mask = GPU_COLOR_WRITE_ALL;
        s_gpu_pipeline *color_pipe =
            gpu_graphics_pipeline_create_stages(gpu, color_stages, 2u, GPU_NULL_HANDLE, &color_state, 0u);
        if (color_pipe == 0) {
            metal_shader_destroy(gpu, sh);
            gpu_backend_destroy(gpu);
            cleanup();
            CHECK(false, "depth-only archive test color PSO failed");
        }

        size_t size_color_only = 0u;
        if (gpu_get_pipeline_cache(gpu, 0, &size_color_only) != k_gpu_ok || size_color_only == 0u) {
            gpu_pipeline_destroy(gpu, color_pipe);
            metal_shader_destroy(gpu, sh);
            gpu_backend_destroy(gpu);
            cleanup();
            CHECK(false, "depth-only archive test baseline cache size failed");
        }

        // 2) Depth-only render PSO with non-nil fragment function (colorAttachments[0].pixelFormat == Invalid).
        s_gpu_shader_stage depth_stages[2] = {};
        depth_stages[0].stage = k_gpu_stage_vertex;
        depth_stages[0].module = sh;
        depth_stages[0].entry = "depth_only_vs";
        depth_stages[1].stage = k_gpu_stage_fragment;
        depth_stages[1].module = sh;
        depth_stages[1].entry = "depth_only_fs";

        s_gpu_graphics_state depth_state = {};
        depth_state.topology = k_gpu_topology_triangle_list;
        depth_state.cull_mode = k_gpu_cull_none;
        depth_state.front_face = k_gpu_front_face_clockwise;
        depth_state.sample_count = 1u;
        depth_state.color_attachment_count = 0u;
        depth_state.depth_format = k_gpu_format_d32_sfloat_s8_uint;
        depth_state.stencil_format = k_gpu_format_d32_sfloat_s8_uint;
        depth_state.depth_test = 1u;
        depth_state.depth_write = 1u;
        depth_state.depth_compare = k_gpu_compare_less_equal;
        s_gpu_pipeline *depth_pipe =
            gpu_graphics_pipeline_create_stages(gpu, depth_stages, 2u, GPU_NULL_HANDLE, &depth_state, 0u);
        if (depth_pipe == 0) {
            gpu_pipeline_destroy(gpu, color_pipe);
            metal_shader_destroy(gpu, sh);
            gpu_backend_destroy(gpu);
            cleanup();
            CHECK(false, "depth-only archive test depth-only PSO failed");
        }

        // 3) Zero-color-write render PSO with non-nil fragment function (writeMask == MTLColorWriteMaskNone).
        s_gpu_graphics_state mask_none_state = {};
        mask_none_state.topology = k_gpu_topology_triangle_list;
        mask_none_state.cull_mode = k_gpu_cull_none;
        mask_none_state.front_face = k_gpu_front_face_clockwise;
        mask_none_state.sample_count = 1u;
        mask_none_state.color_attachment_count = 1u;
        mask_none_state.color_formats[0] = k_gpu_format_r8g8b8a8_unorm;
        mask_none_state.blend[0].enable = 1u;
        mask_none_state.blend[0].write_mask = 0u;
        mask_none_state.depth_format = k_gpu_format_d32_sfloat_s8_uint;
        mask_none_state.stencil_format = k_gpu_format_d32_sfloat_s8_uint;
        mask_none_state.depth_test = 1u;
        mask_none_state.depth_write = 1u;
        mask_none_state.depth_compare = k_gpu_compare_less_equal;
        s_gpu_pipeline *mask_none_pipe =
            gpu_graphics_pipeline_create_stages(gpu, depth_stages, 2u, GPU_NULL_HANDLE, &mask_none_state, 0u);
        if (mask_none_pipe == 0) {
            gpu_pipeline_destroy(gpu, depth_pipe);
            gpu_pipeline_destroy(gpu, color_pipe);
            metal_shader_destroy(gpu, sh);
            gpu_backend_destroy(gpu);
            cleanup();
            CHECK(false, "depth-only archive test zero-color-write PSO failed");
        }

        size_t cache_size = 0;
        const gpu_result cache_res = gpu_get_pipeline_cache(gpu, 0, &cache_size);
        std::string selected_name = gpu_caps(gpu)->device_name;

        gpu_pipeline_destroy(gpu, mask_none_pipe);
        gpu_pipeline_destroy(gpu, depth_pipe);
        gpu_pipeline_destroy(gpu, color_pipe);
        metal_shader_destroy(gpu, sh);
        gpu_backend_destroy(gpu);

        if (cache_res != k_gpu_ok || cache_size == 0u) {
            cleanup();
            CHECK(false, "depth-only archive test gpu_get_pipeline_cache succeeded");
        }
        if (cache_size != size_color_only) {
            cleanup();
            CHECK(false, "depth-only and zero-color-write PSOs were excluded from binary archive");
        }
        if (cap.serialize_error_count != 0u) {
            cleanup();
            CHECK(false, "MTLBinaryArchive serialized with 0 serializeToURL error logs");
        }

        struct stat st = {};
        if (stat(archivePath, &st) != 0 || st.st_size <= 0) {
            cleanup();
            CHECK(false, "depth-only archive test wrote non-empty .metallib");
        }
        if (stat(tmpSibling.c_str(), &st) == 0) {
            cleanup();
            CHECK(false, "no leftover .tmp archive file after serialization");
        }

        id<MTLDevice> dev = find_metal_device_by_name(selected_name.c_str());
        CHECK(dev != nil, "MTLDevice selection succeeded");
        MTLBinaryArchiveDescriptor *bad = [[MTLBinaryArchiveDescriptor alloc] init];
        bad.url = [NSURL fileURLWithPath:nsPath];
        NSError *archErr = nil;
        id<MTLBinaryArchive> loaded = [dev newBinaryArchiveWithDescriptor:bad error:&archErr];
        if (loaded == nil || archErr != nil) {
            cleanup();
            CHECK(false, "depth-only archive test .metallib opens cleanly");
        }

        cleanup();
        printf("PASS: MTLBinaryArchive depth-only + zero-color-write PSO serialization logged 0 errors (%zu bytes)\n",
               cache_size);
    }
    return 0;
}

static int test_binary_archive_bundle_seeding(void)
{
    if (@available(macOS 11.0, *)) {
        static const char k_seed_msl[] =
            "#include <metal_stdlib>\n"
            "using namespace metal;\n"
            "struct VsOut { float4 pos [[position]]; };\n"
            "vertex VsOut seed_vs(uint vid [[vertex_id]]) {\n"
            "    VsOut o;\n"
            "    o.pos = float4(vid == 0 ? 0.0 : 1.0, vid == 2 ? 1.0 : 0.0, 0.0, 1.0);\n"
            "    return o;\n"
            "}\n"
            "fragment float4 seed_fs() { return float4(0.1, 0.8, 0.3, 1.0); }\n";

        auto save_env = [](const char *k, std::string &val, bool &had) {
            const char *v = getenv(k);
            had = (v != 0);
            val = had ? v : "";
        };
        std::string saved_arch, saved_data, saved_seed, saved_cache;
        bool had_arch = false, had_data = false, had_seed = false, had_cache = false;
        save_env("HALO3_METAL_ARCHIVE", saved_arch, had_arch);
        save_env("HALO3_DATA", saved_data, had_data);
        save_env("HALO3_METAL_ARCHIVE_SEED", saved_seed, had_seed);
        save_env("HALO3_PIPELINE_CACHE", saved_cache, had_cache);

        NSString *seedDir = [NSTemporaryDirectory()
            stringByAppendingPathComponent:[NSString stringWithFormat:@"halo3_seed_src_%d", (int)getpid()]];
        NSString *dstDir = [NSTemporaryDirectory()
            stringByAppendingPathComponent:[NSString stringWithFormat:@"halo3_seed_dst_%d", (int)getpid()]];
        NSString *seedPath = [seedDir stringByAppendingPathComponent:@"metal_pso.metallib"];
        NSString *dstPath = [dstDir stringByAppendingPathComponent:@"metal_pso.metallib"];

        auto cleanup = [&]() {
            [[NSFileManager defaultManager] removeItemAtPath:seedDir error:nil];
            [[NSFileManager defaultManager] removeItemAtPath:dstDir error:nil];
            restore_env("HALO3_METAL_ARCHIVE", saved_arch.c_str(), had_arch);
            restore_env("HALO3_DATA", saved_data.c_str(), had_data);
            restore_env("HALO3_METAL_ARCHIVE_SEED", saved_seed.c_str(), had_seed);
            restore_env("HALO3_PIPELINE_CACHE", saved_cache.c_str(), had_cache);
        };
        cleanup();

        // 1. Create a valid seed archive via HALO3_METAL_ARCHIVE
        setenv("HALO3_METAL_ARCHIVE", seedPath.UTF8String, 1);
        setenv("HALO3_PIPELINE_CACHE", "1", 1);
        unsetenv("HALO3_METAL_ARCHIVE_SEED");
        unsetenv("HALO3_DATA");

        s_archive_log_capture cap = {};
        s_gpu_backend_create_info info = {};
        info.application_name = "halo3_metal_seed_test";
        info.window_system = k_gpu_window_system_none;
        info.frames_in_flight = 2;
        info.device_index = -1;
        info.log = archive_capture_log;
        info.log_context = &cap;

        s_gpu_backend *gpu_seed = 0;
        if (metal_gpu_backend_create(&info, &gpu_seed) != k_gpu_ok || gpu_seed == 0) {
            cleanup();
            CHECK(false, "seed test gpu_seed create failed");
        }
        gpu_shader sh = metal_shader_create_msl(gpu_seed, k_seed_msl, sizeof(k_seed_msl) - 1u, 0);
        s_gpu_shader_stage stages[2] = {};
        stages[0].stage = k_gpu_stage_vertex;
        stages[0].module = sh;
        stages[0].entry = "seed_vs";
        stages[1].stage = k_gpu_stage_fragment;
        stages[1].module = sh;
        stages[1].entry = "seed_fs";
        s_gpu_graphics_state state = {};
        state.topology = k_gpu_topology_triangle_list;
        state.cull_mode = k_gpu_cull_none;
        state.front_face = k_gpu_front_face_clockwise;
        state.sample_count = 1u;
        state.color_attachment_count = 1u;
        state.color_formats[0] = k_gpu_format_r8g8b8a8_unorm;
        state.blend[0].write_mask = GPU_COLOR_WRITE_ALL;
        s_gpu_pipeline *pipe = gpu_graphics_pipeline_create_stages(gpu_seed, stages, 2u, GPU_NULL_HANDLE, &state, 0u);
        if (pipe == 0) {
            metal_shader_destroy(gpu_seed, sh);
            gpu_backend_destroy(gpu_seed);
            cleanup();
            CHECK(false, "seed test PSO compile failed");
        }
        gpu_pipeline_destroy(gpu_seed, pipe);
        metal_shader_destroy(gpu_seed, sh);
        gpu_backend_destroy(gpu_seed);

        struct stat seed_st = {};
        if (stat(seedPath.UTF8String, &seed_st) != 0 || seed_st.st_size <= 0) {
            cleanup();
            CHECK(false, "seed archive created on disk");
        }

        // 2. Missing destination in HALO3_DATA is seeded automatically from HALO3_METAL_ARCHIVE_SEED
        unsetenv("HALO3_METAL_ARCHIVE");
        setenv("HALO3_DATA", dstDir.UTF8String, 1);
        setenv("HALO3_METAL_ARCHIVE_SEED", seedPath.UTF8String, 1);

        s_gpu_backend *gpu_dst = 0;
        if (metal_gpu_backend_create(&info, &gpu_dst) != k_gpu_ok || gpu_dst == 0) {
            cleanup();
            CHECK(false, "seed test gpu_dst create failed");
        }
        gpu_backend_destroy(gpu_dst);

        struct stat dst_st = {};
        if (stat(dstPath.UTF8String, &dst_st) != 0 || dst_st.st_size != seed_st.st_size) {
            cleanup();
            CHECK(false, "missing destination metal_pso.metallib was seeded with exact seed size");
        }

        // 3. Smaller destination is upgraded to the larger seed; larger destination is preserved
        FILE *f_small = fopen(dstPath.UTF8String, "wb");
        if (f_small != 0) {
            fwrite("TINY", 1, 4, f_small);
            fclose(f_small);
        }
        if (metal_gpu_backend_create(&info, &gpu_dst) != k_gpu_ok || gpu_dst == 0) {
            cleanup();
            CHECK(false, "seed test upgrade create failed");
        }
        gpu_backend_destroy(gpu_dst);
        if (stat(dstPath.UTF8String, &dst_st) != 0 || dst_st.st_size != seed_st.st_size) {
            cleanup();
            CHECK(false, "smaller destination metal_pso.metallib was upgraded from seed");
        }

        // Larger destination must NOT be overwritten
        FILE *f_append = fopen(dstPath.UTF8String, "ab");
        if (f_append != 0) {
            fwrite("EXTRA_BYTES", 1, 11, f_append);
            fclose(f_append);
        }
        if (metal_gpu_backend_create(&info, &gpu_dst) != k_gpu_ok || gpu_dst == 0) {
            cleanup();
            CHECK(false, "seed test preserve larger create failed");
        }
        gpu_backend_destroy(gpu_dst);
        if (stat(dstPath.UTF8String, &dst_st) != 0 || dst_st.st_size != seed_st.st_size + 11) {
            cleanup();
            CHECK(false, "larger destination metal_pso.metallib was preserved");
        }
        if (cap.serialize_error_count != 0u) {
            cleanup();
            CHECK(false, "seed test logged 0 serializeToURL errors");
        }

        cleanup();
        printf("PASS: MTLBinaryArchive bundle seeding (missing/smaller upgraded, larger preserved, 0 errors)\n");
    }
    return 0;
}

static int test_occlusion_queries(s_gpu_backend *gpu)
{
    static const char k_occ_msl[] =
        "#include <metal_stdlib>\n"
        "using namespace metal;\n"
        "struct VsOut { float4 pos [[position]]; };\n"
        "vertex VsOut occ_vs(uint vid [[vertex_id]], const device float4 *positions [[buffer(0)]]) {\n"
        "    VsOut o;\n"
        "    o.pos = positions[vid];\n"
        "    return o;\n"
        "}\n"
        "fragment float4 occ_fs() { return float4(0.0, 1.0, 0.0, 1.0); }\n";

    const uint32_t k_w = 64u, k_h = 64u;
    s_gpu_image_desc cdesc = {};
    cdesc.view_type = k_gpu_view_2d;
    cdesc.format = k_gpu_format_r8g8b8a8_unorm;
    cdesc.width = k_w;
    cdesc.height = k_h;
    cdesc.depth = 1u;
    cdesc.mip_levels = 1u;
    cdesc.array_layers = 1u;
    cdesc.usage = k_gpu_image_color_attachment | k_gpu_image_sampled;
    s_gpu_image *color = gpu_image_create(gpu, &cdesc);
    CHECK(color != 0, "occlusion test color image created");

    s_gpu_image_desc ddesc = {};
    ddesc.view_type = k_gpu_view_2d;
    ddesc.format = k_gpu_format_d32_sfloat_s8_uint;
    ddesc.width = k_w;
    ddesc.height = k_h;
    ddesc.depth = 1u;
    ddesc.mip_levels = 1u;
    ddesc.array_layers = 1u;
    ddesc.usage = k_gpu_image_depth_stencil_attachment;
    s_gpu_image *depth = gpu_image_create(gpu, &ddesc);
    CHECK(depth != 0, "occlusion test depth image created");

    // Front triangle (z = 0.25) and occluded back triangle (z = 0.75) in one vertex buffer
    const float verts[6][4] = {
        {  0.0f,  0.6f, 0.25f, 1.0f },
        {  0.6f, -0.6f, 0.25f, 1.0f },
        { -0.6f, -0.6f, 0.25f, 1.0f },
        {  0.0f,  0.3f, 0.75f, 1.0f },
        {  0.3f, -0.3f, 0.75f, 1.0f },
        { -0.3f, -0.3f, 0.75f, 1.0f },
    };
    s_gpu_buffer *vb = gpu_buffer_create(
        gpu, sizeof(verts), k_gpu_buffer_vertex, k_gpu_memory_upload);
    CHECK(vb != 0, "occlusion test vertex buffer created");
    memcpy(gpu_buffer_mapped(gpu, vb), verts, sizeof(verts));

    gpu_shader sh = metal_shader_create_msl(gpu, k_occ_msl, sizeof(k_occ_msl) - 1u, 0);
    CHECK(sh != GPU_NULL_HANDLE, "occlusion test shader compiled");

    s_gpu_shader_stage stages[2] = {};
    stages[0].stage = k_gpu_stage_vertex;
    stages[0].module = sh;
    stages[0].entry = "occ_vs";
    stages[1].stage = k_gpu_stage_fragment;
    stages[1].module = sh;
    stages[1].entry = "occ_fs";

    s_gpu_graphics_state state = {};
    state.topology = k_gpu_topology_triangle_list;
    state.cull_mode = k_gpu_cull_none;
    state.front_face = k_gpu_front_face_clockwise;
    state.depth_test = 1u;
    state.depth_write = 1u;
    state.depth_compare = k_gpu_compare_less_equal;
    state.sample_count = 1u;
    state.color_attachment_count = 1u;
    state.color_formats[0] = k_gpu_format_r8g8b8a8_unorm;
    state.depth_format = k_gpu_format_d32_sfloat_s8_uint;
    state.stencil_format = k_gpu_format_d32_sfloat_s8_uint;
    state.blend[0].write_mask = GPU_COLOR_WRITE_ALL;

    s_gpu_pipeline *pipe = gpu_graphics_pipeline_create_stages(gpu, stages, 2u, GPU_NULL_HANDLE, &state, 0u);
    CHECK(pipe != 0, "occlusion test pipeline created");

    // Frame A: visible triangle + depth-occluded triangle inside render pass
    CHECK(gpu_frame_begin(gpu) == k_gpu_ok, "occlusion frame A begin");

    s_gpu_clear clr = {};
    clr.flags = k_gpu_clear_color | k_gpu_clear_depth | k_gpu_clear_stencil;
    clr.color_mask = 1u;
    clr.color[3] = 1.0f;
    clr.depth = 1.0f;
    clr.stencil = 0u;

    gpu_cmd_begin_rendering(gpu, &color, 1u, depth, &clr);
    gpu_cmd_set_viewport(gpu, 0.0f, 0.0f, (float)k_w, (float)k_h, 0.0f, 1.0f);
    gpu_cmd_set_scissor(gpu, 0, 0, k_w, k_h);
    gpu_cmd_bind_pipeline(gpu, pipe);
    gpu_cmd_bind_vertex_buffer(gpu, 0u, vb, 0u, sizeof(float) * 4u);

    uint32_t serial_vis = 0u, rec_vis = 0u;
    CHECK(gpu_occlusion_begin(gpu, &serial_vis, &rec_vis) == 1, "gpu_occlusion_begin visible succeeded");
    CHECK(gpu_occlusion_active(gpu) == 1, "gpu_occlusion_active == 1 while open");
    gpu_cmd_draw(gpu, 3u, 1u, 0u, 0u);
    gpu_occlusion_end(gpu);
    CHECK(gpu_occlusion_active(gpu) == 0, "gpu_occlusion_active == 0 after end");

    uint32_t serial_occ = 0u, rec_occ = 0u;
    CHECK(gpu_occlusion_begin(gpu, &serial_occ, &rec_occ) == 1, "gpu_occlusion_begin occluded succeeded");
    gpu_cmd_draw(gpu, 3u, 1u, 3u, 0u);
    gpu_occlusion_end(gpu);

    uint64_t pending_samples = 0u;
    CHECK(gpu_occlusion_result(gpu, serial_vis, rec_vis, &pending_samples) == 0,
          "occlusion_result returns 0 while frame is still recording");

    gpu_cmd_end_rendering(gpu);
    CHECK(gpu_frame_end(gpu, 1u) == k_gpu_ok, "occlusion frame A end");

    uint64_t vis_samples = 0u, occ_samples = 999u;
    CHECK(gpu_occlusion_result(gpu, serial_vis, rec_vis, &vis_samples) == 1 && vis_samples > 0u,
          "visible triangle occlusion_result > 0");
    CHECK(gpu_occlusion_result(gpu, serial_occ, rec_occ, &occ_samples) == 1 && occ_samples == 0u,
          "depth-occluded triangle occlusion_result == 0");

    // Frame B: query begun BEFORE begin_rendering spanning a render pass
    CHECK(gpu_frame_begin(gpu) == k_gpu_ok, "occlusion frame B begin");
    uint32_t serial_pre = 0u, rec_pre = 0u;
    CHECK(gpu_occlusion_begin(gpu, &serial_pre, &rec_pre) == 1, "gpu_occlusion_begin before rendering succeeded");
    gpu_cmd_begin_rendering(gpu, &color, 1u, depth, &clr);
    gpu_cmd_set_viewport(gpu, 0.0f, 0.0f, (float)k_w, (float)k_h, 0.0f, 1.0f);
    gpu_cmd_set_scissor(gpu, 0, 0, k_w, k_h);
    gpu_cmd_bind_pipeline(gpu, pipe);
    gpu_cmd_bind_vertex_buffer(gpu, 0u, vb, 0u, sizeof(float) * 4u);
    gpu_cmd_draw(gpu, 3u, 1u, 0u, 0u);
    gpu_cmd_end_rendering(gpu);
    gpu_occlusion_end(gpu);
    CHECK(gpu_frame_end(gpu, 1u) == k_gpu_ok, "occlusion frame B end");

    uint64_t pre_samples = 0u;
    CHECK(gpu_occlusion_result(gpu, serial_pre, rec_pre, &pre_samples) == 1 && pre_samples == vis_samples,
          "pre-render-pass occlusion query sample count matches");

    // Frame C: wrap frame slot 0 so Frame A's result comes from cached ring results[]
    CHECK(gpu_frame_begin(gpu) == k_gpu_ok, "occlusion frame C begin");
    CHECK(gpu_frame_end(gpu, 1u) == k_gpu_ok, "occlusion frame C end");

    uint64_t cached_samples = 0u;
    CHECK(gpu_occlusion_result(gpu, serial_vis, rec_vis, &cached_samples) == 1 && cached_samples == vis_samples,
          "ring-cached occlusion_result preserves Frame A samples after slot reuse");

    // Verify mipmap + anisotropy + single-mip sampler creation
    s_gpu_sampler_desc aniso_desc = {};
    aniso_desc.mag_filter = k_gpu_filter_linear;
    aniso_desc.min_filter = k_gpu_filter_linear;
    aniso_desc.mipmap_mode = k_gpu_filter_linear;
    aniso_desc.max_anisotropy = 16.0f;
    aniso_desc.min_lod = 0.0f;
    aniso_desc.max_lod = 1000.0f;
    gpu_sampler aniso_smp = gpu_sampler_create(gpu, &aniso_desc);
    CHECK(aniso_smp != GPU_NULL_HANDLE, "16x anisotropic mipmapped sampler created");
    gpu_sampler_destroy(gpu, aniso_smp);

    s_gpu_sampler_desc single_mip_desc = {};
    single_mip_desc.mag_filter = k_gpu_filter_linear;
    single_mip_desc.min_filter = k_gpu_filter_linear;
    single_mip_desc.mipmap_mode = k_gpu_filter_nearest;
    single_mip_desc.min_lod = 0.0f;
    single_mip_desc.max_lod = 0.0f;
    gpu_sampler single_mip_smp = gpu_sampler_create(gpu, &single_mip_desc);
    CHECK(single_mip_smp != GPU_NULL_HANDLE, "explicit single-mip (max_lod=0) sampler created");
    gpu_sampler_destroy(gpu, single_mip_smp);

    gpu_pipeline_destroy(gpu, pipe);
    metal_shader_destroy(gpu, sh);
    gpu_buffer_destroy(gpu, vb);
    gpu_image_destroy(gpu, depth);
    gpu_image_destroy(gpu, color);

    printf("PASS: Metal 3 occlusion queries verified (visible=%llu, occluded=%llu, prepass=%llu, cached=%llu)\n",
           (unsigned long long)vis_samples, (unsigned long long)occ_samples,
           (unsigned long long)pre_samples, (unsigned long long)cached_samples);
    return 0;
}

static int test_d24s8_fallback_render(s_gpu_backend *gpu, id<MTLDevice> selected_dev)
{
    static const char k_d24_msl[] =
        "#include <metal_stdlib>\n"
        "using namespace metal;\n"
        "struct VsOut { float4 pos [[position]]; };\n"
        "vertex VsOut d24_vs(uint vid [[vertex_id]]) {\n"
        "    const float2 pos[3] = { float2(0.0, 0.5), float2(0.5, -0.5), float2(-0.5, -0.5) };\n"
        "    VsOut o;\n"
        "    o.pos = float4(pos[vid], 0.5, 1.0);\n"
        "    return o;\n"
        "}\n"
        "fragment float4 d24_fs() { return float4(0.1, 0.8, 0.3, 1.0); }\n";

    s_gpu_image_desc cdesc = {};
    cdesc.view_type = k_gpu_view_2d;
    cdesc.format = k_gpu_format_r8g8b8a8_unorm;
    cdesc.width = 32u;
    cdesc.height = 32u;
    cdesc.depth = 1u;
    cdesc.mip_levels = 1u;
    cdesc.array_layers = 1u;
    cdesc.usage = k_gpu_image_color_attachment | k_gpu_image_sampled;
    s_gpu_image *color = gpu_image_create(gpu, &cdesc);
    CHECK(color != 0, "D24S8 render test color image created");

    s_gpu_image_desc ddesc = {};
    ddesc.view_type = k_gpu_view_2d;
    ddesc.format = k_gpu_format_d24_unorm_s8_uint;
    ddesc.width = 32u;
    ddesc.height = 32u;
    ddesc.depth = 1u;
    ddesc.mip_levels = 1u;
    ddesc.array_layers = 1u;
    ddesc.usage = k_gpu_image_depth_stencil_attachment | k_gpu_image_sampled;
    s_gpu_image *depth = gpu_image_create(gpu, &ddesc);
    CHECK(depth != 0, "D24S8 render test depth-stencil image created");

    gpu_shader sh = metal_shader_create_msl(gpu, k_d24_msl, sizeof(k_d24_msl) - 1u, 0);
    CHECK(sh != GPU_NULL_HANDLE, "D24S8 render test shader compiled");

    s_gpu_shader_stage stages[2] = {};
    stages[0].stage = k_gpu_stage_vertex;
    stages[0].module = sh;
    stages[0].entry = "d24_vs";
    stages[1].stage = k_gpu_stage_fragment;
    stages[1].module = sh;
    stages[1].entry = "d24_fs";

    s_gpu_graphics_state state = {};
    state.topology = k_gpu_topology_triangle_list;
    state.cull_mode = k_gpu_cull_none;
    state.front_face = k_gpu_front_face_clockwise;
    state.depth_test = 1u;
    state.depth_write = 1u;
    state.depth_compare = k_gpu_compare_less_equal;
    state.sample_count = 1u;
    state.color_attachment_count = 1u;
    state.color_formats[0] = k_gpu_format_r8g8b8a8_unorm;
    state.depth_format = k_gpu_format_d24_unorm_s8_uint;
    state.stencil_format = k_gpu_format_d24_unorm_s8_uint;
    state.blend[0].write_mask = GPU_COLOR_WRITE_ALL;

    s_gpu_pipeline *pipe = gpu_graphics_pipeline_create_stages(gpu, stages, 2u, GPU_NULL_HANDLE, &state, 0u);
    CHECK(pipe != 0, "D24S8 graphics pipeline created (native or D32FS8 fallback)");

    CHECK(gpu_frame_begin(gpu) == k_gpu_ok, "D24S8 render frame begin");
    s_gpu_clear clr = {};
    clr.flags = k_gpu_clear_color | k_gpu_clear_depth | k_gpu_clear_stencil;
    clr.color_mask = 1u;
    clr.color[3] = 1.0f;
    clr.depth = 1.0f;
    clr.stencil = 0u;
    gpu_cmd_begin_rendering(gpu, &color, 1u, depth, &clr);
    gpu_cmd_set_viewport(gpu, 0.0f, 0.0f, 32.0f, 32.0f, 0.0f, 1.0f);
    gpu_cmd_set_scissor(gpu, 0, 0, 32u, 32u);
    gpu_cmd_bind_pipeline(gpu, pipe);
    gpu_cmd_draw(gpu, 3u, 1u, 0u, 0u);
    gpu_cmd_end_rendering(gpu);
    CHECK(gpu_frame_end(gpu, 1u) == k_gpu_ok, "D24S8 render frame end");

    gpu_pipeline_destroy(gpu, pipe);
    metal_shader_destroy(gpu, sh);
    gpu_image_destroy(gpu, depth);
    gpu_image_destroy(gpu, color);

    printf("PASS: D24S8 depth-stencil pipeline + render pass verified (D24S8=%d -> %s)\n",
           (int)selected_dev.isDepth24Stencil8PixelFormatSupported,
           selected_dev.isDepth24Stencil8PixelFormatSupported ? "Depth24Unorm_Stencil8"
                                                              : "Depth32Float_Stencil8");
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
        id<MTLDevice> selected_dev = find_metal_device_by_name(caps->device_name);
        CHECK(selected_dev != nil, "selected MTLDevice resolved by name");
#if defined(__APPLE__)
        if (@available(macOS 11.0, *)) {
            if ([selected_dev supportsFamily:MTLGPUFamilyMetal3] ||
                [selected_dev supportsFamily:MTLGPUFamilyMac2]) {
                CHECK(caps->tessellation == 1u, "caps.tessellation == 1 on Metal 3 / Mac2");
            }
        }
#endif
        CHECK(caps->pipeline_library == 0u, "caps.pipeline_library == 0");

        printf("Selected GPU: %s (rwTier=%lu, D24S8=%d)\n",
               caps->device_name,
               (unsigned long)selected_dev.readWriteTextureSupport,
               (int)selected_dev.isDepth24Stencil8PixelFormatSupported);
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
        const MTLPixelFormat expected_d24 = selected_dev.isDepth24Stencil8PixelFormatSupported
                                                ? MTLPixelFormatDepth24Unorm_Stencil8
                                                : MTLPixelFormatDepth32Float_Stencil8;
        CHECK(metal_pixel_format_from_gpu(gpu, k_gpu_format_d24_unorm_s8_uint) == expected_d24,
              "D24S8 format mapping (native or D32FS8 fallback)");
        CHECK(gpu_format_storage(gpu, k_gpu_format_r8g8b8a8_unorm) == 1u,
              "RGBA8Unorm storage supported on Tier 1 and Tier 2");
        const uint32_t expected_bgra_storage =
            selected_dev.readWriteTextureSupport >= MTLReadWriteTextureTier2 ? 1u : 0u;
        CHECK(gpu_format_storage(gpu, k_gpu_format_b8g8r8a8_unorm) == expected_bgra_storage,
              "BGRA8Unorm storage gated by MTLReadWriteTextureTier2");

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

        // 4b. D24S8 fallback image (Depth24Unorm_Stencil8 or Depth32Float_Stencil8) + Tier 1 storage image
        s_gpu_image_desc d24_desc = {};
        d24_desc.view_type = k_gpu_view_2d;
        d24_desc.format = k_gpu_format_d24_unorm_s8_uint;
        d24_desc.width = 64;
        d24_desc.height = 64;
        d24_desc.depth = 1;
        d24_desc.mip_levels = 1;
        d24_desc.array_layers = 1;
        d24_desc.usage = k_gpu_image_depth_stencil_attachment | k_gpu_image_sampled;

        s_gpu_image *d24_img = gpu_image_create(gpu, &d24_desc);
        CHECK(d24_img != 0, "D24S8 s_gpu_image created (native or D32FS8 fallback)");
        CHECK(gpu_image_sampled_view(gpu, d24_img) != GPU_NULL_HANDLE, "D24S8 sampled_view valid");
        gpu_image_destroy(gpu, d24_img);

        s_gpu_image_desc storage_desc = {};
        storage_desc.view_type = k_gpu_view_2d;
        storage_desc.format = k_gpu_format_r8g8b8a8_unorm;
        storage_desc.width = 32;
        storage_desc.height = 32;
        storage_desc.depth = 1;
        storage_desc.mip_levels = 1;
        storage_desc.array_layers = 1;
        storage_desc.usage = k_gpu_image_storage | k_gpu_image_sampled;

        s_gpu_image *storage_img = gpu_image_create(gpu, &storage_desc);
        CHECK(storage_img != 0, "RGBA8 storage s_gpu_image created");
        CHECK(gpu_image_view(gpu, storage_img) != GPU_NULL_HANDLE, "RGBA8 storage image_view valid");
        gpu_image_destroy(gpu, storage_img);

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
        CHECK(stats.memory_allocations == 6u, "6 allocations recorded");
        CHECK(stats.immediate_submits == 1u, "1 immediate submit recorded (readback only)");

        if (test_occlusion_queries(gpu) != 0)
            return 1;

        if (test_d24s8_fallback_render(gpu, selected_dev) != 0)
            return 1;

        gpu_backend_destroy(gpu);

        if (test_binary_archive_persistence() != 0)
            return 1;

        if (test_binary_archive_depth_only_zero_errors() != 0)
            return 1;

        if (test_binary_archive_bundle_seeding() != 0)
            return 1;

        printf("PASS: Metal 3 backend smoke test completed cleanly\n");
    }
    return 0;
}
