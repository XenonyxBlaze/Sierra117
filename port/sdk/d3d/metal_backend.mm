// port/sdk/d3d: native Metal 3 backend implementing gpu_backend.h for macOS.

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

#include "metal_backend.h"

#include <limits.h>
#include <math.h>
#include <new>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <vector>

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

enum e_metal_encoder_kind {
    k_encoder_none = 0,
    k_encoder_render = 1,
    k_encoder_compute = 2,
    k_encoder_blit = 3,
};

struct s_metal_frame {
    dispatch_semaphore_t semaphore;
    bool semaphore_acquired;
    id<MTLCommandBuffer> command_buffer;
    id<MTLCommandBuffer> submitted_cb;
    uint32_t serial;
    std::vector<s_gpu_buffer *> retired_buffers;
    std::vector<s_gpu_image *> retired_images;
};

struct s_metal_state {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    gpu_log_function log;
    void *log_context;
    gpu_checkpoint_describe_function checkpoint_describe;
    void *checkpoint_context;
    uint32_t frame_count;
    uint32_t frame_index;
    uint32_t frame_serial;
    uint32_t recording;
    s_metal_frame frames[GPU_FRAMES_MAX];
    id<MTLCommandBuffer> active_cb;
    uint32_t encoder_kind;
    id<MTLRenderCommandEncoder> render_enc;
    id<MTLComputeCommandEncoder> compute_enc;
    id<MTLBlitCommandEncoder> blit_enc;
    uint32_t view_epoch;
    uint32_t rendering;
    uint32_t rendering_width;
    uint32_t rendering_height;
    uint32_t occlusion_active;
    uint32_t pipelines_created;
    s_gpu_stats stats;

