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

// opaque seam handle types (defined cleanly in the Metal backend)
struct s_gpu_buffer {
    id<MTLBuffer> buffer;
    void *mapped;
    uint32_t size;
    uint32_t usage;
    uint32_t memory_usage;
    MTLResourceOptions resource_options;
};

struct s_gpu_image {
    id<MTLTexture> texture;
    id<MTLTexture> view;
    id<MTLTexture> sampled_view;
    id<MTLTexture> array_view;
    id<MTLTexture> swizzled_view;
    uint32_t swizzled_swizzle;
    s_gpu_image_desc desc;
    MTLPixelFormat pixel_format;
};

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

bool format_is_depth_stencil(uint32_t format)
{
    return format == k_gpu_format_d24_unorm_s8_uint || format == k_gpu_format_d32_sfloat_s8_uint;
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

MTLTextureSwizzle mtl_swizzle_component(uint32_t comp, MTLTextureSwizzle identity_val)
{
    switch (comp) {
    case k_gpu_swizzle_identity: return identity_val;
    case k_gpu_swizzle_zero: return MTLTextureSwizzleZero;
    case k_gpu_swizzle_one: return MTLTextureSwizzleOne;
    case k_gpu_swizzle_r: return MTLTextureSwizzleRed;
    case k_gpu_swizzle_g: return MTLTextureSwizzleGreen;
    case k_gpu_swizzle_b: return MTLTextureSwizzleBlue;
    case k_gpu_swizzle_a: return MTLTextureSwizzleAlpha;
    default: return identity_val;
    }
}

MTLTextureSwizzleChannels mtl_swizzle_channels(uint32_t swizzle)
{
    if (swizzle == 0u)
        return MTLTextureSwizzleChannelsDefault;
    return MTLTextureSwizzleChannelsMake(
        mtl_swizzle_component((swizzle >> 0u) & 0xffu, MTLTextureSwizzleRed),
        mtl_swizzle_component((swizzle >> 8u) & 0xffu, MTLTextureSwizzleGreen),
        mtl_swizzle_component((swizzle >> 16u) & 0xffu, MTLTextureSwizzleBlue),
        mtl_swizzle_component((swizzle >> 24u) & 0xffu, MTLTextureSwizzleAlpha));
}

NSUInteger image_slice_count(const s_gpu_image *image)
{
    if (image->desc.view_type == k_gpu_view_cube)
        return image->desc.array_layers >= 6u ? (NSUInteger)image->desc.array_layers : 6u;
    if (image->desc.view_type == k_gpu_view_3d)
        return 1u;
    return image->desc.array_layers > 0u ? (NSUInteger)image->desc.array_layers : 1u;
}

// ---- backend state ----

struct s_metal_state {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    gpu_log_function log;
    void *log_context;
    gpu_checkpoint_describe_function checkpoint_describe;
    void *checkpoint_context;
    uint32_t frame_index;
    uint32_t view_epoch;
    uint32_t rendering;
    uint32_t rendering_width;
    uint32_t rendering_height;
    uint32_t occlusion_active;
    uint32_t pipelines_created;
    s_gpu_stats stats;
};

struct s_metal_gpu {
    s_gpu_backend base; // must remain first and standard-layout
    s_metal_state *m;
};

s_metal_state *mtl(s_gpu_backend *gpu) { return ((s_metal_gpu *)gpu)->m; }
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

// ---- backend operations ----

void op_destroy(s_gpu_backend *gpu)
{
    if (gpu == 0)
        return;
    s_metal_gpu *self = (s_metal_gpu *)gpu;
    delete self->m;
    free(self);
}

gpu_result op_wait_idle(s_gpu_backend *gpu)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->queue == nil)
        return k_gpu_error;
    @autoreleasepool {
        id<MTLCommandBuffer> cb = [m->queue commandBuffer];
        if (cb == nil)
            return k_gpu_error;
        [cb commit];
        [cb waitUntilCompleted];
        return cb.error != nil ? k_gpu_error : k_gpu_ok;
    }
}

gpu_result op_get_pipeline_cache(s_gpu_backend *gpu, void *data, size_t *size)
{
    // TODO(phase3): export MTLBinaryArchive bytes when pipeline archive support is wired.
    if (size != 0)
        *size = 0;
    return k_gpu_unsupported;
}

uint32_t op_pipelines_created(const s_gpu_backend *gpu)
{
    const s_metal_state *m = mtl(gpu);
    return m != 0 ? m->pipelines_created : 0u;
}

uint32_t op_frame_index(const s_gpu_backend *gpu)
{
    const s_metal_state *m = mtl(gpu);
    return m != 0 ? m->frame_index : 0u;
}

uint32_t op_view_epoch(const s_gpu_backend *gpu)
{
    const s_metal_state *m = mtl(gpu);
    return m != 0 ? m->view_epoch : 0u;
}

void op_get_stats(const s_gpu_backend *gpu, struct s_gpu_stats *out)
{
    if (out == 0)
        return;
    const s_metal_state *m = mtl(gpu);
    if (m != 0)
        *out = m->stats;
    else
        memset(out, 0, sizeof(*out));
}

int op_rendering(const s_gpu_backend *gpu, uint32_t *out_width, uint32_t *out_height)
{
    const s_metal_state *m = mtl(gpu);
    if (m == 0)
        return 0;
    if (out_width != 0)
        *out_width = m->rendering_width;
    if (out_height != 0)
        *out_height = m->rendering_height;
    return m->rendering != 0 ? 1 : 0;
}

int op_occlusion_active(const s_gpu_backend *gpu)
{
    const s_metal_state *m = mtl(gpu);
    return (m != 0 && m->occlusion_active != 0) ? 1 : 0;
}

void op_set_checkpoint_describe(s_gpu_backend *gpu, gpu_checkpoint_describe_function describe, void *context)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0)
        return;
    m->checkpoint_describe = describe;
    m->checkpoint_context = context;
}

