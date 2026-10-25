// port/sdk/d3d: native Metal 3 backend implementing gpu_backend.h for macOS.

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

#include "metal_backend.h"

#include <limits.h>
#include <new>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

namespace {

// ---- format translation ----

constexpr MTLPixelFormat k_mtl_formats[] = {
    MTLPixelFormatInvalid, // k_gpu_format_undefined

    // r8g8b8a8
    MTLPixelFormatRGBA8Unorm,
    MTLPixelFormatRGBA8Snorm,
    MTLPixelFormatInvalid, // r8g8b8a8_uscaled (vertex-only)
    MTLPixelFormatInvalid, // r8g8b8a8_sscaled (vertex-only)
    MTLPixelFormatRGBA8Uint,
    MTLPixelFormatRGBA8Sint,
    MTLPixelFormatRGBA8Unorm_sRGB,

    // b8g8r8a8
    MTLPixelFormatBGRA8Unorm,
    MTLPixelFormatInvalid, // b8g8r8a8_snorm
    MTLPixelFormatInvalid, // b8g8r8a8_uscaled
    MTLPixelFormatInvalid, // b8g8r8a8_sscaled
    MTLPixelFormatInvalid, // b8g8r8a8_uint
    MTLPixelFormatInvalid, // b8g8r8a8_sint
    MTLPixelFormatBGRA8Unorm_sRGB,

    // a2b10g10r10 (R in bits 0..9, G in 10..19, B in 20..29, A in 30..31)
    MTLPixelFormatRGB10A2Unorm,
    MTLPixelFormatInvalid, // a2b10g10r10_snorm
    MTLPixelFormatInvalid, // a2b10g10r10_uscaled
    MTLPixelFormatInvalid, // a2b10g10r10_sscaled
    MTLPixelFormatRGB10A2Uint,
    MTLPixelFormatInvalid, // a2b10g10r10_sint

    // r16g16
    MTLPixelFormatRG16Unorm,
    MTLPixelFormatRG16Snorm,
    MTLPixelFormatInvalid, // r16g16_uscaled
    MTLPixelFormatInvalid, // r16g16_sscaled
    MTLPixelFormatRG16Uint,
    MTLPixelFormatRG16Sint,
    MTLPixelFormatRG16Float,

    // r16g16b16a16
    MTLPixelFormatRGBA16Unorm,
    MTLPixelFormatRGBA16Snorm,
    MTLPixelFormatInvalid, // r16g16b16a16_uscaled
    MTLPixelFormatInvalid, // r16g16b16a16_sscaled
    MTLPixelFormatRGBA16Uint,
    MTLPixelFormatRGBA16Sint,
    MTLPixelFormatRGBA16Float,

    // r32
    MTLPixelFormatR32Uint,
    MTLPixelFormatR32Sint,
    MTLPixelFormatR32Float,

    // r32g32
    MTLPixelFormatRG32Uint,
    MTLPixelFormatRG32Sint,
    MTLPixelFormatRG32Float,

    // r32g32b32 (96-bit 3-component textures are not valid MTLPixelFormats)
    MTLPixelFormatInvalid,
    MTLPixelFormatInvalid,
    MTLPixelFormatInvalid,

    // r32g32b32a32
    MTLPixelFormatRGBA32Uint,
    MTLPixelFormatRGBA32Sint,
    MTLPixelFormatRGBA32Float,

    // r8 / r8g8 / r16
    MTLPixelFormatR8Unorm,
    MTLPixelFormatR8Snorm,
    MTLPixelFormatRG8Unorm,
    MTLPixelFormatRG8Snorm,
    MTLPixelFormatR16Unorm,
    MTLPixelFormatR16Snorm,
    MTLPixelFormatR16Float,

    // packed 16-bit formats (Vulkan MSB->LSB bit naming mapped to Metal LSB->MSB)
    MTLPixelFormatABGR4Unorm,  // k_gpu_format_b4g4r4a4_unorm_pack16
    MTLPixelFormatB5G6R5Unorm, // k_gpu_format_b5g6r5_unorm_pack16
    MTLPixelFormatBGR5A1Unorm, // k_gpu_format_a1r5g5b5_unorm_pack16

    // BC1-BC5 block compressed
    MTLPixelFormatBC1_RGBA,
    MTLPixelFormatBC1_RGBA_sRGB,
    MTLPixelFormatBC2_RGBA,
    MTLPixelFormatBC2_RGBA_sRGB,
    MTLPixelFormatBC3_RGBA,
    MTLPixelFormatBC3_RGBA_sRGB,
    MTLPixelFormatBC4_RUnorm,
    MTLPixelFormatBC5_RGUnorm,
    MTLPixelFormatBC5_RGSnorm,

    // depth / stencil
    MTLPixelFormatDepth24Unorm_Stencil8,
    MTLPixelFormatDepth32Float_Stencil8,
};
static_assert(sizeof(k_mtl_formats) / sizeof(k_mtl_formats[0]) == k_gpu_format_count,
              "k_mtl_formats must have one entry per e_gpu_format");

bool format_is_bc(uint32_t format)
{
    return format >= k_gpu_format_bc1_rgba_unorm && format <= k_gpu_format_bc5_snorm;
}

MTLPixelFormat resolve_pixel_format(id<MTLDevice> dev, uint32_t format)
{
    if (format >= k_gpu_format_count)
        return MTLPixelFormatInvalid;
    MTLPixelFormat mtl_fmt = k_mtl_formats[format];
    if (mtl_fmt == MTLPixelFormatInvalid)
        return MTLPixelFormatInvalid;
    if (format == k_gpu_format_d24_unorm_s8_uint) {
        if (dev == nil || !dev.isDepth24Stencil8PixelFormatSupported)
            return MTLPixelFormatDepth32Float_Stencil8;
    }
    if (format_is_bc(format)) {
        if (dev == nil || !dev.supportsBCTextureCompression)
            return MTLPixelFormatInvalid;
    }
    return mtl_fmt;
}

// ---- backend state ----

struct s_metal_state {
    id<MTLDevice> device;
    gpu_log_function log;
    void *log_context;
    uint32_t frame_index;
    uint32_t view_epoch;
    uint32_t rendering;
    uint32_t rendering_width;
    uint32_t rendering_height;
    uint32_t pipelines_created;
    s_gpu_stats stats;
};

struct s_metal_gpu {
    s_gpu_backend base; // must remain first and standard-layout
    s_metal_state *m;
};

const s_metal_state *mtl(const s_gpu_backend *gpu) { return ((const s_metal_gpu *)gpu)->m; }

void default_log(void *context, const char *text)
{
    (void)context;
    if (text != 0)
        fprintf(stderr, "%s", text);
}

void log_text(const s_metal_state *m, const char *fmt, ...)
{
    if (m == 0 || m->log == 0)
        return;
    char buffer[1024];
    va_list args;
    va_start(args, fmt);
    int n = vsnprintf(buffer, sizeof(buffer) - 2u, fmt, args);
    va_end(args);
    if (n < 0)
        return;
    size_t len = (size_t)n;
    if (len >= sizeof(buffer) - 2u)
        len = sizeof(buffer) - 2u;
    if (len == 0 || buffer[len - 1] != '\n')
        buffer[len++] = '\n';
    buffer[len] = '\0';
    m->log(m->log_context, buffer);
}

id<MTLDevice> select_metal_device(const s_metal_state *m, const s_gpu_backend_create_info *info)
{
    NSArray<id<MTLDevice>> *devices = MTLCopyAllDevices();

    int32_t requested_index = info != 0 ? info->device_index : -1;
    const char *env_dev = getenv("HALO3_METAL_DEVICE");
    if (env_dev != 0 && env_dev[0] != '\0') {
        char *end = 0;
        long parsed = strtol(env_dev, &end, 10);
        if (end != env_dev && *end == '\0' && parsed >= 0 && parsed <= INT32_MAX) {
            requested_index = (int32_t)parsed;
        } else {
            log_text(m, "metal: ignoring invalid HALO3_METAL_DEVICE='%s'", env_dev);
        }
    }

    if (requested_index >= 0) {
        if ((NSUInteger)requested_index < devices.count)
            return devices[(NSUInteger)requested_index];
        log_text(m, "metal: requested device index %d out of range (found %lu Metal devices)",
                 requested_index, (unsigned long)devices.count);
        return nil;
    }

    // Auto-select: prefer discrete (!isLowPower && !isHeadless), then !isLowPower,
    // then !isHeadless, then first device, then MTLCreateSystemDefaultDevice().
    for (id<MTLDevice> dev in devices) {
        if (!dev.isLowPower && !dev.isHeadless)
            return dev;
    }
    for (id<MTLDevice> dev in devices) {
        if (!dev.isLowPower)
            return dev;
    }
    for (id<MTLDevice> dev in devices) {
        if (!dev.isHeadless)
            return dev;
    }
    if (devices.count > 0)
        return devices[0];

    return MTLCreateSystemDefaultDevice();
}

void populate_caps(s_gpu_caps *caps, id<MTLDevice> dev, const s_gpu_backend_create_info *info)
{
    memset(caps, 0, sizeof(*caps));
    caps->kind = k_gpu_backend_metal;
    caps->name = "metal";
    caps->api_name = "Metal";
    if ([dev supportsFamily:MTLGPUFamilyMetal3]) {
        caps->api_major = 3;
        caps->api_minor = 0;
    } else {
        caps->api_major = 2;
        caps->api_minor = 0;
    }
    const char *dev_name = dev.name != nil ? dev.name.UTF8String : "Unknown Metal GPU";
    if (dev_name != 0) {
        strncpy(caps->device_name, dev_name, sizeof(caps->device_name) - 1u);
        caps->device_name[sizeof(caps->device_name) - 1u] = '\0';
    }
    caps->shader_module_format = SHADER_PACK_MODULE_FORMAT_MSL;
    caps->pipeline_cache_file = "pipeline_cache_metal.bin";
    uint32_t frames = info != 0 ? info->frames_in_flight : 0u;
    if (frames == 0u)
        frames = 2u;
    if (frames > GPU_FRAMES_MAX)
        frames = GPU_FRAMES_MAX;
    caps->frames_in_flight = frames;

    // macOS Metal constant buffer bind offsets require 256-byte alignment.
    caps->uniform_offset_alignment = 256u;
    caps->depth_stencil_format = k_gpu_format_d32_sfloat_s8_uint;

    const char *mtl_debug = getenv("MTL_DEBUG_LAYER");
    const bool env_validation = (mtl_debug != 0 && mtl_debug[0] != '\0' && mtl_debug[0] != '0');
    caps->validation = ((info != 0 && info->validation != 0) || env_validation) ? 1u : 0u;
    caps->checkpoints = 0u;

    // Phase 3 bring-up uses explicit vertex/export bindings via cmd_xenos_bind_memory.
    caps->buffer_device_address = 0u;
    caps->vertex_id_excludes_base_vertex = 0u; // Metal [[vertex_id]] includes baseVertex
    caps->point_sprites = 1u;                  // Metal supports [[point_size]]
    caps->triangle_fans = 0u;                  // Metal has no triangle fan primitive
    caps->clip_distance = 1u;                  // Metal supports [[clip_distance]]
    caps->geometry = 0u;                       // Metal has no geometry shaders
    caps->tessellation = 0u;                   // Phase 3A VS grid; Phase 4 enables hardware patches
    caps->full_draw_index = 1u;
    caps->sampler_mirror_clamp_to_edge = [dev supportsFamily:MTLGPUFamilyMac2] ? 1u : 0u;
    caps->pipeline_library = 0u;
    caps->pipeline_library_fast_link = 0u;

    caps->max_stage_samplers = (dev.argumentBuffersSupport >= MTLArgumentBuffersTier2) ? 2048u : 16u;
    caps->max_stage_sampled_images = 128u;
    caps->max_stage_uniform_buffers = 31u;
    caps->max_dynamic_uniform_buffers = 14u;
    caps->max_bind_groups = 2u;
}

// ---- minimal scaffold ops (completed in next commit) ----

void op_destroy(s_gpu_backend *gpu)
{
    if (gpu == 0)
        return;
    s_metal_gpu *self = (s_metal_gpu *)gpu;
    delete self->m;
    free(self);
}

s_gpu_backend_ops make_scaffold_ops()
{
    s_gpu_backend_ops ops = {};
    ops.destroy = op_destroy;
    return ops;
}

const s_gpu_backend_ops k_ops = make_scaffold_ops();

} // namespace