    // dynamic render state
    MTLViewport viewport;
    bool has_viewport;
    MTLScissorRect scissor;
    bool has_scissor;
    float blend_constants[4];
    bool has_blend_constants;
    uint32_t stencil_front_ref;
    uint32_t stencil_back_ref;
    bool has_stencil_ref;
    float depth_bias_constant;
    float depth_bias_slope;
    float depth_bias_clamp;
    bool has_depth_bias;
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

void end_active_encoder(s_metal_state *m)
{
    if (m == 0)
        return;
    switch (m->encoder_kind) {
    case k_encoder_render:
        if (m->render_enc != nil)
            [m->render_enc endEncoding];
        m->render_enc = nil;
        break;
    case k_encoder_compute:
        if (m->compute_enc != nil)
            [m->compute_enc endEncoding];
        m->compute_enc = nil;
        break;
    case k_encoder_blit:
        if (m->blit_enc != nil)
            [m->blit_enc endEncoding];
        m->blit_enc = nil;
        break;
    default:
        break;
    }
    m->encoder_kind = k_encoder_none;
}

id<MTLComputeCommandEncoder> ensure_compute_encoder(s_metal_state *m, const char *caller)
{
    if (m == 0 || m->recording == 0 || m->active_cb == nil) {
        log_text(m, "metal: %s called outside frame_begin / frame_end", caller);
        return nil;
    }
    if (m->rendering != 0) {
        log_text(m, "metal: %s called inside render pass", caller);
        return nil;
    }
    if (m->encoder_kind == k_encoder_compute && m->compute_enc != nil)
        return m->compute_enc;
    end_active_encoder(m);
    m->compute_enc = [m->active_cb computeCommandEncoder];
    if (m->compute_enc == nil) {
        log_text(m, "metal: computeCommandEncoder failed in %s", caller);
        return nil;
    }
    m->encoder_kind = k_encoder_compute;
    return m->compute_enc;
}

[[maybe_unused]] id<MTLBlitCommandEncoder> ensure_blit_encoder(s_metal_state *m, const char *caller)
{
    if (m == 0 || m->recording == 0 || m->active_cb == nil) {
        log_text(m, "metal: %s called outside frame_begin / frame_end", caller);
        return nil;
    }
    if (m->rendering != 0) {
        log_text(m, "metal: %s called inside render pass", caller);
        return nil;
    }
    if (m->encoder_kind == k_encoder_blit && m->blit_enc != nil)
        return m->blit_enc;
    end_active_encoder(m);
    m->blit_enc = [m->active_cb blitCommandEncoder];
    if (m->blit_enc == nil) {
        log_text(m, "metal: blitCommandEncoder failed in %s", caller);
        return nil;
    }
    m->encoder_kind = k_encoder_blit;
    return m->blit_enc;
}

void destroy_frame_retired(s_metal_frame &f)
{
    for (s_gpu_buffer *buf : f.retired_buffers) {
        if (buf != 0) {
            buf->mapped = 0;
            buf->buffer = nil;
            delete buf;
        }
    }
    f.retired_buffers.clear();
    for (s_gpu_image *img : f.retired_images) {
        if (img != 0) {
            img->swizzled_view = nil;
            img->array_view = nil;
            img->sampled_view = nil;
            img->view = nil;
            img->texture = nil;
            delete img;
        }
    }
    f.retired_images.clear();
}

void op_destroy(s_gpu_backend *gpu)
{
    if (gpu == 0)
        return;
    s_metal_gpu *self = (s_metal_gpu *)gpu;
    s_metal_state *m = self->m;
    if (m != 0) {
        @autoreleasepool {
            if (m->recording != 0) {
                end_active_encoder(m);
                m->rendering = 0;
                m->rendering_width = 0;
                m->rendering_height = 0;
                s_metal_frame &cur = m->frames[m->frame_index];
                if (m->active_cb != nil) {
                    if (cur.semaphore_acquired && cur.semaphore != nil) {
                        dispatch_semaphore_t sem = cur.semaphore;
                        [m->active_cb addCompletedHandler:^(id<MTLCommandBuffer> cb) {
                            (void)cb;
                            dispatch_semaphore_signal(sem);
                        }];
                    }
                    [m->active_cb commit];
                    [m->active_cb waitUntilCompleted];
                } else if (cur.semaphore_acquired && cur.semaphore != nil) {
                    dispatch_semaphore_signal(cur.semaphore);
                }
                m->active_cb = nil;
                cur.command_buffer = nil;
                m->recording = 0;
            }
            for (uint32_t i = 0; i < m->frame_count; i++) {
                s_metal_frame &f = m->frames[i];
                if (f.submitted_cb != nil) {
                    [f.submitted_cb waitUntilCompleted];
                    f.submitted_cb = nil;
                }
                if (f.semaphore_acquired && f.semaphore != nil) {
                    // Restore semaphore count to initial value (1) before ARC releases it.
                    dispatch_semaphore_wait(f.semaphore, DISPATCH_TIME_FOREVER);
                    dispatch_semaphore_signal(f.semaphore);
                    f.semaphore_acquired = false;
                }
                destroy_frame_retired(f);
                f.semaphore = nil;
            }
        }
        delete m;
    }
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
    s_metal_state *m = mtl(gpu);
    if (buffer == 0)
        return;
    if (m != 0 && m->recording != 0 && m->frame_count > 0u) {
        m->frames[m->frame_index].retired_buffers.push_back(buffer);
        return;
    }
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
    s_metal_state *m = mtl(gpu);
    if (image == 0)
        return;
    if (m != 0 && m->recording != 0 && m->frame_count > 0u) {
        m->frames[m->frame_index].retired_images.push_back(image);
        return;
    }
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

// ---- frames ----

gpu_result op_frame_begin(s_gpu_backend *gpu)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->queue == nil || m->frame_count == 0u)
        return k_gpu_error;
    if (m->recording != 0) {
        log_text(m, "metal: frame_begin called while already recording");
        return k_gpu_error;
    }

    @autoreleasepool {
        if (m->frame_serial > 0u)
            m->frame_index = (m->frame_index + 1u) % m->frame_count;
        s_metal_frame &f = m->frames[m->frame_index];

        dispatch_semaphore_wait(f.semaphore, DISPATCH_TIME_FOREVER);
        f.semaphore_acquired = true;

        destroy_frame_retired(f);
        f.submitted_cb = nil;

        id<MTLCommandBuffer> cb = [m->queue commandBuffer];
        if (cb == nil) {
            log_text(m, "metal: [queue commandBuffer] returned nil");
            dispatch_semaphore_signal(f.semaphore);
            f.semaphore_acquired = false;
            return k_gpu_error;
        }

        f.command_buffer = cb;
        f.serial = ++m->frame_serial;
        m->active_cb = cb;
        m->recording = 1u;
        m->encoder_kind = k_encoder_none;
        m->render_enc = nil;
        m->compute_enc = nil;
        m->blit_enc = nil;
        m->rendering = 0u;
        m->rendering_width = 0u;
        m->rendering_height = 0u;
        return k_gpu_ok;
    }
}