uint32_t op_format_storage(s_gpu_backend *gpu, uint32_t format)
{
    const s_metal_state *m = mtl(gpu);
    if (m == 0 || m->device == nil)
        return 0u;
    if (format_is_bc(format) || format_is_depth_stencil(format))
        return 0u;
    switch (format) {
    case k_gpu_format_r8g8b8a8_unorm:
    case k_gpu_format_r8g8b8a8_snorm:
    case k_gpu_format_r8g8b8a8_uint:
    case k_gpu_format_r8g8b8a8_sint:
    case k_gpu_format_a2b10g10r10_unorm:
    case k_gpu_format_a2b10g10r10_uint:
    case k_gpu_format_r16g16_unorm:
    case k_gpu_format_r16g16_snorm:
    case k_gpu_format_r16g16_uint:
    case k_gpu_format_r16g16_sint:
    case k_gpu_format_r16g16_sfloat:
    case k_gpu_format_r16g16b16a16_unorm:
    case k_gpu_format_r16g16b16a16_snorm:
    case k_gpu_format_r16g16b16a16_uint:
    case k_gpu_format_r16g16b16a16_sint:
    case k_gpu_format_r16g16b16a16_sfloat:
    case k_gpu_format_r32_uint:
    case k_gpu_format_r32_sint:
    case k_gpu_format_r32_sfloat:
    case k_gpu_format_r32g32_uint:
    case k_gpu_format_r32g32_sint:
    case k_gpu_format_r32g32_sfloat:
    case k_gpu_format_r32g32b32a32_uint:
    case k_gpu_format_r32g32b32a32_sint:
    case k_gpu_format_r32g32b32a32_sfloat:
    case k_gpu_format_r8_unorm:
    case k_gpu_format_r8_snorm:
    case k_gpu_format_r8g8_unorm:
    case k_gpu_format_r8g8_snorm:
    case k_gpu_format_r16_unorm:
    case k_gpu_format_r16_snorm:
    case k_gpu_format_r16_sfloat:
        return 1u;
    case k_gpu_format_b8g8r8a8_unorm:
        return m->device.readWriteTextureSupport >= MTLReadWriteTextureTier2 ? 1u : 0u;
    default:
        return 0u;
    }
}

uint32_t op_format_blendable_filterable(s_gpu_backend *gpu, uint32_t format)
{
    const s_metal_state *m = mtl(gpu);
    if (m == 0 || m->device == nil)
        return 0u;
    switch (format) {
    case k_gpu_format_r8g8b8a8_unorm:
    case k_gpu_format_r8g8b8a8_snorm:
    case k_gpu_format_r8g8b8a8_srgb:
    case k_gpu_format_b8g8r8a8_unorm:
    case k_gpu_format_b8g8r8a8_srgb:
    case k_gpu_format_a2b10g10r10_unorm:
    case k_gpu_format_r16g16_unorm:
    case k_gpu_format_r16g16_snorm:
    case k_gpu_format_r16g16_sfloat:
    case k_gpu_format_r16g16b16a16_unorm:
    case k_gpu_format_r16g16b16a16_snorm:
    case k_gpu_format_r16g16b16a16_sfloat:
    case k_gpu_format_r8_unorm:
    case k_gpu_format_r8_snorm:
    case k_gpu_format_r8g8_unorm:
    case k_gpu_format_r8g8_snorm:
    case k_gpu_format_r16_unorm:
    case k_gpu_format_r16_snorm:
    case k_gpu_format_r16_sfloat:
        return 1u;
    case k_gpu_format_r32_sfloat:
    case k_gpu_format_r32g32_sfloat:
    case k_gpu_format_r32g32b32a32_sfloat:
        return m->device.supports32BitFloatFiltering ? 1u : 0u;
    default:
        return 0u;
    }
}

// ---- buffers ----

s_gpu_buffer *op_buffer_create(s_gpu_backend *gpu, uint32_t size, uint32_t usage, uint32_t memory_usage)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->device == nil)
        return 0;

    @autoreleasepool {
        const NSUInteger alloc_size = size > 0u ? (NSUInteger)size : 4u;
        MTLResourceOptions options = MTLResourceStorageModePrivate;
        if (memory_usage == k_gpu_memory_upload || memory_usage == k_gpu_memory_readback)
            options = MTLResourceStorageModeShared;

        id<MTLBuffer> mtl_buf = [m->device newBufferWithLength:alloc_size options:options];
        if (mtl_buf == nil) {
            log_text(m, "metal: newBufferWithLength(%lu, opts=0x%lx) failed",
                     (unsigned long)alloc_size, (unsigned long)options);
            return 0;
        }

        s_gpu_buffer *buf = new (std::nothrow) s_gpu_buffer{};
        if (buf == 0)
            return 0;

        buf->buffer = mtl_buf;
        buf->size = size;
        buf->usage = usage;
        buf->memory_usage = memory_usage;
        buf->resource_options = options;
        buf->mapped = (memory_usage != k_gpu_memory_gpu) ? mtl_buf.contents : 0;
        m->stats.memory_allocations++;
        return buf;
    }
}

void op_buffer_destroy(s_gpu_backend *gpu, s_gpu_buffer *buffer)
{
    (void)gpu;
    if (buffer == 0)
        return;
    buffer->mapped = 0;
    buffer->buffer = nil;
    delete buffer;
}

void op_buffer_retire(s_gpu_backend *gpu, s_gpu_buffer *buffer)
{
    // TODO(phase3): defer destruction until in-flight command buffers finish.
    op_buffer_destroy(gpu, buffer);
}

void *op_buffer_mapped(const s_gpu_backend *gpu, const s_gpu_buffer *buffer)
{
    (void)gpu;
    return buffer != 0 ? buffer->mapped : 0;
}

void op_buffer_invalidate(s_gpu_backend *gpu, s_gpu_buffer *buffer)
{
    // MTLResourceStorageModeShared is CPU/GPU coherent after command buffer completion.
    (void)gpu;
    (void)buffer;
}