extern "C" {

gpu_result metal_gpu_backend_create(const struct s_gpu_backend_create_info *info, s_gpu_backend **out_backend)
{
    if (out_backend == 0)
        return k_gpu_error;
    *out_backend = 0;

    @autoreleasepool {
        s_metal_gpu *self = (s_metal_gpu *)calloc(1, sizeof(s_metal_gpu));
        if (self == 0)
            return k_gpu_out_of_memory;

        s_metal_state *m = new (std::nothrow) s_metal_state{};
        if (m == 0) {
            free(self);
            return k_gpu_out_of_memory;
        }
        m->log = (info != 0 && info->log != 0) ? info->log : default_log;
        m->log_context = (info != 0 && info->log != 0) ? info->log_context : 0;
        m->stats.gpu_frame_ms = -1.0f;

        id<MTLDevice> dev = select_metal_device(m, info);
        if (dev == nil) {
            log_text(m, "metal: failed to find a Metal GPU device");
            delete m;
            free(self);
            return k_gpu_unsupported;
        }
        m->device = dev;

        self->m = m;
        self->base.ops = &k_ops;
        self->base.frame_index_ptr = &m->frame_index;
        self->base.rendering_ptr = &m->rendering;
        self->base.rendering_width_ptr = &m->rendering_width;
        self->base.rendering_height_ptr = &m->rendering_height;

        populate_caps(&self->base.caps, dev, info);

        log_text(m, "metal: %s (Metal %u.%u, %s, argbuf tier %u, BC=%u, D24S8=%u)",
                 self->base.caps.device_name,
                 self->base.caps.api_major,
                 self->base.caps.api_minor,
                 dev.isLowPower ? "low-power" : "discrete",
                 (unsigned)dev.argumentBuffersSupport + 1u,
                 (unsigned)dev.supportsBCTextureCompression,
                 (unsigned)dev.isDepth24Stencil8PixelFormatSupported);

        *out_backend = &self->base;
        return k_gpu_ok;
    }
}

void metal_gpu_backend_destroy(s_gpu_backend *gpu)
{
    op_destroy(gpu);
}

uint32_t metal_pixel_format_from_gpu(const s_gpu_backend *gpu, uint32_t format)
{
    id<MTLDevice> dev = (gpu != 0 && mtl(gpu) != 0) ? mtl(gpu)->device : nil;
    return (uint32_t)resolve_pixel_format(dev, format);
}

} // extern "C"