gpu_result op_frame_end(s_gpu_backend *gpu, uint32_t wait)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->recording == 0 || m->active_cb == nil) {
        log_text(m, "metal: frame_end called outside frame_begin / frame_end");
        return k_gpu_error;
    }

    @autoreleasepool {
        end_active_encoder(m);
        m->rendering = 0u;
        m->rendering_width = 0u;
        m->rendering_height = 0u;

        s_metal_frame &f = m->frames[m->frame_index];
        id<MTLCommandBuffer> cb = m->active_cb;
        m->active_cb = nil;
        f.command_buffer = nil;
        m->recording = 0u;

        dispatch_semaphore_t sem = f.semaphore;
        [cb addCompletedHandler:^(id<MTLCommandBuffer> completed) {
            (void)completed;
            dispatch_semaphore_signal(sem);
        }];

        f.submitted_cb = cb;
        [cb commit];
        if (wait != 0u)
            [cb waitUntilCompleted];
        if (cb.error != nil) {
            log_text(m, "metal: command buffer execution failed: %s",
                     cb.error.localizedDescription.UTF8String);
            return k_gpu_error;
        }
        return k_gpu_ok;
    }
}

gpu_result op_frame_wait(s_gpu_backend *gpu, uint32_t slot)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || slot >= m->frame_count)
        return k_gpu_error;
    if (m->recording != 0 && slot == m->frame_index)
        return k_gpu_not_ready;

    @autoreleasepool {
        s_metal_frame &f = m->frames[slot];
        if (f.submitted_cb != nil) {
            [f.submitted_cb waitUntilCompleted];
            if (f.submitted_cb.error != nil) {
                log_text(m, "metal: frame slot %u command buffer error: %s",
                         slot, f.submitted_cb.error.localizedDescription.UTF8String);
                return k_gpu_error;
            }
        }
        return k_gpu_ok;
    }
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

// ---- commands ----

void apply_render_dynamic_state(s_metal_state *m)
{
    if (m == 0 || m->render_enc == nil)
        return;
    if (m->has_viewport)
        [m->render_enc setViewport:m->viewport];
    if (m->has_scissor) {
        MTLScissorRect sr = m->scissor;
        if (m->rendering_width > 0u && m->rendering_height > 0u) {
            if (sr.x >= m->rendering_width)
                sr.x = m->rendering_width - 1u;
            if (sr.y >= m->rendering_height)
                sr.y = m->rendering_height - 1u;
            if (sr.x + sr.width > m->rendering_width)
                sr.width = m->rendering_width - sr.x;
            if (sr.y + sr.height > m->rendering_height)
                sr.height = m->rendering_height - sr.y;
        }
        [m->render_enc setScissorRect:sr];
    }
    if (m->has_blend_constants) {
        [m->render_enc setBlendColorRed:m->blend_constants[0]
                                 green:m->blend_constants[1]
                                  blue:m->blend_constants[2]
                                 alpha:m->blend_constants[3]];
    }
    if (m->has_stencil_ref)
        [m->render_enc setStencilFrontReferenceValue:m->stencil_front_ref backReferenceValue:m->stencil_back_ref];
    if (m->has_depth_bias) {
        [m->render_enc setDepthBias:m->depth_bias_constant
                        slopeScale:m->depth_bias_slope
                             clamp:m->depth_bias_clamp];
    }
}