gpu_result op_buffer_download(s_gpu_backend *gpu, s_gpu_buffer *buffer, uint32_t offset, void *data, uint32_t size)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || buffer == 0 || buffer->buffer == nil)
        return k_gpu_error;
    if (offset > buffer->size || size > buffer->size - offset)
        return k_gpu_error;
    if (size == 0u)
        return k_gpu_ok;
    if (data == 0)
        return k_gpu_error;

    if (buffer->mapped != 0) {
        memcpy(data, (const uint8_t *)buffer->mapped + offset, size);
        return k_gpu_ok;
    }

    @autoreleasepool {
        id<MTLBuffer> staging = [m->device newBufferWithLength:size options:MTLResourceStorageModeShared];
        if (staging == nil)
            return k_gpu_out_of_memory;
        id<MTLCommandBuffer> cb = [m->queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
        if (cb == nil || blit == nil)
            return k_gpu_error;
        [blit copyFromBuffer:buffer->buffer sourceOffset:offset toBuffer:staging destinationOffset:0 size:size];
        [blit endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        m->stats.immediate_submits++;
        if (cb.error != nil)
            return k_gpu_error;
        memcpy(data, staging.contents, size);
        return k_gpu_ok;
    }
}

gpu_result op_buffer_upload(s_gpu_backend *gpu, s_gpu_buffer *buffer, uint32_t offset, const void *data, uint32_t size)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || buffer == 0 || buffer->buffer == nil)
        return k_gpu_error;
    if (offset > buffer->size || size > buffer->size - offset)
        return k_gpu_error;
    if (size == 0u)
        return k_gpu_ok;
    if (data == 0)
        return k_gpu_error;

    if (buffer->mapped != 0) {
        memcpy((uint8_t *)buffer->mapped + offset, data, size);
        return k_gpu_ok;
    }

    @autoreleasepool {
        id<MTLBuffer> staging = [m->device newBufferWithBytes:data length:size options:MTLResourceStorageModeShared];
        if (staging == nil)
            return k_gpu_out_of_memory;
        id<MTLCommandBuffer> cb = [m->queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
        if (cb == nil || blit == nil)
            return k_gpu_error;
        [blit copyFromBuffer:staging sourceOffset:0 toBuffer:buffer->buffer destinationOffset:offset size:size];
        [blit endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        m->stats.immediate_submits++;
        return cb.error != nil ? k_gpu_error : k_gpu_ok;
    }
}

void op_buffer_device_address(const s_gpu_backend *gpu, const s_gpu_buffer *buffer, uint32_t *out_lo, uint32_t *out_hi)
{
    (void)gpu;
    (void)buffer;
    if (out_lo != 0)
        *out_lo = 0u;
    if (out_hi != 0)
        *out_hi = 0u;
}

// ---- images, samplers ----

s_gpu_image *op_image_create(s_gpu_backend *gpu, const struct s_gpu_image_desc *desc)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->device == nil || desc == 0)
        return 0;
    if (desc->width == 0u || desc->height == 0u)
        return 0;

    @autoreleasepool {
        const MTLPixelFormat mtl_fmt = resolve_pixel_format(m->device, desc->format);
        if (mtl_fmt == MTLPixelFormatInvalid) {
            log_text(m, "metal: unsupported image format %u", desc->format);
            return 0;
        }

        s_gpu_image_desc norm = *desc;
        if (norm.view_type == k_gpu_view_none)
            norm.view_type = k_gpu_view_2d;
        if (norm.depth == 0u)
            norm.depth = 1u;
        if (norm.mip_levels == 0u)
            norm.mip_levels = 1u;
        if (norm.view_type == k_gpu_view_cube && norm.array_layers == 0u)
            norm.array_layers = 6u;
        else if (norm.array_layers == 0u)
            norm.array_layers = 1u;
        if (norm.usage == 0u)
            norm.usage = k_gpu_image_sampled | k_gpu_image_transfer_dst;

        MTLTextureDescriptor *td = [[MTLTextureDescriptor alloc] init];
        td.pixelFormat = mtl_fmt;
        td.width = norm.width;
        td.height = norm.height;
        td.mipmapLevelCount = norm.mip_levels;
        td.storageMode = MTLStorageModePrivate;

        if (norm.view_type == k_gpu_view_3d) {
            td.textureType = MTLTextureType3D;
            td.depth = norm.depth;
            td.arrayLength = 1;
        } else if (norm.view_type == k_gpu_view_cube) {
            if (norm.array_layers > 6u) {
                td.textureType = MTLTextureTypeCubeArray;
                td.arrayLength = norm.array_layers / 6u;
            } else {
                td.textureType = MTLTextureTypeCube;
                td.arrayLength = 1;
            }
            td.depth = 1;
        } else if (norm.view_type == k_gpu_view_2d_array || norm.array_layers > 1u) {
            td.textureType = MTLTextureType2DArray;
            td.depth = 1;
            td.arrayLength = norm.array_layers;
        } else {
            td.textureType = MTLTextureType2D;
            td.depth = 1;
            td.arrayLength = 1;
        }

        MTLTextureUsage mtl_usage = MTLTextureUsageUnknown;
        if ((norm.usage & k_gpu_image_sampled) != 0u)
            mtl_usage |= MTLTextureUsageShaderRead;
        if ((norm.usage & k_gpu_image_storage) != 0u)
            mtl_usage |= MTLTextureUsageShaderWrite | MTLTextureUsageShaderRead;
        if ((norm.usage & (k_gpu_image_color_attachment | k_gpu_image_depth_stencil_attachment)) != 0u)
            mtl_usage |= MTLTextureUsageRenderTarget;
        if ((norm.usage & (k_gpu_image_sampled | k_gpu_image_storage)) != 0u || norm.swizzle != 0u)
            mtl_usage |= MTLTextureUsagePixelFormatView;
        td.usage = mtl_usage;

        id<MTLTexture> tex = [m->device newTextureWithDescriptor:td];
        if (tex == nil) {
            log_text(m, "metal: newTextureWithDescriptor(%ux%u, fmt=%u) failed",
                     norm.width, norm.height, (unsigned)mtl_fmt);
            return 0;
        }

        s_gpu_image *img = new (std::nothrow) s_gpu_image{};
        if (img == 0)
            return 0;

        img->texture = tex;
        img->desc = norm;
        img->pixel_format = mtl_fmt;

        const NSUInteger slices = image_slice_count(img);
        if (norm.swizzle != 0u) {
            img->view = [tex newTextureViewWithPixelFormat:mtl_fmt
                                               textureType:tex.textureType
                                                    levels:NSMakeRange(0, norm.mip_levels)
                                                    slices:NSMakeRange(0, slices)
                                                   swizzle:mtl_swizzle_channels(norm.swizzle)];
            if (img->view == nil)
                img->view = tex;
        } else {
            img->view = [tex newTextureViewWithPixelFormat:mtl_fmt];
            if (img->view == nil)
                img->view = tex;
        }

        if (format_is_depth_stencil(norm.format) && (mtl_usage & MTLTextureUsageShaderRead) != 0u) {
            MTLTextureSwizzleChannels depth_swizzle = MTLTextureSwizzleChannelsMake(
                MTLTextureSwizzleRed, MTLTextureSwizzleRed, MTLTextureSwizzleRed, MTLTextureSwizzleRed);
            img->sampled_view = [tex newTextureViewWithPixelFormat:mtl_fmt
                                                       textureType:tex.textureType
                                                            levels:NSMakeRange(0, norm.mip_levels)
                                                            slices:NSMakeRange(0, slices)
                                                           swizzle:depth_swizzle];
        }
        if (img->sampled_view == nil)
            img->sampled_view = img->view;

        m->stats.memory_allocations++;
        return img;
    }
}

void op_image_destroy(s_gpu_backend *gpu, s_gpu_image *image)
{
    (void)gpu;
    if (image == 0)
        return;
    image->swizzled_view = nil;
    image->array_view = nil;
    image->sampled_view = nil;
    image->view = nil;
    image->texture = nil;
    delete image;
}

void op_image_retire(s_gpu_backend *gpu, s_gpu_image *image)
{
    // TODO(phase3): defer destruction until in-flight command buffers finish.
    op_image_destroy(gpu, image);
}

void op_image_get_desc(const s_gpu_backend *gpu, const s_gpu_image *image, struct s_gpu_image_desc *out)
{
    (void)gpu;
    if (image != 0 && out != 0)
        *out = image->desc;
}

gpu_view op_image_view(const s_gpu_backend *gpu, const s_gpu_image *image)
{
    (void)gpu;
    if (image == 0 || image->view == nil)
        return GPU_NULL_HANDLE;
    return (gpu_view)(__bridge void *)image->view;
}

gpu_view op_image_sampled_view(const s_gpu_backend *gpu, const s_gpu_image *image)
{
    (void)gpu;
    if (image == 0 || image->sampled_view == nil)
        return GPU_NULL_HANDLE;
    return (gpu_view)(__bridge void *)image->sampled_view;
}

gpu_view op_image_array_view(s_gpu_backend *gpu, s_gpu_image *image)
{
    (void)gpu;
    if (image == 0 || image->texture == nil)
        return GPU_NULL_HANDLE;
    if (image->array_view == nil) {
        @autoreleasepool {
            if (image->texture.textureType == MTLTextureType2DArray) {
                image->array_view = image->view;
            } else if (image->texture.textureType == MTLTextureType2D) {
                image->array_view = [image->texture newTextureViewWithPixelFormat:image->pixel_format
                                                                     textureType:MTLTextureType2DArray
                                                                          levels:NSMakeRange(0, image->desc.mip_levels)
                                                                          slices:NSMakeRange(0, 1)
                                                                         swizzle:mtl_swizzle_channels(image->desc.swizzle)];
            }
        }
    }
    return image->array_view != nil ? (gpu_view)(__bridge void *)image->array_view : GPU_NULL_HANDLE;
}

gpu_view op_image_swizzled_view(s_gpu_backend *gpu, s_gpu_image *image, uint32_t swizzle)
{
    const s_metal_state *m = mtl(gpu);
    if (image == 0 || image->texture == nil)
        return GPU_NULL_HANDLE;
    if (swizzle == image->desc.swizzle)
        return op_image_view(gpu, image);
    if (image->swizzled_view != nil) {
        if (image->swizzled_swizzle == swizzle)
            return (gpu_view)(__bridge void *)image->swizzled_view;
        log_text(m, "metal: image already has a swizzled view (0x%08x); refusing 0x%08x",
                 image->swizzled_swizzle, swizzle);
        return GPU_NULL_HANDLE;
    }
    @autoreleasepool {
        image->swizzled_view = [image->texture newTextureViewWithPixelFormat:image->pixel_format
                                                                textureType:image->texture.textureType
                                                                     levels:NSMakeRange(0, image->desc.mip_levels)
                                                                     slices:NSMakeRange(0, image_slice_count(image))
                                                                    swizzle:mtl_swizzle_channels(swizzle)];
        if (image->swizzled_view == nil)
            return GPU_NULL_HANDLE;
        image->swizzled_swizzle = swizzle;
        return (gpu_view)(__bridge void *)image->swizzled_view;
    }
}

gpu_result op_image_upload(s_gpu_backend *gpu, s_gpu_image *image, const struct s_gpu_image_region *regions,
                           uint32_t region_count, const void *data, uint32_t size)
{
    // TODO(phase3): staging buffer + MTLBlitCommandEncoder copyFromBuffer:toTexture:.
    (void)gpu;
    (void)image;
    (void)regions;
    (void)region_count;
    (void)data;
    (void)size;
    return k_gpu_unsupported;
}

gpu_sampler op_sampler_create(s_gpu_backend *gpu, const struct s_gpu_sampler_desc *desc)
{
    // TODO(phase3): MTLSamplerDescriptor -> newSamplerStateWithDescriptor:.
    (void)gpu;
    (void)desc;
    return GPU_NULL_HANDLE;
}

void op_sampler_destroy(s_gpu_backend *gpu, gpu_sampler sampler)
{
    // TODO(phase3): release MTLSamplerState.
    (void)gpu;
    (void)sampler;
}

// ---- shader pack modules and pipelines (TODO(phase3)) ----

gpu_shader op_pack_shader_module(s_gpu_backend *gpu, struct s_shader_pack *pack, uint32_t module_index,
                                 const char **out_entry_point)
{
    // TODO(phase3): load MSL / MTLLibrary from shader pack.
    (void)gpu;
    (void)pack;
    (void)module_index;
    if (out_entry_point != 0)
        *out_entry_point = 0;
    return GPU_NULL_HANDLE;
}

gpu_shader op_pack_xenos_module(s_gpu_backend *gpu, struct s_shader_pack *pack, uint32_t module_index)
{
    // TODO(phase3): compile Xenos MSL module into id<MTLLibrary>.
    (void)gpu;
    (void)pack;
    (void)module_index;
    return GPU_NULL_HANDLE;
}

void op_pack_release(s_gpu_backend *gpu)
{
    // TODO(phase3): release cached MTLLibrary shader modules.
    (void)gpu;
}

s_gpu_pipeline *op_pack_graphics_pipeline(s_gpu_backend *gpu, struct s_shader_pack *pack, uint32_t vertex_shader,
                                          uint32_t pixel_shader, const struct s_xenos_vertex_declaration *declaration,
                                          const struct s_gpu_graphics_state *state)
{
    // TODO(phase3): create MTLRenderPipelineState from pack modules.
    (void)gpu;
    (void)pack;
    (void)vertex_shader;
    (void)pixel_shader;
    (void)declaration;
    (void)state;
    return 0;
}