void op_cmd_begin_rendering(s_gpu_backend *gpu, s_gpu_image *const *colors, uint32_t color_count, s_gpu_image *depth,
                            const struct s_gpu_clear *clear)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->recording == 0 || m->active_cb == nil) {
        log_text(m, "metal: cmd_begin_rendering called outside frame_begin / frame_end");
        return;
    }

    @autoreleasepool {
        if (m->rendering != 0)
            end_active_encoder(m);
        else
            end_active_encoder(m);

        if (color_count > GPU_MAX_COLOR_ATTACHMENTS)
            color_count = GPU_MAX_COLOR_ATTACHMENTS;

        uint32_t width = 0u, height = 0u;
        bool sized = false;
        auto cover = [&](const s_gpu_image *img) {
            if (!sized || img->desc.width < width)
                width = img->desc.width;
            if (!sized || img->desc.height < height)
                height = img->desc.height;
            sized = true;
        };
        if (depth != 0)
            cover(depth);
        for (uint32_t i = 0; i < color_count; i++) {
            if (colors != 0 && colors[i] != 0)
                cover(colors[i]);
        }
        if (!sized || width == 0u || height == 0u) {
            log_text(m, "metal: cmd_begin_rendering without valid attachments");
            return;
        }

        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.renderTargetWidth = width;
        rpd.renderTargetHeight = height;

        const uint32_t flags = clear != 0 ? clear->flags : 0u;
        for (uint32_t i = 0; i < color_count; i++) {
            s_gpu_image *img = (colors != 0) ? colors[i] : 0;
            if (img == 0 || img->texture == nil)
                continue;
            MTLRenderPassColorAttachmentDescriptor *ca = rpd.colorAttachments[i];
            ca.texture = img->texture;
            ca.level = 0;
            ca.slice = 0;
            const bool cleared = (flags & k_gpu_clear_color) != 0u && (clear->color_mask & (1u << i)) != 0u;
            const bool discard = (flags & k_gpu_discard_color) != 0u && (clear->color_mask & (1u << i)) != 0u;
            if (cleared) {
                ca.loadAction = MTLLoadActionClear;
                ca.clearColor = MTLClearColorMake((double)clear->color[0], (double)clear->color[1],
                                                  (double)clear->color[2], (double)clear->color[3]);
            } else if (discard) {
                ca.loadAction = MTLLoadActionDontCare;
            } else {
                ca.loadAction = MTLLoadActionLoad;
            }
            ca.storeAction = MTLStoreActionStore;
        }

        if (depth != 0 && depth->texture != nil) {
            MTLRenderPassDepthAttachmentDescriptor *da = rpd.depthAttachment;
            da.texture = depth->texture;
            da.level = 0;
            da.slice = 0;
            da.loadAction = (flags & k_gpu_clear_depth) != 0u ? MTLLoadActionClear : MTLLoadActionLoad;
            da.storeAction = MTLStoreActionStore;
            da.clearDepth = clear != 0 ? (double)clear->depth : 1.0;

            if (format_is_depth_stencil(depth->desc.format) ||
                depth->pixel_format == MTLPixelFormatDepth24Unorm_Stencil8 ||
                depth->pixel_format == MTLPixelFormatDepth32Float_Stencil8) {
                MTLRenderPassStencilAttachmentDescriptor *sa = rpd.stencilAttachment;
                sa.texture = depth->texture;
                sa.level = 0;
                sa.slice = 0;
                sa.loadAction = (flags & k_gpu_clear_stencil) != 0u ? MTLLoadActionClear : MTLLoadActionLoad;
                sa.storeAction = MTLStoreActionStore;
                sa.clearStencil = clear != 0 ? clear->stencil : 0u;
            }
        }

        id<MTLRenderCommandEncoder> enc = [m->active_cb renderCommandEncoderWithDescriptor:rpd];
        if (enc == nil) {
            log_text(m, "metal: renderCommandEncoderWithDescriptor failed");
            return;
        }

        m->render_enc = enc;
        m->encoder_kind = k_encoder_render;
        m->rendering = 1u;
        m->rendering_width = width;
        m->rendering_height = height;

        m->viewport = MTLViewport{ 0.0, 0.0, (double)width, (double)height, 0.0, 1.0 };
        m->has_viewport = true;
        m->scissor = MTLScissorRect{ 0u, 0u, width, height };
        m->has_scissor = true;
        apply_render_dynamic_state(m);
    }
}

void op_cmd_end_rendering(s_gpu_backend *gpu)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->rendering == 0u)
        return;
    @autoreleasepool {
        end_active_encoder(m);
        m->rendering = 0u;
        m->rendering_width = 0u;
        m->rendering_height = 0u;
    }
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
    s_metal_state *m = mtl(gpu);
    if (m == 0)
        return;
    double vw = (double)width;
    double vh = (double)height;
    if (vw <= 0.0)
        vw = 1.0;
    if (vh <= 0.0)
        vh = 1.0;
    m->viewport = MTLViewport{ (double)x, (double)y, vw, vh, (double)min_depth, (double)max_depth };
    m->has_viewport = true;
    if (m->encoder_kind == k_encoder_render && m->render_enc != nil)
        [m->render_enc setViewport:m->viewport];
}