s_gpu_pipeline *op_pack_compute_pipeline(s_gpu_backend *gpu, struct s_shader_pack *pack, uint32_t compute_shader)
{
    // TODO(phase3): create MTLComputePipelineState from pack module.
    (void)gpu;
    (void)pack;
    (void)compute_shader;
    return 0;
}

int op_xenos_layout(s_gpu_backend *gpu, struct s_shader_pack *pack, struct s_gpu_xenos_layout *out)
{
    // TODO(phase3): build universal Xenos Metal bind layouts.
    (void)gpu;
    (void)pack;
    if (out != 0)
        memset(out, 0, sizeof(*out));
    return 0;
}

s_gpu_pipeline *op_graphics_pipeline_create_stages(s_gpu_backend *gpu, const struct s_gpu_shader_stage *stages,
                                                   uint32_t stage_count, gpu_pipeline_layout layout,
                                                   const struct s_gpu_graphics_state *state,
                                                   uint32_t patch_control_points)
{
    // TODO(phase3): create MTLRenderPipelineState + MTLDepthStencilState.
    (void)gpu;
    (void)stages;
    (void)stage_count;
    (void)layout;
    (void)state;
    (void)patch_control_points;
    return 0;
}

gpu_pipeline_handle op_compute_pipeline_create_handle(s_gpu_backend *gpu, gpu_shader module, const char *entry,
                                                      gpu_pipeline_layout layout)
{
    // TODO(phase3): create MTLComputePipelineState handle.
    (void)gpu;
    (void)module;
    (void)entry;
    (void)layout;
    return GPU_NULL_HANDLE;
}

s_gpu_pipeline *op_pipeline_adopt(s_gpu_backend *gpu, gpu_pipeline_handle handle, gpu_pipeline_layout layout,
                                  uint32_t bind_point)
{
    // TODO(phase3): wrap pipeline handle in s_gpu_pipeline.
    (void)gpu;
    (void)handle;
    (void)layout;
    (void)bind_point;
    return 0;
}

void op_pipeline_destroy(s_gpu_backend *gpu, s_gpu_pipeline *pipeline)
{
    // TODO(phase3): destroy s_gpu_pipeline.
    (void)gpu;
    (void)pipeline;
}

gpu_bind_layout op_pipeline_bind_layout(const s_gpu_backend *gpu, const s_gpu_pipeline *pipeline, uint32_t set)
{
    // TODO(phase3): return pipeline bind layout for set.
    (void)gpu;
    (void)pipeline;
    (void)set;
    return GPU_NULL_HANDLE;
}

uint32_t op_pipeline_vertex_streams(const s_gpu_backend *gpu, const s_gpu_pipeline *pipeline)
{
    // TODO(phase3): return vertex stream mask.
    (void)gpu;
    (void)pipeline;
    return 0u;
}

gpu_pipeline_handle op_pipeline_library_vertex_input(s_gpu_backend *gpu, const struct s_gpu_graphics_state *state,
                                                     uint32_t patch_control_points)
{
    (void)gpu;
    (void)state;
    (void)patch_control_points;
    return GPU_NULL_HANDLE;
}

gpu_pipeline_handle op_pipeline_library_pre_rasterization(s_gpu_backend *gpu, const struct s_gpu_shader_stage *stages,
                                                          uint32_t stage_count, gpu_pipeline_layout layout,
                                                          const struct s_gpu_graphics_state *state,
                                                          uint32_t patch_control_points)
{
    (void)gpu;
    (void)stages;
    (void)stage_count;
    (void)layout;
    (void)state;
    (void)patch_control_points;
    return GPU_NULL_HANDLE;
}

gpu_pipeline_handle op_pipeline_library_fragment_shader(s_gpu_backend *gpu, gpu_shader fragment,
                                                        gpu_pipeline_layout layout, uint32_t alpha_test_enable)
{
    (void)gpu;
    (void)fragment;
    (void)layout;
    (void)alpha_test_enable;
    return GPU_NULL_HANDLE;
}

gpu_pipeline_handle op_pipeline_library_fragment_output(s_gpu_backend *gpu, const struct s_gpu_graphics_state *state)
{
    (void)gpu;
    (void)state;
    return GPU_NULL_HANDLE;
}

void op_pipeline_library_destroy(s_gpu_backend *gpu, gpu_pipeline_handle library)
{
    (void)gpu;
    (void)library;
}

s_gpu_pipeline *op_pipeline_link(s_gpu_backend *gpu, const gpu_pipeline_handle libraries[4], gpu_pipeline_layout layout,
                                 const struct s_gpu_graphics_state *state, uint32_t optimize)
{
    (void)gpu;
    (void)libraries;
    (void)layout;
    (void)state;
    (void)optimize;
    return 0;
}

gpu_pipeline_handle op_pipeline_link_handle(s_gpu_backend *gpu, const gpu_pipeline_handle libraries[4],
                                            gpu_pipeline_layout layout, uint32_t optimize)
{
    (void)gpu;
    (void)libraries;
    (void)layout;
    (void)optimize;
    return GPU_NULL_HANDLE;
}

void op_pipeline_replace(s_gpu_backend *gpu, s_gpu_pipeline *pipeline, gpu_pipeline_handle handle)
{
    (void)gpu;
    (void)pipeline;
    (void)handle;
}

void op_graphics_state_static_key(const s_gpu_backend *gpu, const struct s_gpu_graphics_state *state,
                                  struct s_gpu_graphics_state *out)
{
    (void)gpu;
    if (state != 0 && out != 0)
        *out = *state;
}

// ---- bind groups (TODO(phase3)) ----

gpu_bind_group op_bind_group_allocate(s_gpu_backend *gpu, gpu_bind_layout layout, uint32_t lifetime)
{
    // TODO(phase3): allocate Metal bind group / argument buffer slot.
    (void)gpu;
    (void)layout;
    (void)lifetime;
    return GPU_NULL_HANDLE;
}

void op_bind_group_free(s_gpu_backend *gpu, gpu_bind_group group)
{
    // TODO(phase3)
    (void)gpu;
    (void)group;
}

void op_bind_groups_reset_cached(s_gpu_backend *gpu)
{
    // TODO(phase3)
    (void)gpu;
}

void op_bind_write_buffer(s_gpu_backend *gpu, gpu_bind_group group, uint32_t binding, uint32_t array_element,
                          uint32_t type, s_gpu_buffer *buffer, uint32_t offset, uint32_t range)
{
    // TODO(phase3)
    (void)gpu;
    (void)group;
    (void)binding;
    (void)array_element;
    (void)type;
    (void)buffer;
    (void)offset;
    (void)range;
}

void op_bind_write_image(s_gpu_backend *gpu, gpu_bind_group group, uint32_t binding, uint32_t array_element,
                         uint32_t type, gpu_view view)
{
    // TODO(phase3)
    (void)gpu;
    (void)group;
    (void)binding;
    (void)array_element;
    (void)type;
    (void)view;
}

void op_bind_write_sampler(s_gpu_backend *gpu, gpu_bind_group group, uint32_t binding, uint32_t array_element,
                           gpu_sampler sampler)
{
    // TODO(phase3)
    (void)gpu;
    (void)group;
    (void)binding;
    (void)array_element;
    (void)sampler;
}

void op_bind_write_textures(s_gpu_backend *gpu, gpu_bind_group group, uint32_t count, const uint32_t *binding,
                            const uint64_t *handle, uint32_t first_sampler)
{
    // TODO(phase3)
    (void)gpu;
    (void)group;
    (void)count;
    (void)binding;
    (void)handle;
    (void)first_sampler;
}

// ---- frames (TODO(phase3)) ----

gpu_result op_frame_begin(s_gpu_backend *gpu)
{
    // TODO(phase3): acquire frame slot command buffer and dispatch semaphore.
    (void)gpu;
    return k_gpu_unsupported;
}

gpu_result op_frame_end(s_gpu_backend *gpu, uint32_t wait)
{
    // TODO(phase3): commit frame command buffer.
    (void)gpu;
    (void)wait;
    return k_gpu_unsupported;
}

gpu_result op_frame_wait(s_gpu_backend *gpu, uint32_t slot)
{
    // TODO(phase3): wait on frame slot completion.
    (void)gpu;
    (void)slot;
    return k_gpu_unsupported;
}

// ---- offscreen render targets (TODO(phase3)) ----

s_gpu_render_target *op_render_target_create(s_gpu_backend *gpu, uint32_t width, uint32_t height, uint32_t color_format,
                                             uint32_t flags)
{
    // TODO(phase3)
    (void)gpu;
    (void)width;
    (void)height;
    (void)color_format;
    (void)flags;
    return 0;
}

void op_render_target_destroy(s_gpu_backend *gpu, s_gpu_render_target *target)
{
    // TODO(phase3)
    (void)gpu;
    (void)target;
}

void op_render_target_get_info(const s_gpu_backend *gpu, const s_gpu_render_target *target,
                               struct s_gpu_render_target_info *out)
{
    // TODO(phase3)
    (void)gpu;
    (void)target;
    if (out != 0)
        memset(out, 0, sizeof(*out));
}

s_gpu_image *op_render_target_color_image(s_gpu_backend *gpu, s_gpu_render_target *target)
{
    // TODO(phase3)
    (void)gpu;
    (void)target;
    return 0;
}

const void *op_render_target_read(s_gpu_backend *gpu, s_gpu_render_target *target)
{
    // TODO(phase3)
    (void)gpu;
    (void)target;
    return 0;
}

// ---- commands (TODO(phase3)) ----

void op_cmd_begin_rendering(s_gpu_backend *gpu, s_gpu_image *const *colors, uint32_t color_count, s_gpu_image *depth,
                            const struct s_gpu_clear *clear)
{
    // TODO(phase3)
    (void)gpu;
    (void)colors;
    (void)color_count;
    (void)depth;
    (void)clear;
}

void op_cmd_end_rendering(s_gpu_backend *gpu)
{
    // TODO(phase3)
    (void)gpu;
}

void op_cmd_clear_attachments(s_gpu_backend *gpu, const struct s_gpu_clear *clear, const int32_t *rects,
                              uint32_t rect_count)
{
    // TODO(phase3)
    (void)gpu;
    (void)clear;
    (void)rects;
    (void)rect_count;
}

void op_cmd_copy_image(s_gpu_backend *gpu, s_gpu_image *source, int32_t source_x, int32_t source_y, uint32_t width,
                       uint32_t height, s_gpu_image *destination, uint32_t destination_level,
                       uint32_t destination_layer, int32_t destination_x, int32_t destination_y,
                       uint32_t destination_width, uint32_t destination_height)
{
    // TODO(phase3)
    (void)gpu;
    (void)source;
    (void)source_x;
    (void)source_y;
    (void)width;
    (void)height;
    (void)destination;
    (void)destination_level;
    (void)destination_layer;
    (void)destination_x;
    (void)destination_y;
    (void)destination_width;
    (void)destination_height;
}

void op_cmd_copy_depth(s_gpu_backend *gpu, s_gpu_image *source, int32_t source_x, int32_t source_y, uint32_t width,
                       uint32_t height, s_gpu_image *destination, int32_t destination_x, int32_t destination_y)
{
    // TODO(phase3)
    (void)gpu;
    (void)source;
    (void)source_x;
    (void)source_y;
    (void)width;
    (void)height;
    (void)destination;
    (void)destination_x;
    (void)destination_y;
}

void op_cmd_copy_rects(s_gpu_backend *gpu, s_gpu_image *source, s_gpu_image *destination,
                       const struct s_gpu_copy_rect *rects, uint32_t count)
{
    // TODO(phase3)
    (void)gpu;
    (void)source;
    (void)destination;
    (void)rects;
    (void)count;
}

void op_cmd_set_viewport(s_gpu_backend *gpu, float x, float y, float width, float height, float min_depth,
                         float max_depth)
{
    // TODO(phase3)
    (void)gpu;
    (void)x;
    (void)y;
    (void)width;
    (void)height;
    (void)min_depth;
    (void)max_depth;
}

void op_cmd_set_scissor(s_gpu_backend *gpu, int32_t x, int32_t y, uint32_t width, uint32_t height)
{
    // TODO(phase3)
    (void)gpu;
    (void)x;
    (void)y;
    (void)width;
    (void)height;
}

void op_cmd_bind_pipeline(s_gpu_backend *gpu, const s_gpu_pipeline *pipeline, const struct s_gpu_graphics_state *state)
{
    // TODO(phase3)
    (void)gpu;
    (void)pipeline;
    (void)state;
}