void op_cmd_set_scissor(s_gpu_backend *gpu, int32_t x, int32_t y, uint32_t width, uint32_t height)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0)
        return;
    int32_t sx = x < 0 ? 0 : x;
    int32_t sy = y < 0 ? 0 : y;
    uint32_t sw = width;
    uint32_t sh = height;
    if (x < 0)
        sw = (uint32_t)(-x) >= sw ? 0u : sw - (uint32_t)(-x);
    if (y < 0)
        sh = (uint32_t)(-y) >= sh ? 0u : sh - (uint32_t)(-y);
    if (m->rendering != 0 && m->rendering_width > 0u && m->rendering_height > 0u) {
        if ((uint32_t)sx >= m->rendering_width) {
            sx = (int32_t)(m->rendering_width - 1u);
            sw = 0u;
        }
        if ((uint32_t)sy >= m->rendering_height) {
            sy = (int32_t)(m->rendering_height - 1u);
            sh = 0u;
        }
        if ((uint32_t)sx + sw > m->rendering_width)
            sw = m->rendering_width - (uint32_t)sx;
        if ((uint32_t)sy + sh > m->rendering_height)
            sh = m->rendering_height - (uint32_t)sy;
    }
    m->scissor = MTLScissorRect{ (NSUInteger)sx, (NSUInteger)sy, (NSUInteger)sw, (NSUInteger)sh };
    m->has_scissor = true;
    if (m->encoder_kind == k_encoder_render && m->render_enc != nil)
        [m->render_enc setScissorRect:m->scissor];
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
    s_metal_state *m = mtl(gpu);
    if (m == 0 || groups_x == 0u || groups_y == 0u || groups_z == 0u)
        return;
    @autoreleasepool {
        id<MTLComputeCommandEncoder> enc = ensure_compute_encoder(m, "cmd_dispatch");
        if (enc == nil)
            return;
        // Task 2 wires bound_compute_pipeline and bind groups; dispatch uses threadgroups here.
        [enc dispatchThreadgroups:MTLSizeMake(groups_x, groups_y, groups_z)
            threadsPerThreadgroup:MTLSizeMake(64, 1, 1)];
    }
}

void op_cmd_memory_barrier(s_gpu_backend *gpu)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->recording == 0)
        return;
    @autoreleasepool {
        if (m->encoder_kind == k_encoder_compute && m->compute_enc != nil) {
            [m->compute_enc memoryBarrierWithScope:MTLBarrierScopeBuffers | MTLBarrierScopeTextures];
        } else if (m->encoder_kind == k_encoder_render && m->render_enc != nil) {
            [m->render_enc memoryBarrierWithScope:MTLBarrierScopeBuffers | MTLBarrierScopeTextures
                                      afterStages:MTLRenderStageFragment
                                     beforeStages:MTLRenderStageVertex];
        }
    }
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
        m->frame_count = info != 0 && info->frames_in_flight > 0u ? info->frames_in_flight : 2u;
        if (m->frame_count > GPU_FRAMES_MAX)
            m->frame_count = GPU_FRAMES_MAX;
        for (uint32_t i = 0; i < m->frame_count; i++) {
            m->frames[i].semaphore = dispatch_semaphore_create(1);
            if (m->frames[i].semaphore == nil) {
                log_text(m, "metal: failed to create frame semaphore %u", i);
                op_destroy(&self->base);
                return k_gpu_error;
            }
        }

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

void metal_cmd_set_blend_constants(s_gpu_backend *gpu, const float constants[4])
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || constants == 0)
        return;
    for (uint32_t i = 0; i < 4; i++)
        m->blend_constants[i] = constants[i];
    m->has_blend_constants = true;
    if (m->encoder_kind == k_encoder_render && m->render_enc != nil) {
        [m->render_enc setBlendColorRed:constants[0]
                                 green:constants[1]
                                  blue:constants[2]
                                 alpha:constants[3]];
    }
}

void metal_cmd_set_stencil_reference(s_gpu_backend *gpu, uint32_t front_ref, uint32_t back_ref)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0)
        return;
    m->stencil_front_ref = front_ref;
    m->stencil_back_ref = back_ref;
    m->has_stencil_ref = true;
    if (m->encoder_kind == k_encoder_render && m->render_enc != nil)
        [m->render_enc setStencilFrontReferenceValue:front_ref backReferenceValue:back_ref];
}

void metal_cmd_set_depth_bias(s_gpu_backend *gpu, float constant_factor, float slope_factor, float clamp)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0)
        return;
    m->depth_bias_constant = constant_factor;
    m->depth_bias_slope = slope_factor;
    m->depth_bias_clamp = clamp;
    m->has_depth_bias = true;
    if (m->encoder_kind == k_encoder_render && m->render_enc != nil)
        [m->render_enc setDepthBias:constant_factor slopeScale:slope_factor clamp:clamp];
}

} // extern "C"