void op_cmd_bind_group(s_gpu_backend *gpu, const s_gpu_pipeline *pipeline, uint32_t set, gpu_bind_group group,
                       uint32_t offset_count, const uint32_t *offsets)
{
    // TODO(phase3)
    (void)gpu;
    (void)pipeline;
    (void)set;
    (void)group;
    (void)offset_count;
    (void)offsets;
}

void op_cmd_bind_group_pair(s_gpu_backend *gpu, const s_gpu_pipeline *pipeline, gpu_bind_group group0,
                            uint32_t offset_count0, const uint32_t *offsets0, gpu_bind_group group1)
{
    // TODO(phase3)
    (void)gpu;
    (void)pipeline;
    (void)group0;
    (void)offset_count0;
    (void)offsets0;
    (void)group1;
}

void op_cmd_bind_vertex_buffer(s_gpu_backend *gpu, uint32_t binding, const s_gpu_buffer *buffer, uint32_t offset,
                               uint32_t stride)
{
    // TODO(phase3)
    (void)gpu;
    (void)binding;
    (void)buffer;
    (void)offset;
    (void)stride;
}

void op_cmd_bind_index_buffer(s_gpu_backend *gpu, const s_gpu_buffer *buffer, uint32_t offset, uint32_t index_type)
{
    // TODO(phase3)
    (void)gpu;
    (void)buffer;
    (void)offset;
    (void)index_type;
}

void op_cmd_xenos_bind_memory(s_gpu_backend *gpu, const s_gpu_pipeline *pipeline, s_gpu_buffer *const *streams,
                              s_gpu_buffer *const *exports)
{
    // TODO(phase3)
    (void)gpu;
    (void)pipeline;
    (void)streams;
    (void)exports;
}

void op_cmd_draw(s_gpu_backend *gpu, uint32_t vertex_count, uint32_t instance_count, uint32_t first_vertex,
                 uint32_t first_instance)
{
    // TODO(phase3)
    (void)gpu;
    (void)vertex_count;
    (void)instance_count;
    (void)first_vertex;
    (void)first_instance;
}

void op_cmd_draw_indexed(s_gpu_backend *gpu, uint32_t index_count, uint32_t instance_count, uint32_t first_index,
                         int32_t vertex_offset, uint32_t first_instance)
{
    // TODO(phase3)
    (void)gpu;
    (void)index_count;
    (void)instance_count;
    (void)first_index;
    (void)vertex_offset;
    (void)first_instance;
}

void op_cmd_dispatch(s_gpu_backend *gpu, uint32_t groups_x, uint32_t groups_y, uint32_t groups_z)
{
    // TODO(phase3)
    (void)gpu;
    (void)groups_x;
    (void)groups_y;
    (void)groups_z;
}

void op_cmd_memory_barrier(s_gpu_backend *gpu)
{
    // TODO(phase3)
    (void)gpu;
}

void op_cmd_copy_buffer(s_gpu_backend *gpu, s_gpu_buffer *source, uint32_t source_offset, s_gpu_buffer *destination,
                        uint32_t destination_offset, uint32_t size)
{
    // TODO(phase3)
    (void)gpu;
    (void)source;
    (void)source_offset;
    (void)destination;
    (void)destination_offset;
    (void)size;
}

void op_cmd_copy_buffer_to_image(s_gpu_backend *gpu, s_gpu_buffer *buffer, uint32_t offset, uint32_t row_length,
                                 s_gpu_image *image, uint32_t width, uint32_t height)
{
    // TODO(phase3)
    (void)gpu;
    (void)buffer;
    (void)offset;
    (void)row_length;
    (void)image;
    (void)width;
    (void)height;
}

void op_cmd_copy_image_to_buffer(s_gpu_backend *gpu, s_gpu_image *image, uint32_t level, uint32_t layer, int32_t x,
                                 int32_t y, uint32_t width, uint32_t height, s_gpu_buffer *buffer, uint32_t offset)
{
    // TODO(phase3)
    (void)gpu;
    (void)image;
    (void)level;
    (void)layer;
    (void)x;
    (void)y;
    (void)width;
    (void)height;
    (void)buffer;
    (void)offset;
}

void op_cmd_readback(s_gpu_backend *gpu, s_gpu_render_target *target)
{
    // TODO(phase3)
    (void)gpu;
    (void)target;
}

void op_cmd_checkpoint(s_gpu_backend *gpu, const void *marker)
{
    // TODO(phase3)
    (void)gpu;
    (void)marker;
}

// ---- compute helper passes (TODO(phase3)) ----

void op_cmd_reinterpret_7e3(s_gpu_backend *gpu, s_gpu_image *source, s_gpu_image *destination)
{
    // TODO(phase3)
    (void)gpu;
    (void)source;
    (void)destination;
}

uint32_t op_cmd_convert_pwl(s_gpu_backend *gpu, s_gpu_image *source, s_gpu_image *destination, uint32_t encode)
{
    // TODO(phase3)
    (void)gpu;
    (void)source;
    (void)destination;
    (void)encode;
    return 0u;
}

uint32_t op_cmd_downscale_image(s_gpu_backend *gpu, s_gpu_image *source, s_gpu_image *destination)
{
    // TODO(phase3)
    (void)gpu;
    (void)source;
    (void)destination;
    return 0u;
}

uint32_t op_cmd_pack_depth_stencil(s_gpu_backend *gpu, s_gpu_image *source, s_gpu_image *destination,
                                   uint32_t float_depth)
{
    // TODO(phase3)
    (void)gpu;
    (void)source;
    (void)destination;
    (void)float_depth;
    return 0u;
}

void op_cmd_apply_display_gamma(s_gpu_backend *gpu, s_gpu_image *source, s_gpu_image *destination, s_gpu_buffer *ramp,
                                uint32_t ramp_offset)
{
    // TODO(phase3)
    (void)gpu;
    (void)source;
    (void)destination;
    (void)ramp;
    (void)ramp_offset;
}

uint32_t op_cmd_scale_image_rect(s_gpu_backend *gpu, s_gpu_image *source, s_gpu_image *destination,
                                 s_gpu_buffer *parameters, uint32_t parameters_offset, uint32_t width, uint32_t height)
{
    // TODO(phase3)
    (void)gpu;
    (void)source;
    (void)destination;
    (void)parameters;
    (void)parameters_offset;
    (void)width;
    (void)height;
    return 0u;
}

// ---- occlusion queries (TODO(phase3)) ----

int op_occlusion_begin(s_gpu_backend *gpu, uint32_t *out_serial, uint32_t *out_record)
{
    // TODO(phase3)
    (void)gpu;
    if (out_serial != 0)
        *out_serial = 0u;
    if (out_record != 0)
        *out_record = 0u;
    return 0;
}

void op_occlusion_end(s_gpu_backend *gpu)
{
    // TODO(phase3)
    (void)gpu;
}

int op_occlusion_result(s_gpu_backend *gpu, uint32_t serial, uint32_t record, uint64_t *out_samples)
{
    // TODO(phase3)
    (void)gpu;
    (void)serial;
    (void)record;
    if (out_samples != 0)
        *out_samples = 0u;
    return 0;
}

// ---- presentation (TODO(phase3)) ----

gpu_result op_surface_create(s_gpu_backend *gpu, uint32_t window_system, void *display, uintptr_t window)
{
    // TODO(phase3): attach CAMetalLayer from SDL3 / NSView.
    (void)gpu;
    (void)window_system;
    (void)display;
    (void)window;
    return k_gpu_unsupported;
}

void op_surface_destroy(s_gpu_backend *gpu)
{
    // TODO(phase3)
    (void)gpu;
}

gpu_result op_swapchain_create(s_gpu_backend *gpu, uint32_t width, uint32_t height, uint32_t vsync)
{
    // TODO(phase3): configure CAMetalLayer drawableSize and displaySyncEnabled.
    (void)gpu;
    (void)width;
    (void)height;
    (void)vsync;
    return k_gpu_unsupported;
}

void op_swapchain_destroy(s_gpu_backend *gpu)
{
    // TODO(phase3)
    (void)gpu;
}

gpu_result op_swapchain_acquire(s_gpu_backend *gpu, uint32_t *out_image_index)
{
    // TODO(phase3): nextDrawable on CAMetalLayer.
    (void)gpu;
    if (out_image_index != 0)
        *out_image_index = 0u;
    return k_gpu_unsupported;
}

void op_cmd_blit_to_swapchain(s_gpu_backend *gpu, s_gpu_render_target *target)
{
    // TODO(phase3)
    (void)gpu;
    (void)target;
}

gpu_result op_swapchain_present(s_gpu_backend *gpu)
{
    // TODO(phase3)
    (void)gpu;
    return k_gpu_unsupported;
}

// ---- operations table ----

const s_gpu_backend_ops k_ops = {
    /* backend */
    op_destroy,
    op_wait_idle,
    op_get_pipeline_cache,
    op_pipelines_created,
    op_frame_index,
    op_view_epoch,
    op_get_stats,
    op_rendering,
    op_occlusion_active,
    op_set_checkpoint_describe,
    op_format_storage,
    op_format_blendable_filterable,

    /* buffers */
    op_buffer_create,
    op_buffer_destroy,
    op_buffer_retire,
    op_buffer_mapped,
    op_buffer_invalidate,
    op_buffer_download,
    op_buffer_upload,
    op_buffer_device_address,

    /* images, samplers */
    op_image_create,
    op_image_destroy,
    op_image_retire,
    op_image_get_desc,
    op_image_view,
    op_image_sampled_view,
    op_image_array_view,
    op_image_swizzled_view,
    op_image_upload,
    op_sampler_create,
    op_sampler_destroy,

    /* shader pack modules and pipelines */
    op_pack_shader_module,
    op_pack_xenos_module,
    op_pack_release,
    op_pack_graphics_pipeline,
    op_pack_compute_pipeline,
    op_xenos_layout,
    op_graphics_pipeline_create_stages,
    op_compute_pipeline_create_handle,
    op_pipeline_adopt,
    op_pipeline_destroy,
    op_pipeline_bind_layout,
    op_pipeline_vertex_streams,
    op_pipeline_library_vertex_input,
    op_pipeline_library_pre_rasterization,
    op_pipeline_library_fragment_shader,
    op_pipeline_library_fragment_output,
    op_pipeline_library_destroy,
    op_pipeline_link,
    op_pipeline_link_handle,
    op_pipeline_replace,
    op_graphics_state_static_key,

    /* bind groups */
    op_bind_group_allocate,
    op_bind_group_free,
    op_bind_groups_reset_cached,
    op_bind_write_buffer,
    op_bind_write_image,
    op_bind_write_sampler,
    op_bind_write_textures,

    /* frames */
    op_frame_begin,
    op_frame_end,
    op_frame_wait,

    /* offscreen render targets */
    op_render_target_create,
    op_render_target_destroy,
    op_render_target_get_info,
    op_render_target_color_image,
    op_render_target_read,

    /* commands */
    op_cmd_begin_rendering,
    op_cmd_end_rendering,
    op_cmd_clear_attachments,
    op_cmd_copy_image,
    op_cmd_copy_depth,
    op_cmd_copy_rects,
    op_cmd_set_viewport,
    op_cmd_set_scissor,
    op_cmd_bind_pipeline,
    op_cmd_bind_group,
    op_cmd_bind_group_pair,
    op_cmd_bind_vertex_buffer,
    op_cmd_bind_index_buffer,
    op_cmd_xenos_bind_memory,
    op_cmd_draw,
    op_cmd_draw_indexed,
    op_cmd_dispatch,
    op_cmd_memory_barrier,
    op_cmd_copy_buffer,
    op_cmd_copy_buffer_to_image,
    op_cmd_copy_image_to_buffer,
    op_cmd_readback,
    op_cmd_checkpoint,

    /* compute helper passes */
    op_cmd_reinterpret_7e3,
    op_cmd_convert_pwl,
    op_cmd_downscale_image,
    op_cmd_pack_depth_stencil,
    op_cmd_apply_display_gamma,
    op_cmd_scale_image_rect,

    /* occlusion queries */
    op_occlusion_begin,
    op_occlusion_end,
    op_occlusion_result,

    /* presentation */
    op_surface_create,
    op_surface_destroy,
    op_swapchain_create,
    op_swapchain_destroy,
    op_swapchain_acquire,
    op_cmd_blit_to_swapchain,
    op_swapchain_present,
};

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

        id<MTLCommandQueue> queue = [dev newCommandQueue];
        if (queue == nil) {
            log_text(m, "metal: failed to create MTLCommandQueue on %s", dev.name.UTF8String);
            delete m;
            free(self);
            return k_gpu_error;
        }
        m->queue = queue;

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
