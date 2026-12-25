// port/sdk/d3d: native Metal 3 backend implementing gpu_backend.h for macOS.

#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <Metal/Metal.h>
#import <MetalFX/MetalFX.h>
#import <QuartzCore/CAMetalLayer.h>

#include "metal_backend.h"
#include "metal_water_tess.h"

#include <dlfcn.h>
#include <mach/mach.h>
#include <pthread.h>
#include <sys/resource.h>
#include <time.h>

extern "C" void port_darwin_set_window_title_perf(const char *title) __attribute__((weak));

static volatile int g_metal_screenshot_requested = 0;
static volatile uint32_t g_metal_burst_remaining = 0u;
static char g_metal_burst_dir[1024] = {};
static uint32_t g_metal_burst_idx = 0u;
static volatile int g_metal_replay_ring_enabled = 1;
static volatile int g_metal_replay_flush_requested = 0;
static volatile int g_metal_gpu_trace_requested = 0;
static volatile int g_metal_vfx_diag = 1;
static volatile uint32_t g_metal_vfx_err_count = 0u;
static volatile int g_metal_gip_mon_enabled = 0;
static volatile int g_metal_debug_ui_open = 0;
static volatile int g_metal_debug_ui_sel = 0;
static pthread_mutex_t g_metal_hud_mtx = PTHREAD_MUTEX_INITIALIZER;
static char g_metal_toast_text[160] = {};
static uint64_t g_metal_toast_until_ns = 0ull;
static char g_metal_gip_summary[128] = "waiting for GIP packet...";

static uint64_t metal_now_ns(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

static void metal_set_toast(const char *fmt, ...)
{
    char buf[160];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    pthread_mutex_lock(&g_metal_hud_mtx);
    snprintf(g_metal_toast_text, sizeof(g_metal_toast_text), "%s", buf);
    g_metal_toast_until_ns = metal_now_ns() + 3000000000ull;
    pthread_mutex_unlock(&g_metal_hud_mtx);
}

static int metal_vfx_diag_enabled(void)
{
    int v = __atomic_load_n(&g_metal_vfx_diag, __ATOMIC_RELAXED);
    if (v < 0) {
        const char *env = getenv("HALO3_VFX_DIAG");
        v = (env != 0 && env[0] == '1') ? 1 : 0;
        __atomic_store_n(&g_metal_vfx_diag, v, __ATOMIC_RELAXED);
    }
    return v;
}

static void metal_vfx_diag_log(const char *fmt, ...)
{
    if (!metal_vfx_diag_enabled())
        return;
    static pthread_mutex_t s_vfx_mtx = PTHREAD_MUTEX_INITIALIZER;
    static FILE *s_vfx_fp = 0;
    char msg[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(msg, sizeof(msg), fmt, ap);
    va_end(ap);
    fprintf(stderr, "[vfx-diag] %s\n", msg);
    pthread_mutex_lock(&s_vfx_mtx);
    if (s_vfx_fp == 0) {
        if (const char *home = getenv("HOME")) {
            char p[1024];
            snprintf(p, sizeof(p), "%s/Library/Application Support/halo3/vfx_diag.log", home);
            s_vfx_fp = fopen(p, "a");
        }
    }
    if (s_vfx_fp != 0) {
        fprintf(s_vfx_fp, "%s\n", msg);
        fflush(s_vfx_fp);
    }
    pthread_mutex_unlock(&s_vfx_mtx);
}

extern "C" void metal_request_screenshot(void)
{
    __atomic_store_n(&g_metal_screenshot_requested, 1, __ATOMIC_RELEASE);
    if (__atomic_load_n(&g_metal_replay_ring_enabled, __ATOMIC_ACQUIRE) != 0)
        __atomic_store_n(&g_metal_replay_flush_requested, 1, __ATOMIC_RELEASE);
    __atomic_store_n(&g_metal_gpu_trace_requested, 1, __ATOMIC_RELEASE);
}

extern "C" void metal_request_burst_capture(uint32_t frame_count)
{
    if (__atomic_load_n(&g_metal_replay_ring_enabled, __ATOMIC_ACQUIRE) != 0) {
        __atomic_store_n(&g_metal_replay_flush_requested, 1, __ATOMIC_RELEASE);
        return;
    }
    if (frame_count == 0u)
        frame_count = 30u;
    __atomic_store_n(&g_metal_burst_remaining, frame_count, __ATOMIC_RELEASE);
}

extern "C" void metal_request_gpu_trace(void)
{
    __atomic_store_n(&g_metal_gpu_trace_requested, 1, __ATOMIC_RELEASE);
}

extern "C" int metal_debug_ui_is_open(void)
{
    return __atomic_load_n(&g_metal_debug_ui_open, __ATOMIC_ACQUIRE);
}

extern "C" void metal_debug_ui_toggle(void)
{
    int cur = __atomic_load_n(&g_metal_debug_ui_open, __ATOMIC_ACQUIRE);
    __atomic_store_n(&g_metal_debug_ui_open, cur ? 0 : 1, __ATOMIC_RELEASE);
}

extern "C" void metal_debug_ui_nav(int action)
{
    const int k_items = 6;
    if (action == 3) {
        __atomic_store_n(&g_metal_debug_ui_open, 0, __ATOMIC_RELEASE);
        return;
    }
    int sel = __atomic_load_n(&g_metal_debug_ui_sel, __ATOMIC_RELAXED);
    if (action == 0) {
        sel = (sel + k_items - 1) % k_items;
        __atomic_store_n(&g_metal_debug_ui_sel, sel, __ATOMIC_RELAXED);
        return;
    }
    if (action == 1) {
        sel = (sel + 1) % k_items;
        __atomic_store_n(&g_metal_debug_ui_sel, sel, __ATOMIC_RELAXED);
        return;
    }
    if (action == 2) {
        switch (sel) {
        case 0:
            metal_request_screenshot();
            break;
        case 1:
            metal_request_burst_capture(30u);
            break;
        case 2: {
            int nxt = __atomic_load_n(&g_metal_replay_ring_enabled, __ATOMIC_ACQUIRE) ? 0 : 1;
            __atomic_store_n(&g_metal_replay_ring_enabled, nxt, __ATOMIC_RELEASE);
            metal_set_toast("Replay Ring 30f: %s", nxt ? "ON (F10 saves)" : "OFF");
            break;
        }
        case 3:
            metal_request_gpu_trace();
            break;
        case 4: {
            int nxt = metal_vfx_diag_enabled() ? 0 : 1;
            __atomic_store_n(&g_metal_vfx_diag, nxt, __ATOMIC_RELEASE);
            metal_set_toast("VFX Diag Log: %s", nxt ? "ON" : "OFF");
            break;
        }
        case 5: {
            int nxt = __atomic_load_n(&g_metal_gip_mon_enabled, __ATOMIC_ACQUIRE) ? 0 : 1;
            __atomic_store_n(&g_metal_gip_mon_enabled, nxt, __ATOMIC_RELEASE);
            metal_set_toast("GIP Share Monitor: %s", nxt ? "ON" : "OFF");
            break;
        }
        default:
            break;
        }
    }
}

extern "C" void metal_debug_set_gip_info(const char *summary)
{
    if (summary == 0)
        return;
    pthread_mutex_lock(&g_metal_hud_mtx);
    snprintf(g_metal_gip_summary, sizeof(g_metal_gip_summary), "%s", summary);
    pthread_mutex_unlock(&g_metal_hud_mtx);
}

#if defined(HALO3_HAS_HELPERS_MSL) && HALO3_HAS_HELPERS_MSL
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-const-variable"
#include "helpers_msl.h"
#pragma clang diagnostic pop
#endif

#if __has_include("xenos_spirv_abi.h")
#include "xenos_spirv_abi.h"
#else
#define XE_SET_CONSTANTS 0
#define XE_SET_TEXTURES 1
#define XE_BINDING_VERTEX_FETCH 5
#define XE_BINDING_SAMPLER 128
#define XE_SAMPLER_VARIANT_STRIDE 32
#endif

#include <algorithm>
#include <errno.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <math.h>
#include <new>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <unordered_map>
#include <unordered_set>
#include <vector>

// opaque seam handle types (defined cleanly in the Metal backend)
struct s_gpu_buffer {
    id<MTLBuffer> buffer;
    void *mapped;
    uint32_t size;
    uint32_t usage;
    uint32_t memory_usage;
    MTLResourceOptions resource_options;
    void *owner;
    uint32_t uploads;
    uint32_t upload_serial;
    uint64_t resident_render_serial;
    uint64_t resident_compute_serial;
};

struct s_gpu_image {
    id<MTLTexture> texture;
    id<MTLTexture> view;
    id<MTLTexture> sampled_view;
    id<MTLTexture> stencil_view;
    id<MTLTexture> array_view;
    id<MTLTexture> swizzled_view;
    uint32_t swizzled_swizzle;
    s_gpu_image_desc desc;
    MTLPixelFormat pixel_format;
    bool packed16_rgba8;
    bool used;
    uint32_t upload_serial;
};

struct s_metal_shader_func {
    std::string name;
    bool has_alpha_test;
    bool alpha_test_enable;
    id<MTLFunction> fn;
};

struct s_metal_shader {
    id<MTLLibrary> library;
    id<MTLFunction> default_function;
    char default_entry[128];
    std::vector<s_metal_shader_func> functions;
    std::vector<s_metal_binding_entry> bindings;
};

struct s_metal_helper_pipeline {
    const char *name;
    id<MTLComputePipelineState> pso;
};

struct s_metal_clear_pipeline_entry {
    uint32_t color_count;
    uint32_t color_mask;
    MTLPixelFormat color_formats[GPU_MAX_COLOR_ATTACHMENTS];
    MTLPixelFormat depth_format;
    MTLPixelFormat stencil_format;
    bool has_color;
    id<MTLRenderPipelineState> pso;
};

struct s_metal_sampler {
    id<MTLSamplerState> state;
};

struct s_metal_bind_layout {
    std::vector<s_metal_bind_layout_entry> entries;
    uint32_t dynamic_buffer_count;
    bool is_xenos_constants;
    bool is_xenos_textures;
};

struct s_metal_pipeline_layout {
    s_metal_bind_layout *sets[4];
    uint32_t set_count;
};

struct s_metal_bound_buffer {
    uint32_t binding;
    uint32_t type;
    id<MTLBuffer> buffer;
    uint32_t offset;
    uint32_t range;
};

struct s_metal_bound_image {
    uint32_t binding;
    uint32_t type;
    id<MTLTexture> texture;
};

struct s_metal_bound_sampler {
    uint32_t binding;
    id<MTLSamplerState> sampler;
};

struct s_metal_bind_group {
    s_metal_bind_layout *layout;
    uint32_t lifetime;
    uint32_t frame_slot;
    std::vector<s_metal_bound_buffer> buffers;
    std::vector<s_metal_bound_image> images;
    std::vector<s_metal_bound_sampler> samplers;
};

struct s_metal_pipeline_handle {
    bool is_compute;
    id<MTLRenderPipelineState> render_pso;
    id<MTLDepthStencilState> depth_stencil_state;
    id<MTLComputePipelineState> compute_pso;
    s_gpu_graphics_state state;
    s_metal_pipeline_layout *layout;
    uint32_t tg_x;
    uint32_t tg_y;
    uint32_t tg_z;
    uint32_t vertex_streams;
    bool has_cs_bindings;
    std::vector<s_metal_binding_entry> cs_bindings;
};

struct s_metal_binding_lut {
    static constexpr uint32_t k_max_binding = 256u;
    int16_t map[4][3][k_max_binding];
    void build(const std::vector<s_metal_binding_entry> &entries)
    {
        memset(map, -1, sizeof(map));
        for (const s_metal_binding_entry &e : entries) {
            if (e.set < 4u && e.kind < 3u && e.binding < k_max_binding)
                map[e.set][e.kind][e.binding] = (int16_t)e.metal_index;
        }
    }
};

struct s_gpu_pipeline {
    bool is_compute;
    bool is_tessellated;
    id<MTLRenderPipelineState> render_pso;
    id<MTLDepthStencilState> depth_stencil_state;
    id<MTLComputePipelineState> compute_pso;
    s_gpu_graphics_state state;
    s_metal_pipeline_layout *layout;
    uint32_t tg_x;
    uint32_t tg_y;
    uint32_t tg_z;
    uint32_t vertex_streams;
    bool has_vs_bindings;
    bool has_fs_bindings;
    bool has_cs_bindings;
    std::vector<s_metal_binding_entry> vs_bindings;
    std::vector<s_metal_binding_entry> fs_bindings;
    std::vector<s_metal_binding_entry> cs_bindings;
    s_metal_binding_lut vs_lut;
    s_metal_binding_lut fs_lut;
    s_metal_binding_lut cs_lut;
};

struct s_gpu_render_target {
    s_gpu_image *color;
    s_gpu_image *depth;
    s_gpu_buffer *readback;
    uint32_t width;
    uint32_t height;
    uint32_t color_format;
    uint32_t depth_format;
    uint32_t readback_row_pitch;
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

bool format_block_info(uint32_t format, uint32_t *out_bw, uint32_t *out_bh, uint32_t *out_bpb)
{
    uint32_t bw = 1u, bh = 1u, bpb = 0u;
    switch (format) {
    case k_gpu_format_r8_unorm:
    case k_gpu_format_r8_snorm:
        bpb = 1u;
        break;
    case k_gpu_format_r8g8_unorm:
    case k_gpu_format_r8g8_snorm:
    case k_gpu_format_r16_unorm:
    case k_gpu_format_r16_snorm:
    case k_gpu_format_r16_sfloat:
    case k_gpu_format_b4g4r4a4_unorm_pack16:
    case k_gpu_format_b5g6r5_unorm_pack16:
    case k_gpu_format_a1r5g5b5_unorm_pack16:
        bpb = 2u;
        break;
    case k_gpu_format_r8g8b8a8_unorm:
    case k_gpu_format_r8g8b8a8_snorm:
    case k_gpu_format_r8g8b8a8_uscaled:
    case k_gpu_format_r8g8b8a8_sscaled:
    case k_gpu_format_r8g8b8a8_uint:
    case k_gpu_format_r8g8b8a8_sint:
    case k_gpu_format_r8g8b8a8_srgb:
    case k_gpu_format_b8g8r8a8_unorm:
    case k_gpu_format_b8g8r8a8_snorm:
    case k_gpu_format_b8g8r8a8_uscaled:
    case k_gpu_format_b8g8r8a8_sscaled:
    case k_gpu_format_b8g8r8a8_uint:
    case k_gpu_format_b8g8r8a8_sint:
    case k_gpu_format_b8g8r8a8_srgb:
    case k_gpu_format_a2b10g10r10_unorm:
    case k_gpu_format_a2b10g10r10_snorm:
    case k_gpu_format_a2b10g10r10_uscaled:
    case k_gpu_format_a2b10g10r10_sscaled:
    case k_gpu_format_a2b10g10r10_uint:
    case k_gpu_format_a2b10g10r10_sint:
    case k_gpu_format_r16g16_unorm:
    case k_gpu_format_r16g16_snorm:
    case k_gpu_format_r16g16_uscaled:
    case k_gpu_format_r16g16_sscaled:
    case k_gpu_format_r16g16_uint:
    case k_gpu_format_r16g16_sint:
    case k_gpu_format_r16g16_sfloat:
    case k_gpu_format_r32_uint:
    case k_gpu_format_r32_sint:
    case k_gpu_format_r32_sfloat:
        bpb = 4u;
        break;
    case k_gpu_format_r16g16b16a16_unorm:
    case k_gpu_format_r16g16b16a16_snorm:
    case k_gpu_format_r16g16b16a16_uscaled:
    case k_gpu_format_r16g16b16a16_sscaled:
    case k_gpu_format_r16g16b16a16_uint:
    case k_gpu_format_r16g16b16a16_sint:
    case k_gpu_format_r16g16b16a16_sfloat:
    case k_gpu_format_r32g32_uint:
    case k_gpu_format_r32g32_sint:
    case k_gpu_format_r32g32_sfloat:
        bpb = 8u;
        break;
    case k_gpu_format_r32g32b32_uint:
    case k_gpu_format_r32g32b32_sint:
    case k_gpu_format_r32g32b32_sfloat:
        bpb = 12u;
        break;
    case k_gpu_format_r32g32b32a32_uint:
    case k_gpu_format_r32g32b32a32_sint:
    case k_gpu_format_r32g32b32a32_sfloat:
        bpb = 16u;
        break;
    case k_gpu_format_bc1_rgba_unorm:
    case k_gpu_format_bc1_rgba_srgb:
    case k_gpu_format_bc4_unorm:
        bw = 4u;
        bh = 4u;
        bpb = 8u;
        break;
    case k_gpu_format_bc2_unorm:
    case k_gpu_format_bc2_srgb:
    case k_gpu_format_bc3_unorm:
    case k_gpu_format_bc3_srgb:
    case k_gpu_format_bc5_unorm:
    case k_gpu_format_bc5_snorm:
        bw = 4u;
        bh = 4u;
        bpb = 16u;
        break;
    default:
        bpb = 0u;
        break;
    }
    if (out_bw != 0)
        *out_bw = bw;
    if (out_bh != 0)
        *out_bh = bh;
    if (out_bpb != 0)
        *out_bpb = bpb;
    return bpb != 0u;
}

MTLCompareFunction mtl_compare_function(uint32_t op)
{
    switch (op) {
    case k_gpu_compare_never: return MTLCompareFunctionNever;
    case k_gpu_compare_less: return MTLCompareFunctionLess;
    case k_gpu_compare_equal: return MTLCompareFunctionEqual;
    case k_gpu_compare_less_equal: return MTLCompareFunctionLessEqual;
    case k_gpu_compare_greater: return MTLCompareFunctionGreater;
    case k_gpu_compare_not_equal: return MTLCompareFunctionNotEqual;
    case k_gpu_compare_greater_equal: return MTLCompareFunctionGreaterEqual;
    case k_gpu_compare_always:
    default: return MTLCompareFunctionAlways;
    }
}

MTLStencilOperation mtl_stencil_op(uint32_t op)
{
    switch (op) {
    case k_gpu_stencil_keep: return MTLStencilOperationKeep;
    case k_gpu_stencil_zero: return MTLStencilOperationZero;
    case k_gpu_stencil_replace: return MTLStencilOperationReplace;
    case k_gpu_stencil_increment_clamp: return MTLStencilOperationIncrementClamp;
    case k_gpu_stencil_decrement_clamp: return MTLStencilOperationDecrementClamp;
    case k_gpu_stencil_invert: return MTLStencilOperationInvert;
    case k_gpu_stencil_increment_wrap: return MTLStencilOperationIncrementWrap;
    case k_gpu_stencil_decrement_wrap: return MTLStencilOperationDecrementWrap;
    default: return MTLStencilOperationKeep;
    }
}

MTLBlendFactor mtl_blend_factor(uint32_t factor)
{
    switch (factor) {
    case k_gpu_blend_zero: return MTLBlendFactorZero;
    case k_gpu_blend_one: return MTLBlendFactorOne;
    case k_gpu_blend_src_color: return MTLBlendFactorSourceColor;
    case k_gpu_blend_one_minus_src_color: return MTLBlendFactorOneMinusSourceColor;
    case k_gpu_blend_dst_color: return MTLBlendFactorDestinationColor;
    case k_gpu_blend_one_minus_dst_color: return MTLBlendFactorOneMinusDestinationColor;
    case k_gpu_blend_src_alpha: return MTLBlendFactorSourceAlpha;
    case k_gpu_blend_one_minus_src_alpha: return MTLBlendFactorOneMinusSourceAlpha;
    case k_gpu_blend_dst_alpha: return MTLBlendFactorDestinationAlpha;
    case k_gpu_blend_one_minus_dst_alpha: return MTLBlendFactorOneMinusDestinationAlpha;
    case k_gpu_blend_constant_color: return MTLBlendFactorBlendColor;
    case k_gpu_blend_one_minus_constant_color: return MTLBlendFactorOneMinusBlendColor;
    case k_gpu_blend_constant_alpha: return MTLBlendFactorBlendAlpha;
    case k_gpu_blend_one_minus_constant_alpha: return MTLBlendFactorOneMinusBlendAlpha;
    case k_gpu_blend_src_alpha_saturate: return MTLBlendFactorSourceAlphaSaturated;
    default: return MTLBlendFactorOne;
    }
}

MTLBlendOperation mtl_blend_op(uint32_t op)
{
    switch (op) {
    case k_gpu_blend_op_add: return MTLBlendOperationAdd;
    case k_gpu_blend_op_subtract: return MTLBlendOperationSubtract;
    case k_gpu_blend_op_reverse_subtract: return MTLBlendOperationReverseSubtract;
    case k_gpu_blend_op_min: return MTLBlendOperationMin;
    case k_gpu_blend_op_max: return MTLBlendOperationMax;
    default: return MTLBlendOperationAdd;
    }
}

MTLColorWriteMask mtl_color_write_mask(uint32_t mask)
{
    MTLColorWriteMask out = MTLColorWriteMaskNone;
    if ((mask & GPU_COLOR_WRITE_R) != 0u)
        out |= MTLColorWriteMaskRed;
    if ((mask & GPU_COLOR_WRITE_G) != 0u)
        out |= MTLColorWriteMaskGreen;
    if ((mask & GPU_COLOR_WRITE_B) != 0u)
        out |= MTLColorWriteMaskBlue;
    if ((mask & GPU_COLOR_WRITE_A) != 0u)
        out |= MTLColorWriteMaskAlpha;
    return out;
}

MTLCullMode mtl_cull_mode(uint32_t mode)
{
    switch (mode) {
    case k_gpu_cull_front: return MTLCullModeFront;
    case k_gpu_cull_back: return MTLCullModeBack;
    default: return MTLCullModeNone;
    }
}

MTLWinding mtl_front_face(uint32_t face)
{
    return face == k_gpu_front_face_counter_clockwise ? MTLWindingCounterClockwise : MTLWindingClockwise;
}

bool mtl_primitive_type(uint32_t topology, MTLPrimitiveType *out)
{
    switch (topology) {
    case k_gpu_topology_point_list: *out = MTLPrimitiveTypePoint; return true;
    case k_gpu_topology_line_list: *out = MTLPrimitiveTypeLine; return true;
    case k_gpu_topology_line_strip: *out = MTLPrimitiveTypeLineStrip; return true;
    case k_gpu_topology_triangle_list: *out = MTLPrimitiveTypeTriangle; return true;
    case k_gpu_topology_triangle_strip: *out = MTLPrimitiveTypeTriangleStrip; return true;
    default: return false;
    }
}

MTLSamplerAddressMode mtl_address_mode(id<MTLDevice> dev, uint32_t mode)
{
    switch (mode) {
    case k_gpu_address_repeat: return MTLSamplerAddressModeRepeat;
    case k_gpu_address_mirrored_repeat: return MTLSamplerAddressModeMirrorRepeat;
    case k_gpu_address_clamp_to_edge: return MTLSamplerAddressModeClampToEdge;
    case k_gpu_address_clamp_to_border: return MTLSamplerAddressModeClampToBorderColor;
    case k_gpu_address_mirror_clamp_to_edge:
        return (dev != nil && [dev supportsFamily:MTLGPUFamilyMac2]) ? MTLSamplerAddressModeMirrorClampToEdge
                                                                    : MTLSamplerAddressModeClampToEdge;
    default: return MTLSamplerAddressModeRepeat;
    }
}

MTLSamplerBorderColor mtl_border_color(uint32_t border)
{
    switch (border) {
    case k_gpu_border_opaque_black: return MTLSamplerBorderColorOpaqueBlack;
    case k_gpu_border_opaque_white: return MTLSamplerBorderColorOpaqueWhite;
    case k_gpu_border_transparent_black:
    default: return MTLSamplerBorderColorTransparentBlack;
    }
}

static bool format_is_packed16(uint32_t fmt)
{
    return fmt == k_gpu_format_b4g4r4a4_unorm_pack16 || fmt == k_gpu_format_b5g6r5_unorm_pack16 ||
           fmt == k_gpu_format_a1r5g5b5_unorm_pack16;
}

static bool device_supports_packed16(id<MTLDevice> dev)
{
    return dev != nil && [dev supportsFamily:MTLGPUFamilyApple1];
}

static void unpack_packed16_to_rgba8(uint32_t fmt, const uint16_t *src, uint32_t src_row_texels,
                                     uint32_t src_slice_rows, uint8_t *dst, uint32_t w, uint32_t h, uint32_t d)
{
    for (uint32_t z = 0u; z < d; z++) {
        const uint16_t *src_slice = src + (size_t)z * src_slice_rows * src_row_texels;
        uint8_t *dst_slice = dst + (size_t)z * w * h * 4u;
        for (uint32_t y = 0u; y < h; y++) {
            const uint16_t *row = src_slice + (size_t)y * src_row_texels;
            uint8_t *out = dst_slice + (size_t)y * w * 4u;
            if (fmt == k_gpu_format_b4g4r4a4_unorm_pack16) {
                for (uint32_t x = 0u; x < w; x++) {
                    const uint16_t v = row[x];
                    const uint8_t b = (uint8_t)((v >> 12) & 0xFu);
                    const uint8_t g = (uint8_t)((v >> 8) & 0xFu);
                    const uint8_t r = (uint8_t)((v >> 4) & 0xFu);
                    const uint8_t a = (uint8_t)(v & 0xFu);
                    out[x * 4u + 0u] = (uint8_t)(r * 17u);
                    out[x * 4u + 1u] = (uint8_t)(g * 17u);
                    out[x * 4u + 2u] = (uint8_t)(b * 17u);
                    out[x * 4u + 3u] = (uint8_t)(a * 17u);
                }
            } else if (fmt == k_gpu_format_b5g6r5_unorm_pack16) {
                for (uint32_t x = 0u; x < w; x++) {
                    const uint16_t v = row[x];
                    const uint8_t b = (uint8_t)((v >> 11) & 0x1Fu);
                    const uint8_t g = (uint8_t)((v >> 5) & 0x3Fu);
                    const uint8_t r = (uint8_t)(v & 0x1Fu);
                    out[x * 4u + 0u] = (uint8_t)((r << 3) | (r >> 2));
                    out[x * 4u + 1u] = (uint8_t)((g << 2) | (g >> 4));
                    out[x * 4u + 2u] = (uint8_t)((b << 3) | (b >> 2));
                    out[x * 4u + 3u] = 255u;
                }
            } else {
                // k_gpu_format_a1r5g5b5_unorm_pack16
                for (uint32_t x = 0u; x < w; x++) {
                    const uint16_t v = row[x];
                    const uint8_t a = (v >> 15) ? 255u : 0u;
                    const uint8_t r = (uint8_t)((v >> 10) & 0x1Fu);
                    const uint8_t g = (uint8_t)((v >> 5) & 0x1Fu);
                    const uint8_t b = (uint8_t)(v & 0x1Fu);
                    out[x * 4u + 0u] = (uint8_t)((r << 3) | (r >> 2));
                    out[x * 4u + 1u] = (uint8_t)((g << 3) | (g >> 2));
                    out[x * 4u + 2u] = (uint8_t)((b << 3) | (b >> 2));
                    out[x * 4u + 3u] = a;
                }
            }
        }
    }
}

MTLPixelFormat resolve_pixel_format(id<MTLDevice> dev, uint32_t format)
{
    if (format >= k_gpu_format_count)
        return MTLPixelFormatInvalid;
    if (format_is_packed16(format) && !device_supports_packed16(dev))
        return MTLPixelFormatRGBA8Unorm;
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

struct s_metal_ds_cache_entry {
    uint64_t key_lo;
    uint64_t key_hi;
    s_gpu_stencil_face front;
    s_gpu_stencil_face back;
    uint32_t depth_test;
    uint32_t depth_write;
    uint32_t depth_compare;
    uint32_t stencil_test;
    id<MTLDepthStencilState> state;
};

struct s_metal_vertex_binding {
    id<MTLBuffer> buffer;
    uint32_t offset;
    uint32_t stride;
};

const uint32_t k_metal_occlusion_slots = 4096u;
const uint32_t k_metal_occlusion_scratch_slot = k_metal_occlusion_slots - 1u;
const uint32_t k_metal_occlusion_usable_slots = k_metal_occlusion_slots - 1u;
const uint32_t k_metal_occlusion_records = 1024u;
const uint32_t k_metal_occlusion_record_slots = 16u;

struct s_metal_occlusion_record {
    uint32_t slots[k_metal_occlusion_record_slots];
    uint32_t end_slots[k_metal_occlusion_record_slots];
    uint32_t slot_count;
};

constexpr NSUInteger k_metal_staging_ring_size = 16u * 1024u * 1024u;

struct s_metal_frame {
    dispatch_semaphore_t semaphore;
    bool semaphore_acquired;
    id<MTLCommandBuffer> command_buffer;
    id<MTLCommandBuffer> submitted_cb;
    id<MTLCommandBuffer> upload_cb;
    id<MTLBlitCommandEncoder> upload_blit_enc;
    id<MTLCommandBuffer> submitted_upload_cb;
    id<MTLBuffer> staging_ring;
    NSUInteger staging_cursor;
    std::vector<id<MTLBuffer>> retired_upload_buffers;
    uint32_t serial;
    std::vector<s_gpu_buffer *> retired_buffers;
    std::vector<s_gpu_image *> retired_images;
    std::vector<s_metal_bind_group *> frame_bind_groups;
    id<MTLBuffer> tess_factor_buf;
    NSUInteger tess_factor_cursor;
    NSUInteger tess_factor_capacity;
    std::vector<id<MTLBuffer>> retired_tess_buffers;
    id<MTLBuffer> visibility_buf;
    uint32_t occlusion_slots;
    uint32_t occlusion_records;
    s_metal_occlusion_record records[k_metal_occlusion_records];
    uint32_t results_serial;
    uint32_t result_count;
    uint64_t results[k_metal_occlusion_records];
};

struct s_metal_render_enc_cache {
    __unsafe_unretained id<MTLRenderPipelineState> pso;
    __unsafe_unretained id<MTLDepthStencilState> dss;
    bool has_graphics_state;
    MTLCullMode cull_mode;
    MTLWinding front_face;
    MTLTriangleFillMode fill_mode;
    float blend_r, blend_g, blend_b, blend_a;
    uint32_t stencil_ref_f, stencil_ref_b;
    bool has_depth_bias;
    float depth_bias_c, depth_bias_s;
    __unsafe_unretained id<MTLBuffer> vs_buf[31];
    NSUInteger vs_off[31];
    __unsafe_unretained id<MTLBuffer> fs_buf[31];
    NSUInteger fs_off[31];
    __unsafe_unretained id<MTLTexture> vs_tex[128];
    __unsafe_unretained id<MTLTexture> fs_tex[128];
    __unsafe_unretained id<MTLSamplerState> vs_smp[16];
    __unsafe_unretained id<MTLSamplerState> fs_smp[16];
    bool has_viewport;
    MTLViewport viewport;
    bool has_scissor;
    MTLScissorRect scissor;
};

struct s_metal_state {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    id<MTLBinaryArchive> binary_archive;
    std::vector<id<MTLBinaryArchive>> loaded_binary_archives;
    NSArray<id<MTLBinaryArchive>> *loaded_archives_nsarray;
    NSArray<id<MTLBinaryArchive>> *all_archives_nsarray;
    std::vector<MTLRenderPipelineDescriptor *> session_rpds;
    std::unordered_map<uint64_t, std::vector<MTLRenderPipelineDescriptor *>> session_rpd_buckets;
    std::vector<MTLComputePipelineDescriptor *> session_cpds;
    std::unordered_set<const void *> session_cpd_fns;
    std::string binary_archive_path;
    std::string session_write_archive_path;
    std::string binary_archive_cache_tmp_path;
    uint64_t binary_archive_loaded_size;
    bool binary_archive_dirty;
    uint32_t binary_archive_pending_adds;
    uint32_t binary_archive_quiet_frames;
    gpu_log_function log;
    void *log_context;
    gpu_checkpoint_describe_function checkpoint_describe;
    void *checkpoint_context;
    uint32_t frame_count;
    uint32_t frame_index;
    uint32_t frame_serial;
    uint32_t last_completed_serial;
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
    s_gpu_image *rendering_colors[GPU_MAX_COLOR_ATTACHMENTS];
    uint32_t rendering_color_count;
    s_gpu_image *rendering_depth;
    uint32_t occlusion_active;
    uint32_t occlusion_running;
    bool is_intel_gpu;
    bool intel_visibility_counter_pair;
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

    // bound pipeline / resources state
    const s_gpu_pipeline *bound_graphics_pipeline;
    s_gpu_graphics_state bound_graphics_state;
    bool has_bound_graphics_state;
    const s_gpu_pipeline *bound_compute_pipeline;
    s_metal_bind_group *bound_groups[4];
    uint32_t bound_dynamic_offsets[4][GPU_MAX_DYNAMIC_OFFSETS];
    uint32_t bound_dynamic_offset_counts[4];
    s_metal_vertex_binding bound_vertex_buffers[16];
    bool bound_vertex_dirty[16];
    const s_gpu_buffer *bound_index_buffer;
    uint32_t bound_index_offset;
    uint32_t bound_index_type;
    id<MTLBuffer> xenos_streams[GPU_XENOS_STREAM_VIEWS];
    id<MTLBuffer> xenos_exports[GPU_XENOS_EXPORT_VIEWS];
    s_gpu_buffer *xenos_stream_bufs[GPU_XENOS_STREAM_VIEWS];
    bool has_xenos_memory;
    bool render_bindings_dirty;
    bool compute_bindings_dirty;

    // thread-safety & BDA residency state
    pthread_mutex_t compiler_mutex;
    bool has_compiler_mutex;
    pthread_mutex_t ds_cache_mutex;
    bool has_ds_cache_mutex;
    pthread_mutex_t live_buffers_mutex;
    bool has_live_buffers_mutex;
    std::vector<s_gpu_buffer *> live_buffers;
    std::vector<__unsafe_unretained id<MTLResource>> live_buffers_scratch;
    std::vector<__unsafe_unretained id<MTLResource>> live_buffers_write_scratch;
    bool has_bda;

    // cached objects & lifetimes
    std::vector<s_metal_ds_cache_entry> ds_cache;
    std::vector<s_metal_bind_group *> cached_bind_groups;
    std::vector<s_metal_shader *> pack_shaders;
    std::vector<s_metal_helper_pipeline> helper_pipelines;
    const struct s_shader_pack *xenos_pack;
    s_gpu_xenos_layout xenos_layout;
    bool has_xenos_layout;
    bool xenos_layout_owned_by_user;
    id<MTLFunction> blit_vs;
    id<MTLFunction> blit_fs;
    id<MTLSamplerState> blit_sampler;
    id<MTLRenderPipelineState> blit_pso;
    MTLPixelFormat blit_pso_format;
    id<MTLFunction> clear_vs;
    id<MTLFunction> clear_fs;
    std::vector<s_metal_clear_pipeline_entry> clear_pipelines;
    id<MTLComputePipelineState> water_tess_pso;
    bool water_tess_pso_attempted;
    id<MTLFXSpatialScaler> metalfx_scaler;
    id<MTLTexture> metalfx_out_tex;
    uint32_t metalfx_in_w, metalfx_in_h, metalfx_out_w, metalfx_out_h;
    MTLPixelFormat metalfx_in_fmt, metalfx_out_fmt;
    bool metalfx_checked;
    bool metalfx_supported;

    // CAMetalLayer swapchain state
    CAMetalLayer *layer;
    id<CAMetalDrawable> current_drawable;
    s_gpu_image *swapchain_image;
    MTLPixelFormat swapchain_pixel_format;
    uint32_t swapchain_width;
    uint32_t swapchain_height;
    uint32_t swapchain_vsync;
    bool swapchain_active;
    bool drawable_presented;
    bool present_pending;
    bool compute_needs_barrier;
    id<MTLFence> storage_fence;
    bool storage_fence_pending;
    bool render_bda_marked;
    bool compute_bda_marked;
    uint64_t render_pass_serial;
    uint64_t compute_pass_serial;
    uint32_t profile_gpu_frame;
    uint32_t profile_pass_idx;
    uint32_t profile_pass_draws;
    uint32_t profile_pass_barriers;
    s_metal_render_enc_cache enc_cache;
    double perf_begin_wait_ms;
    double perf_acquire_ms;
    double perf_end_wait_ms;
    double perf_last_fps;
    bool gpu_trace_active;
    id<MTLTexture> debug_hud_tex;
    id<MTLRenderPipelineState> debug_hud_pso;
    std::vector<uint32_t> debug_hud_pixels;
    struct {
        id<MTLBuffer> staging;
        uint32_t w, h, row_bytes;
        size_t total_bytes;
        bool valid;
    } replay_ring[120];
    uint32_t replay_head;
};

inline void reset_render_enc_cache(s_metal_state *m)
{
    if (m != 0)
        memset((void *)&m->enc_cache, 0, sizeof(m->enc_cache));
}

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
    const char *env_name = 0;
    const char *env_dev = getenv("HALO3_METAL_DEVICE");
    if (env_dev != 0 && env_dev[0] != '\0') {
        env_name = "HALO3_METAL_DEVICE";
    } else if (requested_index < 0) {
        const char *env_idx = getenv("HALO3_METAL_DEVICE_INDEX");
        if (env_idx != 0 && env_idx[0] != '\0') {
            env_name = "HALO3_METAL_DEVICE_INDEX";
            env_dev = env_idx;
        } else {
            const char *env_gpu_idx = getenv("HALO3_GPU_DEVICE_INDEX");
            if (env_gpu_idx != 0 && env_gpu_idx[0] != '\0') {
                env_name = "HALO3_GPU_DEVICE_INDEX";
                env_dev = env_gpu_idx;
            }
        }
    }

    if (env_dev != 0 && env_dev[0] != '\0') {
        char *end = 0;
        long parsed = strtol(env_dev, &end, 10);
        if (end != env_dev && *end == '\0' && parsed >= 0 && parsed <= INT32_MAX) {
            requested_index = (int32_t)parsed;
        } else {
            NSString *selector = [NSString stringWithUTF8String:env_dev];
            if (selector != nil) {
                if ([selector caseInsensitiveCompare:@"integrated"] == NSOrderedSame ||
                    [selector caseInsensitiveCompare:@"lowpower"] == NSOrderedSame ||
                    [selector caseInsensitiveCompare:@"low-power"] == NSOrderedSame ||
                    [selector caseInsensitiveCompare:@"low_power"] == NSOrderedSame) {
                    for (id<MTLDevice> dev in devices) {
                        if (dev.isLowPower)
                            return dev;
                    }
                    log_text(m, "metal: %s='%s' found no low-power Metal device", env_name, env_dev);
                    return nil;
                }
                if ([selector caseInsensitiveCompare:@"discrete"] == NSOrderedSame) {
                    for (id<MTLDevice> dev in devices) {
                        if (!dev.isLowPower && !dev.isHeadless)
                            return dev;
                    }
                    for (id<MTLDevice> dev in devices) {
                        if (!dev.isLowPower)
                            return dev;
                    }
                    log_text(m, "metal: %s='%s' found no discrete Metal device", env_name, env_dev);
                    return nil;
                }
                for (id<MTLDevice> dev in devices) {
                    if (dev.name != nil &&
                        [dev.name rangeOfString:selector options:NSCaseInsensitiveSearch].location != NSNotFound) {
                        return dev;
                    }
                }
            }
            log_text(m, "metal: ignoring invalid %s='%s'", env_name, env_dev);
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

uint32_t resolve_frame_count(const s_gpu_backend_create_info *info)
{
    uint32_t frames = (info != 0 && info->frames_in_flight > 0u) ? info->frames_in_flight : 3u;
    const char *env_frames = getenv("HALO3_FRAMES_IN_FLIGHT");
    if (env_frames != 0 && env_frames[0] >= '1' && env_frames[0] <= '4' && env_frames[1] == '\0')
        frames = (uint32_t)(env_frames[0] - '0');
    if (frames > GPU_FRAMES_MAX)
        frames = GPU_FRAMES_MAX;
    if (frames == 0u)
        frames = 3u;
    return frames;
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
    uint32_t frames = resolve_frame_count(info);
    caps->frames_in_flight = frames;

    // macOS Metal constant buffer bind offsets require 256-byte alignment.
    caps->uniform_offset_alignment = 256u;
    caps->depth_stencil_format = k_gpu_format_d32_sfloat_s8_uint;

    const char *mtl_debug = getenv("MTL_DEBUG_LAYER");
    const bool env_validation = (mtl_debug != 0 && mtl_debug[0] != '\0' && mtl_debug[0] != '0');
    caps->validation = ((info != 0 && info->validation != 0) || env_validation) ? 1u : 0u;
    caps->checkpoints = 0u;

    // Enable 64-bit buffer device address (GPU VA) on Argument Buffers Tier 2 (macOS 13+ gpuAddress).
    if (@available(macOS 13.0, *)) {
        caps->buffer_device_address = (dev.argumentBuffersSupport == MTLArgumentBuffersTier2) ? 1u : 0u;
    } else {
        caps->buffer_device_address = 0u;
    }
    caps->vertex_id_excludes_base_vertex = 0u; // Metal [[vertex_id]] includes baseVertex
    caps->point_sprites = 1u;                  // Metal supports [[point_size]]
    caps->triangle_fans = 0u;                  // Metal has no triangle fan primitive
    caps->clip_distance = 1u;                  // Metal supports [[clip_distance]]
    caps->geometry = 0u;                       // Metal has no geometry shaders
    if (@available(macOS 11.0, *)) {
        if (@available(macOS 13.0, *)) {
            caps->tessellation = ([dev supportsFamily:MTLGPUFamilyMetal3] || [dev supportsFamily:MTLGPUFamilyMac2])
                                     ? 1u
                                     : 0u;
        } else {
            caps->tessellation = [dev supportsFamily:MTLGPUFamilyMac2] ? 1u : 0u;
        }
    } else {
        caps->tessellation = 0u;
    }
    caps->full_draw_index = 1u;
    caps->sampler_mirror_clamp_to_edge = [dev supportsFamily:MTLGPUFamilyMac2] ? 1u : 0u;
    // caps->pipeline_library is the VK_EXT_graphics_pipeline_library 4-part VkPipeline
    // split-linking API (op_pipeline_library_* / op_pipeline_link*), not MTLBinaryArchive.
    // Keep pipeline_library=0 on Metal and persist compiled PSOs internally via MTLBinaryArchive.
    caps->pipeline_library = 0u;
    caps->pipeline_library_fast_link = 0u;

    caps->max_stage_samplers = (dev.argumentBuffersSupport >= MTLArgumentBuffersTier2) ? 2048u : 16u;
    caps->max_stage_sampled_images = 128u;
    caps->max_stage_uniform_buffers = 31u;
    caps->max_dynamic_uniform_buffers = 14u;
    caps->max_bind_groups = 2u;
}

// ---- thread-safety & BDA residency helpers ----

struct s_metal_mutex_guard {
    pthread_mutex_t *mtx;
    explicit s_metal_mutex_guard(pthread_mutex_t *mutex, bool enabled) : mtx(enabled ? mutex : 0)
    {
        if (mtx != 0)
            pthread_mutex_lock(mtx);
    }
    ~s_metal_mutex_guard()
    {
        if (mtx != 0)
            pthread_mutex_unlock(mtx);
    }
    s_metal_mutex_guard(const s_metal_mutex_guard &) = delete;
    s_metal_mutex_guard &operator=(const s_metal_mutex_guard &) = delete;
};

// ---- MTLBinaryArchive persistence helpers ----

const uint32_t k_binary_archive_bulk_flush_adds = 32u;
const uint32_t k_binary_archive_frame_flush_adds = 8u;
const uint32_t k_binary_archive_quiet_frames = 10u;
const uint32_t k_binary_archive_max_shards = 16u;

bool is_pipeline_cache_enabled()
{
    const char *env = getenv("HALO3_PIPELINE_CACHE");
    return env == 0 || strcmp(env, "0") != 0;
}

std::string binary_archive_shard_path(const std::string &base_path, uint32_t shard_index)
{
    if (shard_index == 0u || base_path.empty())
        return base_path;
    const std::string suffix = ".d" + std::to_string(shard_index) + ".metallib";
    const std::string ext = ".metallib";
    if (base_path.size() > ext.size() &&
        base_path.compare(base_path.size() - ext.size(), ext.size(), ext) == 0) {
        return base_path.substr(0u, base_path.size() - ext.size()) + suffix;
    }
    return base_path + suffix;
}

bool ensure_parent_directory_exists(const s_metal_state *m, const std::string &file_path)
{
    NSString *dstPath = [NSString stringWithUTF8String:file_path.c_str()];
    if (dstPath == nil || dstPath.length == 0u)
        return false;
    NSString *parentDir = [dstPath stringByDeletingLastPathComponent];
    if (parentDir == nil || parentDir.length == 0u)
        return true;
    NSError *dirErr = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:parentDir
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:&dirErr]) {
        log_text(m, "metal: cannot create archive directory '%s': %s",
                 parentDir.UTF8String,
                 dirErr != nil ? dirErr.localizedDescription.UTF8String : "unknown error");
        return false;
    }
    return true;
}

bool copy_file_atomic(const s_metal_state *m, const std::string &src_path, const std::string &dst_path)
{
    if (!ensure_parent_directory_exists(m, dst_path))
        return false;
    FILE *in = fopen(src_path.c_str(), "rb");
    if (in == 0)
        return false;
    const std::string tmp_path = dst_path + ".seed." + std::to_string((unsigned long)getpid());
    FILE *out = fopen(tmp_path.c_str(), "wb");
    if (out == 0) {
        fclose(in);
        return false;
    }
    char buf[65536];
    bool ok = true;
    size_t n = 0u;
    while ((n = fread(buf, 1u, sizeof(buf), in)) > 0u) {
        if (fwrite(buf, 1u, n, out) != n) {
            ok = false;
            break;
        }
    }
    if (ferror(in))
        ok = false;
    fclose(in);
    if (fclose(out) != 0)
        ok = false;
    if (!ok || rename(tmp_path.c_str(), dst_path.c_str()) != 0) {
        unlink(tmp_path.c_str());
        return false;
    }
    return true;
}

std::string find_bundled_seed_archive_path()
{
    const char *seed_env = getenv("HALO3_METAL_ARCHIVE_SEED");
    if (seed_env != 0) {
        if (seed_env[0] == '\0' || strcmp(seed_env, "0") == 0)
            return std::string();
        struct stat st = {};
        if (stat(seed_env, &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 0)
            return std::string(seed_env);
        return std::string();
    }

    char exe_raw[PATH_MAX];
    uint32_t exe_size = (uint32_t)sizeof(exe_raw);
    if (_NSGetExecutablePath(exe_raw, &exe_size) == 0) {
        char resolved[PATH_MAX];
        const char *exe_path = realpath(exe_raw, resolved) != 0 ? resolved : exe_raw;
        std::string dir(exe_path);
        const size_t slash = dir.rfind('/');
        if (slash != std::string::npos) {
            dir.resize(slash);
            const std::string res_cand = dir + "/../Resources/shaders/metal_pso.metallib";
            struct stat st = {};
            if (stat(res_cand.c_str(), &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 0) {
                char res_resolved[PATH_MAX];
                if (realpath(res_cand.c_str(), res_resolved) != 0)
                    return std::string(res_resolved);
                return res_cand;
            }
        }
    }

    @autoreleasepool {
        NSString *bundlePath = [[NSBundle mainBundle] pathForResource:@"metal_pso"
                                                               ofType:@"metallib"
                                                          inDirectory:@"shaders"];
        if (bundlePath != nil && bundlePath.length > 0u) {
            const char *utf8 = bundlePath.UTF8String;
            struct stat st = {};
            if (utf8 != 0 && stat(utf8, &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 0)
                return std::string(utf8);
        }
    }
    return std::string();
}

void seed_archive_if_missing_or_smaller(const s_metal_state *m, const std::string &seed_base,
                                        const std::string &dst_base)
{
    if (seed_base.empty() || dst_base.empty() || seed_base == dst_base)
        return;
    for (uint32_t shard = 0u; shard <= k_binary_archive_max_shards; shard++) {
        const std::string src = binary_archive_shard_path(seed_base, shard);
        struct stat src_st = {};
        if (stat(src.c_str(), &src_st) != 0 || !S_ISREG(src_st.st_mode) || src_st.st_size <= 0) {
            if (shard == 0u)
                return;
            continue;
        }
        const std::string dst = binary_archive_shard_path(dst_base, shard);
        struct stat dst_st = {};
        const bool dst_ok = (stat(dst.c_str(), &dst_st) == 0 && S_ISREG(dst_st.st_mode) && dst_st.st_size > 0);
        if (!dst_ok || (uint64_t)dst_st.st_size < (uint64_t)src_st.st_size) {
            if (copy_file_atomic(m, src, dst)) {
                log_text(m, "metal: seeded binary archive (%lld bytes) from %s -> %s",
                         (long long)src_st.st_size, src.c_str(), dst.c_str());
            }
        }
    }
}

std::string resolve_binary_archive_path(bool *out_explicit_env)
{
    if (out_explicit_env != 0)
        *out_explicit_env = false;
    if (!is_pipeline_cache_enabled())
        return std::string();

    const char *archive_env = getenv("HALO3_METAL_ARCHIVE");
    if (archive_env != 0 && archive_env[0] != '\0') {
        if (out_explicit_env != 0)
            *out_explicit_env = true;
        return std::string(archive_env);
    }

    const char *data_env = getenv("HALO3_DATA");
    if (data_env != 0 && data_env[0] != '\0') {
        std::string base(data_env);
        while (!base.empty() && base.back() == '/')
            base.pop_back();
        if (!base.empty())
            return base + "/metal_pso.metallib";
    }

    const char *home = getenv("HOME");
    if (home != 0 && home[0] != '\0') {
        std::string base(home);
        while (!base.empty() && base.back() == '/')
            base.pop_back();
        if (!base.empty())
            return base + "/Library/Application Support/halo3/metal_pso.metallib";
    }

    return std::string();
}

// Build a brand-new MTLBinaryArchive containing all session descriptors and serialize once.
// Never re-serializing a disk-loaded or previously-serialized MTLBinaryArchive avoids
// com.apple.gpuarchiver stage-mismatch errors and entry truncation on amdgpu_gfx1012.
// Caller must hold m->compiler_mutex.
bool serialize_session_archive_to_url_locked(s_metal_state *m, NSURL *dst_url, NSError **out_err)
{
    if (out_err != 0)
        *out_err = nil;
    if (m == 0 || m->device == nil || dst_url == nil)
        return false;
    if (m->session_rpds.empty() && m->session_cpds.empty())
        return false;
    if (@available(macOS 11.0, *)) {
        MTLBinaryArchiveDescriptor *freshBad = [[MTLBinaryArchiveDescriptor alloc] init];
        freshBad.url = nil;
        NSError *archErr = nil;
        id<MTLBinaryArchive> freshArch = [m->device newBinaryArchiveWithDescriptor:freshBad error:&archErr];
        if (freshArch == nil) {
            if (out_err != 0)
                *out_err = archErr;
            return false;
        }
        for (MTLRenderPipelineDescriptor *d : m->session_rpds) {
            NSError *ae = nil;
            [freshArch addRenderPipelineFunctionsWithDescriptor:d error:&ae];
        }
        for (MTLComputePipelineDescriptor *d : m->session_cpds) {
            NSError *ae = nil;
            [freshArch addComputePipelineFunctionsWithDescriptor:d error:&ae];
        }
        return [freshArch serializeToURL:dst_url error:out_err] == YES;
    }
    return false;
}

// Caller must hold m->compiler_mutex.
bool persist_binary_archive_locked(s_metal_state *m)
{
    if (m == 0 || m->binary_archive == nil || m->session_write_archive_path.empty() ||
        !__atomic_load_n(&m->binary_archive_dirty, __ATOMIC_RELAXED))
        return false;

    if (@available(macOS 11.0, *)) {
        @autoreleasepool {
            if (m->session_rpds.empty() && m->session_cpds.empty()) {
                __atomic_store_n(&m->binary_archive_dirty, false, __ATOMIC_RELEASE);
                m->binary_archive_pending_adds = 0u;
                m->binary_archive_quiet_frames = 0u;
                return false;
            }
            if (!ensure_parent_directory_exists(m, m->session_write_archive_path))
                return false;

            // Serialize to a sibling temp file and rename() atomically so SIGTERM or a crash
            // cannot truncate or corrupt an existing archive on disk.
            std::string tmpStr = m->session_write_archive_path + ".tmp." + std::to_string((unsigned long)getpid());
            NSString *tmpPath = [NSString stringWithUTF8String:tmpStr.c_str()];
            if (tmpPath == nil)
                return false;
            NSURL *tmpUrl = [NSURL fileURLWithPath:tmpPath];
            NSError *serErr = nil;
            BOOL ok = serialize_session_archive_to_url_locked(m, tmpUrl, &serErr);
            if (!ok) {
                unlink(tmpStr.c_str());
                __atomic_store_n(&m->binary_archive_dirty, false, __ATOMIC_RELEASE);
                m->binary_archive_pending_adds = 0u;
                m->binary_archive_quiet_frames = 0u;
                const char *errStr = (serErr != nil && serErr.localizedDescription != nil)
                                         ? serErr.localizedDescription.UTF8String
                                         : "unknown error";
                if (strstr(errStr, "Nothing to serialize") == 0) {
                    log_text(m, "metal: binary archive serializeToURL error for '%s': %s",
                             m->session_write_archive_path.c_str(), errStr);
                }
                return false;
            }
            struct stat tmp_st = {};
            const uint64_t tmp_size = (stat(tmpStr.c_str(), &tmp_st) == 0 && tmp_st.st_size > 0)
                                          ? (uint64_t)tmp_st.st_size
                                          : 0ull;
            if (rename(tmpStr.c_str(), m->session_write_archive_path.c_str()) != 0) {
                const int err_no = errno;
                unlink(tmpStr.c_str());
                log_text(m, "metal: binary archive rename '%s' -> '%s' errno=%d",
                         tmpStr.c_str(), m->session_write_archive_path.c_str(), err_no);
                return false;
            }
            if (tmp_size > 0ull && m->session_write_archive_path == m->binary_archive_path)
                m->binary_archive_loaded_size = tmp_size;
            __atomic_store_n(&m->binary_archive_dirty, false, __ATOMIC_RELEASE);
            m->binary_archive_pending_adds = 0u;
            m->binary_archive_quiet_frames = 0u;
            return true;
        }
    }
    return false;
}

bool persist_binary_archive(s_metal_state *m)
{
    if (m == 0 || m->binary_archive == nil || m->session_write_archive_path.empty() ||
        !__atomic_load_n(&m->binary_archive_dirty, __ATOMIC_RELAXED))
        return false;
    s_metal_mutex_guard lock(&m->compiler_mutex, m->has_compiler_mutex);
    return persist_binary_archive_locked(m);
}

void rebuild_archive_nsarrays(s_metal_state *m)
{
    if (m == 0)
        return;
    if (!m->loaded_binary_archives.empty()) {
        NSMutableArray<id<MTLBinaryArchive>> *arr =
            [NSMutableArray arrayWithCapacity:(NSUInteger)m->loaded_binary_archives.size()];
        for (id<MTLBinaryArchive> a : m->loaded_binary_archives) {
            if (a != nil)
                [arr addObject:a];
        }
        m->loaded_archives_nsarray = arr.count > 0u ? [arr copy] : nil;
    } else {
        m->loaded_archives_nsarray = nil;
    }

    NSMutableArray<id<MTLBinaryArchive>> *allArr = [NSMutableArray array];
    if (m->loaded_archives_nsarray != nil)
        [allArr addObjectsFromArray:m->loaded_archives_nsarray];
    if (m->binary_archive != nil)
        [allArr addObject:m->binary_archive];
    m->all_archives_nsarray = allArr.count > 0u ? [allArr copy] : nil;
}

void init_binary_archive(s_metal_state *m, id<MTLDevice> dev, const struct s_gpu_backend_create_info *info)
{
    if (m == 0 || dev == nil)
        return;
    if (@available(macOS 11.0, *)) {
        bool explicit_env = false;
        m->binary_archive_path = resolve_binary_archive_path(&explicit_env);
        m->session_write_archive_path = m->binary_archive_path;
        m->binary_archive_loaded_size = 0ull;
        __atomic_store_n(&m->binary_archive_dirty, false, __ATOMIC_RELAXED);
        m->binary_archive_pending_adds = 0u;
        m->binary_archive_quiet_frames = 0u;
        m->loaded_binary_archives.clear();
        m->loaded_archives_nsarray = nil;
        m->all_archives_nsarray = nil;

        const std::string seed_path = !explicit_env && !m->binary_archive_path.empty()
                                          ? find_bundled_seed_archive_path()
                                          : std::string();
        if (!seed_path.empty())
            seed_archive_if_missing_or_smaller(m, seed_path, m->binary_archive_path);

        auto try_load_path = [&](const std::string &path, bool log_on_success) -> id<MTLBinaryArchive> {
            struct stat st = {};
            if (path.empty() || stat(path.c_str(), &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0)
                return nil;
            NSString *pathStr = [NSString stringWithUTF8String:path.c_str()];
            if (pathStr == nil)
                return nil;
            MTLBinaryArchiveDescriptor *bad = [[MTLBinaryArchiveDescriptor alloc] init];
            bad.url = [NSURL fileURLWithPath:pathStr];
            NSError *err = nil;
            id<MTLBinaryArchive> arch = [dev newBinaryArchiveWithDescriptor:bad error:&err];
            if (arch == nil) {
                log_text(m, "metal: ignoring unreadable binary archive '%s' (%s); starting fresh",
                         path.c_str(),
                         err != nil ? err.localizedDescription.UTF8String : "unknown error");
                return nil;
            }
            if (log_on_success) {
                log_text(m, "metal: loaded binary archive (%lld bytes) from %s",
                         (long long)st.st_size, path.c_str());
                m->binary_archive_loaded_size = (uint64_t)st.st_size;
            }
            return arch;
        };

        auto try_load_mem = [&]() -> id<MTLBinaryArchive> {
            if (info == 0 || info->pipeline_cache_data == 0 || info->pipeline_cache_size == 0u)
                return nil;
            NSString *tmpPath = [NSTemporaryDirectory()
                stringByAppendingPathComponent:[NSString stringWithFormat:@"halo3_mtl_init_%d_%p.bin",
                                                                          (int)getpid(), (void *)m]];
            NSURL *url = [NSURL fileURLWithPath:tmpPath];
            NSData *blob = [NSData dataWithBytes:info->pipeline_cache_data length:info->pipeline_cache_size];
            id<MTLBinaryArchive> arch = nil;
            if ([blob writeToURL:url atomically:YES]) {
                MTLBinaryArchiveDescriptor *bad = [[MTLBinaryArchiveDescriptor alloc] init];
                bad.url = url;
                arch = [dev newBinaryArchiveWithDescriptor:bad error:nil];
                [[NSFileManager defaultManager] removeItemAtURL:url error:nil];
            }
            return arch;
        };

        struct stat base_st = {};
        const bool disk_exists = !m->binary_archive_path.empty() &&
                                 stat(m->binary_archive_path.c_str(), &base_st) == 0 &&
                                 S_ISREG(base_st.st_mode) && base_st.st_size > 0;
        const bool has_mem = (info != 0 && info->pipeline_cache_data != 0 && info->pipeline_cache_size > 0u);

        const bool prefer_disk = disk_exists &&
                                 (explicit_env || !has_mem ||
                                  (uint64_t)base_st.st_size >= (uint64_t)info->pipeline_cache_size);
        bool base_loaded = false;
        if (prefer_disk) {
            id<MTLBinaryArchive> disk_arch = try_load_path(m->binary_archive_path, true);
            if (disk_arch != nil) {
                m->loaded_binary_archives.push_back(disk_arch);
                base_loaded = true;
            } else if (has_mem) {
                id<MTLBinaryArchive> mem_arch = try_load_mem();
                if (mem_arch != nil)
                    m->loaded_binary_archives.push_back(mem_arch);
            }
        } else if (has_mem) {
            id<MTLBinaryArchive> mem_arch = try_load_mem();
            if (mem_arch != nil) {
                m->loaded_binary_archives.push_back(mem_arch);
            } else if (disk_exists) {
                id<MTLBinaryArchive> disk_arch = try_load_path(m->binary_archive_path, true);
                if (disk_arch != nil) {
                    m->loaded_binary_archives.push_back(disk_arch);
                    base_loaded = true;
                }
            }
        }

        // If the writable base path failed to load or wasn't created (e.g., read-only HOME),
        // fall back to loading the bundled seed archive directly as read-only.
        if (!base_loaded && !seed_path.empty() && seed_path != m->binary_archive_path) {
            id<MTLBinaryArchive> seed_arch = try_load_path(seed_path, true);
            if (seed_arch != nil) {
                m->loaded_binary_archives.push_back(seed_arch);
                for (uint32_t s = 1u; s <= k_binary_archive_max_shards; s++) {
                    id<MTLBinaryArchive> s_arch = try_load_path(binary_archive_shard_path(seed_path, s), false);
                    if (s_arch != nil)
                        m->loaded_binary_archives.push_back(s_arch);
                }
            }
        }

        if (base_loaded) {
            // Load any companion delta shards (.d1..dN) and choose the next free delta shard
            // so we never re-serialize or overwrite the read-only base archive.
            std::string chosen_write;
            uint32_t loaded_shards = 0u;
            for (uint32_t s = 1u; s <= k_binary_archive_max_shards; s++) {
                const std::string sp = binary_archive_shard_path(m->binary_archive_path, s);
                id<MTLBinaryArchive> s_arch = try_load_path(sp, false);
                if (s_arch != nil) {
                    m->loaded_binary_archives.push_back(s_arch);
                    loaded_shards++;
                } else if (chosen_write.empty()) {
                    chosen_write = sp;
                }
            }
            if (chosen_write.empty())
                chosen_write = binary_archive_shard_path(m->binary_archive_path, k_binary_archive_max_shards);
            m->session_write_archive_path = chosen_write;
            if (loaded_shards > 0u) {
                log_text(m, "metal: loaded %u binary archive delta shard(s)", loaded_shards);
            }
        }

        // Always create a fresh in-memory mutable archive for this session's lookups.
        MTLBinaryArchiveDescriptor *bad = [[MTLBinaryArchiveDescriptor alloc] init];
        bad.url = nil;
        m->binary_archive = [dev newBinaryArchiveWithDescriptor:bad error:nil];
        rebuild_archive_nsarrays(m);
    }
}

void track_live_buffer(s_metal_state *m, s_gpu_buffer *buf)
{
    if (m == 0 || buf == 0)
        return;
    s_metal_mutex_guard lock(&m->live_buffers_mutex, m->has_live_buffers_mutex);
    m->live_buffers.push_back(buf);
}

void untrack_live_buffer(s_metal_state *m, s_gpu_buffer *buf)
{
    if (m == 0 || buf == 0)
        return;
    s_metal_mutex_guard lock(&m->live_buffers_mutex, m->has_live_buffers_mutex);
    auto it = std::find(m->live_buffers.begin(), m->live_buffers.end(), buf);
    if (it != m->live_buffers.end()) {
        *it = m->live_buffers.back();
        m->live_buffers.pop_back();
    }
}

void mark_live_buffers_resident_render(s_metal_state *m, id<MTLRenderCommandEncoder> enc)
{
    if (m == 0 || !m->has_bda || enc == nil)
        return;
    s_metal_mutex_guard lock(&m->live_buffers_mutex, m->has_live_buffers_mutex);
    if (m->live_buffers.empty())
        return;
    m->live_buffers_scratch.clear();
    m->live_buffers_write_scratch.clear();
    m->live_buffers_scratch.reserve(m->live_buffers.size());
    for (s_gpu_buffer *b : m->live_buffers) {
        if (b != 0 && b->buffer != nil) {
            if ((b->usage & k_gpu_buffer_storage) != 0u)
                m->live_buffers_write_scratch.push_back(b->buffer);
            else
                m->live_buffers_scratch.push_back(b->buffer);
        }
    }
    if (!m->live_buffers_scratch.empty()) {
        [enc useResources:m->live_buffers_scratch.data()
                    count:(NSUInteger)m->live_buffers_scratch.size()
                    usage:MTLResourceUsageRead
                   stages:(MTLRenderStageVertex | MTLRenderStageFragment)];
    }
    if (!m->live_buffers_write_scratch.empty()) {
        [enc useResources:m->live_buffers_write_scratch.data()
                    count:(NSUInteger)m->live_buffers_write_scratch.size()
                    usage:(MTLResourceUsageRead | MTLResourceUsageWrite)
                   stages:(MTLRenderStageVertex | MTLRenderStageFragment)];
    }
}

void mark_live_buffers_resident_compute(s_metal_state *m, id<MTLComputeCommandEncoder> enc)
{
    if (m == 0 || !m->has_bda || enc == nil)
        return;
    s_metal_mutex_guard lock(&m->live_buffers_mutex, m->has_live_buffers_mutex);
    if (m->live_buffers.empty())
        return;
    m->live_buffers_scratch.clear();
    m->live_buffers_write_scratch.clear();
    m->live_buffers_scratch.reserve(m->live_buffers.size());
    for (s_gpu_buffer *b : m->live_buffers) {
        if (b != 0 && b->buffer != nil) {
            if ((b->usage & k_gpu_buffer_storage) != 0u)
                m->live_buffers_write_scratch.push_back(b->buffer);
            else
                m->live_buffers_scratch.push_back(b->buffer);
        }
    }
    if (!m->live_buffers_scratch.empty()) {
        [enc useResources:m->live_buffers_scratch.data()
                    count:(NSUInteger)m->live_buffers_scratch.size()
                    usage:MTLResourceUsageRead];
    }
    if (!m->live_buffers_write_scratch.empty()) {
        [enc useResources:m->live_buffers_write_scratch.data()
                    count:(NSUInteger)m->live_buffers_write_scratch.size()
                    usage:(MTLResourceUsageRead | MTLResourceUsageWrite)];
    }
}

void mark_single_buffer_resident_if_active(s_metal_state *m, id<MTLBuffer> mtl_buf, uint32_t usage)
{
    if (m == 0 || !m->has_bda || m->recording == 0 || mtl_buf == nil)
        return;
    const MTLResourceUsage mtl_usage =
        (usage & k_gpu_buffer_storage) != 0u ? (MTLResourceUsageRead | MTLResourceUsageWrite) : MTLResourceUsageRead;
    if (m->encoder_kind == k_encoder_render && m->render_enc != nil) {
        if (m->render_bda_marked) {
            [m->render_enc useResource:mtl_buf
                                 usage:mtl_usage
                                stages:(MTLRenderStageVertex | MTLRenderStageFragment)];
        }
    } else if (m->encoder_kind == k_encoder_compute && m->compute_enc != nil) {
        if (m->compute_bda_marked)
            [m->compute_enc useResource:mtl_buf usage:mtl_usage];
    }
}

// ---- backend operations ----

void mark_serial_completed(s_metal_state *m, uint32_t serial)
{
    if (m == 0 || serial == 0u)
        return;
    uint32_t cur = __atomic_load_n(&m->last_completed_serial, __ATOMIC_RELAXED);
    while (serial > cur &&
           !__atomic_compare_exchange_n(&m->last_completed_serial, &cur, serial,
                                        true, __ATOMIC_RELEASE, __ATOMIC_RELAXED)) {
    }
}

uint64_t sum_occlusion_record(const s_metal_state *m, const s_metal_frame &frame,
                              const s_metal_occlusion_record &rec)
{
    if (frame.visibility_buf == nil || frame.visibility_buf.contents == 0)
        return 0u;
    const uint64_t *slot_values = (const uint64_t *)frame.visibility_buf.contents;
    uint64_t total = 0u;
    const uint32_t sc = rec.slot_count <= k_metal_occlusion_record_slots
                            ? rec.slot_count
                            : k_metal_occlusion_record_slots;
    for (uint32_t s = 0u; s < sc; s++) {
        const uint32_t slot = rec.slots[s];
        if (slot >= k_metal_occlusion_usable_slots)
            continue;
        if (m->intel_visibility_counter_pair) {
            const uint32_t end_slot = rec.end_slots[s];
            if (end_slot < k_metal_occlusion_usable_slots) {
                // Intel Gen9 Metal writes -PS_DEPTH_COUNT at Counting begin without adding +PS_DEPTH_COUNT on Disabled.
                total += (slot_values[slot] - slot_values[end_slot]);
            }
        } else {
            total += slot_values[slot];
        }
    }
    return total;
}

void occlusion_resume(s_metal_state *m)
{
    if (m == 0 || m->occlusion_active == 0u || m->occlusion_running != 0u)
        return;
    if (m->rendering == 0u || m->render_enc == nil)
        return;
    s_metal_frame &frame = m->frames[m->frame_index];
    if (frame.visibility_buf == nil || m->occlusion_active > frame.occlusion_records)
        return;
    s_metal_occlusion_record &record = frame.records[m->occlusion_active - 1u];
    const uint32_t needed_slots = m->intel_visibility_counter_pair ? 2u : 1u;
    if (frame.occlusion_slots + needed_slots > k_metal_occlusion_usable_slots ||
        record.slot_count >= k_metal_occlusion_record_slots) {
        return;
    }
    const uint32_t slot = frame.occlusion_slots++;
    record.slots[record.slot_count] = slot;
    record.end_slots[record.slot_count] = k_metal_occlusion_scratch_slot;
    record.slot_count++;
    [m->render_enc setVisibilityResultMode:MTLVisibilityResultModeCounting
                                    offset:(NSUInteger)slot * sizeof(uint64_t)];
    m->occlusion_running = slot + 1u;
}

void occlusion_suspend(s_metal_state *m)
{
    if (m == 0 || m->occlusion_running == 0u)
        return;
    if (m->encoder_kind == k_encoder_render && m->render_enc != nil) {
        if (m->intel_visibility_counter_pair) {
            s_metal_frame &frame = m->frames[m->frame_index];
            if (m->occlusion_active > 0u && m->occlusion_active <= frame.occlusion_records) {
                s_metal_occlusion_record &record = frame.records[m->occlusion_active - 1u];
                if (record.slot_count > 0u && frame.occlusion_slots < k_metal_occlusion_usable_slots) {
                    const uint32_t end_slot = frame.occlusion_slots++;
                    record.end_slots[record.slot_count - 1u] = end_slot;
                    [m->render_enc setVisibilityResultMode:MTLVisibilityResultModeCounting
                                                    offset:(NSUInteger)end_slot * sizeof(uint64_t)];
                }
            }
            [m->render_enc setVisibilityResultMode:MTLVisibilityResultModeDisabled
                                            offset:(NSUInteger)k_metal_occlusion_scratch_slot * sizeof(uint64_t)];
        } else {
            [m->render_enc setVisibilityResultMode:MTLVisibilityResultModeDisabled offset:0u];
        }
    }
    m->occlusion_running = 0u;
}

void end_active_encoder(s_metal_state *m)
{
    if (m == 0)
        return;
    const uint32_t prev_kind = m->encoder_kind;
    switch (prev_kind) {
    case k_encoder_render:
        occlusion_suspend(m);
        if (m->render_enc != nil)
            [m->render_enc endEncoding];
        m->render_enc = nil;
        break;
    case k_encoder_compute:
        if (m->compute_enc != nil) {
            if (m->storage_fence != nil) {
                [m->compute_enc updateFence:m->storage_fence];
                m->storage_fence_pending = true;
            }
            [m->compute_enc endEncoding];
        }
        m->compute_enc = nil;
        m->compute_needs_barrier = false;
        break;
    case k_encoder_blit:
        if (m->blit_enc != nil) {
            if (m->storage_fence != nil) {
                [m->blit_enc updateFence:m->storage_fence];
                m->storage_fence_pending = true;
            }
            [m->blit_enc endEncoding];
        }
        m->blit_enc = nil;
        break;
    default:
        break;
    }
    m->encoder_kind = k_encoder_none;

    if (prev_kind != k_encoder_none && m->profile_gpu_frame != 0u && m->frame_serial == m->profile_gpu_frame &&
        m->active_cb != nil) {
        id<MTLCommandBuffer> cb = m->active_cb;
        [cb commit];
        [cb waitUntilCompleted];
        double ms = 0.0;
        if (@available(macOS 10.15, *)) {
            if (cb.GPUEndTime > cb.GPUStartTime && cb.GPUStartTime > 0.0)
                ms = (cb.GPUEndTime - cb.GPUStartTime) * 1000.0;
        }
        const char *kname = prev_kind == k_encoder_render ? "render" : (prev_kind == k_encoder_compute ? "compute" : "blit");
        log_text(m, "metal: [gpu-prof] f=%u pass=%u kind=%s %ux%u colors=%u draws=%u barriers=%u gpu=%.3fms",
                 m->frame_serial, m->profile_pass_idx++, kname, m->rendering_width, m->rendering_height,
                 m->rendering_color_count, m->profile_pass_draws, m->profile_pass_barriers, ms);
        m->profile_pass_draws = 0u;
        m->profile_pass_barriers = 0u;
        m->active_cb = [m->queue commandBuffer];
    }
}

void end_render_pass_if_active(s_metal_state *m)
{
    if (m == 0 || m->rendering == 0u)
        return;
    end_active_encoder(m);
    m->rendering = 0u;
    m->rendering_width = 0u;
    m->rendering_height = 0u;
    m->rendering_color_count = 0u;
    m->rendering_depth = 0;
    memset(m->rendering_colors, 0, sizeof(m->rendering_colors));
}

id<MTLComputeCommandEncoder> ensure_compute_encoder(s_metal_state *m, const char *caller)
{
    if (m == 0 || m->recording == 0 || m->active_cb == nil) {
        log_text(m, "metal: %s called outside frame_begin / frame_end", caller);
        return nil;
    }
    end_render_pass_if_active(m);
    if (m->encoder_kind == k_encoder_compute && m->compute_enc != nil)
        return m->compute_enc;
    end_active_encoder(m);
    m->compute_enc = [m->active_cb computeCommandEncoderWithDispatchType:MTLDispatchTypeConcurrent];
    if (m->compute_enc == nil) {
        log_text(m, "metal: computeCommandEncoder failed in %s", caller);
        return nil;
    }
    m->encoder_kind = k_encoder_compute;
    m->compute_bindings_dirty = true;
    m->compute_bda_marked = false;
    m->compute_pass_serial++;
    if (m->compute_pass_serial == 0u)
        m->compute_pass_serial = 1u;
    if (m->storage_fence != nil && m->storage_fence_pending) {
        [m->compute_enc waitForFence:m->storage_fence];
        m->storage_fence_pending = false;
    }
    return m->compute_enc;
}

id<MTLBlitCommandEncoder> ensure_blit_encoder(s_metal_state *m, const char *caller)
{
    if (m == 0 || m->recording == 0 || m->active_cb == nil) {
        log_text(m, "metal: %s called outside frame_begin / frame_end", caller);
        return nil;
    }
    end_render_pass_if_active(m);
    if (m->encoder_kind == k_encoder_blit && m->blit_enc != nil)
        return m->blit_enc;
    end_active_encoder(m);
    m->blit_enc = [m->active_cb blitCommandEncoder];
    if (m->blit_enc == nil) {
        log_text(m, "metal: blitCommandEncoder failed in %s", caller);
        return nil;
    }
    m->encoder_kind = k_encoder_blit;
    if (m->storage_fence != nil && m->storage_fence_pending) {
        [m->blit_enc waitForFence:m->storage_fence];
        m->storage_fence_pending = false;
    }
    return m->blit_enc;
}

void destroy_frame_retired(s_metal_state *m, s_metal_frame &f)
{
    for (s_gpu_buffer *buf : f.retired_buffers) {
        if (buf != 0) {
            untrack_live_buffer(m, buf);
            buf->owner = 0;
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
            img->stencil_view = nil;
            img->sampled_view = nil;
            img->view = nil;
            img->texture = nil;
            delete img;
        }
    }
    f.retired_images.clear();
    for (s_metal_bind_group *bg : f.frame_bind_groups) {
        delete bg;
    }
    f.frame_bind_groups.clear();
    f.retired_tess_buffers.clear();
    f.tess_factor_cursor = 0u;
    f.retired_upload_buffers.clear();
    f.staging_cursor = 0u;
}

id<MTLBlitCommandEncoder> ensure_upload_blit(s_metal_state *m)
{
    if (m == 0 || m->recording == 0 || m->queue == nil)
        return nil;
    s_metal_frame &f = m->frames[m->frame_index];
    if (f.upload_blit_enc != nil)
        return f.upload_blit_enc;
    if (f.upload_cb == nil) {
        f.upload_cb = [m->queue commandBuffer];
        if (f.upload_cb == nil)
            return nil;
    }
    f.upload_blit_enc = [f.upload_cb blitCommandEncoder];
    if (f.upload_blit_enc == nil)
        f.upload_cb = nil;
    return f.upload_blit_enc;
}

id<MTLBuffer> staging_ring_alloc(s_metal_state *m, s_metal_frame &f, NSUInteger size, NSUInteger align,
                                 NSUInteger *out_offset)
{
    if (out_offset != 0)
        *out_offset = 0u;
    if (m == 0 || m->device == nil)
        return nil;
    const NSUInteger a = align > 0u ? align : 16u;
    const NSUInteger aligned = (f.staging_cursor + a - 1u) & ~(a - 1u);
    if (size <= k_metal_staging_ring_size) {
        if (f.staging_ring == nil) {
            f.staging_ring =
                [m->device newBufferWithLength:k_metal_staging_ring_size options:MTLResourceStorageModeShared];
        }
        if (f.staging_ring != nil && aligned + size <= k_metal_staging_ring_size) {
            f.staging_cursor = aligned + size;
            if (out_offset != 0)
                *out_offset = aligned;
            return f.staging_ring;
        }
    }
    id<MTLBuffer> overflow = [m->device newBufferWithLength:size options:MTLResourceStorageModeShared];
    if (overflow == nil)
        return nil;
    f.retired_upload_buffers.push_back(overflow);
    return overflow;
}

void flush_pending_uploads_sync(s_metal_state *m)
{
    if (m == 0 || m->recording == 0 || m->frame_count == 0u)
        return;
    s_metal_frame &f = m->frames[m->frame_index];
    if (f.upload_blit_enc != nil) {
        [f.upload_blit_enc endEncoding];
        f.upload_blit_enc = nil;
    }
    if (f.upload_cb != nil) {
        [f.upload_cb commit];
        [f.upload_cb waitUntilCompleted];
        f.upload_cb = nil;
    }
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
                flush_pending_uploads_sync(m);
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
                if (f.submitted_upload_cb != nil) {
                    [f.submitted_upload_cb waitUntilCompleted];
                    f.submitted_upload_cb = nil;
                }
                if (f.submitted_cb != nil) {
                    [f.submitted_cb waitUntilCompleted];
                    f.submitted_cb = nil;
                }
                if (f.semaphore_acquired && f.semaphore != nil) {
                    dispatch_semaphore_wait(f.semaphore, DISPATCH_TIME_FOREVER);
                    dispatch_semaphore_signal(f.semaphore);
                    f.semaphore_acquired = false;
                }
                destroy_frame_retired(m, f);
                f.staging_ring = nil;
                f.tess_factor_buf = nil;
                f.tess_factor_capacity = 0u;
                f.tess_factor_cursor = 0u;
                f.visibility_buf = nil;
                f.occlusion_slots = 0u;
        m->storage_fence_pending = false;
        m->profile_pass_idx = 0u;
        m->profile_pass_draws = 0u;
        m->profile_pass_barriers = 0u;
                f.occlusion_records = 0u;
                f.results_serial = 0u;
                f.result_count = 0u;
                f.semaphore = nil;
            }
            for (s_metal_bind_group *bg : m->cached_bind_groups)
                delete bg;
            m->cached_bind_groups.clear();
            for (s_metal_shader *sh : m->pack_shaders)
                delete sh;
            m->pack_shaders.clear();
            m->helper_pipelines.clear();
            if (m->has_xenos_layout) {
                delete (s_metal_pipeline_layout *)m->xenos_layout.layout;
                delete (s_metal_bind_layout *)m->xenos_layout.constants;
                delete (s_metal_bind_layout *)m->xenos_layout.textures;
                m->has_xenos_layout = false;
            }
            {
                s_metal_mutex_guard ds_lock(&m->ds_cache_mutex, m->has_ds_cache_mutex);
                m->ds_cache.clear();
            }
            {
                s_metal_mutex_guard buf_lock(&m->live_buffers_mutex, m->has_live_buffers_mutex);
                for (s_gpu_buffer *b : m->live_buffers) {
                    if (b != 0)
                        b->owner = 0;
                }
                m->live_buffers.clear();
                m->live_buffers_scratch.clear();
                m->live_buffers_write_scratch.clear();
            }
            m->current_drawable = nil;
            if (m->swapchain_image != 0) {
                m->swapchain_image->swizzled_view = nil;
                m->swapchain_image->array_view = nil;
                m->swapchain_image->stencil_view = nil;
                m->swapchain_image->sampled_view = nil;
                m->swapchain_image->view = nil;
                m->swapchain_image->texture = nil;
                delete m->swapchain_image;
                m->swapchain_image = 0;
            }
            m->layer = nil;
            m->swapchain_active = false;
            m->drawable_presented = false;
            m->present_pending = false;
            persist_binary_archive(m);
            m->session_rpds.clear();
            m->session_rpd_buckets.clear();
            m->session_cpds.clear();
            m->session_cpd_fns.clear();
            m->loaded_binary_archives.clear();
            m->loaded_archives_nsarray = nil;
            m->all_archives_nsarray = nil;
            m->binary_archive = nil;
            if (!m->binary_archive_cache_tmp_path.empty()) {
                unlink(m->binary_archive_cache_tmp_path.c_str());
                m->binary_archive_cache_tmp_path.clear();
            }
            m->blit_pso = nil;
            m->blit_sampler = nil;
            m->blit_vs = nil;
            m->blit_fs = nil;
            m->clear_pipelines.clear();
            m->clear_vs = nil;
            m->clear_fs = nil;
            m->water_tess_pso = nil;
            m->water_tess_pso_attempted = false;
        }
        if (m->has_live_buffers_mutex) {
            pthread_mutex_destroy(&m->live_buffers_mutex);
            m->has_live_buffers_mutex = false;
        }
        if (m->has_ds_cache_mutex) {
            pthread_mutex_destroy(&m->ds_cache_mutex);
            m->has_ds_cache_mutex = false;
        }
        if (m->has_compiler_mutex) {
            pthread_mutex_destroy(&m->compiler_mutex);
            m->has_compiler_mutex = false;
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
        flush_pending_uploads_sync(m);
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
    s_metal_state *m = mtl(gpu);
    if (size == 0)
        return k_gpu_error;
    if (m == 0 || m->binary_archive == nil) {
        *size = 0;
        return k_gpu_unsupported;
    }
    @autoreleasepool {
        if (@available(macOS 11.0, *)) {
            s_metal_mutex_guard lock(&m->compiler_mutex, m->has_compiler_mutex);
            NSData *blob = nil;
            if (!m->binary_archive_path.empty()) {
                if (__atomic_load_n(&m->binary_archive_dirty, __ATOMIC_RELAXED))
                    persist_binary_archive_locked(m);
                NSString *diskPath = [NSString stringWithUTF8String:m->binary_archive_path.c_str()];
                if (diskPath != nil && [[NSFileManager defaultManager] fileExistsAtPath:diskPath])
                    blob = [NSData dataWithContentsOfFile:diskPath];
            }
            if (blob == nil) {
                if (m->binary_archive_cache_tmp_path.empty()) {
                    NSString *tmpPath = [NSTemporaryDirectory()
                        stringByAppendingPathComponent:[NSString stringWithFormat:@"halo3_mtl_archive_%d_%p.bin",
                                                                                  (int)getpid(), (void *)m]];
                    if (tmpPath != nil)
                        m->binary_archive_cache_tmp_path = tmpPath.UTF8String;
                }
                if (m->binary_archive_cache_tmp_path.empty()) {
                    *size = 0;
                    return k_gpu_error;
                }
                NSString *tmpPath = [NSString stringWithUTF8String:m->binary_archive_cache_tmp_path.c_str()];
                NSURL *url = [NSURL fileURLWithPath:tmpPath];
                NSError *err = nil;
                BOOL ok = serialize_session_archive_to_url_locked(m, url, &err);
                if (!ok) {
                    if (err == nil && m->session_rpds.empty() && m->session_cpds.empty()) {
                        *size = 0;
                        return k_gpu_ok;
                    }
                    log_text(m, "metal: op_get_pipeline_cache serializeToURL failed: %s",
                             err != nil ? err.localizedDescription.UTF8String : "unknown error");
                    *size = 0;
                    return k_gpu_error;
                }
                blob = [NSData dataWithContentsOfURL:url];
            }
            if (blob == nil) {
                *size = 0;
                return k_gpu_error;
            }
            const size_t total = (size_t)blob.length;
            if (data == 0) {
                *size = total;
                return k_gpu_ok;
            }
            const size_t cap = *size;
            *size = total;
            if (cap < total) {
                if (cap > 0u)
                    memcpy(data, blob.bytes, cap);
                return k_gpu_incomplete;
            }
            if (total > 0u)
                memcpy(data, blob.bytes, total);
            return k_gpu_ok;
        }
        *size = 0;
        return k_gpu_unsupported;
    }
}

uint32_t op_pipelines_created(const s_gpu_backend *gpu)
{
    const s_metal_state *m = mtl(gpu);
    return m != 0 ? __atomic_load_n(&m->pipelines_created, __ATOMIC_RELAXED) : 0u;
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
        if ((usage & k_gpu_buffer_storage) != 0u && m->storage_fence != nil)
            options |= MTLResourceHazardTrackingModeUntracked;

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
        buf->owner = m;
        buf->mapped = (memory_usage != k_gpu_memory_gpu) ? mtl_buf.contents : 0;
        if ((usage & k_gpu_buffer_storage) != 0u && usage != k_gpu_buffer_storage) {
            track_live_buffer(m, buf);
            mark_single_buffer_resident_if_active(m, mtl_buf, usage);
        }
        m->stats.memory_allocations++;
        return buf;
    }
}

void op_buffer_destroy(s_gpu_backend *gpu, s_gpu_buffer *buffer)
{
    if (buffer == 0)
        return;
    s_metal_state *m = gpu != 0 ? mtl(gpu) : (s_metal_state *)buffer->owner;
    untrack_live_buffer(m, buffer);
    buffer->owner = 0;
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
        flush_pending_uploads_sync(m);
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

    const bool first_upload = (buffer->uploads++ == 0u);
    const bool pending = (buffer->upload_serial == m->frame_serial && m->recording != 0u);
    const bool use_upload_cb = (first_upload || pending);
    if (m->recording != 0u && (m->rendering == 0u || use_upload_cb)) {
        @autoreleasepool {
            id<MTLBlitCommandEncoder> blit = use_upload_cb ? ensure_upload_blit(m)
                                                           : ensure_blit_encoder(m, "buffer_upload");
            if (blit != nil) {
                s_metal_frame &f = m->frames[m->frame_index];
                NSUInteger staging_off = 0u;
                id<MTLBuffer> staging = staging_ring_alloc(m, f, size, 16u, &staging_off);
                if (staging == nil)
                    return k_gpu_out_of_memory;
                memcpy((uint8_t *)staging.contents + staging_off, data, size);
                [blit copyFromBuffer:staging
                        sourceOffset:staging_off
                            toBuffer:buffer->buffer
                   destinationOffset:offset
                                size:size];
                if (use_upload_cb)
                    buffer->upload_serial = m->frame_serial;
                m->stats.deferred_uploads++;
                return k_gpu_ok;
            }
        }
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
        if (m->recording == 0u) {
            id<MTLBuffer> keep_staging = staging;
            [cb addCompletedHandler:^(id<MTLCommandBuffer> completed) {
                (void)completed;
                (void)keep_staging;
            }];
            [cb commit];
            m->stats.deferred_uploads++;
            return k_gpu_ok;
        }
        [cb commit];
        [cb waitUntilCompleted];
        m->stats.immediate_submits++;
        return cb.error != nil ? k_gpu_error : k_gpu_ok;
    }
}

void op_buffer_device_address(const s_gpu_backend *gpu, const s_gpu_buffer *buffer, uint32_t *out_lo, uint32_t *out_hi)
{
    uint64_t addr = 0ull;
    const s_metal_state *m = gpu != 0 ? mtl(gpu) : 0;
    if (m != 0 && m->has_bda && buffer != 0 && buffer->buffer != nil) {
        if (@available(macOS 13.0, *))
            addr = (uint64_t)buffer->buffer.gpuAddress;
    }
    if (out_lo != 0)
        *out_lo = (uint32_t)(addr & 0xffffffffu);
    if (out_hi != 0)
        *out_hi = (uint32_t)(addr >> 32);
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
        img->packed16_rgba8 = format_is_packed16(norm.format) && !device_supports_packed16(m->device);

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
    image->stencil_view = nil;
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

// ---- shader compilation, pipelines, and bind group helpers ----

size_t find_matching_paren(const std::string &s, size_t open_idx)
{
    int depth = 0;
    for (size_t i = open_idx; i < s.size(); i++) {
        if (s[i] == '(')
            depth++;
        else if (s[i] == ')') {
            depth--;
            if (depth == 0)
                return i;
        }
    }
    return std::string::npos;
}

void replace_all_substr(std::string &s, const std::string &from, const std::string &to)
{
    size_t pos = 0;
    while ((pos = s.find(from, pos)) != std::string::npos) {
        s.replace(pos, from.size(), to);
        pos += to.size();
    }
}

// AMD RDNA1 Metal compiler (libAMDIL902.dylib) crashes with EXC_BAD_ACCESS in
// llvm::ILTargetLowering::getPtrRsrcId when lowering loads/stores through
// integer-to-pointer BDA casts (`reinterpret_cast<[const ]device XeWords*>(as_type<ulong>(uint2(...)))`)
// sourced from constant buffer uint4 arrays (XeVertexFetch.stream[16] / XeSystem.memexport[4]).
// Work around an AMD Metal compiler bug where deeply nested spirv-cross alpha_test
// conditions (`if (!(((((<A> < <R>) && ((sys.alpha_test.x & 1u) != 0u)) || ... ) || (sys.alpha_test.x == 7u)))`)
// fail to execute `discard_fragment()` on some shaders (e.g. decorator_default / decorator_no_wind).
// Work around Halo 3's low-tap camera motion blur in `displacement_motion_blur` producing
// stepped double/triple after-images during fast cutscene camera pans and camera shake at
// ~25-30 FPS, while preserving `do_distortion` (tf0_2d) heat-haze / explosion / camo refraction.
// Opt out with HALO3_KEEP_MOTION_BLUR=1.
void rewrite_msl_motion_blur_afterimage(std::string &src)
{
    if (const char *keep = getenv("HALO3_KEEP_MOTION_BLUR")) {
        if (keep[0] == '1')
            return;
    }
    if (src.find("-0.50000762939453125") == std::string::npos ||
        src.find("tf3_2d.sample") == std::string::npos)
        return;
    const size_t eq_pos = src.find(".w != 0.0;");
    if (eq_pos == std::string::npos)
        return;
    const size_t line_start = src.rfind('\n', eq_pos);
    const size_t start = (line_start == std::string::npos) ? 0u : (line_start + 1u);
    const size_t bool_pos = src.find("bool ", start);
    if (bool_pos == std::string::npos || bool_pos >= eq_pos)
        return;
    const size_t assign_pos = src.find(" = ", bool_pos);
    if (assign_pos == std::string::npos || assign_pos >= eq_pos)
        return;
    src.replace(assign_pos + 3u, (eq_pos + 10u) - (assign_pos + 3u), "false;");
}

void rewrite_msl_alpha_test(std::string &src)
{
    static const char k_marker[] = ".alpha_test.x & 1u) != 0u))";
    if (src.find(k_marker) == std::string::npos)
        return;

    size_t pos = 0u;
    while ((pos = src.find("if (!(((((", pos)) != std::string::npos) {
        const size_t cond_start = pos;
        const size_t lt_pos = src.find(" < ", cond_start + 10u);
        const size_t amp_pos = src.find(") && ((", cond_start + 10u);
        const size_t m_pos = src.find(k_marker, cond_start + 10u);
        if (lt_pos == std::string::npos || amp_pos == std::string::npos || m_pos == std::string::npos ||
            lt_pos >= amp_pos || amp_pos >= m_pos) {
            pos += 10u;
            continue;
        }
        const std::string lhs = src.substr(cond_start + 10u, lt_pos - (cond_start + 10u));
        const std::string rhs = src.substr(lt_pos + 3u, amp_pos - (lt_pos + 3u));
        const std::string sys = src.substr(amp_pos + 7u, m_pos - (amp_pos + 7u));
        const std::string tail = ") || (" + sys + ".alpha_test.x == 7u)))";
        const size_t tail_pos = src.find(tail, m_pos + sizeof(k_marker) - 1u);
        if (tail_pos == std::string::npos || tail_pos - cond_start > 512u) {
            pos += 10u;
            continue;
        }
        const size_t cond_end = tail_pos + tail.size();
        const std::string replacement =
            "uint _at_cmp = (" + lhs + " < " + rhs + ") ? 1u : ((" + lhs + " == " + rhs +
            ") ? 2u : ((" + lhs + " > " + rhs + ") ? 4u : 0u));\n        if (" + sys +
            ".alpha_test.x != 7u && (" + sys + ".alpha_test.x & _at_cmp) == 0u)";
        src.replace(cond_start, cond_end - cond_start, replacement);
        pos = cond_start + replacement.size();
    }
}

// Replacing those uint4 slots with identically-sized 16-byte Metal pointer descriptors preserves
// the exact constant-buffer byte layout while giving AMDIL proper pointer resource descriptors.
std::string rewrite_msl_bda_structs(const std::string &src)
{
    static const char k_needle[] = "as_type<ulong>(";
    if (src.find(k_needle) == std::string::npos || src.find("struct XeWords") == std::string::npos)
        return src;

    std::string rewritten;
    rewritten.reserve(src.size() + 256u);
    bool rewrote_stream = false;
    bool rewrote_memexport = false;

    const std::string p_const = "reinterpret_cast<const device XeWords*>(";
    const std::string p_mut = "reinterpret_cast<device XeWords*>(";
    size_t pos = 0;
    while (pos < src.size()) {
        size_t hit = src.find(k_needle, pos);
        if (hit == std::string::npos) {
            rewritten.append(src, pos, src.size() - pos);
            break;
        }
        size_t cast_start = hit;
        bool has_cast = false;
        bool is_const_cast = false;
        if (hit >= p_const.size() && src.compare(hit - p_const.size(), p_const.size(), p_const) == 0) {
            cast_start = hit - p_const.size();
            has_cast = true;
            is_const_cast = true;
        } else if (hit >= p_mut.size() && src.compare(hit - p_mut.size(), p_mut.size(), p_mut) == 0) {
            cast_start = hit - p_mut.size();
            has_cast = true;
        }
        if (!has_cast) {
            rewritten.append(src, pos, hit - pos + 1u);
            pos = hit + 1u;
            continue;
        }
        size_t cast_open = hit - 1u;
        size_t cast_close = find_matching_paren(src, cast_open);
        size_t ulong_open = hit + sizeof(k_needle) - 2u; // '(' of as_type<ulong>(
        size_t ulong_close = find_matching_paren(src, ulong_open);
        if (cast_close == std::string::npos || ulong_close == std::string::npos || ulong_close > cast_close) {
            rewritten.append(src, pos, hit - pos + 1u);
            pos = hit + 1u;
            continue;
        }

        std::string inner = src.substr(ulong_open + 1u, ulong_close - ulong_open - 1u);
        if (inner.compare(0u, 6u, "uint2(") == 0 && inner.back() == ')')
            inner = inner.substr(6u, inner.size() - 7u);

        if (inner.size() > 3u && inner.compare(inner.size() - 3u, 3u, ".xy") == 0 &&
            inner.find(".stream[") != std::string::npos && inner.find(',') == std::string::npos) {
            rewritten.append(src, pos, cast_start - pos);
            rewritten.append(inner.substr(0, inner.size() - 3u));
            rewritten.append(".ptr");
            rewrote_stream = true;
            pos = cast_close + 1u;
            continue;
        }

        int depth = 0;
        size_t comma = std::string::npos;
        for (size_t i = 0; i < inner.size(); i++) {
            if (inner[i] == '(')
                depth++;
            else if (inner[i] == ')')
                depth--;
            else if (inner[i] == ',' && depth == 0) {
                comma = i;
                break;
            }
        }
        if (comma != std::string::npos) {
            std::string lo = inner.substr(0, comma);
            if (lo.find(".memexport[") != std::string::npos && lo.find(".z") != std::string::npos) {
                const char *null_ptr = is_const_cast ? ": (const device XeWords*)0" : ": (device XeWords*)0";
                replace_all_substr(lo, ".z", ".ptr");
                replace_all_substr(lo, ": 0u)", std::string(null_ptr) + ")");
                if (lo.size() >= 4u && lo.compare(lo.size() - 4u, 4u, ": 0u") == 0)
                    lo.replace(lo.size() - 4u, 4u, null_ptr);
                rewritten.append(src, pos, cast_start - pos);
                rewritten.append("(");
                rewritten.append(lo);
                rewritten.append(")");
                rewrote_memexport = true;
                pos = cast_close + 1u;
                continue;
            }
        }

        rewritten.append(src, pos, cast_close - pos + 1u);
        pos = cast_close + 1u;
    }

    if (!rewrote_stream && !rewrote_memexport)
        return src;

    std::string decls;
    if (rewrote_stream) {
        decls += "\n\nstruct XeStreamDesc\n{\n    device XeWords* ptr;\n    uint z;\n    uint w;\n};";
        replace_all_substr(rewritten, "uint4 stream[16];", "XeStreamDesc stream[16];");
    }
    if (rewrote_memexport) {
        decls += "\n\nstruct XeMemexportDesc\n{\n    uint x;\n    uint y;\n    device XeWords* ptr;\n};";
        replace_all_substr(rewritten, "uint4 memexport[4];", "XeMemexportDesc memexport[4];");
    }

    size_t xw_def = rewritten.find("struct XeWords\n{");
    if (xw_def == std::string::npos)
        xw_def = rewritten.find("struct XeWords {");
    if (xw_def != std::string::npos) {
        size_t semi = rewritten.find("};", xw_def);
        if (semi != std::string::npos)
            rewritten.insert(semi + 2u, decls);
    }
    return rewritten;
}

bool is_xpc_interrupted_error(NSError *err)
{
    if (err == nil)
        return false;
    NSString *desc = err.localizedDescription;
    if (desc != nil) {
        if ([desc rangeOfString:@"XPC_ERROR_CONNECTION_INTERRUPTED"].location != NSNotFound ||
            [desc rangeOfString:@"interrupted connection"].location != NSNotFound) {
            return true;
        }
    }
    NSError *underlying = err.userInfo[NSUnderlyingErrorKey];
    if (underlying != nil && underlying != err)
        return is_xpc_interrupted_error(underlying);
    return false;
}

id<MTLLibrary> compile_library_locked(s_metal_state *m, NSString *src, MTLCompileOptions *opts, NSError **out_err)
{
    NSError *err = nil;
    for (uint32_t attempt = 0u; attempt < 3u; attempt++) {
        err = nil;
        id<MTLLibrary> lib = [m->device newLibraryWithSource:src options:opts error:&err];
        if (lib != nil) {
            if (out_err != 0)
                *out_err = nil;
            return lib;
        }
        if (!is_xpc_interrupted_error(err) || attempt == 2u)
            break;
        log_text(m, "metal: newLibraryWithSource XPC_ERROR_CONNECTION_INTERRUPTED (attempt %u/3), retrying after 50ms",
                 attempt + 1u);
        usleep(50000);
    }
    if (out_err != 0)
        *out_err = err;
    return nil;
}

id<MTLFunction> specialize_function_locked(s_metal_state *m, id<MTLLibrary> lib, NSString *name,
                                           MTLFunctionConstantValues *fcv, NSError **out_err)
{
    s_metal_mutex_guard lock(&m->compiler_mutex, m->has_compiler_mutex);
    NSError *err = nil;
    for (uint32_t attempt = 0u; attempt < 3u; attempt++) {
        err = nil;
        id<MTLFunction> fn = [lib newFunctionWithName:name constantValues:fcv error:&err];
        if (fn != nil) {
            if (out_err != 0)
                *out_err = nil;
            return fn;
        }
        if (!is_xpc_interrupted_error(err) || attempt == 2u)
            break;
        log_text(m,
                 "metal: newFunctionWithName:constantValues: XPC_ERROR_CONNECTION_INTERRUPTED (attempt %u/3), "
                 "retrying after 50ms",
                 attempt + 1u);
        usleep(50000);
    }
    if (out_err != 0)
        *out_err = err;
    return nil;
}

static bool rpd_eligible_for_binary_archive(MTLRenderPipelineDescriptor *rpd)
{
    if (rpd == nil || rpd.vertexFunction == nil || rpd.fragmentFunction == nil)
        return false;
    if (rpd.vertexFunction.patchType != MTLPatchTypeNone)
        return false;
    if (rpd.tessellationPartitionMode != MTLTessellationPartitionModePow2 ||
        rpd.tessellationFactorStepFunction != MTLTessellationFactorStepFunctionConstant)
        return false;
    for (NSUInteger i = 0u; i < 8u; i++) {
        MTLRenderPipelineColorAttachmentDescriptor *ca = rpd.colorAttachments[i];
        if (ca != nil && ca.pixelFormat != MTLPixelFormatInvalid && ca.writeMask != MTLColorWriteMaskNone)
            return true;
    }
    return false;
}

static inline uint64_t archive_hash_mix(uint64_t h, uint64_t v)
{
    h ^= v + 0x9e3779b97f4a7c15ull + (h << 6) + (h >> 2);
    return h;
}

static uint64_t rpd_archive_hash(MTLRenderPipelineDescriptor *rpd)
{
    uint64_t h = 0xcbf29ce484222325ull;
    h = archive_hash_mix(h, (uint64_t)(uintptr_t)(__bridge const void *)rpd.vertexFunction);
    h = archive_hash_mix(h, (uint64_t)(uintptr_t)(__bridge const void *)rpd.fragmentFunction);
    h = archive_hash_mix(h, (uint64_t)rpd.rasterSampleCount);
    h = archive_hash_mix(h, (uint64_t)rpd.alphaToCoverageEnabled);
    h = archive_hash_mix(h, (uint64_t)rpd.depthAttachmentPixelFormat);
    h = archive_hash_mix(h, (uint64_t)rpd.stencilAttachmentPixelFormat);
    h = archive_hash_mix(h, (uint64_t)rpd.inputPrimitiveTopology);
    for (NSUInteger i = 0u; i < 8u; i++) {
        MTLRenderPipelineColorAttachmentDescriptor *ca = rpd.colorAttachments[i];
        if (ca == nil || ca.pixelFormat == MTLPixelFormatInvalid)
            continue;
        h = archive_hash_mix(h, (uint64_t)i);
        h = archive_hash_mix(h, (uint64_t)ca.pixelFormat);
        h = archive_hash_mix(h, (uint64_t)ca.writeMask);
        h = archive_hash_mix(h, (uint64_t)ca.blendingEnabled);
        if (ca.blendingEnabled) {
            h = archive_hash_mix(h, (uint64_t)ca.sourceRGBBlendFactor);
            h = archive_hash_mix(h, (uint64_t)ca.destinationRGBBlendFactor);
            h = archive_hash_mix(h, (uint64_t)ca.rgbBlendOperation);
            h = archive_hash_mix(h, (uint64_t)ca.sourceAlphaBlendFactor);
            h = archive_hash_mix(h, (uint64_t)ca.destinationAlphaBlendFactor);
            h = archive_hash_mix(h, (uint64_t)ca.alphaBlendOperation);
        }
    }
    MTLVertexDescriptor *vd = rpd.vertexDescriptor;
    if (vd != nil) {
        for (NSUInteger i = 0u; i < 31u; i++) {
            MTLVertexAttributeDescriptor *a = vd.attributes[i];
            if (a != nil && a.format != MTLVertexFormatInvalid) {
                h = archive_hash_mix(h, (uint64_t)i | 0x100u);
                h = archive_hash_mix(h, (uint64_t)a.format);
                h = archive_hash_mix(h, (uint64_t)a.offset);
                h = archive_hash_mix(h, (uint64_t)a.bufferIndex);
            }
            MTLVertexBufferLayoutDescriptor *l = vd.layouts[i];
            if (l != nil && (l.stride != 0u || l.stepFunction != MTLVertexStepFunctionPerVertex)) {
                h = archive_hash_mix(h, (uint64_t)i | 0x200u);
                h = archive_hash_mix(h, (uint64_t)l.stride);
                h = archive_hash_mix(h, (uint64_t)l.stepFunction);
                h = archive_hash_mix(h, (uint64_t)l.stepRate);
            }
        }
    }
    return h;
}

static bool rpd_archive_equals(MTLRenderPipelineDescriptor *a, MTLRenderPipelineDescriptor *b)
{
    if (a == b)
        return true;
    if (a == nil || b == nil)
        return false;
    if (a.vertexFunction != b.vertexFunction || a.fragmentFunction != b.fragmentFunction ||
        a.rasterSampleCount != b.rasterSampleCount || a.alphaToCoverageEnabled != b.alphaToCoverageEnabled ||
        a.depthAttachmentPixelFormat != b.depthAttachmentPixelFormat ||
        a.stencilAttachmentPixelFormat != b.stencilAttachmentPixelFormat ||
        a.inputPrimitiveTopology != b.inputPrimitiveTopology) {
        return false;
    }
    for (NSUInteger i = 0u; i < 8u; i++) {
        MTLRenderPipelineColorAttachmentDescriptor *ca = a.colorAttachments[i];
        MTLRenderPipelineColorAttachmentDescriptor *cb = b.colorAttachments[i];
        const MTLPixelFormat fa = ca != nil ? ca.pixelFormat : MTLPixelFormatInvalid;
        const MTLPixelFormat fb = cb != nil ? cb.pixelFormat : MTLPixelFormatInvalid;
        if (fa != fb)
            return false;
        if (fa == MTLPixelFormatInvalid)
            continue;
        if (ca.writeMask != cb.writeMask || ca.blendingEnabled != cb.blendingEnabled)
            return false;
        if (ca.blendingEnabled &&
            (ca.sourceRGBBlendFactor != cb.sourceRGBBlendFactor ||
             ca.destinationRGBBlendFactor != cb.destinationRGBBlendFactor ||
             ca.rgbBlendOperation != cb.rgbBlendOperation ||
             ca.sourceAlphaBlendFactor != cb.sourceAlphaBlendFactor ||
             ca.destinationAlphaBlendFactor != cb.destinationAlphaBlendFactor ||
             ca.alphaBlendOperation != cb.alphaBlendOperation)) {
            return false;
        }
    }
    MTLVertexDescriptor *va = a.vertexDescriptor;
    MTLVertexDescriptor *vb = b.vertexDescriptor;
    if (va != vb) {
        for (NSUInteger i = 0u; i < 31u; i++) {
            MTLVertexAttributeDescriptor *aa = va != nil ? va.attributes[i] : nil;
            MTLVertexAttributeDescriptor *ab = vb != nil ? vb.attributes[i] : nil;
            const MTLVertexFormat fa = aa != nil ? aa.format : MTLVertexFormatInvalid;
            const MTLVertexFormat fb = ab != nil ? ab.format : MTLVertexFormatInvalid;
            if (fa != fb)
                return false;
            if (fa != MTLVertexFormatInvalid && (aa.offset != ab.offset || aa.bufferIndex != ab.bufferIndex))
                return false;
            MTLVertexBufferLayoutDescriptor *la = va != nil ? va.layouts[i] : nil;
            MTLVertexBufferLayoutDescriptor *lb = vb != nil ? vb.layouts[i] : nil;
            const NSUInteger sa = la != nil ? la.stride : 0u;
            const NSUInteger sb = lb != nil ? lb.stride : 0u;
            const MTLVertexStepFunction sfa = la != nil ? la.stepFunction : MTLVertexStepFunctionPerVertex;
            const MTLVertexStepFunction sfb = lb != nil ? lb.stepFunction : MTLVertexStepFunctionPerVertex;
            const NSUInteger sra = la != nil ? la.stepRate : 1u;
            const NSUInteger srb = lb != nil ? lb.stepRate : 1u;
            if (sa != sb || sfa != sfb || ((sa != 0u || sfa != MTLVertexStepFunctionPerVertex) && sra != srb))
                return false;
        }
    }
    return true;
}

id<MTLRenderPipelineState> create_render_pso_locked(s_metal_state *m, MTLRenderPipelineDescriptor *rpd,
                                                    NSError **out_err)
{
    const bool eligible = (m->binary_archive != nil && rpd_eligible_for_binary_archive(rpd));
    NSArray<id<MTLBinaryArchive>> *loaded_archives = nil;
    NSArray<id<MTLBinaryArchive>> *all_archives = nil;
    if (@available(macOS 11.0, *)) {
        s_metal_mutex_guard lock(&m->compiler_mutex, m->has_compiler_mutex);
        loaded_archives = m->loaded_archives_nsarray;
        all_archives = m->all_archives_nsarray;
    }
    if (@available(macOS 11.0, *)) {
        if (eligible && loaded_archives != nil) {
            rpd.binaryArchives = loaded_archives;
            NSError *missErr = nil;
            id<MTLRenderPipelineState> cached = [m->device
                newRenderPipelineStateWithDescriptor:rpd
                                             options:MTLPipelineOptionFailOnBinaryArchiveMiss
                                          reflection:nil
                                               error:&missErr];
            if (cached != nil) {
                if (out_err != 0)
                    *out_err = nil;
                return cached;
            }
        }
        if (all_archives != nil)
            rpd.binaryArchives = all_archives;
    }
    NSError *err = nil;
    id<MTLRenderPipelineState> pso = nil;
    for (uint32_t attempt = 0u; attempt < 3u; attempt++) {
        err = nil;
        pso = [m->device newRenderPipelineStateWithDescriptor:rpd error:&err];
        if (pso != nil)
            break;
        if (!is_xpc_interrupted_error(err) || attempt == 2u)
            break;
        log_text(m,
                 "metal: newRenderPipelineStateWithDescriptor XPC_ERROR_CONNECTION_INTERRUPTED (attempt %u/3), "
                 "retrying after 50ms",
                 attempt + 1u);
        usleep(50000);
    }
    if (pso == nil) {
        if (@available(macOS 11.0, *)) {
            if (rpd.binaryArchives != nil) {
                rpd.binaryArchives = nil;
                err = nil;
                pso = [m->device newRenderPipelineStateWithDescriptor:rpd error:&err];
            }
        }
    }
    if (pso != nil) {
        if (eligible) {
            if (@available(macOS 11.0, *)) {
                s_metal_mutex_guard lock(&m->compiler_mutex, m->has_compiler_mutex);
                const uint64_t h = rpd_archive_hash(rpd);
                std::vector<MTLRenderPipelineDescriptor *> &bucket = m->session_rpd_buckets[h];
                bool exists = false;
                for (MTLRenderPipelineDescriptor *existing : bucket) {
                    if (rpd_archive_equals(existing, rpd)) {
                        exists = true;
                        break;
                    }
                }
                if (!exists) {
                    MTLRenderPipelineDescriptor *copyRpd = [rpd copy];
                    copyRpd.binaryArchives = nil;
                    bucket.push_back(copyRpd);
                    m->session_rpds.push_back(copyRpd);
                    [m->binary_archive addRenderPipelineFunctionsWithDescriptor:copyRpd error:nil];
                    __atomic_store_n(&m->binary_archive_dirty, true, __ATOMIC_RELEASE);
                    m->binary_archive_quiet_frames = 0u;
                    m->binary_archive_pending_adds++;
                    if (m->binary_archive_pending_adds >= k_binary_archive_bulk_flush_adds &&
                        getenv("HALO3_ARCHIVE_FRAME_FLUSH") != 0)
                        persist_binary_archive_locked(m);
                }
            }
        }
        if (out_err != 0)
            *out_err = nil;
        return pso;
    }
    if (out_err != 0)
        *out_err = err;
    return nil;
}

id<MTLComputePipelineState> create_compute_pso_locked(s_metal_state *m, MTLComputePipelineDescriptor *cpd,
                                                      NSError **out_err)
{
    NSArray<id<MTLBinaryArchive>> *loaded_archives = nil;
    NSArray<id<MTLBinaryArchive>> *all_archives = nil;
    if (@available(macOS 11.0, *)) {
        s_metal_mutex_guard lock(&m->compiler_mutex, m->has_compiler_mutex);
        loaded_archives = m->loaded_archives_nsarray;
        all_archives = m->all_archives_nsarray;
    }
    if (@available(macOS 11.0, *)) {
        if (m->binary_archive != nil && loaded_archives != nil) {
            cpd.binaryArchives = loaded_archives;
            NSError *missErr = nil;
            id<MTLComputePipelineState> cached = [m->device
                newComputePipelineStateWithDescriptor:cpd
                                              options:MTLPipelineOptionFailOnBinaryArchiveMiss
                                           reflection:nil
                                                error:&missErr];
            if (cached != nil) {
                if (out_err != 0)
                    *out_err = nil;
                return cached;
            }
        }
        if (all_archives != nil)
            cpd.binaryArchives = all_archives;
    }
    NSError *err = nil;
    id<MTLComputePipelineState> cpso = nil;
    for (uint32_t attempt = 0u; attempt < 3u; attempt++) {
        err = nil;
        cpso = [m->device newComputePipelineStateWithDescriptor:cpd
                                                      options:MTLPipelineOptionNone
                                                   reflection:nil
                                                        error:&err];
        if (cpso != nil)
            break;
        if (!is_xpc_interrupted_error(err) || attempt == 2u)
            break;
        log_text(m,
                 "metal: newComputePipelineStateWithDescriptor XPC_ERROR_CONNECTION_INTERRUPTED (attempt %u/3), "
                 "retrying after 50ms",
                 attempt + 1u);
        usleep(50000);
    }
    if (cpso == nil) {
        if (@available(macOS 11.0, *)) {
            if (cpd.binaryArchives != nil) {
                cpd.binaryArchives = nil;
                err = nil;
                cpso = [m->device newComputePipelineStateWithDescriptor:cpd
                                                              options:MTLPipelineOptionNone
                                                           reflection:nil
                                                                error:&err];
            }
        }
    }
    if (cpso != nil) {
        if (m->binary_archive != nil && cpd.computeFunction != nil) {
            if (@available(macOS 11.0, *)) {
                s_metal_mutex_guard lock(&m->compiler_mutex, m->has_compiler_mutex);
                const void *fn_key = (__bridge const void *)cpd.computeFunction;
                if (m->session_cpd_fns.find(fn_key) == m->session_cpd_fns.end()) {
                    m->session_cpd_fns.insert(fn_key);
                    MTLComputePipelineDescriptor *copyCpd = [cpd copy];
                    copyCpd.binaryArchives = nil;
                    m->session_cpds.push_back(copyCpd);
                    [m->binary_archive addComputePipelineFunctionsWithDescriptor:copyCpd error:nil];
                    __atomic_store_n(&m->binary_archive_dirty, true, __ATOMIC_RELEASE);
                    m->binary_archive_quiet_frames = 0u;
                    m->binary_archive_pending_adds++;
                    if (m->binary_archive_pending_adds >= k_binary_archive_bulk_flush_adds &&
                        getenv("HALO3_ARCHIVE_FRAME_FLUSH") != 0)
                        persist_binary_archive_locked(m);
                }
            }
        }
        if (out_err != 0)
            *out_err = nil;
        return cpso;
    }
    if (out_err != 0)
        *out_err = err;
    return nil;
}

void count_vertex_descriptor_entries(MTLVertexDescriptor *vd, uint32_t *out_attrs, uint32_t *out_layouts)
{
    uint32_t attrs = 0u;
    uint32_t layouts = 0u;
    if (vd != nil) {
        for (NSUInteger i = 0u; i < 31u; i++) {
            MTLVertexAttributeDescriptor *a = vd.attributes[i];
            if (a != nil && a.format != MTLVertexFormatInvalid)
                attrs++;
            MTLVertexBufferLayoutDescriptor *l = vd.layouts[i];
            if (l != nil && (l.stride != 0u || l.stepFunction != MTLVertexStepFunctionPerVertex))
                layouts++;
        }
    }
    if (out_attrs != 0)
        *out_attrs = attrs;
    if (out_layouts != 0)
        *out_layouts = layouts;
}

bool validate_render_pipeline_descriptor(s_metal_state *m, MTLRenderPipelineDescriptor *rpd)
{
    if (m == 0 || m->device == nil || rpd == nil)
        return false;
    if (rpd.vertexFunction == nil) {
        log_text(m, "metal: invalid render pipeline descriptor: missing vertexFunction");
        return false;
    }
    for (uint32_t i = 0u; i < GPU_MAX_COLOR_ATTACHMENTS; i++) {
        MTLRenderPipelineColorAttachmentDescriptor *ca = rpd.colorAttachments[i];
        if (ca != nil && ca.pixelFormat == MTLPixelFormatInvalid &&
            (ca.blendingEnabled || ca.writeMask != MTLColorWriteMaskAll)) {
            log_text(m,
                     "metal: invalid render pipeline descriptor: colorAttachment[%u] has MTLPixelFormatInvalid "
                     "with blend=%u writeMask=0x%lx",
                     i, (unsigned)ca.blendingEnabled, (unsigned long)ca.writeMask);
            return false;
        }
    }
    if (rpd.depthAttachmentPixelFormat != MTLPixelFormatInvalid &&
        rpd.stencilAttachmentPixelFormat != MTLPixelFormatInvalid &&
        rpd.depthAttachmentPixelFormat != rpd.stencilAttachmentPixelFormat) {
        log_text(m,
                 "metal: invalid render pipeline descriptor: mismatched depth (%lu) vs stencil (%lu) pixel format "
                 "(D24S8=%u)",
                 (unsigned long)rpd.depthAttachmentPixelFormat, (unsigned long)rpd.stencilAttachmentPixelFormat,
                 (unsigned)m->device.isDepth24Stencil8PixelFormatSupported);
        return false;
    }
    if (rpd.vertexDescriptor != nil) {
        for (NSUInteger i = 0u; i < 31u; i++) {
            MTLVertexAttributeDescriptor *a = rpd.vertexDescriptor.attributes[i];
            if (a != nil && a.format != MTLVertexFormatInvalid) {
                if (a.bufferIndex >= 31u) {
                    log_text(m, "metal: invalid vertexDescriptor attr[%lu] bufferIndex=%lu",
                             (unsigned long)i, (unsigned long)a.bufferIndex);
                    return false;
                }
                MTLVertexBufferLayoutDescriptor *l = rpd.vertexDescriptor.layouts[a.bufferIndex];
                if (l != nil && l.stepFunction != MTLVertexStepFunctionConstant && l.stride == 0u) {
                    log_text(m,
                             "metal: invalid vertexDescriptor layout[%lu] stride=0 with stepFunction=%lu for attr[%lu]",
                             (unsigned long)a.bufferIndex, (unsigned long)l.stepFunction, (unsigned long)i);
                    return false;
                }
            }
        }
    }
    return true;
}

void log_render_pipeline_diagnostics(s_metal_state *m, NSError *err, const s_metal_shader *vs_sh,
                                     const s_metal_shader *fs_sh, MTLRenderPipelineDescriptor *rpd,
                                     const s_gpu_graphics_state *state)
{
    uint32_t vd_attrs = 0u, vd_layouts = 0u;
    count_vertex_descriptor_entries(rpd.vertexDescriptor, &vd_attrs, &vd_layouts);
    const NSUInteger vs_fc = rpd.vertexFunction != nil ? rpd.vertexFunction.functionConstantsDictionary.count : 0u;
    const NSUInteger fs_fc = rpd.fragmentFunction != nil ? rpd.fragmentFunction.functionConstantsDictionary.count : 0u;
    log_text(m,
             "metal: newRenderPipelineStateWithDescriptor failed: domain=%s code=%ld desc=%s | vs=%p(%s,fc=%lu) "
             "fs=%p(%s,fc=%lu) colors=[%lu,%lu,%lu,%lu] depth=%lu stencil=%lu samples=%lu topo=%u(cls=%lu) "
             "vd(attrs=%u,layouts=%u)",
             err != nil && err.domain != nil ? err.domain.UTF8String : "none",
             err != nil ? (long)err.code : 0L,
             err != nil ? err.localizedDescription.UTF8String : "unknown error",
             (const void *)vs_sh, vs_sh != 0 ? vs_sh->default_entry : "null", (unsigned long)vs_fc,
             (const void *)fs_sh, fs_sh != 0 ? fs_sh->default_entry : "null", (unsigned long)fs_fc,
             (unsigned long)rpd.colorAttachments[0].pixelFormat,
             (unsigned long)rpd.colorAttachments[1].pixelFormat,
             (unsigned long)rpd.colorAttachments[2].pixelFormat,
             (unsigned long)rpd.colorAttachments[3].pixelFormat,
             (unsigned long)rpd.depthAttachmentPixelFormat,
             (unsigned long)rpd.stencilAttachmentPixelFormat,
             (unsigned long)rpd.rasterSampleCount,
             state != 0 ? state->topology : 0u,
             (unsigned long)rpd.inputPrimitiveTopology,
             vd_attrs, vd_layouts);
}

void log_compute_pipeline_diagnostics(s_metal_state *m, NSError *err, const s_metal_shader *sh, const char *entry,
                                      id<MTLFunction> fn, uint32_t tg_x, uint32_t tg_y, uint32_t tg_z)
{
    const NSUInteger fc = fn != nil ? fn.functionConstantsDictionary.count : 0u;
    log_text(m,
             "metal: newComputePipelineStateWithDescriptor failed: domain=%s code=%ld desc=%s | sh=%p(entry=%s,fc=%lu) "
             "tg=(%u,%u,%u)",
             err != nil && err.domain != nil ? err.domain.UTF8String : "none",
             err != nil ? (long)err.code : 0L,
             err != nil ? err.localizedDescription.UTF8String : "unknown error",
             (const void *)sh, entry != 0 ? entry : (sh != 0 ? sh->default_entry : "null"), (unsigned long)fc,
             tg_x, tg_y, tg_z);
}

s_metal_shader *compile_msl_shader(s_metal_state *m, const void *source, size_t size, const char *entry_point)
{
    if (m == 0 || m->device == nil || source == 0 || size == 0u)
        return 0;

    @autoreleasepool {
        std::string patched = rewrite_msl_bda_structs(std::string((const char *)source, size));
        rewrite_msl_alpha_test(patched);
        rewrite_msl_motion_blur_afterimage(patched);
        NSString *src = [[NSString alloc] initWithBytes:patched.data()
                                                 length:patched.size()
                                               encoding:NSUTF8StringEncoding];
        if (src == nil) {
            log_text(m, "metal: invalid UTF-8 MSL shader source (%zu bytes)", size);
            return 0;
        }
        MTLCompileOptions *opts = [[MTLCompileOptions alloc] init];
        if ([m->device supportsFamily:MTLGPUFamilyMetal3])
            opts.languageVersion = MTLLanguageVersion3_0;

        NSError *err = nil;
        id<MTLLibrary> lib = compile_library_locked(m, src, opts, &err);
        if (lib == nil) {
            __atomic_add_fetch(&g_metal_vfx_err_count, 1u, __ATOMIC_RELAXED);
            metal_vfx_diag_log("MSL compile failed: domain=%s code=%ld %s",
                               err != nil && err.domain != nil ? err.domain.UTF8String : "none",
                               err != nil ? (long)err.code : 0L,
                               err != nil ? err.localizedDescription.UTF8String : "unknown");
            log_text(m, "metal: MSL compilation failed: domain=%s code=%ld %s",
                     err != nil && err.domain != nil ? err.domain.UTF8String : "none",
                     err != nil ? (long)err.code : 0L,
                     err != nil ? err.localizedDescription.UTF8String : "unknown error");
            return 0;
        }

        s_metal_shader *sh = new (std::nothrow) s_metal_shader{};
        if (sh == 0)
            return 0;
        sh->library = lib;

        s_metal_mutex_guard lock(&m->compiler_mutex, m->has_compiler_mutex);
        const char *resolved_entry = entry_point;
        id<MTLFunction> fn = nil;
        if (resolved_entry != 0 && resolved_entry[0] != '\0') {
            fn = [lib newFunctionWithName:[NSString stringWithUTF8String:resolved_entry]];
            if (fn == nil) {
                log_text(m, "metal: MSL entry point '%s' not found in library", resolved_entry);
                delete sh;
                return 0;
            }
        } else {
            NSArray<NSString *> *names = lib.functionNames;
            if (names.count == 1u) {
                NSString *only = names[0];
                fn = [lib newFunctionWithName:only];
                resolved_entry = only.UTF8String;
            } else {
                const char *fallbacks[] = { "main0", "main" };
                for (const char *cand : fallbacks) {
                    fn = [lib newFunctionWithName:[NSString stringWithUTF8String:cand]];
                    if (fn != nil) {
                        resolved_entry = cand;
                        break;
                    }
                }
            }
        }

        if (fn != nil && resolved_entry != 0) {
            sh->default_function = fn;
            strncpy(sh->default_entry, resolved_entry, sizeof(sh->default_entry) - 1u);
            sh->default_entry[sizeof(sh->default_entry) - 1u] = '\0';
            sh->functions.push_back(s_metal_shader_func{ std::string(sh->default_entry), false, false, fn });
        }
        return sh;
    }
}

id<MTLFunction> resolve_shader_function_impl(s_metal_state *m, s_metal_shader *sh, const char *entry,
                                             bool specialize_alpha_test, bool alpha_test_enable)
{
    if (sh == 0 || sh->library == nil)
        return nil;

    s_metal_mutex_guard lock(m != 0 ? &m->compiler_mutex : 0, m != 0 && m->has_compiler_mutex);

    const char *resolved_entry = entry;
    if (resolved_entry == 0 || resolved_entry[0] == '\0') {
        if (sh->default_entry[0] != '\0') {
            resolved_entry = sh->default_entry;
        } else {
            NSArray<NSString *> *names = sh->library.functionNames;
            if (names.count == 0u)
                return nil;
            NSString *picked = names[0];
            if (names.count > 1u) {
                for (NSString *cand in names) {
                    if ([cand isEqualToString:@"main0"] || [cand isEqualToString:@"main"]) {
                        picked = cand;
                        break;
                    }
                }
            }
            const char *utf8 = picked.UTF8String;
            if (utf8 == 0)
                return nil;
            strncpy(sh->default_entry, utf8, sizeof(sh->default_entry) - 1u);
            sh->default_entry[sizeof(sh->default_entry) - 1u] = '\0';
            resolved_entry = sh->default_entry;
        }
    }

    id<MTLFunction> base_fn = nil;
    for (const s_metal_shader_func &it : sh->functions) {
        if (!it.has_alpha_test && it.name == resolved_entry) {
            base_fn = it.fn;
            break;
        }
    }

    if (base_fn == nil) {
        @autoreleasepool {
            base_fn = [sh->library newFunctionWithName:[NSString stringWithUTF8String:resolved_entry]];
            if (base_fn == nil) {
                log_text(m, "metal: shader function '%s' not found in MTLLibrary", resolved_entry);
                return nil;
            }
            sh->functions.push_back(s_metal_shader_func{ std::string(resolved_entry), false, false, base_fn });
            if (sh->default_function == nil && strcmp(resolved_entry, sh->default_entry) == 0)
                sh->default_function = base_fn;
        }
    }

    if (!specialize_alpha_test)
        return base_fn;

    bool has_fc0 = false;
    @autoreleasepool {
        NSDictionary<NSString *, MTLFunctionConstant *> *fcs = base_fn.functionConstantsDictionary;
        if (fcs != nil) {
            for (NSString *key in fcs) {
                MTLFunctionConstant *fc = fcs[key];
                if (fc != nil && fc.index == 0u) {
                    has_fc0 = true;
                    break;
                }
            }
        }
    }
    if (!has_fc0)
        return base_fn;

    for (const s_metal_shader_func &it : sh->functions) {
        if (it.has_alpha_test && it.alpha_test_enable == alpha_test_enable && it.name == resolved_entry)
            return it.fn;
    }

    @autoreleasepool {
        MTLFunctionConstantValues *fcv = [[MTLFunctionConstantValues alloc] init];
        bool val = alpha_test_enable;
        [fcv setConstantValue:&val type:MTLDataTypeBool atIndex:0];
        NSError *err = nil;
        id<MTLFunction> spec_fn =
            specialize_function_locked(m, sh->library, [NSString stringWithUTF8String:resolved_entry], fcv, &err);
        if (spec_fn == nil) {
            log_text(m, "metal: function_constant(0) specialization failed for '%s' (alpha_test=%u): %s",
                     resolved_entry, (unsigned)alpha_test_enable,
                     err != nil ? err.localizedDescription.UTF8String : "unknown error");
            return nil;
        }
        sh->functions.push_back(
            s_metal_shader_func{ std::string(resolved_entry), true, alpha_test_enable, spec_fn });
        return spec_fn;
    }
}

id<MTLFunction> resolve_shader_function(s_metal_state *m, s_metal_shader *sh, const char *entry)
{
    return resolve_shader_function_impl(m, sh, entry, false, false);
}

#if defined(HALO3_HAS_HELPERS_MSL) && HALO3_HAS_HELPERS_MSL
void compile_helper_pipelines(s_metal_state *m)
{
    if (m == 0 || m->device == nil)
        return;

    m->helper_pipelines.clear();
    m->helper_pipelines.reserve(k_helper_msl_count);

    @autoreleasepool {
        MTLCompileOptions *opts = [[MTLCompileOptions alloc] init];
        if ([m->device supportsFamily:MTLGPUFamilyMetal3])
            opts.languageVersion = MTLLanguageVersion3_0;

        for (size_t i = 0u; i < k_helper_msl_count; i++) {
            const s_helper_msl_entry &entry = k_helper_msl_entries[i];
            NSString *src = [[NSString alloc] initWithBytes:entry.source
                                                     length:entry.size
                                                   encoding:NSUTF8StringEncoding];
            if (src == nil) {
                log_text(m, "metal: helper shader '%s' invalid UTF-8", entry.name);
                continue;
            }
            NSError *err = nil;
            id<MTLLibrary> lib = compile_library_locked(m, src, opts, &err);
            if (lib == nil) {
                log_text(m, "metal: helper shader '%s' MSL compile failed: %s", entry.name,
                         err != nil ? err.localizedDescription.UTF8String : "unknown error");
                continue;
            }
            id<MTLFunction> fn = nil;
            {
                s_metal_mutex_guard lock(&m->compiler_mutex, m->has_compiler_mutex);
                fn = [lib newFunctionWithName:@"main0"];
                if (fn == nil) {
                    NSArray<NSString *> *names = lib.functionNames;
                    if (names.count > 0u)
                        fn = [lib newFunctionWithName:names[0]];
                }
            }
            if (fn == nil) {
                log_text(m, "metal: helper shader '%s' entry point not found", entry.name);
                continue;
            }
            MTLComputePipelineDescriptor *cpd = [[MTLComputePipelineDescriptor alloc] init];
            cpd.computeFunction = fn;
            err = nil;
            id<MTLComputePipelineState> cpso = create_compute_pso_locked(m, cpd, &err);
            if (cpso == nil) {
                log_text(m, "metal: helper shader '%s' compute PSO failed: %s", entry.name,
                         err != nil ? err.localizedDescription.UTF8String : "unknown error");
                continue;
            }
            m->helper_pipelines.push_back(s_metal_helper_pipeline{ entry.name, cpso });
        }
    }
    log_text(m, "metal: precompiled %zu/%zu helper compute pipelines",
             m->helper_pipelines.size(), k_helper_msl_count);
}
#endif

id<MTLComputePipelineState> find_helper_pipeline(const s_metal_state *m, const char *name)
{
    if (m == 0 || name == 0)
        return nil;
    for (const s_metal_helper_pipeline &hp : m->helper_pipelines) {
        if (hp.name != 0 && strcmp(hp.name, name) == 0)
            return hp.pso;
    }
    return nil;
}

void fill_stencil_descriptor(MTLStencilDescriptor *sd, const s_gpu_stencil_face &face)
{
    sd.stencilFailureOperation = mtl_stencil_op(face.fail_op);
    sd.depthFailureOperation = mtl_stencil_op(face.depth_fail_op);
    sd.depthStencilPassOperation = mtl_stencil_op(face.pass_op);
    sd.stencilCompareFunction = mtl_compare_function(face.compare_op);
    sd.readMask = face.compare_mask;
    sd.writeMask = face.write_mask;
}

id<MTLDepthStencilState> get_depth_stencil_state(s_metal_state *m, const s_gpu_graphics_state &st)
{
    if (m == 0 || m->device == nil)
        return nil;

    s_metal_mutex_guard ds_lock(&m->ds_cache_mutex, m->has_ds_cache_mutex);

    const bool d_test = st.depth_test != 0u;
    const bool d_write = d_test && st.depth_write != 0u;
    const uint32_t d_cmp = d_test ? st.depth_compare : k_gpu_compare_always;
    const bool s_test = st.stencil_test != 0u;

    for (const s_metal_ds_cache_entry &e : m->ds_cache) {
        if (e.depth_test == (uint32_t)d_test && e.depth_write == (uint32_t)d_write && e.depth_compare == d_cmp &&
            e.stencil_test == (uint32_t)s_test &&
            (!s_test ||
             (e.front.fail_op == st.stencil_front.fail_op && e.front.pass_op == st.stencil_front.pass_op &&
              e.front.depth_fail_op == st.stencil_front.depth_fail_op &&
              e.front.compare_op == st.stencil_front.compare_op &&
              e.front.compare_mask == st.stencil_front.compare_mask &&
              e.front.write_mask == st.stencil_front.write_mask &&
              e.back.fail_op == st.stencil_back.fail_op && e.back.pass_op == st.stencil_back.pass_op &&
              e.back.depth_fail_op == st.stencil_back.depth_fail_op &&
              e.back.compare_op == st.stencil_back.compare_op &&
              e.back.compare_mask == st.stencil_back.compare_mask &&
              e.back.write_mask == st.stencil_back.write_mask))) {
            return e.state;
        }
    }

    @autoreleasepool {
        MTLDepthStencilDescriptor *dsd = [[MTLDepthStencilDescriptor alloc] init];
        dsd.depthWriteEnabled = d_write;
        dsd.depthCompareFunction = d_test ? mtl_compare_function(d_cmp) : MTLCompareFunctionAlways;
        if (s_test) {
            MTLStencilDescriptor *front = [[MTLStencilDescriptor alloc] init];
            MTLStencilDescriptor *back = [[MTLStencilDescriptor alloc] init];
            fill_stencil_descriptor(front, st.stencil_front);
            fill_stencil_descriptor(back, st.stencil_back);
            dsd.frontFaceStencil = front;
            dsd.backFaceStencil = back;
        }
        id<MTLDepthStencilState> state = [m->device newDepthStencilStateWithDescriptor:dsd];
        if (state == nil)
            return nil;

        s_metal_ds_cache_entry entry = {};
        entry.depth_test = (uint32_t)d_test;
        entry.depth_write = (uint32_t)d_write;
        entry.depth_compare = d_cmp;
        entry.stencil_test = (uint32_t)s_test;
        entry.front = st.stencil_front;
        entry.back = st.stencil_back;
        entry.state = state;
        m->ds_cache.push_back(entry);
        return state;
    }
}

uint32_t layout_stages_for_binding(const s_metal_bind_layout *layout, uint32_t binding, uint32_t type)
{
    if (layout == 0)
        return k_gpu_stage_all;
    for (const s_metal_bind_layout_entry &e : layout->entries) {
        if (e.binding == binding && e.type == type)
            return e.stages != 0u ? e.stages : k_gpu_stage_all;
    }
    return k_gpu_stage_all;
}

inline bool find_binding_remap(const s_metal_binding_lut &lut, const std::vector<s_metal_binding_entry> &table,
                               uint32_t set, uint32_t binding, uint8_t kind, uint32_t *out_metal_index)
{
    if (set < 4u && kind < 3u && binding < s_metal_binding_lut::k_max_binding) {
        const int16_t idx = lut.map[set][kind][binding];
        if (idx >= 0) {
            if (out_metal_index != 0)
                *out_metal_index = (uint32_t)idx;
            return true;
        }
        return false;
    }
    for (const s_metal_binding_entry &e : table) {
        if (e.set == set && e.binding == binding && e.kind == kind) {
            if (out_metal_index != 0)
                *out_metal_index = e.metal_index;
            return true;
        }
    }
    return false;
}

inline void enc_set_vs_buffer(s_metal_state *m, id<MTLRenderCommandEncoder> enc, id<MTLBuffer> buf, NSUInteger off, uint32_t slot)
{
    if (slot >= 31u)
        return;
    if (m->enc_cache.vs_buf[slot] == buf) {
        if (buf != nil && m->enc_cache.vs_off[slot] != off) {
            [enc setVertexBufferOffset:off atIndex:slot];
            m->enc_cache.vs_off[slot] = off;
        }
        return;
    }
    [enc setVertexBuffer:buf offset:off atIndex:slot];
    m->enc_cache.vs_buf[slot] = buf;
    m->enc_cache.vs_off[slot] = off;
}

inline void enc_set_fs_buffer(s_metal_state *m, id<MTLRenderCommandEncoder> enc, id<MTLBuffer> buf, NSUInteger off, uint32_t slot)
{
    if (slot >= 31u)
        return;
    if (m->enc_cache.fs_buf[slot] == buf) {
        if (buf != nil && m->enc_cache.fs_off[slot] != off) {
            [enc setFragmentBufferOffset:off atIndex:slot];
            m->enc_cache.fs_off[slot] = off;
        }
        return;
    }
    [enc setFragmentBuffer:buf offset:off atIndex:slot];
    m->enc_cache.fs_buf[slot] = buf;
    m->enc_cache.fs_off[slot] = off;
}

inline void enc_set_vs_texture(s_metal_state *m, id<MTLRenderCommandEncoder> enc, id<MTLTexture> tex, uint32_t slot)
{
    if (slot >= 128u || m->enc_cache.vs_tex[slot] == tex)
        return;
    [enc setVertexTexture:tex atIndex:slot];
    m->enc_cache.vs_tex[slot] = tex;
}

inline void enc_set_fs_texture(s_metal_state *m, id<MTLRenderCommandEncoder> enc, id<MTLTexture> tex, uint32_t slot)
{
    if (slot >= 128u || m->enc_cache.fs_tex[slot] == tex)
        return;
    [enc setFragmentTexture:tex atIndex:slot];
    m->enc_cache.fs_tex[slot] = tex;
}

inline void enc_set_vs_sampler(s_metal_state *m, id<MTLRenderCommandEncoder> enc, id<MTLSamplerState> smp, uint32_t slot)
{
    if (slot >= 16u || m->enc_cache.vs_smp[slot] == smp)
        return;
    [enc setVertexSamplerState:smp atIndex:slot];
    m->enc_cache.vs_smp[slot] = smp;
}

inline void enc_set_fs_sampler(s_metal_state *m, id<MTLRenderCommandEncoder> enc, id<MTLSamplerState> smp, uint32_t slot)
{
    if (slot >= 16u || m->enc_cache.fs_smp[slot] == smp)
        return;
    [enc setFragmentSamplerState:smp atIndex:slot];
    m->enc_cache.fs_smp[slot] = smp;
}

void apply_bind_group_render(s_metal_state *m, id<MTLRenderCommandEncoder> enc, const s_gpu_pipeline *pipeline, uint32_t set,
                             const s_metal_bind_group *bg, uint32_t offset_count, const uint32_t *offsets)
{
    if (m == 0 || enc == nil || bg == 0)
        return;
    const bool use_vs_remap = pipeline != 0 && pipeline->has_vs_bindings;
    const bool use_fs_remap = pipeline != 0 && pipeline->has_fs_bindings;

    uint32_t dyn_idx = 0u;
    for (const s_metal_bound_buffer &b : bg->buffers) {
        NSUInteger off = b.offset;
        if (b.type == k_gpu_binding_uniform_buffer_dynamic) {
            if (dyn_idx < offset_count && offsets != 0)
                off += offsets[dyn_idx];
            dyn_idx++;
        }
        const uint32_t stages = layout_stages_for_binding(bg->layout, b.binding, b.type);
        if (use_vs_remap) {
            uint32_t slot = 0u;
            if (find_binding_remap(pipeline->vs_lut, pipeline->vs_bindings, set, b.binding, k_metal_binding_buffer, &slot) && slot < 31u)
                enc_set_vs_buffer(m, enc, b.buffer, off, slot);
        } else if (b.binding < 31u && (stages & k_gpu_stage_vertex) != 0u) {
            enc_set_vs_buffer(m, enc, b.buffer, off, b.binding);
        }

        if (use_fs_remap) {
            uint32_t slot = 0u;
            if (find_binding_remap(pipeline->fs_lut, pipeline->fs_bindings, set, b.binding, k_metal_binding_buffer, &slot) && slot < 31u)
                enc_set_fs_buffer(m, enc, b.buffer, off, slot);
        } else if (b.binding < 31u && (stages & k_gpu_stage_fragment) != 0u) {
            enc_set_fs_buffer(m, enc, b.buffer, off, b.binding);
        }
    }
    for (const s_metal_bound_image &im : bg->images) {
        const uint32_t stages = layout_stages_for_binding(bg->layout, im.binding, im.type);
        if (use_vs_remap) {
            uint32_t slot = 0u;
            if (find_binding_remap(pipeline->vs_lut, pipeline->vs_bindings, set, im.binding, k_metal_binding_texture, &slot) &&
                slot < 128u)
                enc_set_vs_texture(m, enc, im.texture, slot);
        } else if (im.binding < 128u && (stages & k_gpu_stage_vertex) != 0u) {
            enc_set_vs_texture(m, enc, im.texture, im.binding);
        }

        if (use_fs_remap) {
            uint32_t slot = 0u;
            if (find_binding_remap(pipeline->fs_lut, pipeline->fs_bindings, set, im.binding, k_metal_binding_texture, &slot) &&
                slot < 128u)
                enc_set_fs_texture(m, enc, im.texture, slot);
        } else if (im.binding < 128u && (stages & k_gpu_stage_fragment) != 0u) {
            enc_set_fs_texture(m, enc, im.texture, im.binding);
        }
    }
    for (const s_metal_bound_sampler &sp : bg->samplers) {
        uint32_t fallback_slot = sp.binding;
        if (bg->layout != 0 && bg->layout->is_xenos_textures && fallback_slot >= XE_BINDING_SAMPLER)
            fallback_slot -= XE_BINDING_SAMPLER;
        const uint32_t stages = layout_stages_for_binding(bg->layout, sp.binding, k_gpu_binding_sampler);

        if (use_vs_remap) {
            uint32_t slot = 0u;
            if (find_binding_remap(pipeline->vs_lut, pipeline->vs_bindings, set, sp.binding, k_metal_binding_sampler, &slot) &&
                slot < 16u)
                enc_set_vs_sampler(m, enc, sp.sampler, slot);
        } else if (fallback_slot < 16u && (stages & k_gpu_stage_vertex) != 0u) {
            enc_set_vs_sampler(m, enc, sp.sampler, fallback_slot);
        }

        if (use_fs_remap) {
            uint32_t slot = 0u;
            if (find_binding_remap(pipeline->fs_lut, pipeline->fs_bindings, set, sp.binding, k_metal_binding_sampler, &slot) &&
                slot < 16u)
                enc_set_fs_sampler(m, enc, sp.sampler, slot);
        } else if (fallback_slot < 16u && (stages & k_gpu_stage_fragment) != 0u) {
            enc_set_fs_sampler(m, enc, sp.sampler, fallback_slot);
        }
    }
}

void apply_bind_group_compute(id<MTLComputeCommandEncoder> enc, const s_gpu_pipeline *pipeline, uint32_t set,
                              const s_metal_bind_group *bg, uint32_t offset_count, const uint32_t *offsets)
{
    if (enc == nil || bg == 0)
        return;
    const bool use_cs_remap = pipeline != 0 && pipeline->has_cs_bindings;
    uint32_t dyn_idx = 0u;
    for (const s_metal_bound_buffer &b : bg->buffers) {
        NSUInteger off = b.offset;
        if (b.type == k_gpu_binding_uniform_buffer_dynamic) {
            if (dyn_idx < offset_count && offsets != 0)
                off += offsets[dyn_idx];
            dyn_idx++;
        }
        if (use_cs_remap) {
            uint32_t slot = 0u;
            if (find_binding_remap(pipeline->cs_lut, pipeline->cs_bindings, set, b.binding, k_metal_binding_buffer, &slot) && slot < 31u)
                [enc setBuffer:b.buffer offset:off atIndex:slot];
        } else if (b.binding < 31u) {
            [enc setBuffer:b.buffer offset:off atIndex:b.binding];
        }
    }
    for (const s_metal_bound_image &im : bg->images) {
        if (use_cs_remap) {
            uint32_t slot = 0u;
            if (find_binding_remap(pipeline->cs_lut, pipeline->cs_bindings, set, im.binding, k_metal_binding_texture, &slot) &&
                slot < 128u)
                [enc setTexture:im.texture atIndex:slot];
        } else if (im.binding < 128u) {
            [enc setTexture:im.texture atIndex:im.binding];
        }
    }
    for (const s_metal_bound_sampler &sp : bg->samplers) {
        if (use_cs_remap) {
            uint32_t slot = 0u;
            if (find_binding_remap(pipeline->cs_lut, pipeline->cs_bindings, set, sp.binding, k_metal_binding_sampler, &slot) &&
                slot < 16u)
                [enc setSamplerState:sp.sampler atIndex:slot];
        } else {
            uint32_t slot = sp.binding;
            if (bg->layout != 0 && bg->layout->is_xenos_textures && slot >= XE_BINDING_SAMPLER)
                slot -= XE_BINDING_SAMPLER;
            if (slot < 16u)
                [enc setSamplerState:sp.sampler atIndex:slot];
        }
    }
}

void apply_xenos_memory_render(s_metal_state *m)
{
    if (m == 0 || m->render_enc == nil || !m->has_xenos_memory)
        return;
    for (uint32_t s = 0u; s < GPU_XENOS_STREAM_VIEWS; s++) {
        [m->render_enc setVertexBuffer:m->xenos_streams[s] offset:0 atIndex:6u + s];
        [m->render_enc setFragmentBuffer:m->xenos_streams[s] offset:0 atIndex:6u + s];
    }
    for (uint32_t e = 0u; e < GPU_XENOS_EXPORT_VIEWS; e++) {
        [m->render_enc setVertexBuffer:m->xenos_exports[e] offset:0 atIndex:22u + e];
        [m->render_enc setFragmentBuffer:m->xenos_exports[e] offset:0 atIndex:22u + e];
    }
}

void apply_xenos_memory_compute(s_metal_state *m)
{
    if (m == 0 || m->compute_enc == nil || !m->has_xenos_memory)
        return;
    if (m->has_bda) {
        if (m->compute_pass_serial == 0u)
            m->compute_pass_serial = 1u;
        for (uint32_t s = 0u; s < GPU_XENOS_STREAM_VIEWS; s++) {
            s_gpu_buffer *b = m->xenos_stream_bufs[s];
            if (b != 0 && b->buffer != nil && b->resident_compute_serial != m->compute_pass_serial) {
                b->resident_compute_serial = m->compute_pass_serial;
                [m->compute_enc useResource:b->buffer usage:MTLResourceUsageRead];
            }
        }
        return;
    }
    for (uint32_t s = 0u; s < GPU_XENOS_STREAM_VIEWS; s++)
        [m->compute_enc setBuffer:m->xenos_streams[s] offset:0 atIndex:6u + s];
    for (uint32_t e = 0u; e < GPU_XENOS_EXPORT_VIEWS; e++)
        [m->compute_enc setBuffer:m->xenos_exports[e] offset:0 atIndex:22u + e];
}

void apply_render_graphics_state(s_metal_state *m, const s_gpu_graphics_state &eff,
                                 id<MTLDepthStencilState> override_ds)
{
    if (m == 0 || m->render_enc == nil)
        return;
    s_metal_render_enc_cache &c = m->enc_cache;
    if (override_ds != nil && c.dss != override_ds) {
        [m->render_enc setDepthStencilState:override_ds];
        c.dss = override_ds;
    }
    const MTLCullMode cm = mtl_cull_mode(eff.cull_mode);
    const MTLWinding fw = mtl_front_face(eff.front_face);
    const MTLTriangleFillMode fm = (eff.polygon_mode == k_gpu_polygon_line) ? MTLTriangleFillModeLines
                                                                            : MTLTriangleFillModeFill;
    const float db_c = eff.depth_bias_enable != 0u ? eff.depth_bias_constant : 0.0f;
    const float db_s = eff.depth_bias_enable != 0u ? eff.depth_bias_slope : 0.0f;
    if (!c.has_graphics_state || c.cull_mode != cm) {
        [m->render_enc setCullMode:cm];
        c.cull_mode = cm;
    }
    if (!c.has_graphics_state || c.front_face != fw) {
        [m->render_enc setFrontFacingWinding:fw];
        c.front_face = fw;
    }
    if (!c.has_graphics_state || c.fill_mode != fm) {
        [m->render_enc setTriangleFillMode:fm];
        c.fill_mode = fm;
    }
    if (!c.has_graphics_state || c.blend_r != eff.blend_constants[0] || c.blend_g != eff.blend_constants[1] ||
        c.blend_b != eff.blend_constants[2] || c.blend_a != eff.blend_constants[3]) {
        [m->render_enc setBlendColorRed:eff.blend_constants[0]
                                  green:eff.blend_constants[1]
                                   blue:eff.blend_constants[2]
                                  alpha:eff.blend_constants[3]];
        c.blend_r = eff.blend_constants[0];
        c.blend_g = eff.blend_constants[1];
        c.blend_b = eff.blend_constants[2];
        c.blend_a = eff.blend_constants[3];
    }
    if (!c.has_graphics_state || c.stencil_ref_f != eff.stencil_front.reference ||
        c.stencil_ref_b != eff.stencil_back.reference) {
        [m->render_enc setStencilFrontReferenceValue:eff.stencil_front.reference
                                  backReferenceValue:eff.stencil_back.reference];
        c.stencil_ref_f = eff.stencil_front.reference;
        c.stencil_ref_b = eff.stencil_back.reference;
    }
    if (!c.has_graphics_state || c.depth_bias_c != db_c || c.depth_bias_s != db_s) {
        [m->render_enc setDepthBias:db_c slopeScale:db_s clamp:0.0f];
        c.depth_bias_c = db_c;
        c.depth_bias_s = db_s;
    }
    c.has_graphics_state = true;
}

void apply_render_dynamic_state(s_metal_state *m);

void flush_render_bindings(s_metal_state *m)
{
    if (m == 0 || m->render_enc == nil || !m->render_bindings_dirty)
        return;
    if (m->bound_graphics_pipeline != 0 && m->bound_graphics_pipeline->render_pso != nil) {
        if (m->enc_cache.pso != m->bound_graphics_pipeline->render_pso) {
            [m->render_enc setRenderPipelineState:m->bound_graphics_pipeline->render_pso];
            m->enc_cache.pso = m->bound_graphics_pipeline->render_pso;
        }
        const s_gpu_graphics_state &eff =
            m->has_bound_graphics_state ? m->bound_graphics_state : m->bound_graphics_pipeline->state;
        id<MTLDepthStencilState> ds =
            m->has_bound_graphics_state ? get_depth_stencil_state(m, eff) : m->bound_graphics_pipeline->depth_stencil_state;
        apply_render_graphics_state(m, eff, ds);
    }
    for (uint32_t set = 0u; set < 4u; set++) {
        if (m->bound_groups[set] != 0) {
            apply_bind_group_render(m, m->render_enc, m->bound_graphics_pipeline, set, m->bound_groups[set],
                                    m->bound_dynamic_offset_counts[set], m->bound_dynamic_offsets[set]);
        }
    }
    for (uint32_t b = 0u; b < 16u; b++) {
        if (m->bound_vertex_buffers[b].buffer != nil) {
            enc_set_vs_buffer(m, m->render_enc, m->bound_vertex_buffers[b].buffer, m->bound_vertex_buffers[b].offset, b);
        }
    }
    apply_xenos_memory_render(m);
    apply_render_dynamic_state(m);
    m->render_bindings_dirty = false;
}

void flush_compute_bindings(s_metal_state *m)
{
    if (m == 0 || m->compute_enc == nil || !m->compute_bindings_dirty)
        return;
    if (m->bound_compute_pipeline != 0 && m->bound_compute_pipeline->compute_pso != nil)
        [m->compute_enc setComputePipelineState:m->bound_compute_pipeline->compute_pso];
    for (uint32_t set = 0u; set < 4u; set++) {
        if (m->bound_groups[set] != 0) {
            apply_bind_group_compute(m->compute_enc, m->bound_compute_pipeline, set, m->bound_groups[set],
                                     m->bound_dynamic_offset_counts[set], m->bound_dynamic_offsets[set]);
        }
    }
    apply_xenos_memory_compute(m);
    m->compute_bindings_dirty = false;
}

bool reopen_render_pass(s_metal_state *m);

gpu_result op_image_upload(s_gpu_backend *gpu, s_gpu_image *image, const struct s_gpu_image_region *regions,
                           uint32_t region_count, const void *data, uint32_t size)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->device == nil || m->queue == nil || image == 0 || image->texture == nil)
        return k_gpu_error;
    if (region_count == 0u)
        return k_gpu_ok;
    if (regions == 0 || data == 0 || size == 0u)
        return k_gpu_error;

    uint32_t bw = 1u, bh = 1u, bpb = 0u;
    if (!format_block_info(image->desc.format, &bw, &bh, &bpb)) {
        log_text(m, "metal: op_image_upload unsupported format %u", image->desc.format);
        return k_gpu_unsupported;
    }

    const bool pending = (image->upload_serial == m->frame_serial && m->recording != 0u);
    const bool use_upload_cb = (m->recording != 0u) && (!image->used || pending);
    const bool defer = (m->recording != 0u);
    const bool reopen_pass = defer && !use_upload_cb && (m->rendering != 0u);

    @autoreleasepool {
        if (image->packed16_rgba8) {
            if (defer) {
                for (uint32_t i = 0u; i < region_count; i++) {
                    const s_gpu_image_region &r = regions[i];
                    const uint32_t w = r.width > 0u ? r.width : 1u;
                    const uint32_t h = r.height > 0u ? r.height : 1u;
                    const uint32_t d = r.depth > 0u ? r.depth : 1u;
                    const NSUInteger row_bytes = r.row_pitch > 0u ? (NSUInteger)r.row_pitch : (NSUInteger)w * 2u;
                    const NSUInteger slice_bytes =
                        r.slice_pitch > 0u ? (NSUInteger)r.slice_pitch : (NSUInteger)h * row_bytes;
                    const uint32_t src_slice_rows = row_bytes > 0u ? (uint32_t)(slice_bytes / row_bytes) : h;
                    const uint32_t layers = r.layer_count > 0u ? r.layer_count : 1u;
                    for (uint32_t l = 0u; l < layers; l++) {
                        const NSUInteger src_off = (NSUInteger)r.offset + (NSUInteger)l * slice_bytes * d;
                        if (src_off + (NSUInteger)src_slice_rows * row_bytes * (d > 0u ? d - 1u : 0u) +
                                (NSUInteger)(h - 1u) * row_bytes + (NSUInteger)w * 2u >
                            (NSUInteger)size) {
                            return k_gpu_error;
                        }
                    }
                }
                id<MTLBlitCommandEncoder> blit = nil;
                if (use_upload_cb) {
                    blit = ensure_upload_blit(m);
                } else if (reopen_pass) {
                    end_active_encoder(m);
                    blit = [m->active_cb blitCommandEncoder];
                    if (blit != nil) {
                        m->blit_enc = blit;
                        m->encoder_kind = k_encoder_blit;
                        if (m->storage_fence != nil && m->storage_fence_pending) {
                            [blit waitForFence:m->storage_fence];
                            m->storage_fence_pending = false;
                        }
                    }
                } else {
                    blit = ensure_blit_encoder(m, "image_upload_p16");
                }
                if (blit != nil) {
                    s_metal_frame &f = m->frames[m->frame_index];
                    for (uint32_t i = 0u; i < region_count; i++) {
                        const s_gpu_image_region &r = regions[i];
                        const uint32_t w = r.width > 0u ? r.width : 1u;
                        const uint32_t h = r.height > 0u ? r.height : 1u;
                        const uint32_t d = r.depth > 0u ? r.depth : 1u;
                        const NSUInteger row_bytes = r.row_pitch > 0u ? (NSUInteger)r.row_pitch : (NSUInteger)w * 2u;
                        const NSUInteger slice_bytes =
                            r.slice_pitch > 0u ? (NSUInteger)r.slice_pitch : (NSUInteger)h * row_bytes;
                        const uint32_t src_row_texels = (uint32_t)(row_bytes / 2u);
                        const uint32_t src_slice_rows = row_bytes > 0u ? (uint32_t)(slice_bytes / row_bytes) : h;
                        const uint32_t layers = r.layer_count > 0u ? r.layer_count : 1u;
                        const NSUInteger dst_row_bytes = (NSUInteger)w * 4u;
                        const NSUInteger dst_slice_bytes = dst_row_bytes * h;
                        const NSUInteger dst_layer_bytes = dst_slice_bytes * d;
                        const NSUInteger total_dst = dst_layer_bytes * layers;
                        NSUInteger staging_off = 0u;
                        id<MTLBuffer> staging = staging_ring_alloc(m, f, total_dst, 256u, &staging_off);
                        if (staging == nil)
                            return k_gpu_out_of_memory;
                        uint8_t *dst_ptr = (uint8_t *)staging.contents + staging_off;
                        for (uint32_t l = 0u; l < layers; l++) {
                            const NSUInteger src_off = (NSUInteger)r.offset + (NSUInteger)l * slice_bytes * d;
                            unpack_packed16_to_rgba8(image->desc.format,
                                                     (const uint16_t *)((const uint8_t *)data + src_off),
                                                     src_row_texels, src_slice_rows,
                                                     dst_ptr + (NSUInteger)l * dst_layer_bytes, w, h, d);
                            [blit copyFromBuffer:staging
                                    sourceOffset:staging_off + (NSUInteger)l * dst_layer_bytes
                               sourceBytesPerRow:dst_row_bytes
                             sourceBytesPerImage:dst_slice_bytes
                                      sourceSize:MTLSizeMake(w, h, d)
                                       toTexture:image->texture
                                destinationSlice:r.base_layer + l
                                destinationLevel:r.mip_level
                               destinationOrigin:MTLOriginMake(0, 0, 0)];
                        }
                    }
                    image->used = true;
                    if (use_upload_cb)
                        image->upload_serial = m->frame_serial;
                    if (reopen_pass) {
                        end_active_encoder(m);
                        reopen_render_pass(m);
                    }
                    m->stats.deferred_uploads++;
                    return k_gpu_ok;
                }
            }
            id<MTLCommandBuffer> cb = [m->queue commandBuffer];
            id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
            if (cb == nil || blit == nil)
                return k_gpu_error;
            std::vector<id<MTLBuffer>> temp_bufs;
            temp_bufs.reserve(region_count);
            for (uint32_t i = 0u; i < region_count; i++) {
                const s_gpu_image_region &r = regions[i];
                const uint32_t w = r.width > 0u ? r.width : 1u;
                const uint32_t h = r.height > 0u ? r.height : 1u;
                const uint32_t d = r.depth > 0u ? r.depth : 1u;
                const NSUInteger row_bytes = r.row_pitch > 0u ? (NSUInteger)r.row_pitch : (NSUInteger)w * 2u;
                const NSUInteger slice_bytes = r.slice_pitch > 0u ? (NSUInteger)r.slice_pitch
                                                                  : (NSUInteger)h * row_bytes;
                const uint32_t src_row_texels = (uint32_t)(row_bytes / 2u);
                const uint32_t src_slice_rows = row_bytes > 0u ? (uint32_t)(slice_bytes / row_bytes) : h;
                const uint32_t layers = r.layer_count > 0u ? r.layer_count : 1u;
                const NSUInteger dst_row_bytes = (NSUInteger)w * 4u;
                const NSUInteger dst_slice_bytes = dst_row_bytes * h;
                const NSUInteger dst_layer_bytes = dst_slice_bytes * d;
                const NSUInteger total_dst = dst_layer_bytes * layers;
                id<MTLBuffer> staging = [m->device newBufferWithLength:total_dst options:MTLResourceStorageModeShared];
                if (staging == nil) {
                    [blit endEncoding];
                    return k_gpu_out_of_memory;
                }
                temp_bufs.push_back(staging);
                uint8_t *dst_ptr = (uint8_t *)staging.contents;
                for (uint32_t l = 0u; l < layers; l++) {
                    const NSUInteger src_off = (NSUInteger)r.offset + (NSUInteger)l * slice_bytes * d;
                    if (src_off + (NSUInteger)src_slice_rows * row_bytes * (d > 0u ? d - 1u : 0u) +
                            (NSUInteger)(h - 1u) * row_bytes + (NSUInteger)w * 2u >
                        (NSUInteger)size) {
                        [blit endEncoding];
                        return k_gpu_error;
                    }
                    unpack_packed16_to_rgba8(image->desc.format,
                                             (const uint16_t *)((const uint8_t *)data + src_off),
                                             src_row_texels, src_slice_rows,
                                             dst_ptr + (NSUInteger)l * dst_layer_bytes, w, h, d);
                    [blit copyFromBuffer:staging
                            sourceOffset:(NSUInteger)l * dst_layer_bytes
                       sourceBytesPerRow:dst_row_bytes
                     sourceBytesPerImage:dst_slice_bytes
                              sourceSize:MTLSizeMake(w, h, d)
                               toTexture:image->texture
                        destinationSlice:r.base_layer + l
                        destinationLevel:r.mip_level
                       destinationOrigin:MTLOriginMake(0, 0, 0)];
                }
            }
            [blit endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            m->stats.immediate_submits++;
            image->used = true;
            return cb.error != nil ? k_gpu_error : k_gpu_ok;
        }

        id<MTLBuffer> staging = nil;
        NSUInteger staging_off = 0u;
        id<MTLCommandBuffer> cb = nil;
        id<MTLBlitCommandEncoder> blit = nil;
        bool using_deferred = false;
        if (defer) {
            if (use_upload_cb) {
                blit = ensure_upload_blit(m);
            } else if (reopen_pass) {
                end_active_encoder(m);
                blit = [m->active_cb blitCommandEncoder];
                if (blit != nil) {
                    m->blit_enc = blit;
                    m->encoder_kind = k_encoder_blit;
                    if (m->storage_fence != nil && m->storage_fence_pending) {
                        [blit waitForFence:m->storage_fence];
                        m->storage_fence_pending = false;
                    }
                }
            } else {
                blit = ensure_blit_encoder(m, "image_upload");
            }
            if (blit != nil) {
                s_metal_frame &f = m->frames[m->frame_index];
                staging = staging_ring_alloc(m, f, size, 256u, &staging_off);
                if (staging == nil)
                    return k_gpu_out_of_memory;
                memcpy((uint8_t *)staging.contents + staging_off, data, size);
                using_deferred = true;
            }
        }
        if (!using_deferred) {
            staging = [m->device newBufferWithBytes:data length:size options:MTLResourceStorageModeShared];
            if (staging == nil)
                return k_gpu_out_of_memory;
            cb = [m->queue commandBuffer];
            blit = [cb blitCommandEncoder];
            if (cb == nil || blit == nil)
                return k_gpu_error;
        }

        for (uint32_t i = 0u; i < region_count; i++) {
            const s_gpu_image_region &r = regions[i];
            const uint32_t w = r.width > 0u ? r.width : 1u;
            const uint32_t h = r.height > 0u ? r.height : 1u;
            const uint32_t d = r.depth > 0u ? r.depth : 1u;
            const uint32_t blocks_x = (w + bw - 1u) / bw;
            const uint32_t blocks_y = (h + bh - 1u) / bh;
            const NSUInteger row_bytes = r.row_pitch > 0u ? (NSUInteger)r.row_pitch : (NSUInteger)blocks_x * bpb;
            const NSUInteger slice_bytes = r.slice_pitch > 0u ? (NSUInteger)r.slice_pitch
                                                              : (NSUInteger)blocks_y * row_bytes;
            const uint32_t layers = r.layer_count > 0u ? r.layer_count : 1u;
            for (uint32_t l = 0u; l < layers; l++) {
                const NSUInteger src_off = staging_off + (NSUInteger)r.offset + (NSUInteger)l * slice_bytes * d;
                [blit copyFromBuffer:staging
                        sourceOffset:src_off
                   sourceBytesPerRow:row_bytes
                 sourceBytesPerImage:slice_bytes
                          sourceSize:MTLSizeMake(w, h, d)
                           toTexture:image->texture
                    destinationSlice:r.base_layer + l
                    destinationLevel:r.mip_level
                   destinationOrigin:MTLOriginMake(0, 0, 0)];
            }
        }
        if (using_deferred) {
            image->used = true;
            if (use_upload_cb)
                image->upload_serial = m->frame_serial;
            if (reopen_pass) {
                end_active_encoder(m);
                reopen_render_pass(m);
            }
            m->stats.deferred_uploads++;
            return k_gpu_ok;
        }
        [blit endEncoding];
        if (m->recording == 0u) {
            id<MTLBuffer> keep_staging = staging;
            [cb addCompletedHandler:^(id<MTLCommandBuffer> completed) {
                (void)completed;
                (void)keep_staging;
            }];
            [cb commit];
            m->stats.deferred_uploads++;
            image->used = true;
            return k_gpu_ok;
        }
        [cb commit];
        [cb waitUntilCompleted];
        m->stats.immediate_submits++;
        image->used = true;
        return cb.error != nil ? k_gpu_error : k_gpu_ok;
    }
}

gpu_sampler op_sampler_create(s_gpu_backend *gpu, const struct s_gpu_sampler_desc *desc)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->device == nil || desc == 0)
        return GPU_NULL_HANDLE;

    @autoreleasepool {
        MTLSamplerDescriptor *sd = [[MTLSamplerDescriptor alloc] init];
        sd.minFilter = (desc->min_filter == k_gpu_filter_linear) ? MTLSamplerMinMagFilterLinear
                                                                 : MTLSamplerMinMagFilterNearest;
        sd.magFilter = (desc->mag_filter == k_gpu_filter_linear) ? MTLSamplerMinMagFilterLinear
                                                                 : MTLSamplerMinMagFilterNearest;
        sd.mipFilter = (desc->mipmap_mode == k_gpu_filter_linear) ? MTLSamplerMipFilterLinear
                                                                  : MTLSamplerMipFilterNearest;
        sd.sAddressMode = mtl_address_mode(m->device, desc->address_u);
        sd.tAddressMode = mtl_address_mode(m->device, desc->address_v);
        sd.rAddressMode = mtl_address_mode(m->device, desc->address_w);
        sd.borderColor = mtl_border_color(desc->border_color);
        sd.maxAnisotropy = desc->max_anisotropy > 1.0f ? (NSUInteger)fminf(desc->max_anisotropy + 0.5f, 16.0f) : 1u;
        sd.lodMinClamp = desc->min_lod >= 0.0f ? desc->min_lod : 0.0f;
        sd.lodMaxClamp = desc->max_lod >= sd.lodMinClamp ? desc->max_lod : sd.lodMinClamp;
        sd.compareFunction = desc->compare_enable != 0u ? mtl_compare_function(desc->compare_op)
                                                        : MTLCompareFunctionNever;
        sd.supportArgumentBuffers = YES;

        id<MTLSamplerState> state = [m->device newSamplerStateWithDescriptor:sd];
        if (state == nil) {
            log_text(m, "metal: newSamplerStateWithDescriptor failed");
            return GPU_NULL_HANDLE;
        }
        s_metal_sampler *s = new (std::nothrow) s_metal_sampler{};
        if (s == 0)
            return GPU_NULL_HANDLE;
        s->state = state;
        return (gpu_sampler)s;
    }
}

void op_sampler_destroy(s_gpu_backend *gpu, gpu_sampler sampler)
{
    (void)gpu;
    if (sampler == GPU_NULL_HANDLE)
        return;
    s_metal_sampler *s = (s_metal_sampler *)sampler;
    s->state = nil;
    delete s;
}

// ---- shader pack modules and pipelines ----

gpu_shader op_pack_shader_module(s_gpu_backend *gpu, struct s_shader_pack *pack, uint32_t module_index,
                                 const char **out_entry_point)
{
    // Pack integration (shader_pack.cpp) wires MSL blobs in a subsequent pass.
    (void)gpu;
    (void)pack;
    (void)module_index;
    if (out_entry_point != 0)
        *out_entry_point = 0;
    return GPU_NULL_HANDLE;
}

gpu_shader op_pack_xenos_module(s_gpu_backend *gpu, struct s_shader_pack *pack, uint32_t module_index)
{
    (void)gpu;
    (void)pack;
    (void)module_index;
    return GPU_NULL_HANDLE;
}

void op_pack_release(s_gpu_backend *gpu)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0)
        return;
    for (s_metal_shader *sh : m->pack_shaders)
        delete sh;
    m->pack_shaders.clear();
}

s_gpu_pipeline *op_pack_graphics_pipeline(s_gpu_backend *gpu, struct s_shader_pack *pack, uint32_t vertex_shader,
                                          uint32_t pixel_shader, const struct s_xenos_vertex_declaration *declaration,
                                          const struct s_gpu_graphics_state *state)
{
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
    (void)gpu;
    (void)pack;
    (void)compute_shader;
    return 0;
}

int op_xenos_layout(s_gpu_backend *gpu, struct s_shader_pack *pack, struct s_gpu_xenos_layout *out)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || out == 0)
        return 0;
    if (m->has_xenos_layout) {
        if (pack != 0 && m->xenos_pack != 0 && m->xenos_pack != pack)
            return 0;
        *out = m->xenos_layout;
        return 1;
    }

    s_metal_bind_layout *const_layout = new (std::nothrow) s_metal_bind_layout{};
    s_metal_bind_layout *tex_layout = new (std::nothrow) s_metal_bind_layout{};
    s_metal_pipeline_layout *pipe_layout = new (std::nothrow) s_metal_pipeline_layout{};
    if (const_layout == 0 || tex_layout == 0 || pipe_layout == 0) {
        delete const_layout;
        delete tex_layout;
        delete pipe_layout;
        return 0;
    }

    const_layout->is_xenos_constants = true;
    const_layout->dynamic_buffer_count = XE_BINDING_VERTEX_FETCH + 1u;
    for (uint32_t b = 0u; b <= XE_BINDING_VERTEX_FETCH; b++) {
        const_layout->entries.push_back(
            s_metal_bind_layout_entry{ b, k_gpu_binding_uniform_buffer_dynamic, k_gpu_stage_all, 1u });
    }

    tex_layout->is_xenos_textures = true;
    for (uint32_t b = 0u; b < XE_BINDING_SAMPLER; b++) {
        tex_layout->entries.push_back(
            s_metal_bind_layout_entry{ b, k_gpu_binding_sampled_image, k_gpu_stage_all, 1u });
    }
    const uint32_t sampler_count = 6u * XE_SAMPLER_VARIANT_STRIDE;
    for (uint32_t s = 0u; s < sampler_count; s++) {
        tex_layout->entries.push_back(
            s_metal_bind_layout_entry{ XE_BINDING_SAMPLER + s, k_gpu_binding_sampler, k_gpu_stage_all, 1u });
    }

    pipe_layout->set_count = 2u;
    pipe_layout->sets[XE_SET_CONSTANTS] = const_layout;
    pipe_layout->sets[XE_SET_TEXTURES] = tex_layout;

    m->xenos_pack = pack;
    m->xenos_layout.constants = (gpu_bind_layout)const_layout;
    m->xenos_layout.textures = (gpu_bind_layout)tex_layout;
    m->xenos_layout.layout = (gpu_pipeline_layout)pipe_layout;
    m->has_xenos_layout = true;
    *out = m->xenos_layout;
    return 1;
}

s_gpu_pipeline *create_graphics_pipeline_internal(s_metal_state *m, const struct s_gpu_shader_stage *stages,
                                                  uint32_t stage_count, gpu_pipeline_layout layout,
                                                  const struct s_gpu_graphics_state *state,
                                                  uint32_t patch_control_points, bool alpha_test_enable)
{
    (void)patch_control_points;
    if (m == 0 || m->device == nil || stages == 0 || stage_count == 0u || state == 0)
        return 0;

    @autoreleasepool {
        id<MTLFunction> vs_fn = nil;
        id<MTLFunction> tes_fn = nil;
        id<MTLFunction> fs_fn = nil;
        s_metal_shader *vs_sh = 0;
        s_metal_shader *tes_sh = 0;
        s_metal_shader *fs_sh = 0;
        bool has_tess_stage = false;
        for (uint32_t i = 0u; i < stage_count; i++) {
            s_metal_shader *sh = (s_metal_shader *)stages[i].module;
            if (stages[i].stage == k_gpu_stage_tess_eval) {
                has_tess_stage = true;
                tes_sh = sh;
                tes_fn = resolve_shader_function(m, sh, stages[i].entry);
                if (sh != 0 && tes_fn == nil) {
                    log_text(m, "metal: graphics_pipeline_create_stages failed to resolve tess_eval function");
                    return 0;
                }
            } else if (stages[i].stage == k_gpu_stage_tess_control) {
                has_tess_stage = true;
            } else if (stages[i].stage == k_gpu_stage_vertex) {
                vs_sh = sh;
                vs_fn = resolve_shader_function(m, sh, stages[i].entry);
            } else if (stages[i].stage == k_gpu_stage_fragment) {
                fs_sh = sh;
                fs_fn = resolve_shader_function_impl(m, sh, stages[i].entry, true, alpha_test_enable);
                if (sh != 0 && fs_fn == nil) {
                    log_text(m, "metal: graphics_pipeline_create_stages failed to resolve fragment function");
                    return 0;
                }
            }
        }
        if (tes_fn != nil) {
            vs_fn = tes_fn;
            vs_sh = tes_sh;
        }
        if (vs_fn == nil) {
            log_text(m, "metal: graphics_pipeline_create_stages missing vertex function");
            return 0;
        }

        const bool is_tessellated = (vs_fn.patchType != MTLPatchTypeNone) ||
                                    (state->topology == k_gpu_topology_patch_list) ||
                                    has_tess_stage;

        MTLRenderPipelineDescriptor *rpd = [[MTLRenderPipelineDescriptor alloc] init];
        rpd.vertexFunction = vs_fn;
        rpd.fragmentFunction = fs_fn;
        if (is_tessellated)
            metal_water_tess_configure_rpd(rpd);
        NSUInteger req_samples = state->sample_count > 0u ? (NSUInteger)state->sample_count : 1u;
        if (![m->device supportsTextureSampleCount:req_samples]) {
            log_text(m, "metal: unsupported rasterSampleCount=%lu; clamping to 1", (unsigned long)req_samples);
            req_samples = 1u;
        }
        rpd.rasterSampleCount = req_samples;
        rpd.alphaToCoverageEnabled = state->alpha_to_coverage != 0u;

        const uint32_t color_count =
            state->color_attachment_count <= GPU_MAX_COLOR_ATTACHMENTS ? state->color_attachment_count
                                                                       : GPU_MAX_COLOR_ATTACHMENTS;
        for (uint32_t i = 0u; i < color_count; i++) {
            if (state->color_formats[i] == k_gpu_format_undefined)
                continue;
            const MTLPixelFormat fmt = resolve_pixel_format(m->device, state->color_formats[i]);
            if (fmt == MTLPixelFormatInvalid) {
                log_text(m, "metal: graphics pipeline color attachment %u unsupported format %u",
                         i, state->color_formats[i]);
                return 0;
            }
            MTLRenderPipelineColorAttachmentDescriptor *ca = rpd.colorAttachments[i];
            ca.pixelFormat = fmt;
            const s_gpu_blend_attachment &b = state->blend[i];
            ca.blendingEnabled = b.enable != 0u;
            ca.sourceRGBBlendFactor = mtl_blend_factor(b.src_color);
            ca.destinationRGBBlendFactor = mtl_blend_factor(b.dst_color);
            ca.rgbBlendOperation = mtl_blend_op(b.color_op);
            ca.sourceAlphaBlendFactor = mtl_blend_factor(b.src_alpha);
            ca.destinationAlphaBlendFactor = mtl_blend_factor(b.dst_alpha);
            ca.alphaBlendOperation = mtl_blend_op(b.alpha_op);
            ca.writeMask = b.enable != 0u || b.write_mask != 0u ? mtl_color_write_mask(b.write_mask)
                                                                : MTLColorWriteMaskAll;
        }

        if (state->depth_format != k_gpu_format_undefined) {
            const MTLPixelFormat d_fmt = resolve_pixel_format(m->device, state->depth_format);
            if (d_fmt == MTLPixelFormatInvalid) {
                log_text(m, "metal: graphics pipeline unsupported depth format %u", state->depth_format);
                return 0;
            }
            rpd.depthAttachmentPixelFormat = d_fmt;
        }
        if (state->stencil_format != k_gpu_format_undefined) {
            const MTLPixelFormat s_fmt = resolve_pixel_format(m->device, state->stencil_format);
            if (s_fmt == MTLPixelFormatInvalid) {
                log_text(m, "metal: graphics pipeline unsupported stencil format %u", state->stencil_format);
                return 0;
            }
            rpd.stencilAttachmentPixelFormat = s_fmt;
        }

        if (!validate_render_pipeline_descriptor(m, rpd))
            return 0;

        NSError *err = nil;
        id<MTLRenderPipelineState> pso = create_render_pso_locked(m, rpd, &err);
        if (pso == nil) {
            __atomic_add_fetch(&g_metal_vfx_err_count, 1u, __ATOMIC_RELAXED);
            metal_vfx_diag_log("Graphics PSO failed: %s",
                               err != nil ? err.localizedDescription.UTF8String : "unknown");
            log_render_pipeline_diagnostics(m, err, vs_sh, fs_sh, rpd, state);
            return 0;
        }

        id<MTLDepthStencilState> dss = get_depth_stencil_state(m, *state);
        if (dss == nil) {
            log_text(m, "metal: failed to create MTLDepthStencilState");
            return 0;
        }

        s_gpu_pipeline *pipe = new (std::nothrow) s_gpu_pipeline{};
        if (pipe == 0)
            return 0;
        pipe->is_compute = false;
        pipe->is_tessellated = is_tessellated;
        pipe->render_pso = pso;
        pipe->depth_stencil_state = dss;
        pipe->state = *state;
        pipe->layout = (s_metal_pipeline_layout *)layout;
        if (vs_sh != 0 && !vs_sh->bindings.empty()) {
            pipe->has_vs_bindings = true;
            pipe->vs_bindings = vs_sh->bindings;
            pipe->vs_lut.build(pipe->vs_bindings);
        }
        if (fs_sh != 0 && !fs_sh->bindings.empty()) {
            pipe->has_fs_bindings = true;
            pipe->fs_bindings = fs_sh->bindings;
            pipe->fs_lut.build(pipe->fs_bindings);
        }
        __atomic_fetch_add(&m->pipelines_created, 1u, __ATOMIC_RELAXED);
        return pipe;
    }
}

s_gpu_pipeline *op_graphics_pipeline_create_stages(s_gpu_backend *gpu, const struct s_gpu_shader_stage *stages,
                                                   uint32_t stage_count, gpu_pipeline_layout layout,
                                                   const struct s_gpu_graphics_state *state,
                                                   uint32_t patch_control_points)
{
    const bool alpha_test_enable = (state != 0 && state->fragcoord_offset[0] != 0);
    return create_graphics_pipeline_internal(mtl(gpu), stages, stage_count, layout, state, patch_control_points,
                                             alpha_test_enable);
}

gpu_pipeline_handle create_compute_handle_internal(s_metal_state *m, gpu_shader module, const char *entry,
                                                   gpu_pipeline_layout layout, uint32_t tg_x, uint32_t tg_y,
                                                   uint32_t tg_z)
{
    if (m == 0 || m->device == nil || module == GPU_NULL_HANDLE)
        return GPU_NULL_HANDLE;

    @autoreleasepool {
        s_metal_shader *sh = (s_metal_shader *)module;
        id<MTLFunction> fn = resolve_shader_function(m, sh, entry);
        if (fn == nil)
            return GPU_NULL_HANDLE;

        MTLComputePipelineDescriptor *cpd = [[MTLComputePipelineDescriptor alloc] init];
        cpd.computeFunction = fn;

        NSError *err = nil;
        id<MTLComputePipelineState> cpso = create_compute_pso_locked(m, cpd, &err);
        if (cpso == nil) {
            log_compute_pipeline_diagnostics(m, err, sh, entry, fn, tg_x, tg_y, tg_z);
            return GPU_NULL_HANDLE;
        }

        s_metal_pipeline_handle *h = new (std::nothrow) s_metal_pipeline_handle{};
        if (h == 0)
            return GPU_NULL_HANDLE;
        const uint32_t max_threads = (uint32_t)cpso.maxTotalThreadsPerThreadgroup;
        uint32_t default_x = max_threads < 64u ? max_threads : 64u;
        if (default_x == 0u)
            default_x = 1u;
        h->is_compute = true;
        h->compute_pso = cpso;
        h->layout = (s_metal_pipeline_layout *)layout;
        h->tg_x = tg_x > 0u ? tg_x : default_x;
        h->tg_y = tg_y > 0u ? tg_y : 1u;
        h->tg_z = tg_z > 0u ? tg_z : 1u;
        if (sh != 0 && !sh->bindings.empty()) {
            h->has_cs_bindings = true;
            h->cs_bindings = sh->bindings;
        }
        return (gpu_pipeline_handle)h;
    }
}

gpu_pipeline_handle op_compute_pipeline_create_handle(s_gpu_backend *gpu, gpu_shader module, const char *entry,
                                                      gpu_pipeline_layout layout)
{
    return create_compute_handle_internal(mtl(gpu), module, entry, layout, 0u, 0u, 0u);
}

s_gpu_pipeline *op_pipeline_adopt(s_gpu_backend *gpu, gpu_pipeline_handle handle, gpu_pipeline_layout layout,
                                  uint32_t bind_point)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || handle == GPU_NULL_HANDLE)
        return 0;
    s_metal_pipeline_handle *h = (s_metal_pipeline_handle *)handle;
    s_gpu_pipeline *pipe = new (std::nothrow) s_gpu_pipeline{};
    if (pipe == 0)
        return 0;
    pipe->is_compute = (bind_point == k_gpu_bind_compute) || h->is_compute;
    pipe->render_pso = h->render_pso;
    pipe->depth_stencil_state = h->depth_stencil_state;
    pipe->compute_pso = h->compute_pso;
    pipe->state = h->state;
    pipe->layout = layout != GPU_NULL_HANDLE ? (s_metal_pipeline_layout *)layout : h->layout;
    pipe->tg_x = h->tg_x;
    pipe->tg_y = h->tg_y;
    pipe->tg_z = h->tg_z;
    pipe->vertex_streams = h->vertex_streams;
    pipe->has_cs_bindings = h->has_cs_bindings;
    pipe->cs_bindings = std::move(h->cs_bindings);
    if (pipe->has_cs_bindings)
        pipe->cs_lut.build(pipe->cs_bindings);
    delete h;
    __atomic_fetch_add(&m->pipelines_created, 1u, __ATOMIC_RELAXED);
    return pipe;
}

void op_pipeline_destroy(s_gpu_backend *gpu, s_gpu_pipeline *pipeline)
{
    if (pipeline == 0)
        return;
    s_metal_state *m = gpu != 0 ? mtl(gpu) : 0;
    if (m != 0) {
        if (m->bound_graphics_pipeline == pipeline) {
            m->bound_graphics_pipeline = 0;
            m->has_bound_graphics_state = false;
        }
        if (m->bound_compute_pipeline == pipeline)
            m->bound_compute_pipeline = 0;
    }
    pipeline->render_pso = nil;
    pipeline->depth_stencil_state = nil;
    pipeline->compute_pso = nil;
    delete pipeline;
}

gpu_bind_layout op_pipeline_bind_layout(const s_gpu_backend *gpu, const s_gpu_pipeline *pipeline, uint32_t set)
{
    (void)gpu;
    if (pipeline == 0 || pipeline->layout == 0 || set >= pipeline->layout->set_count)
        return GPU_NULL_HANDLE;
    return (gpu_bind_layout)pipeline->layout->sets[set];
}

uint32_t op_pipeline_vertex_streams(const s_gpu_backend *gpu, const s_gpu_pipeline *pipeline)
{
    (void)gpu;
    return pipeline != 0 ? pipeline->vertex_streams : 0u;
}

// VK_EXT_graphics_pipeline_library 4-part split-linking stubs (unused on Metal;
// caps->pipeline_library == 0u, PSOs are cached internally via MTLBinaryArchive).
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

// ---- bind groups ----

gpu_bind_group op_bind_group_allocate(s_gpu_backend *gpu, gpu_bind_layout layout, uint32_t lifetime)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0)
        return GPU_NULL_HANDLE;
    s_metal_bind_group *bg = new (std::nothrow) s_metal_bind_group{};
    if (bg == 0)
        return GPU_NULL_HANDLE;
    bg->layout = (s_metal_bind_layout *)layout;
    bg->lifetime = lifetime;
    bg->frame_slot = m->frame_index;
    if (lifetime == k_gpu_bind_frame || lifetime == k_gpu_bind_frame_textures)
        m->frames[m->frame_index].frame_bind_groups.push_back(bg);
    else if (lifetime == k_gpu_bind_cached_textures)
        m->cached_bind_groups.push_back(bg);
    return (gpu_bind_group)bg;
}

void op_bind_group_free(s_gpu_backend *gpu, gpu_bind_group group)
{
    if (group == GPU_NULL_HANDLE)
        return;
    s_metal_state *m = gpu != 0 ? mtl(gpu) : 0;
    s_metal_bind_group *bg = (s_metal_bind_group *)group;
    if (m != 0) {
        for (uint32_t s = 0u; s < 4u; s++) {
            if (m->bound_groups[s] == bg)
                m->bound_groups[s] = 0;
        }
        auto remove_from = [&](std::vector<s_metal_bind_group *> &vec) {
            auto it = std::find(vec.begin(), vec.end(), bg);
            if (it != vec.end())
                vec.erase(it);
        };
        if (bg->lifetime == k_gpu_bind_frame || bg->lifetime == k_gpu_bind_frame_textures) {
            if (bg->frame_slot < m->frame_count)
                remove_from(m->frames[bg->frame_slot].frame_bind_groups);
        } else if (bg->lifetime == k_gpu_bind_cached_textures) {
            remove_from(m->cached_bind_groups);
        }
    }
    delete bg;
}

void op_bind_groups_reset_cached(s_gpu_backend *gpu)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0)
        return;
    for (s_metal_bind_group *bg : m->cached_bind_groups) {
        for (uint32_t s = 0u; s < 4u; s++) {
            if (m->bound_groups[s] == bg)
                m->bound_groups[s] = 0;
        }
        delete bg;
    }
    m->cached_bind_groups.clear();
}

void op_bind_write_buffer(s_gpu_backend *gpu, gpu_bind_group group, uint32_t binding, uint32_t array_element,
                          uint32_t type, s_gpu_buffer *buffer, uint32_t offset, uint32_t range)
{
    (void)gpu;
    if (group == GPU_NULL_HANDLE)
        return;
    s_metal_bind_group *bg = (s_metal_bind_group *)group;
    const uint32_t slot = binding + array_element;
    id<MTLBuffer> mtl_buf = buffer != 0 ? buffer->buffer : nil;
    for (s_metal_bound_buffer &it : bg->buffers) {
        if (it.binding == slot) {
            it.type = type;
            it.buffer = mtl_buf;
            it.offset = offset;
            it.range = range;
            return;
        }
    }
    bg->buffers.push_back(s_metal_bound_buffer{ slot, type, mtl_buf, offset, range });
    std::sort(bg->buffers.begin(), bg->buffers.end(),
              [](const s_metal_bound_buffer &a, const s_metal_bound_buffer &b) { return a.binding < b.binding; });
}

void op_bind_write_image(s_gpu_backend *gpu, gpu_bind_group group, uint32_t binding, uint32_t array_element,
                         uint32_t type, gpu_view view)
{
    (void)gpu;
    if (group == GPU_NULL_HANDLE)
        return;
    s_metal_bind_group *bg = (s_metal_bind_group *)group;
    const uint32_t slot = binding + array_element;
    id<MTLTexture> tex = view != GPU_NULL_HANDLE ? (__bridge id<MTLTexture>)(void *)view : nil;
    for (s_metal_bound_image &it : bg->images) {
        if (it.binding == slot) {
            it.type = type;
            it.texture = tex;
            return;
        }
    }
    bg->images.push_back(s_metal_bound_image{ slot, type, tex });
}

void op_bind_write_sampler(s_gpu_backend *gpu, gpu_bind_group group, uint32_t binding, uint32_t array_element,
                           gpu_sampler sampler)
{
    (void)gpu;
    if (group == GPU_NULL_HANDLE)
        return;
    s_metal_bind_group *bg = (s_metal_bind_group *)group;
    const uint32_t slot = binding + array_element;
    id<MTLSamplerState> ss = sampler != GPU_NULL_HANDLE ? ((s_metal_sampler *)sampler)->state : nil;
    for (s_metal_bound_sampler &it : bg->samplers) {
        if (it.binding == slot) {
            it.sampler = ss;
            return;
        }
    }
    bg->samplers.push_back(s_metal_bound_sampler{ slot, ss });
}

void op_bind_write_textures(s_gpu_backend *gpu, gpu_bind_group group, uint32_t count, const uint32_t *binding,
                            const uint64_t *handle, uint32_t first_sampler)
{
    if (group == GPU_NULL_HANDLE || count == 0u || binding == 0 || handle == 0)
        return;
    for (uint32_t i = 0u; i < count; i++) {
        if (binding[i] < first_sampler) {
            op_bind_write_image(gpu, group, binding[i], 0u, k_gpu_binding_sampled_image,
                                (gpu_view)(uintptr_t)handle[i]);
        } else {
            op_bind_write_sampler(gpu, group, binding[i], 0u, (gpu_sampler)(uintptr_t)handle[i]);
        }
    }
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

        struct timespec bw_t0, bw_t1;
        clock_gettime(CLOCK_MONOTONIC, &bw_t0);
        dispatch_semaphore_wait(f.semaphore, DISPATCH_TIME_FOREVER);
        clock_gettime(CLOCK_MONOTONIC, &bw_t1);
        m->perf_begin_wait_ms =
            ((double)(bw_t1.tv_sec - bw_t0.tv_sec) * 1000.0) + ((double)(bw_t1.tv_nsec - bw_t0.tv_nsec) * 1e-6);
        m->perf_acquire_ms = 0.0;
        m->perf_end_wait_ms = 0.0;
        f.semaphore_acquired = true;

        if (f.serial != 0u)
            mark_serial_completed(m, f.serial);
        if (f.visibility_buf != nil && f.visibility_buf.contents != 0) {
            const uint32_t rec_count =
                f.occlusion_records <= k_metal_occlusion_records ? f.occlusion_records : k_metal_occlusion_records;
            for (uint32_t r = 0u; r < rec_count; r++)
                f.results[r] = sum_occlusion_record(m, f, f.records[r]);
            f.result_count = rec_count;
            f.results_serial = f.serial;
            if (f.occlusion_slots > 0u) {
                const uint32_t clear_slots =
                    f.occlusion_slots <= k_metal_occlusion_usable_slots ? f.occlusion_slots
                                                                        : k_metal_occlusion_usable_slots;
                memset(f.visibility_buf.contents, 0, (size_t)clear_slots * sizeof(uint64_t));
            }
        } else {
            f.result_count = 0u;
            f.results_serial = f.serial;
        }
        f.occlusion_slots = 0u;
        m->storage_fence_pending = false;
        m->profile_pass_idx = 0u;
        m->profile_pass_draws = 0u;
        m->profile_pass_barriers = 0u;
        f.occlusion_records = 0u;
        m->occlusion_active = 0u;
        m->occlusion_running = 0u;

        destroy_frame_retired(m, f);
        f.submitted_cb = nil;
        f.submitted_upload_cb = nil;
        f.upload_cb = nil;
        f.upload_blit_enc = nil;

        id<MTLCommandBuffer> cb = [m->queue commandBuffer];
        if (cb == nil) {
            log_text(m, "metal: [queue commandBuffer] returned nil");
            dispatch_semaphore_signal(f.semaphore);
            f.semaphore_acquired = false;
            return k_gpu_error;
        }

        f.command_buffer = cb;
        f.serial = ++m->frame_serial;
        if (__atomic_exchange_n(&g_metal_gpu_trace_requested, 0, __ATOMIC_ACQ_REL) != 0) {
            if (@available(macOS 10.15, *)) {
                MTLCaptureManager *mgr = [MTLCaptureManager sharedCaptureManager];
                if (mgr != nil && !mgr.isCapturing &&
                    [mgr supportsDestination:MTLCaptureDestinationGPUTraceDocument]) {
                    if (const char *home = getenv("HOME")) {
                        char cap_dir[1024];
                        snprintf(cap_dir, sizeof(cap_dir), "%s/Library/Application Support/halo3/captures", home);
                        NSString *dirStr = [NSString stringWithUTF8String:cap_dir];
                        [[NSFileManager defaultManager] createDirectoryAtPath:dirStr
                                                  withIntermediateDirectories:YES
                                                                   attributes:nil
                                                                        error:nil];
                        struct timespec ts_now;
                        clock_gettime(CLOCK_REALTIME, &ts_now);
                        struct tm tm_now;
                        localtime_r(&ts_now.tv_sec, &tm_now);
                        char trace_name[128];
                        snprintf(trace_name, sizeof(trace_name), "halo3_trace_%04d%02d%02d_%02d%02d%02d.gputrace",
                                 tm_now.tm_year + 1900, tm_now.tm_mon + 1, tm_now.tm_mday,
                                 tm_now.tm_hour, tm_now.tm_min, tm_now.tm_sec);
                        NSString *tracePath =
                            [dirStr stringByAppendingPathComponent:[NSString stringWithUTF8String:trace_name]];
                        MTLCaptureDescriptor *cd = [[MTLCaptureDescriptor alloc] init];
                        cd.captureObject = m->device;
                        cd.destination = MTLCaptureDestinationGPUTraceDocument;
                        cd.outputURL = [NSURL fileURLWithPath:tracePath];
                        NSError *capErr = nil;
                        if ([mgr startCaptureWithDescriptor:cd error:&capErr]) {
                            m->gpu_trace_active = true;
                            fprintf(stderr, "metal: started .gputrace -> %s\n", tracePath.UTF8String);
                        } else {
                            metal_set_toast("gputrace failed: %s",
                                            capErr != nil ? capErr.localizedDescription.UTF8String : "unsupported");
                        }
                    }
                } else {
                    metal_set_toast("gputrace unavailable (enable MetalCaptureEnabled)");
                }
            }
        }
        m->active_cb = cb;
        m->recording = 1u;
        if (m->drawable_presented)
            m->present_pending = false;
        m->encoder_kind = k_encoder_none;
        m->render_enc = nil;
        m->compute_enc = nil;
        m->blit_enc = nil;
        m->rendering = 0u;
        m->rendering_width = 0u;
        m->rendering_height = 0u;
        m->rendering_color_count = 0u;
        m->rendering_depth = 0;
        memset(m->rendering_colors, 0, sizeof(m->rendering_colors));
        m->bound_graphics_pipeline = 0;
        m->has_bound_graphics_state = false;
        m->bound_compute_pipeline = 0;
        for (uint32_t i = 0u; i < 4u; i++) {
            m->bound_groups[i] = 0;
            m->bound_dynamic_offset_counts[i] = 0u;
        }
        for (uint32_t i = 0u; i < 16u; i++)
            m->bound_vertex_buffers[i] = s_metal_vertex_binding{};
        m->bound_index_buffer = 0;
        m->bound_index_offset = 0u;
        m->bound_index_type = k_gpu_index_uint16;
        m->has_xenos_memory = false;
        m->render_bindings_dirty = false;
        m->compute_bindings_dirty = false;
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
        struct timespec ew_t0, ew_t1;
        clock_gettime(CLOCK_MONOTONIC, &ew_t0);
        end_active_encoder(m);
        m->occlusion_active = 0u;
        m->rendering = 0u;
        m->rendering_width = 0u;
        m->rendering_height = 0u;
        m->rendering_color_count = 0u;
        m->rendering_depth = 0;
        memset(m->rendering_colors, 0, sizeof(m->rendering_colors));

        s_metal_frame &f = m->frames[m->frame_index];
        id<MTLCommandBuffer> cb = m->active_cb;
        m->active_cb = nil;
        f.command_buffer = nil;
        m->recording = 0u;

        if (m->current_drawable != nil && !m->drawable_presented) {
            [cb presentDrawable:m->current_drawable];
            m->drawable_presented = true;
            m->present_pending = true;
            m->current_drawable = nil;
            if (m->swapchain_image != 0) {
                m->swapchain_image->swizzled_view = nil;
                m->swapchain_image->array_view = nil;
                m->swapchain_image->stencil_view = nil;
                m->swapchain_image->sampled_view = nil;
                m->swapchain_image->view = nil;
                m->swapchain_image->texture = nil;
            }
        }

        const uint32_t cb_serial = f.serial;
        dispatch_semaphore_t sem = f.semaphore;
        [cb addCompletedHandler:^(id<MTLCommandBuffer> completed) {
            if (@available(macOS 10.15, *)) {
                const CFTimeInterval gpu_start = completed.GPUStartTime;
                const CFTimeInterval gpu_end = completed.GPUEndTime;
                if (gpu_end > gpu_start && gpu_start > 0.0)
                    m->stats.gpu_frame_ms = (float)((gpu_end - gpu_start) * 1000.0);
            }
            mark_serial_completed(m, cb_serial);
            dispatch_semaphore_signal(sem);
        }];

        if (f.upload_blit_enc != nil) {
            [f.upload_blit_enc endEncoding];
            f.upload_blit_enc = nil;
        }
        id<MTLCommandBuffer> upload_cb = f.upload_cb;
        f.upload_cb = nil;
        if (upload_cb != nil) {
            f.submitted_upload_cb = upload_cb;
            [upload_cb commit];
        } else {
            f.submitted_upload_cb = nil;
        }

        f.submitted_cb = cb;
        [cb commit];
        if (wait != 0u) {
            [cb waitUntilCompleted];
            mark_serial_completed(m, cb_serial);
        }
        if (m->gpu_trace_active) {
            m->gpu_trace_active = false;
            if (@available(macOS 10.15, *)) {
                [[MTLCaptureManager sharedCaptureManager] stopCapture];
                metal_set_toast("Saved .gputrace -> captures/");
            }
        }
        clock_gettime(CLOCK_MONOTONIC, &ew_t1);
        m->perf_end_wait_ms =
            ((double)(ew_t1.tv_sec - ew_t0.tv_sec) * 1000.0) + ((double)(ew_t1.tv_nsec - ew_t0.tv_nsec) * 1e-6);
        if (cb.error != nil) {
            log_text(m, "metal: command buffer execution failed: %s",
                     cb.error.localizedDescription.UTF8String);
            return k_gpu_error;
        }
        if (__atomic_load_n(&m->binary_archive_dirty, __ATOMIC_RELAXED) && !m->binary_archive_path.empty() &&
            getenv("HALO3_ARCHIVE_FRAME_FLUSH") != 0) {
            s_metal_mutex_guard lock(&m->compiler_mutex, m->has_compiler_mutex);
            if (m->binary_archive_dirty) {
                m->binary_archive_quiet_frames++;
                if (m->binary_archive_pending_adds >= k_binary_archive_frame_flush_adds ||
                    m->binary_archive_quiet_frames >= k_binary_archive_quiet_frames) {
                    persist_binary_archive_locked(m);
                }
            }
        }
        {
            const char *perf_env = getenv("HALO3_PERF_TELEMETRY");
            if (perf_env == 0 || perf_env[0] != '0') {
                static struct {
                    bool init;
                    uint64_t start_ns;
                    uint64_t prev_frame_ns;
                    uint64_t win_start_ns;
                    double prev_cpu_sec;
                    uint32_t prev_pso;
                    uint32_t frame_num;
                    uint32_t win_hitches;
                    uint32_t total_hitches;
                    FILE *fp;
                    FILE *hitch_fp;
                    std::vector<double> win_ms;
                } s_perf = {};

                struct timespec ts;
                clock_gettime(CLOCK_MONOTONIC, &ts);
                const uint64_t now_ns = (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;

                auto get_cpu_sec = []() -> double {
                    struct rusage ru;
                    if (getrusage(RUSAGE_SELF, &ru) != 0)
                        return 0.0;
                    return (double)ru.ru_utime.tv_sec + (double)ru.ru_utime.tv_usec * 1e-6 +
                           (double)ru.ru_stime.tv_sec + (double)ru.ru_stime.tv_usec * 1e-6;
                };
                auto get_rss_mb = []() -> uint32_t {
                    mach_task_basic_info_data_t info;
                    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
                    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) == KERN_SUCCESS)
                        return (uint32_t)(info.resident_size / (1024ull * 1024ull));
                    return 0u;
                };

                if (!s_perf.init) {
                    s_perf.init = true;
                    s_perf.start_ns = now_ns;
                    s_perf.prev_frame_ns = now_ns;
                    s_perf.win_start_ns = now_ns;
                    s_perf.prev_cpu_sec = get_cpu_sec();
                    s_perf.prev_pso = __atomic_load_n(&m->pipelines_created, __ATOMIC_RELAXED);
                    s_perf.win_ms.reserve(256u);

                    const char *custom_log = getenv("HALO3_PERF_LOG");
                    char path_buf[1024] = {};
                    if (custom_log != 0 && custom_log[0] != '\0') {
                        snprintf(path_buf, sizeof(path_buf), "%s", custom_log);
                    } else if (const char *home = getenv("HOME")) {
                        snprintf(path_buf, sizeof(path_buf),
                                 "%s/Library/Application Support/halo3/perf_latest.tsv", home);
                    }
                    if (path_buf[0] != '\0') {
                        s_perf.fp = fopen(path_buf, "w");
                        if (s_perf.fp != 0) {
                            fprintf(s_perf.fp,
                                    "sec\tfps\tavg_ms\tp99_ms\tworst_ms\tgpu_ms\tcpu_pct\trss_mb\tvram_mb\tpso_delta\tpso_total\thitches\n");
                            fflush(s_perf.fp);
                        }
                        if (custom_log == 0 || custom_log[0] == '\0') {
                            if (const char *home = getenv("HOME")) {
                                char hitch_path[1024] = {};
                                snprintf(hitch_path, sizeof(hitch_path),
                                         "%s/Library/Application Support/halo3/perf_hitches.log", home);
                                s_perf.hitch_fp = fopen(hitch_path, "w");
                            }
                        }
                    }
                } else {
                    s_perf.frame_num++;
                    const double frame_ms = (double)(now_ns - s_perf.prev_frame_ns) * 1e-6;
                    s_perf.prev_frame_ns = now_ns;
                    if (s_perf.win_ms.size() < 2048u)
                        s_perf.win_ms.push_back(frame_ms);

                    const uint32_t cur_pso = __atomic_load_n(&m->pipelines_created, __ATOMIC_RELAXED);
                    if (frame_ms >= 100.0) {
                        s_perf.win_hitches++;
                        s_perf.total_hitches++;
                        const uint32_t vram_mb =
                            (uint32_t)([m->device currentAllocatedSize] / (1024ull * 1024ull));
                        const uint32_t rss_mb = get_rss_mb();
                        fprintf(stderr,
                                "[perf-hitch] frame=%u wall=%.1fms gpu=%.1fms beg_wait=%.1fms acq=%.1fms end=%.1fms pso_total=%u rss=%uMB vram=%uMB\n",
                                s_perf.frame_num, frame_ms, (double)m->stats.gpu_frame_ms,
                                m->perf_begin_wait_ms, m->perf_acquire_ms, m->perf_end_wait_ms,
                                cur_pso, rss_mb, vram_mb);
                        if (s_perf.hitch_fp != 0) {
                            fprintf(s_perf.hitch_fp,
                                    "[perf-hitch] t=%.2fs frame=%u wall=%.1fms gpu=%.1fms beg_wait=%.1fms acq=%.1fms end=%.1fms pso_total=%u rss=%uMB vram=%uMB\n",
                                    (double)(now_ns - s_perf.start_ns) * 1e-9, s_perf.frame_num, frame_ms,
                                    (double)m->stats.gpu_frame_ms, m->perf_begin_wait_ms, m->perf_acquire_ms,
                                    m->perf_end_wait_ms, cur_pso, rss_mb, vram_mb);
                            fflush(s_perf.hitch_fp);
                        }
                    }

                    const double win_sec = (double)(now_ns - s_perf.win_start_ns) * 1e-9;
                    if (win_sec >= 1.0 && !s_perf.win_ms.empty()) {
                        const double elapsed_sec = (double)(now_ns - s_perf.start_ns) * 1e-9;
                        const size_t n = s_perf.win_ms.size();
                        double sum_ms = 0.0;
                        for (double v : s_perf.win_ms)
                            sum_ms += v;
                        std::sort(s_perf.win_ms.begin(), s_perf.win_ms.end());
                        const double avg_ms = sum_ms / (double)n;
                        const double p99_ms = s_perf.win_ms[(n * 99u) / 100u];
                        const double worst_ms = s_perf.win_ms.back();
                        const double fps = (double)n / win_sec;
                        m->perf_last_fps = fps;
                        const double cur_cpu = get_cpu_sec();
                        const double cpu_pct = ((cur_cpu - s_perf.prev_cpu_sec) / win_sec) * 100.0;
                        const uint32_t rss_mb = get_rss_mb();
                        const uint32_t vram_mb =
                            (uint32_t)([m->device currentAllocatedSize] / (1024ull * 1024ull));
                        const uint32_t pso_delta = cur_pso - s_perf.prev_pso;
                        const double gpu_ms = (double)m->stats.gpu_frame_ms;

                        if (s_perf.fp != 0) {
                            fprintf(s_perf.fp,
                                    "%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f\t%.1f\t%u\t%u\t%u\t%u\t%u\n",
                                    elapsed_sec, fps, avg_ms, p99_ms, worst_ms, gpu_ms, cpu_pct, rss_mb, vram_mb,
                                    pso_delta, cur_pso, s_perf.win_hitches);
                            fflush(s_perf.fp);
                        }
                        if (getenv("HALO3_PERF_QUIET") == 0) {
                            fprintf(stderr,
                                    "[perf] t=%.1fs | %.1f FPS (avg %.1fms p99 %.1fms worst %.1fms) | GPU %.1fms | CPU %.0f%% | RAM %uMB | VRAM %uMB | PSO +%u (%u) | hitches %u\n",
                                    elapsed_sec, fps, avg_ms, p99_ms, worst_ms, gpu_ms, cpu_pct, rss_mb, vram_mb,
                                    pso_delta, cur_pso, s_perf.total_hitches);
                        }
                        if (port_darwin_set_window_title_perf != 0) {
                            char title[192];
                            snprintf(title, sizeof(title),
                                     "Halo 3 | %.1f FPS | GPU %.1fms | CPU %.0f%% | RAM %uMB | VRAM %uMB | Hitches %u",
                                     fps, gpu_ms, cpu_pct, rss_mb, vram_mb, s_perf.total_hitches);
                            port_darwin_set_window_title_perf(title);
                        }
                        s_perf.win_start_ns = now_ns;
                        s_perf.prev_cpu_sec = cur_cpu;
                        s_perf.prev_pso = cur_pso;
                        s_perf.win_hitches = 0u;
                        s_perf.win_ms.clear();
                    }
                }
            }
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
        if (f.submitted_upload_cb != nil) {
            [f.submitted_upload_cb waitUntilCompleted];
            f.submitted_upload_cb = nil;
        }
        if (f.submitted_cb != nil) {
            [f.submitted_cb waitUntilCompleted];
            mark_serial_completed(m, f.serial);
            if (f.submitted_cb.error != nil) {
                log_text(m, "metal: frame slot %u command buffer error: %s",
                         slot, f.submitted_cb.error.localizedDescription.UTF8String);
                return k_gpu_error;
            }
        }
        return k_gpu_ok;
    }
}

// ---- offscreen render targets ----

s_gpu_render_target *op_render_target_create(s_gpu_backend *gpu, uint32_t width, uint32_t height, uint32_t color_format,
                                             uint32_t flags)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || width == 0u || height == 0u)
        return 0;

    uint32_t bw = 1u, bh = 1u, bpb = 0u;
    if (!format_block_info(color_format, &bw, &bh, &bpb))
        return 0;

    s_gpu_image_desc cdesc = {};
    cdesc.view_type = k_gpu_view_2d;
    cdesc.format = color_format;
    cdesc.width = width;
    cdesc.height = height;
    cdesc.depth = 1u;
    cdesc.mip_levels = 1u;
    cdesc.array_layers = 1u;
    cdesc.usage = k_gpu_image_color_attachment | k_gpu_image_sampled | k_gpu_image_transfer_src;
    if ((flags & k_gpu_render_target_storage) != 0u)
        cdesc.usage |= k_gpu_image_storage;

    s_gpu_image *color = op_image_create(gpu, &cdesc);
    if (color == 0)
        return 0;

    s_gpu_image *depth = 0;
    uint32_t depth_fmt = k_gpu_format_undefined;
    if ((flags & k_gpu_render_target_depth) != 0u) {
        depth_fmt = k_gpu_format_d32_sfloat_s8_uint;
        s_gpu_image_desc ddesc = {};
        ddesc.view_type = k_gpu_view_2d;
        ddesc.format = depth_fmt;
        ddesc.width = width;
        ddesc.height = height;
        ddesc.depth = 1u;
        ddesc.mip_levels = 1u;
        ddesc.array_layers = 1u;
        ddesc.usage = k_gpu_image_depth_stencil_attachment | k_gpu_image_transfer_src;
        depth = op_image_create(gpu, &ddesc);
        if (depth == 0) {
            op_image_destroy(gpu, color);
            return 0;
        }
    }

    const uint32_t row_pitch = width * bpb;
    s_gpu_buffer *readback = op_buffer_create(gpu, row_pitch * height, k_gpu_buffer_transfer_dst, k_gpu_memory_readback);
    if (readback == 0) {
        op_image_destroy(gpu, depth);
        op_image_destroy(gpu, color);
        return 0;
    }

    s_gpu_render_target *rt = new (std::nothrow) s_gpu_render_target{};
    if (rt == 0) {
        op_buffer_destroy(gpu, readback);
        op_image_destroy(gpu, depth);
        op_image_destroy(gpu, color);
        return 0;
    }
    rt->color = color;
    rt->depth = depth;
    rt->readback = readback;
    rt->width = width;
    rt->height = height;
    rt->color_format = color_format;
    rt->depth_format = depth_fmt;
    rt->readback_row_pitch = row_pitch;
    return rt;
}

void op_render_target_destroy(s_gpu_backend *gpu, s_gpu_render_target *target)
{
    if (target == 0)
        return;
    op_buffer_destroy(gpu, target->readback);
    op_image_destroy(gpu, target->depth);
    op_image_destroy(gpu, target->color);
    delete target;
}

void op_render_target_get_info(const s_gpu_backend *gpu, const s_gpu_render_target *target,
                               struct s_gpu_render_target_info *out)
{
    (void)gpu;
    if (out == 0)
        return;
    if (target == 0) {
        memset(out, 0, sizeof(*out));
        return;
    }
    out->width = target->width;
    out->height = target->height;
    out->color_format = target->color_format;
    out->depth_format = target->depth_format;
    out->readback_row_pitch = target->readback_row_pitch;
}

s_gpu_image *op_render_target_color_image(s_gpu_backend *gpu, s_gpu_render_target *target)
{
    (void)gpu;
    return target != 0 ? target->color : 0;
}

const void *op_render_target_read(s_gpu_backend *gpu, s_gpu_render_target *target)
{
    (void)gpu;
    return (target != 0 && target->readback != 0) ? target->readback->mapped : 0;
}

// ---- commands ----

void apply_render_dynamic_state(s_metal_state *m)
{
    if (m == 0 || m->render_enc == nil)
        return;
    s_metal_render_enc_cache &c = m->enc_cache;
    if (m->has_viewport) {
        const MTLViewport &vp = m->viewport;
        if (!c.has_viewport || c.viewport.originX != vp.originX || c.viewport.originY != vp.originY ||
            c.viewport.width != vp.width || c.viewport.height != vp.height || c.viewport.znear != vp.znear ||
            c.viewport.zfar != vp.zfar) {
            [m->render_enc setViewport:vp];
            c.viewport = vp;
            c.has_viewport = true;
        }
    }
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
        if (!c.has_scissor || c.scissor.x != sr.x || c.scissor.y != sr.y || c.scissor.width != sr.width ||
            c.scissor.height != sr.height) {
            [m->render_enc setScissorRect:sr];
            c.scissor = sr;
            c.has_scissor = true;
        }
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
        end_render_pass_if_active(m);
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
        s_metal_frame &cur_frame = m->frames[m->frame_index];
        if (cur_frame.visibility_buf != nil)
            rpd.visibilityResultBuffer = cur_frame.visibility_buf;

        const uint32_t flags = clear != 0 ? clear->flags : 0u;
        for (uint32_t i = 0; i < color_count; i++) {
            s_gpu_image *img = (colors != 0) ? colors[i] : 0;
            if (img == 0 || img->texture == nil)
                continue;
            img->used = true;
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
                ca.loadAction = MTLLoadActionClear;
                ca.clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 0.0);
            } else {
                ca.loadAction = MTLLoadActionLoad;
            }
            ca.storeAction = MTLStoreActionStore;
        }

        if (depth != 0 && depth->texture != nil) {
            depth->used = true;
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
        reset_render_enc_cache(m);
        m->rendering = 1u;
        m->rendering_width = width;
        m->rendering_height = height;
        m->rendering_color_count = color_count;
        for (uint32_t i = 0u; i < GPU_MAX_COLOR_ATTACHMENTS; i++)
            m->rendering_colors[i] = (i < color_count && colors != 0) ? colors[i] : 0;
        m->rendering_depth = depth;

        if (m->storage_fence != nil && m->storage_fence_pending) {
            [enc waitForFence:m->storage_fence beforeStages:MTLRenderStageVertex];
            m->storage_fence_pending = false;
        }
        m->render_bda_marked = false;
        m->render_pass_serial++;
        if (m->render_pass_serial == 0u)
            m->render_pass_serial = 1u;

        m->viewport = MTLViewport{ 0.0, 0.0, (double)width, (double)height, 0.0, 1.0 };
        m->has_viewport = true;
        m->scissor = MTLScissorRect{ 0u, 0u, width, height };
        m->has_scissor = true;
        m->render_bindings_dirty = true;
        flush_render_bindings(m);
        occlusion_resume(m);
    }
}

void op_cmd_end_rendering(s_gpu_backend *gpu)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->rendering == 0u)
        return;
    @autoreleasepool {
        end_render_pass_if_active(m);
    }
}

static id<MTLRenderPipelineState> ensure_clear_pipeline(s_metal_state *m, const struct s_gpu_clear *clear,
                                                        bool has_color)
{
    if (m == 0 || m->device == nil || clear == 0)
        return nil;

    const uint32_t color_count =
        m->rendering_color_count <= GPU_MAX_COLOR_ATTACHMENTS ? m->rendering_color_count : GPU_MAX_COLOR_ATTACHMENTS;
    const uint32_t color_mask = has_color ? (clear->color_mask & ((1u << color_count) - 1u)) : 0u;

    MTLPixelFormat color_formats[GPU_MAX_COLOR_ATTACHMENTS] = {};
    for (uint32_t i = 0u; i < color_count; i++) {
        s_gpu_image *img = m->rendering_colors[i];
        color_formats[i] = (img != 0 && img->texture != nil) ? img->pixel_format : MTLPixelFormatInvalid;
    }
    MTLPixelFormat depth_format = MTLPixelFormatInvalid;
    MTLPixelFormat stencil_format = MTLPixelFormatInvalid;
    if (m->rendering_depth != 0 && m->rendering_depth->texture != nil) {
        depth_format = m->rendering_depth->pixel_format;
        if (format_is_depth_stencil(m->rendering_depth->desc.format) ||
            depth_format == MTLPixelFormatDepth24Unorm_Stencil8 ||
            depth_format == MTLPixelFormatDepth32Float_Stencil8) {
            stencil_format = depth_format;
        }
    }

    for (const s_metal_clear_pipeline_entry &entry : m->clear_pipelines) {
        if (entry.color_count == color_count && entry.color_mask == color_mask && entry.has_color == has_color &&
            entry.depth_format == depth_format && entry.stencil_format == stencil_format &&
            memcmp(entry.color_formats, color_formats, sizeof(color_formats)) == 0) {
            return entry.pso;
        }
    }

    if (m->clear_vs == nil || m->clear_fs == nil) {
        static const char k_clear_msl[] =
            "#include <metal_stdlib>\n"
            "using namespace metal;\n"
            "struct VsOut { float4 pos [[position]]; };\n"
            "struct ClearParams { float4 color; float depth; };\n"
            "vertex VsOut clear_vs(uint vid [[vertex_id]], constant ClearParams &p [[buffer(0)]]) {\n"
            "    float2 pos = float2((vid == 1) ? 3.0 : -1.0, (vid == 2) ? 3.0 : -1.0);\n"
            "    VsOut o;\n"
            "    o.pos = float4(pos, p.depth, 1.0);\n"
            "    return o;\n"
            "}\n"
            "struct FsOut {\n"
            "    float4 c0 [[color(0)]];\n"
            "    float4 c1 [[color(1)]];\n"
            "    float4 c2 [[color(2)]];\n"
            "    float4 c3 [[color(3)]];\n"
            "};\n"
            "fragment FsOut clear_fs(constant ClearParams &p [[buffer(0)]]) {\n"
            "    FsOut o;\n"
            "    o.c0 = p.color;\n"
            "    o.c1 = p.color;\n"
            "    o.c2 = p.color;\n"
            "    o.c3 = p.color;\n"
            "    return o;\n"
            "}\n";
        s_metal_shader *sh = compile_msl_shader(m, k_clear_msl, sizeof(k_clear_msl) - 1u, "clear_vs");
        if (sh == 0)
            return nil;
        m->clear_vs = resolve_shader_function(m, sh, "clear_vs");
        m->clear_fs = resolve_shader_function(m, sh, "clear_fs");
        delete sh;
        if (m->clear_vs == nil || m->clear_fs == nil)
            return nil;
    }

    MTLRenderPipelineDescriptor *rpd = [[MTLRenderPipelineDescriptor alloc] init];
    rpd.vertexFunction = m->clear_vs;
    rpd.fragmentFunction = has_color ? m->clear_fs : nil;
    for (uint32_t i = 0u; i < color_count; i++) {
        rpd.colorAttachments[i].pixelFormat = color_formats[i];
        rpd.colorAttachments[i].writeMask =
            (color_formats[i] != MTLPixelFormatInvalid && (color_mask & (1u << i)) != 0u)
                ? MTLColorWriteMaskAll
                : MTLColorWriteMaskNone;
    }
    rpd.depthAttachmentPixelFormat = depth_format;
    rpd.stencilAttachmentPixelFormat = stencil_format;

    NSError *err = nil;
    id<MTLRenderPipelineState> pso = create_render_pso_locked(m, rpd, &err);
    if (pso == nil) {
        log_text(m, "metal: clear render pipeline failed: %s",
                 err != nil ? err.localizedDescription.UTF8String : "unknown error");
        return nil;
    }

    s_metal_clear_pipeline_entry entry = {};
    entry.color_count = color_count;
    entry.color_mask = color_mask;
    memcpy(entry.color_formats, color_formats, sizeof(color_formats));
    entry.depth_format = depth_format;
    entry.stencil_format = stencil_format;
    entry.has_color = has_color;
    entry.pso = pso;
    m->clear_pipelines.push_back(entry);
    return pso;
}

void op_cmd_clear_attachments(s_gpu_backend *gpu, const struct s_gpu_clear *clear, const int32_t *rects,
                              uint32_t rect_count)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->recording == 0u || m->rendering == 0u || m->render_enc == nil || clear == 0)
        return;
    if (m->rendering_width == 0u || m->rendering_height == 0u)
        return;

    const bool clear_color = (clear->flags & k_gpu_clear_color) != 0u && clear->color_mask != 0u;
    const bool clear_depth = (clear->flags & k_gpu_clear_depth) != 0u && m->rendering_depth != 0;
    const bool clear_stencil = (clear->flags & k_gpu_clear_stencil) != 0u && m->rendering_depth != 0;
    if (!clear_color && !clear_depth && !clear_stencil)
        return;

    @autoreleasepool {
        id<MTLRenderPipelineState> pso = ensure_clear_pipeline(m, clear, clear_color);
        if (pso == nil)
            return;

        s_gpu_graphics_state ds_st = {};
        if (clear_depth) {
            ds_st.depth_test = 1u;
            ds_st.depth_write = 1u;
            ds_st.depth_compare = k_gpu_compare_always;
        }
        if (clear_stencil) {
            ds_st.stencil_test = 1u;
            const s_gpu_stencil_face replace_face = {
                k_gpu_stencil_replace, k_gpu_stencil_replace, k_gpu_stencil_replace,
                k_gpu_compare_always, 0xFFu, 0xFFu, 0u
            };
            ds_st.stencil_front = replace_face;
            ds_st.stencil_back = replace_face;
        }
        id<MTLDepthStencilState> ds_state = get_depth_stencil_state(m, ds_st);

        occlusion_suspend(m);

        id<MTLRenderCommandEncoder> enc = m->render_enc;
        [enc setRenderPipelineState:pso];
        if (ds_state != nil)
            [enc setDepthStencilState:ds_state];
        if (clear_stencil)
            [enc setStencilReferenceValue:clear->stencil];
        [enc setCullMode:MTLCullModeNone];
        [enc setFrontFacingWinding:MTLWindingCounterClockwise];
        [enc setDepthBias:0.0f slopeScale:0.0f clamp:0.0f];
        [enc setViewport:MTLViewport{ 0.0, 0.0, (double)m->rendering_width, (double)m->rendering_height, 0.0, 1.0 }];

        struct {
            float color[4];
            float depth;
            float pad[3];
        } params = {
            { clear->color[0], clear->color[1], clear->color[2], clear->color[3] },
            clear->depth,
            { 0.0f, 0.0f, 0.0f }
        };
        [enc setVertexBytes:&params length:sizeof(params) atIndex:0];
        if (clear_color)
            [enc setFragmentBytes:&params length:sizeof(params) atIndex:0];

        const int32_t w = (int32_t)m->rendering_width;
        const int32_t h = (int32_t)m->rendering_height;
        if (rect_count == 0u || rects == 0) {
            [enc setScissorRect:MTLScissorRect{ 0u, 0u, m->rendering_width, m->rendering_height }];
            [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        } else {
            for (uint32_t i = 0u; i < rect_count; i++) {
                int32_t x0 = rects[i * 4u + 0u];
                int32_t y0 = rects[i * 4u + 1u];
                int32_t x1 = rects[i * 4u + 2u];
                int32_t y1 = rects[i * 4u + 3u];
                if (x0 < 0) x0 = 0;
                if (y0 < 0) y0 = 0;
                if (x1 > w) x1 = w;
                if (y1 > h) y1 = h;
                if (x1 > x0 && y1 > y0) {
                    [enc setScissorRect:MTLScissorRect{
                        (NSUInteger)x0, (NSUInteger)y0, (NSUInteger)(x1 - x0), (NSUInteger)(y1 - y0)
                    }];
                    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                }
            }
        }

        reset_render_enc_cache(m);
        occlusion_resume(m);
        m->render_bindings_dirty = true;
        flush_render_bindings(m);
    }
}

bool ensure_blit_pipeline(s_metal_state *m, MTLPixelFormat dst_format)
{
    if (m->blit_pso != nil && m->blit_pso_format == dst_format)
        return true;
    if (m->blit_vs == nil || m->blit_fs == nil) {
        static const char k_blit_msl[] =
            "#include <metal_stdlib>\n"
            "using namespace metal;\n"
            "struct VsOut { float4 pos [[position]]; float2 uv; };\n"
            "struct BlitParams { float4 uv_rect; };\n"
            "vertex VsOut blit_vs(uint vid [[vertex_id]], constant BlitParams &p [[buffer(0)]]) {\n"
            "    float2 pos = float2((vid == 1) ? 3.0 : -1.0, (vid == 2) ? 3.0 : -1.0);\n"
            "    float2 t = float2((vid == 1) ? 2.0 : 0.0, (vid == 2) ? 0.0 : 1.0);\n"
            "    if (vid == 2) t = float2(0.0, -1.0);\n"
            "    VsOut o;\n"
            "    o.pos = float4(pos, 0.0, 1.0);\n"
            "    o.uv = p.uv_rect.xy + t * p.uv_rect.zw;\n"
            "    return o;\n"
            "}\n"
            "fragment float4 blit_fs(VsOut in [[stage_in]], texture2d<float> tex [[texture(0)]],\n"
            "                        sampler smp [[sampler(0)]]) {\n"
            "    float2 inv_sz = 1.0 / float2(max(tex.get_width(), 1u), max(tex.get_height(), 1u));\n"
            "    float3 c = tex.sample(smp, in.uv).rgb;\n"
            "    float3 n = tex.sample(smp, in.uv + float2(0.0, -inv_sz.y)).rgb;\n"
            "    float3 s = tex.sample(smp, in.uv + float2(0.0,  inv_sz.y)).rgb;\n"
            "    float3 w = tex.sample(smp, in.uv + float2(-inv_sz.x, 0.0)).rgb;\n"
            "    float3 e = tex.sample(smp, in.uv + float2( inv_sz.x, 0.0)).rgb;\n"
            "    float3 mn = min(c, min(min(n, s), min(w, e)));\n"
            "    float3 mx = max(c, max(max(n, s), max(w, e)));\n"
            "    float3 amp = clamp(min(mn, 1.0 - mx) / max(mx, float3(1e-4)), 0.0, 1.0);\n"
            "    float3 w_cas = sqrt(amp) * -0.14;\n"
            "    float3 out_c = clamp((c + (n + s + w + e) * w_cas) / (1.0 + 4.0 * w_cas), 0.0, 1.0);\n"
            "    return float4(out_c, 1.0);\n"
            "}\n";
        s_metal_shader *sh = compile_msl_shader(m, k_blit_msl, sizeof(k_blit_msl) - 1u, "blit_vs");
        if (sh == 0)
            return false;
        m->blit_vs = resolve_shader_function(m, sh, "blit_vs");
        m->blit_fs = resolve_shader_function(m, sh, "blit_fs");
        delete sh;
        if (m->blit_vs == nil || m->blit_fs == nil)
            return false;
    }
    if (m->blit_sampler == nil) {
        MTLSamplerDescriptor *sd = [[MTLSamplerDescriptor alloc] init];
        sd.minFilter = MTLSamplerMinMagFilterLinear;
        sd.magFilter = MTLSamplerMinMagFilterLinear;
        sd.sAddressMode = MTLSamplerAddressModeClampToEdge;
        sd.tAddressMode = MTLSamplerAddressModeClampToEdge;
        m->blit_sampler = [m->device newSamplerStateWithDescriptor:sd];
        if (m->blit_sampler == nil)
            return false;
    }
    MTLRenderPipelineDescriptor *rpd = [[MTLRenderPipelineDescriptor alloc] init];
    rpd.vertexFunction = m->blit_vs;
    rpd.fragmentFunction = m->blit_fs;
    rpd.colorAttachments[0].pixelFormat = dst_format;
    NSError *err = nil;
    m->blit_pso = create_render_pso_locked(m, rpd, &err);
    if (m->blit_pso == nil) {
        log_text(m, "metal: blit render pipeline failed: %s",
                 err != nil ? err.localizedDescription.UTF8String : "unknown error");
        return false;
    }
    m->blit_pso_format = dst_format;
    return true;
}

void op_cmd_copy_image(s_gpu_backend *gpu, s_gpu_image *source, int32_t source_x, int32_t source_y, uint32_t width,
                       uint32_t height, s_gpu_image *destination, uint32_t destination_level,
                       uint32_t destination_layer, int32_t destination_x, int32_t destination_y,
                       uint32_t destination_width, uint32_t destination_height)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || source == 0 || destination == 0 || source->texture == nil || destination->texture == nil)
        return;
    source->used = true;
    destination->used = true;
    if (width == 0u || height == 0u)
        return;

    const uint32_t dst_w = destination_width != 0u ? destination_width : width;
    const uint32_t dst_h = destination_height != 0u ? destination_height : height;
    const uint32_t dst_mip_w = (destination->desc.width >> destination_level) != 0u
                                   ? (destination->desc.width >> destination_level) : 1u;
    const uint32_t dst_mip_h = (destination->desc.height >> destination_level) != 0u
                                   ? (destination->desc.height >> destination_level) : 1u;

    const bool exact_copy = source->pixel_format == destination->pixel_format && dst_w == width && dst_h == height &&
                            source_x >= 0 && source_y >= 0 && destination_x >= 0 && destination_y >= 0 &&
                            (uint64_t)source_x + width <= source->desc.width &&
                            (uint64_t)source_y + height <= source->desc.height &&
                            (uint64_t)destination_x + dst_w <= dst_mip_w &&
                            (uint64_t)destination_y + dst_h <= dst_mip_h;

    @autoreleasepool {
        if (exact_copy) {
            id<MTLBlitCommandEncoder> blit = ensure_blit_encoder(m, "cmd_copy_image");
            if (blit == nil)
                return;
            [blit copyFromTexture:source->texture
                      sourceSlice:0
                      sourceLevel:0
                     sourceOrigin:MTLOriginMake((NSUInteger)source_x, (NSUInteger)source_y, 0)
                       sourceSize:MTLSizeMake(width, height, 1)
                        toTexture:destination->texture
                 destinationSlice:destination_layer
                 destinationLevel:destination_level
                destinationOrigin:MTLOriginMake((NSUInteger)destination_x, (NSUInteger)destination_y, 0)];
            return;
        }

        if (m->recording == 0 || m->active_cb == nil) {
            log_text(m, "metal: scaled cmd_copy_image called outside frame_begin / frame_end");
            return;
        }
        end_render_pass_if_active(m);
        end_active_encoder(m);
        if (!ensure_blit_pipeline(m, destination->pixel_format))
            return;

        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = destination->texture;
        rpd.colorAttachments[0].level = destination_level;
        rpd.colorAttachments[0].slice = destination_layer;
        const bool full_dst = destination_x == 0 && destination_y == 0 && dst_w == dst_mip_w && dst_h == dst_mip_h;
        rpd.colorAttachments[0].loadAction = full_dst ? MTLLoadActionDontCare : MTLLoadActionLoad;
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;

        id<MTLRenderCommandEncoder> enc = [m->active_cb renderCommandEncoderWithDescriptor:rpd];
        if (enc == nil)
            return;
        [enc setRenderPipelineState:m->blit_pso];
        [enc setViewport:MTLViewport{ (double)destination_x, (double)destination_y, (double)dst_w, (double)dst_h, 0.0,
                                      1.0 }];
        const float uv[4] = {
            (float)source_x / (float)source->desc.width,
            (float)source_y / (float)source->desc.height,
            (float)width / (float)source->desc.width,
            (float)height / (float)source->desc.height,
        };
        [enc setVertexBytes:uv length:sizeof(uv) atIndex:0];
        [enc setFragmentTexture:(source->sampled_view != nil ? source->sampled_view : source->texture) atIndex:0];
        [enc setFragmentSamplerState:m->blit_sampler atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc endEncoding];
    }
}

void op_cmd_copy_depth(s_gpu_backend *gpu, s_gpu_image *source, int32_t source_x, int32_t source_y, uint32_t width,
                       uint32_t height, s_gpu_image *destination, int32_t destination_x, int32_t destination_y)
{
    op_cmd_copy_image(gpu, source, source_x, source_y, width, height, destination, 0u, 0u, destination_x,
                      destination_y, width, height);
}

void op_cmd_copy_rects(s_gpu_backend *gpu, s_gpu_image *source, s_gpu_image *destination,
                       const struct s_gpu_copy_rect *rects, uint32_t count)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || source == 0 || destination == 0 || rects == 0 || count == 0u)
        return;
    source->used = true;
    destination->used = true;
    @autoreleasepool {
        id<MTLBlitCommandEncoder> blit = ensure_blit_encoder(m, "cmd_copy_rects");
        if (blit == nil)
            return;
        for (uint32_t i = 0u; i < count; i++) {
            const s_gpu_copy_rect &r = rects[i];
            if (r.width == 0u || r.height == 0u)
                continue;
            [blit copyFromTexture:source->texture
                      sourceSlice:0
                      sourceLevel:0
                     sourceOrigin:MTLOriginMake((NSUInteger)r.source_x, (NSUInteger)r.source_y, 0)
                       sourceSize:MTLSizeMake(r.width, r.height, 1)
                        toTexture:destination->texture
                 destinationSlice:0
                 destinationLevel:0
                destinationOrigin:MTLOriginMake((NSUInteger)r.destination_x, (NSUInteger)r.destination_y, 0)];
        }
    }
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
    if (m->encoder_kind == k_encoder_render && m->render_enc != nil) {
        if (!m->enc_cache.has_viewport || m->enc_cache.viewport.originX != m->viewport.originX ||
            m->enc_cache.viewport.originY != m->viewport.originY || m->enc_cache.viewport.width != m->viewport.width ||
            m->enc_cache.viewport.height != m->viewport.height || m->enc_cache.viewport.znear != m->viewport.znear ||
            m->enc_cache.viewport.zfar != m->viewport.zfar) {
            [m->render_enc setViewport:m->viewport];
            m->enc_cache.viewport = m->viewport;
            m->enc_cache.has_viewport = true;
        }
    }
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
    if (m->encoder_kind == k_encoder_render && m->render_enc != nil) {
        if (!m->enc_cache.has_scissor || m->enc_cache.scissor.x != m->scissor.x ||
            m->enc_cache.scissor.y != m->scissor.y || m->enc_cache.scissor.width != m->scissor.width ||
            m->enc_cache.scissor.height != m->scissor.height) {
            [m->render_enc setScissorRect:m->scissor];
            m->enc_cache.scissor = m->scissor;
            m->enc_cache.has_scissor = true;
        }
    }
}

void op_cmd_bind_pipeline(s_gpu_backend *gpu, const s_gpu_pipeline *pipeline, const struct s_gpu_graphics_state *state)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || pipeline == 0)
        return;

    if (pipeline->is_compute) {
        const bool same_pipe = (m->bound_compute_pipeline == pipeline);
        if (same_pipe && m->encoder_kind == k_encoder_compute && !m->compute_bindings_dirty) {
            m->stats.pipelines_skipped++;
            return;
        }
        const s_gpu_pipeline *prev_pipe = m->bound_compute_pipeline;
        m->bound_compute_pipeline = pipeline;
        m->stats.pipelines++;
        if (m->encoder_kind == k_encoder_compute && m->compute_enc != nil && pipeline->compute_pso != nil) {
            [m->compute_enc setComputePipelineState:pipeline->compute_pso];
            if (!same_pipe && (pipeline->has_cs_bindings || (prev_pipe != 0 && prev_pipe->has_cs_bindings)))
                m->compute_bindings_dirty = true;
        } else {
            m->compute_bindings_dirty = true;
        }
        return;
    }

    const bool same_pipe = (m->bound_graphics_pipeline == pipeline);
    const bool same_state = (state == 0 && !m->has_bound_graphics_state) ||
                            (state != 0 && m->has_bound_graphics_state &&
                             memcmp(state, &m->bound_graphics_state, sizeof(*state)) == 0);
    if (same_pipe && same_state && m->encoder_kind == k_encoder_render && !m->render_bindings_dirty) {
        m->stats.pipelines_skipped++;
        return;
    }

    const s_gpu_pipeline *prev_pipe = m->bound_graphics_pipeline;
    m->bound_graphics_pipeline = pipeline;
    if (state != 0) {
        m->bound_graphics_state = *state;
        m->has_bound_graphics_state = true;
        m->stats.dynamic_states++;
    } else {
        m->has_bound_graphics_state = false;
    }
    m->stats.pipelines++;

    if (m->encoder_kind == k_encoder_render && m->render_enc != nil && pipeline->render_pso != nil) {
        @autoreleasepool {
            if (m->enc_cache.pso != pipeline->render_pso) {
                [m->render_enc setRenderPipelineState:pipeline->render_pso];
                m->enc_cache.pso = pipeline->render_pso;
            }
            const s_gpu_graphics_state &eff = state != 0 ? *state : pipeline->state;
            id<MTLDepthStencilState> ds =
                state != 0 ? get_depth_stencil_state(m, eff) : pipeline->depth_stencil_state;
            apply_render_graphics_state(m, eff, ds);
            if (!same_pipe && (pipeline->has_vs_bindings || pipeline->has_fs_bindings ||
                               (prev_pipe != 0 && (prev_pipe->has_vs_bindings || prev_pipe->has_fs_bindings)))) {
                m->render_bindings_dirty = true;
            }
        }
    } else {
        m->render_bindings_dirty = true;
    }
}

void op_cmd_bind_group(s_gpu_backend *gpu, const s_gpu_pipeline *pipeline, uint32_t set, gpu_bind_group group,
                       uint32_t offset_count, const uint32_t *offsets)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || set >= 4u)
        return;

    s_metal_bind_group *bg = (s_metal_bind_group *)group;
    const uint32_t clamped_count = offset_count <= GPU_MAX_DYNAMIC_OFFSETS ? offset_count : GPU_MAX_DYNAMIC_OFFSETS;
    const bool is_compute = (pipeline != 0) ? pipeline->is_compute : (m->encoder_kind == k_encoder_compute);
    const s_gpu_pipeline *bound_pipe = is_compute ? m->bound_compute_pipeline : m->bound_graphics_pipeline;
    const s_gpu_pipeline *eff_pipe = pipeline != 0 ? pipeline : bound_pipe;

    bool same = (m->bound_groups[set] == bg && m->bound_dynamic_offset_counts[set] == clamped_count);
    if (same && clamped_count > 0u && offsets != 0)
        same = (memcmp(m->bound_dynamic_offsets[set], offsets, clamped_count * sizeof(uint32_t)) == 0);

    const bool active_enc = is_compute ? (m->encoder_kind == k_encoder_compute && m->compute_enc != nil)
                                       : (m->encoder_kind == k_encoder_render && m->render_enc != nil);
    if (same && active_enc && (pipeline == 0 || pipeline == bound_pipe) &&
        !(is_compute ? m->compute_bindings_dirty : m->render_bindings_dirty)) {
        m->stats.sets_skipped++;
        return;
    }

    m->bound_groups[set] = bg;
    m->bound_dynamic_offset_counts[set] = clamped_count;
    if (clamped_count > 0u && offsets != 0)
        memcpy(m->bound_dynamic_offsets[set], offsets, clamped_count * sizeof(uint32_t));
    m->stats.sets++;

    if (is_compute) {
        if (m->encoder_kind == k_encoder_compute && m->compute_enc != nil)
            apply_bind_group_compute(m->compute_enc, eff_pipe, set, bg, clamped_count, offsets);
        else
            m->compute_bindings_dirty = true;
    } else {
        if (m->encoder_kind == k_encoder_render && m->render_enc != nil)
            apply_bind_group_render(m, m->render_enc, eff_pipe, set, bg, clamped_count, offsets);
        else
            m->render_bindings_dirty = true;
    }
}

void op_cmd_bind_group_pair(s_gpu_backend *gpu, const s_gpu_pipeline *pipeline, gpu_bind_group group0,
                            uint32_t offset_count0, const uint32_t *offsets0, gpu_bind_group group1)
{
    op_cmd_bind_group(gpu, pipeline, 0u, group0, offset_count0, offsets0);
    op_cmd_bind_group(gpu, pipeline, 1u, group1, 0u, 0);
}

void op_cmd_bind_vertex_buffer(s_gpu_backend *gpu, uint32_t binding, const s_gpu_buffer *buffer, uint32_t offset,
                               uint32_t stride)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || binding >= 16u)
        return;
    id<MTLBuffer> mtl_buf = buffer != 0 ? buffer->buffer : nil;
    m->bound_vertex_buffers[binding] = s_metal_vertex_binding{ mtl_buf, offset, stride };
    if (m->encoder_kind == k_encoder_render && m->render_enc != nil)
        enc_set_vs_buffer(m, m->render_enc, mtl_buf, offset, binding);
    else
        m->render_bindings_dirty = true;
}

void op_cmd_bind_index_buffer(s_gpu_backend *gpu, const s_gpu_buffer *buffer, uint32_t offset, uint32_t index_type)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0)
        return;
    if (m->bound_index_buffer == buffer && m->bound_index_offset == offset && m->bound_index_type == index_type) {
        m->stats.index_buffers_skipped++;
        return;
    }
    m->bound_index_buffer = buffer;
    m->bound_index_offset = offset;
    m->bound_index_type = index_type;
    m->stats.index_buffers++;
}

void op_cmd_xenos_bind_memory(s_gpu_backend *gpu, const s_gpu_pipeline *pipeline, s_gpu_buffer *const *streams,
                              s_gpu_buffer *const *exports)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0)
        return;
    const bool is_compute = pipeline != 0 && pipeline->is_compute;
    if (m->has_bda) {
        m->has_xenos_memory = true;
        for (uint32_t s = 0u; s < GPU_XENOS_STREAM_VIEWS; s++)
            m->xenos_stream_bufs[s] = streams != 0 ? streams[s] : 0;
        if (is_compute) {
            if (m->encoder_kind == k_encoder_compute && m->compute_enc != nil) {
                if (m->compute_pass_serial == 0u)
                    m->compute_pass_serial = 1u;
                for (uint32_t s = 0u; s < GPU_XENOS_STREAM_VIEWS; s++) {
                    s_gpu_buffer *b = m->xenos_stream_bufs[s];
                    if (b != 0 && b->buffer != nil && b->resident_compute_serial != m->compute_pass_serial) {
                        b->resident_compute_serial = m->compute_pass_serial;
                        [m->compute_enc useResource:b->buffer usage:MTLResourceUsageRead];
                    }
                }
            } else {
                m->compute_bindings_dirty = true;
            }
        } else if (m->encoder_kind == k_encoder_render && m->render_enc != nil) {
            if (m->render_pass_serial == 0u)
                m->render_pass_serial = 1u;
            for (uint32_t s = 0u; s < GPU_XENOS_STREAM_VIEWS; s++) {
                s_gpu_buffer *b = m->xenos_stream_bufs[s];
                if (b != 0 && b->buffer != nil && b->resident_render_serial != m->render_pass_serial) {
                    b->resident_render_serial = m->render_pass_serial;
                    [m->render_enc useResource:b->buffer
                                         usage:MTLResourceUsageRead
                                        stages:(MTLRenderStageVertex | MTLRenderStageFragment)];
                }
            }
        }
        return;
    }

    for (uint32_t s = 0u; s < GPU_XENOS_STREAM_VIEWS; s++) {
        m->xenos_stream_bufs[s] = streams != 0 ? streams[s] : 0;
        m->xenos_streams[s] = (streams != 0 && streams[s] != 0) ? streams[s]->buffer : nil;
    }
    for (uint32_t e = 0u; e < GPU_XENOS_EXPORT_VIEWS; e++)
        m->xenos_exports[e] = (exports != 0 && exports[e] != 0) ? exports[e]->buffer : nil;
    m->has_xenos_memory = true;

    if (is_compute) {
        if (m->encoder_kind == k_encoder_compute && m->compute_enc != nil)
            apply_xenos_memory_compute(m);
        else
            m->compute_bindings_dirty = true;
    } else {
        if (m->encoder_kind == k_encoder_render && m->render_enc != nil)
            apply_xenos_memory_render(m);
        else
            m->render_bindings_dirty = true;
    }
}

void op_cmd_draw(s_gpu_backend *gpu, uint32_t vertex_count, uint32_t instance_count, uint32_t first_vertex,
                 uint32_t first_instance)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->rendering == 0u || m->render_enc == nil || m->bound_graphics_pipeline == 0)
        return;
    if (vertex_count == 0u || instance_count == 0u)
        return;

    if (!m->render_bda_marked) {
        mark_live_buffers_resident_render(m, m->render_enc);
        m->render_bda_marked = true;
    }
    flush_render_bindings(m);

    MTLPrimitiveType prim = MTLPrimitiveTypeTriangle;
    if (!mtl_primitive_type(m->bound_graphics_pipeline->state.topology, &prim)) {
        log_text(m, "metal: unsupported draw topology %u", m->bound_graphics_pipeline->state.topology);
        return;
    }
    [m->render_enc drawPrimitives:prim
                      vertexStart:first_vertex
                      vertexCount:vertex_count
                    instanceCount:instance_count
                     baseInstance:first_instance];
    if (m->profile_gpu_frame != 0u)
        m->profile_pass_draws++;
}

bool reopen_render_pass(s_metal_state *m)
{
    if (m == 0 || m->recording == 0 || m->active_cb == nil || m->rendering == 0u ||
        m->rendering_width == 0u || m->rendering_height == 0u) {
        return false;
    }

    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
    rpd.renderTargetWidth = m->rendering_width;
    rpd.renderTargetHeight = m->rendering_height;
    s_metal_frame &cur_frame = m->frames[m->frame_index];
    if (cur_frame.visibility_buf != nil)
        rpd.visibilityResultBuffer = cur_frame.visibility_buf;

    const uint32_t color_count =
        m->rendering_color_count <= GPU_MAX_COLOR_ATTACHMENTS ? m->rendering_color_count : GPU_MAX_COLOR_ATTACHMENTS;
    for (uint32_t i = 0u; i < color_count; i++) {
        s_gpu_image *img = m->rendering_colors[i];
        if (img == 0 || img->texture == nil)
            continue;
        MTLRenderPassColorAttachmentDescriptor *ca = rpd.colorAttachments[i];
        ca.texture = img->texture;
        ca.level = 0;
        ca.slice = 0;
        ca.loadAction = MTLLoadActionLoad;
        ca.storeAction = MTLStoreActionStore;
    }

    if (m->rendering_depth != 0 && m->rendering_depth->texture != nil) {
        s_gpu_image *depth = m->rendering_depth;
        MTLRenderPassDepthAttachmentDescriptor *da = rpd.depthAttachment;
        da.texture = depth->texture;
        da.level = 0;
        da.slice = 0;
        da.loadAction = MTLLoadActionLoad;
        da.storeAction = MTLStoreActionStore;

        if (format_is_depth_stencil(depth->desc.format) ||
            depth->pixel_format == MTLPixelFormatDepth24Unorm_Stencil8 ||
            depth->pixel_format == MTLPixelFormatDepth32Float_Stencil8) {
            MTLRenderPassStencilAttachmentDescriptor *sa = rpd.stencilAttachment;
            sa.texture = depth->texture;
            sa.level = 0;
            sa.slice = 0;
            sa.loadAction = MTLLoadActionLoad;
            sa.storeAction = MTLStoreActionStore;
        }
    }

    id<MTLRenderCommandEncoder> enc = [m->active_cb renderCommandEncoderWithDescriptor:rpd];
    if (enc == nil) {
        log_text(m, "metal: reopen renderCommandEncoderWithDescriptor failed");
        m->rendering = 0u;
        m->rendering_width = 0u;
        m->rendering_height = 0u;
        m->rendering_color_count = 0u;
        m->rendering_depth = 0;
        memset(m->rendering_colors, 0, sizeof(m->rendering_colors));
        return false;
    }

    m->render_enc = enc;
    m->encoder_kind = k_encoder_render;
    reset_render_enc_cache(m);
    if (m->storage_fence != nil && m->storage_fence_pending) {
        [enc waitForFence:m->storage_fence beforeStages:MTLRenderStageVertex];
        m->storage_fence_pending = false;
    }
    m->render_bda_marked = false;
    m->render_pass_serial++;
    if (m->render_pass_serial == 0u)
        m->render_pass_serial = 1u;
    m->render_bindings_dirty = true;
    flush_render_bindings(m);
    occlusion_resume(m);
    return true;
}

id<MTLComputePipelineState> ensure_water_tess_pso(s_metal_state *m)
{
    if (m == 0 || m->device == nil)
        return nil;
    if (m->water_tess_pso != nil)
        return m->water_tess_pso;
    s_metal_mutex_guard lock(&m->compiler_mutex, m->has_compiler_mutex);
    if (m->water_tess_pso == nil && !m->water_tess_pso_attempted) {
        m->water_tess_pso_attempted = true;
        NSError *err = nil;
        m->water_tess_pso = metal_water_tess_compile_kernel(m->device, &err);
        if (m->water_tess_pso == nil) {
            log_text(m, "metal: water_tess_factors kernel compile failed: %s",
                     err != nil ? err.localizedDescription.UTF8String : "unknown error");
        }
    }
    return m->water_tess_pso;
}

void read_water_tess_system_params(const s_metal_state *m, float *out_min_factor, float *out_max_factor,
                                   uint32_t *out_endian_mode)
{
    *out_min_factor = 1.0f;
    *out_max_factor = (float)METAL_WATER_TESS_MAX_FACTOR;
    *out_endian_mode = k_metal_water_tess_endian_none;
    if (m == 0 || m->bound_groups[0] == 0)
        return;
    const s_metal_bind_group *bg0 = m->bound_groups[0];
    uint32_t dyn_idx = 0u;
    for (const s_metal_bound_buffer &b : bg0->buffers) {
        NSUInteger off = b.offset;
        if (b.type == k_gpu_binding_uniform_buffer_dynamic) {
            if (dyn_idx < m->bound_dynamic_offset_counts[0])
                off += m->bound_dynamic_offsets[0][dyn_idx];
            dyn_idx++;
        }
        if (b.binding == 0u && b.buffer != nil) {
            const uint8_t *sys_bytes = (const uint8_t *)b.buffer.contents;
            if (sys_bytes != 0 && off + 192u <= b.buffer.length) {
                float sys_min = 1.0f;
                float sys_max = (float)METAL_WATER_TESS_MAX_FACTOR;
                uint32_t sys_endian = 0u;
                memcpy(&sys_min, sys_bytes + off + 176u, sizeof(float));
                memcpy(&sys_max, sys_bytes + off + 180u, sizeof(float));
                memcpy(&sys_endian, sys_bytes + off + 184u, sizeof(uint32_t));
                if (sys_min != 0.0f || sys_max != 0.0f) {
                    *out_min_factor = sys_min;
                    *out_max_factor = sys_max;
                }
                if (sys_endian <= k_metal_water_tess_endian_16in32)
                    *out_endian_mode = sys_endian;
            }
            break;
        }
    }
}

void op_cmd_draw_indexed(s_gpu_backend *gpu, uint32_t index_count, uint32_t instance_count, uint32_t first_index,
                         int32_t vertex_offset, uint32_t first_instance)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->rendering == 0u || m->render_enc == nil || m->bound_graphics_pipeline == 0 ||
        m->bound_index_buffer == 0 || m->bound_index_buffer->buffer == nil)
        return;
    if (index_count == 0u || instance_count == 0u)
        return;

    const MTLIndexType idx_type = (m->bound_index_type == k_gpu_index_uint32) ? MTLIndexTypeUInt32 : MTLIndexTypeUInt16;
    const NSUInteger idx_bytes = (idx_type == MTLIndexTypeUInt32) ? 4u : 2u;
    const NSUInteger byte_offset = (NSUInteger)m->bound_index_offset + (NSUInteger)first_index * idx_bytes;

    if (m->bound_graphics_pipeline->is_tessellated ||
        m->bound_graphics_pipeline->state.topology == k_gpu_topology_patch_list) {
        (void)vertex_offset;
        if (m->bound_index_type != k_gpu_index_uint32) {
            log_text(m, "metal: tessellated draw_indexed requires uint32 factor words");
            return;
        }
        const uint32_t patch_count = index_count / 3u;
        if (patch_count == 0u)
            return;
        if (byte_offset + (NSUInteger)patch_count * 12u > m->bound_index_buffer->buffer.length) {
            log_text(m, "metal: tessellated draw_indexed factor buffer out of bounds");
            return;
        }
        @autoreleasepool {
            id<MTLComputePipelineState> tess_pso = ensure_water_tess_pso(m);
            if (tess_pso == nil)
                return;

            float min_factor = 1.0f;
            float max_factor = (float)METAL_WATER_TESS_MAX_FACTOR;
            uint32_t endian_mode = k_metal_water_tess_endian_none;
            read_water_tess_system_params(m, &min_factor, &max_factor, &endian_mode);

            const NSUInteger factor_bytes = (NSUInteger)patch_count * METAL_WATER_TESS_FACTOR_BYTES;
            const NSUInteger aligned_bytes = (factor_bytes + 15u) & ~(NSUInteger)15u;
            s_metal_frame &frame = m->frames[m->frame_index];
            if (frame.tess_factor_buf == nil ||
                frame.tess_factor_cursor + aligned_bytes > frame.tess_factor_capacity) {
                if (frame.tess_factor_buf != nil)
                    frame.retired_tess_buffers.push_back(frame.tess_factor_buf);
                NSUInteger new_cap = frame.tess_factor_capacity * 2u;
                if (new_cap < 64u * 1024u)
                    new_cap = 64u * 1024u;
                if (new_cap < aligned_bytes)
                    new_cap = aligned_bytes;
                frame.tess_factor_buf = [m->device newBufferWithLength:new_cap options:MTLResourceStorageModePrivate];
                if (frame.tess_factor_buf == nil) {
                    frame.tess_factor_capacity = 0u;
                    frame.tess_factor_cursor = 0u;
                    log_text(m, "metal: failed to allocate tessellation factor buffer (%lu bytes)",
                             (unsigned long)new_cap);
                    return;
                }
                frame.tess_factor_capacity = new_cap;
                frame.tess_factor_cursor = 0u;
            }
            id<MTLBuffer> factor_buf = frame.tess_factor_buf;
            const NSUInteger factor_offset = frame.tess_factor_cursor;
            frame.tess_factor_cursor += aligned_bytes;

            id<MTLBuffer> src_buf = m->bound_index_buffer->buffer;
            end_active_encoder(m);
            id<MTLComputeCommandEncoder> comp_enc = [m->active_cb computeCommandEncoder];
            if (comp_enc == nil) {
                log_text(m, "metal: computeCommandEncoder failed for water_tess_factors");
                reopen_render_pass(m);
                return;
            }
            m->compute_enc = comp_enc;
            m->encoder_kind = k_encoder_compute;
            metal_water_tess_dispatch_factors(comp_enc, tess_pso, src_buf, byte_offset, factor_buf, factor_offset,
                                              patch_count, k_metal_water_tess_input_xenos_u32x3, endian_mode, 1u,
                                              min_factor, max_factor);
            end_active_encoder(m);
            if (!reopen_render_pass(m))
                return;

            [m->render_enc setTessellationFactorBuffer:factor_buf
                                                offset:factor_offset
                                        instanceStride:0u];
            [m->render_enc drawPatches:0u
                            patchStart:0u
                            patchCount:(NSUInteger)patch_count
                      patchIndexBuffer:nil
                patchIndexBufferOffset:0u
                         instanceCount:(NSUInteger)instance_count
                          baseInstance:(NSUInteger)first_instance];
        }
        return;
    }

    if (!m->render_bda_marked) {
        mark_live_buffers_resident_render(m, m->render_enc);
        m->render_bda_marked = true;
    }
    flush_render_bindings(m);

    MTLPrimitiveType prim = MTLPrimitiveTypeTriangle;
    if (!mtl_primitive_type(m->bound_graphics_pipeline->state.topology, &prim)) {
        log_text(m, "metal: unsupported draw_indexed topology %u", m->bound_graphics_pipeline->state.topology);
        return;
    }

    [m->render_enc drawIndexedPrimitives:prim
                              indexCount:index_count
                               indexType:idx_type
                             indexBuffer:m->bound_index_buffer->buffer
                       indexBufferOffset:byte_offset
                           instanceCount:instance_count
                              baseVertex:vertex_offset
                            baseInstance:first_instance];
    if (m->profile_gpu_frame != 0u)
        m->profile_pass_draws++;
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
        if (m->bound_compute_pipeline == 0 || m->bound_compute_pipeline->compute_pso == nil) {
            log_text(m, "metal: cmd_dispatch without bound compute pipeline");
            return;
        }
        if (!m->compute_bda_marked) {
            mark_live_buffers_resident_compute(m, enc);
            m->compute_bda_marked = true;
        }
        flush_compute_bindings(m);
        const uint32_t tx = m->bound_compute_pipeline->tg_x > 0u ? m->bound_compute_pipeline->tg_x : 64u;
        const uint32_t ty = m->bound_compute_pipeline->tg_y > 0u ? m->bound_compute_pipeline->tg_y : 1u;
        const uint32_t tz = m->bound_compute_pipeline->tg_z > 0u ? m->bound_compute_pipeline->tg_z : 1u;
        [enc dispatchThreadgroups:MTLSizeMake(groups_x, groups_y, groups_z)
            threadsPerThreadgroup:MTLSizeMake(tx, ty, tz)];
        m->compute_needs_barrier = true;
        if (m->profile_gpu_frame != 0u)
            m->profile_pass_draws++;
    }
}

void op_cmd_memory_barrier(s_gpu_backend *gpu)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->recording == 0)
        return;
    @autoreleasepool {
        if (m->encoder_kind == k_encoder_compute && m->compute_enc != nil) {
            if (m->compute_needs_barrier) {
                [m->compute_enc memoryBarrierWithScope:MTLBarrierScopeBuffers];
                m->compute_needs_barrier = false;
                if (m->profile_gpu_frame != 0u)
                    m->profile_pass_barriers++;
            }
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
    s_metal_state *m = mtl(gpu);
    if (m == 0 || source == 0 || destination == 0 || source->buffer == nil || destination->buffer == nil || size == 0u)
        return;
    @autoreleasepool {
        id<MTLBlitCommandEncoder> blit = ensure_blit_encoder(m, "cmd_copy_buffer");
        if (blit == nil)
            return;
        [blit copyFromBuffer:source->buffer
                sourceOffset:source_offset
                    toBuffer:destination->buffer
           destinationOffset:destination_offset
                        size:size];
    }
}

void op_cmd_copy_buffer_to_image(s_gpu_backend *gpu, s_gpu_buffer *buffer, uint32_t offset, uint32_t row_length,
                                 s_gpu_image *image, uint32_t width, uint32_t height)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || buffer == 0 || buffer->buffer == nil || image == 0 || image->texture == nil || width == 0u ||
        height == 0u)
        return;
    image->used = true;

    if (image->packed16_rgba8) {
        if (buffer->mapped == 0) {
            static bool warned_unmapped = false;
            if (!warned_unmapped) {
                warned_unmapped = true;
                log_text(m, "metal: cmd_copy_buffer_to_image packed16 fallback requires mapped source buffer");
            }
            return;
        }
        const uint32_t src_row_texels = row_length != 0u ? row_length : width;
        const size_t src_need =
            (size_t)offset + (size_t)(height - 1u) * src_row_texels * 2u + (size_t)width * 2u;
        if (src_need > (size_t)buffer->size) {
            log_text(m, "metal: cmd_copy_buffer_to_image packed16 source out of bounds (%zu > %u)",
                     src_need, buffer->size);
            return;
        }
        const NSUInteger dst_row_bytes = (NSUInteger)width * 4u;
        const NSUInteger dst_img_bytes = dst_row_bytes * height;
        @autoreleasepool {
            id<MTLBuffer> staging =
                [m->device newBufferWithLength:dst_img_bytes options:MTLResourceStorageModeShared];
            if (staging == nil) {
                log_text(m, "metal: cmd_copy_buffer_to_image packed16 staging allocation failed (%lu bytes)",
                         (unsigned long)dst_img_bytes);
                return;
            }
            unpack_packed16_to_rgba8(image->desc.format,
                                     (const uint16_t *)((const uint8_t *)buffer->mapped + offset),
                                     src_row_texels, height, (uint8_t *)staging.contents, width, height, 1u);
            id<MTLBlitCommandEncoder> blit = ensure_blit_encoder(m, "cmd_copy_buffer_to_image");
            if (blit == nil)
                return;
            [blit copyFromBuffer:staging
                    sourceOffset:0
               sourceBytesPerRow:dst_row_bytes
             sourceBytesPerImage:dst_img_bytes
                      sourceSize:MTLSizeMake(width, height, 1)
                       toTexture:image->texture
                destinationSlice:0
                destinationLevel:0
               destinationOrigin:MTLOriginMake(0, 0, 0)];
            [m->active_cb addCompletedHandler:^(id<MTLCommandBuffer>) {
                (void)staging;
            }];
        }
        return;
    }

    uint32_t bw = 1u, bh = 1u, bpb = 0u;
    if (!format_block_info(image->desc.format, &bw, &bh, &bpb)) {
        log_text(m, "metal: cmd_copy_buffer_to_image unsupported format %u", image->desc.format);
        return;
    }
    const uint32_t texels_per_row = row_length != 0u ? row_length : width;
    const uint32_t blocks_x = (texels_per_row + bw - 1u) / bw;
    const uint32_t blocks_y = (height + bh - 1u) / bh;
    const NSUInteger row_bytes = (NSUInteger)blocks_x * bpb;
    const NSUInteger img_bytes = (NSUInteger)blocks_y * row_bytes;

    @autoreleasepool {
        id<MTLBlitCommandEncoder> blit = ensure_blit_encoder(m, "cmd_copy_buffer_to_image");
        if (blit == nil)
            return;
        [blit copyFromBuffer:buffer->buffer
                sourceOffset:offset
           sourceBytesPerRow:row_bytes
         sourceBytesPerImage:img_bytes
                  sourceSize:MTLSizeMake(width, height, 1)
                   toTexture:image->texture
            destinationSlice:0
            destinationLevel:0
           destinationOrigin:MTLOriginMake(0, 0, 0)];
    }
}

void op_cmd_copy_image_to_buffer(s_gpu_backend *gpu, s_gpu_image *image, uint32_t level, uint32_t layer, int32_t x,
                                 int32_t y, uint32_t width, uint32_t height, s_gpu_buffer *buffer, uint32_t offset)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || image == 0 || image->texture == nil || buffer == 0 || buffer->buffer == nil || width == 0u ||
        height == 0u)
        return;
    image->used = true;
    if (x < 0 || y < 0) {
        log_text(m, "metal: cmd_copy_image_to_buffer negative origin (%d, %d)", x, y);
        return;
    }

    uint32_t bw = 1u, bh = 1u, bpb = 0u;
    if (!format_block_info(image->desc.format, &bw, &bh, &bpb)) {
        log_text(m, "metal: cmd_copy_image_to_buffer unsupported format %u", image->desc.format);
        return;
    }
    const uint32_t blocks_x = (width + bw - 1u) / bw;
    const uint32_t blocks_y = (height + bh - 1u) / bh;
    const NSUInteger row_bytes = (NSUInteger)blocks_x * bpb;
    const NSUInteger img_bytes = (NSUInteger)blocks_y * row_bytes;

    @autoreleasepool {
        id<MTLBlitCommandEncoder> blit = ensure_blit_encoder(m, "cmd_copy_image_to_buffer");
        if (blit == nil)
            return;
        [blit copyFromTexture:image->texture
                  sourceSlice:layer
                  sourceLevel:level
                 sourceOrigin:MTLOriginMake((NSUInteger)x, (NSUInteger)y, 0)
                   sourceSize:MTLSizeMake(width, height, 1)
                     toBuffer:buffer->buffer
            destinationOffset:offset
       destinationBytesPerRow:row_bytes
     destinationBytesPerImage:img_bytes];
    }
}

void op_cmd_readback(s_gpu_backend *gpu, s_gpu_render_target *target)
{
    if (target == 0 || target->color == 0 || target->readback == 0)
        return;
    op_cmd_copy_image_to_buffer(gpu, target->color, 0u, 0u, 0, 0, target->width, target->height, target->readback, 0u);
}

void op_cmd_checkpoint(s_gpu_backend *gpu, const void *marker)
{
    // TODO(phase3)
    (void)gpu;
    (void)marker;
}

// ---- compute helper passes ----

id<MTLTexture> helper_source_texture(const s_gpu_image *img)
{
    if (img == 0)
        return nil;
    if (img->sampled_view != nil)
        return img->sampled_view;
    if (img->view != nil)
        return img->view;
    return img->texture;
}

id<MTLTexture> helper_dest_texture(const s_gpu_image *img)
{
    if (img == 0 || img->texture == nil)
        return nil;
    if ((img->texture.usage & MTLTextureUsageShaderWrite) == 0)
        return nil;
    return img->texture;
}

id<MTLTexture> image_stencil_view(const s_metal_state *m, s_gpu_image *img)
{
    if (m == 0 || img == 0 || img->texture == nil)
        return nil;
    if (img->stencil_view != nil)
        return img->stencil_view;
    MTLPixelFormat stencil_fmt = MTLPixelFormatInvalid;
    if (img->pixel_format == MTLPixelFormatDepth24Unorm_Stencil8)
        stencil_fmt = MTLPixelFormatX24_Stencil8;
    else if (img->pixel_format == MTLPixelFormatDepth32Float_Stencil8)
        stencil_fmt = MTLPixelFormatX32_Stencil8;
    else
        return nil;
    if ((img->texture.usage & MTLTextureUsagePixelFormatView) == 0 ||
        (img->texture.usage & MTLTextureUsageShaderRead) == 0)
        return nil;
    img->stencil_view = [img->texture newTextureViewWithPixelFormat:stencil_fmt];
    return img->stencil_view;
}

bool dispatch_helper_pass(s_metal_state *m, const char *pipeline_name, const char *caller, id<MTLTexture> tex0,
                          id<MTLTexture> tex1, id<MTLTexture> tex2, id<MTLBuffer> buf0, uint32_t buf0_offset,
                          uint32_t width, uint32_t height, uint32_t tg_w, uint32_t tg_h,
                          uint32_t pixels_per_thread_x)
{
    if (m == 0 || pipeline_name == 0 || tex0 == nil || tex1 == nil || width == 0u || height == 0u || tg_w == 0u ||
        tg_h == 0u || pixels_per_thread_x == 0u)
        return false;

    id<MTLComputePipelineState> pso = find_helper_pipeline(m, pipeline_name);
    if (pso == nil) {
        log_text(m, "metal: %s helper pipeline '%s' unavailable", caller, pipeline_name);
        return false;
    }

    @autoreleasepool {
        id<MTLComputeCommandEncoder> enc = ensure_compute_encoder(m, caller);
        if (enc == nil)
            return false;

        [enc setComputePipelineState:pso];
        [enc setTexture:tex0 atIndex:0];
        [enc setTexture:tex1 atIndex:1];
        if (tex2 != nil)
            [enc setTexture:tex2 atIndex:2];
        if (buf0 != nil)
            [enc setBuffer:buf0 offset:buf0_offset atIndex:0];

        const uint32_t cover_x = tg_w * pixels_per_thread_x;
        const uint32_t groups_x = (width + cover_x - 1u) / cover_x;
        const uint32_t groups_y = (height + tg_h - 1u) / tg_h;
        [enc dispatchThreadgroups:MTLSizeMake(groups_x, groups_y, 1u)
            threadsPerThreadgroup:MTLSizeMake(tg_w, tg_h, 1u)];
        [enc memoryBarrierWithScope:MTLBarrierScopeBuffers | MTLBarrierScopeTextures];

        m->bound_compute_pipeline = 0;
        m->compute_bindings_dirty = true;
        return true;
    }
}

void op_cmd_reinterpret_7e3(s_gpu_backend *gpu, s_gpu_image *source, s_gpu_image *destination)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || source == 0 || destination == 0)
        return;
    id<MTLTexture> src_tex = helper_source_texture(source);
    id<MTLTexture> dst_tex = helper_dest_texture(destination);
    if (src_tex == nil || dst_tex == nil) {
        log_text(m, "metal: cmd_reinterpret_7e3 requires readable source and storage destination");
        return;
    }
    dispatch_helper_pass(m, "edram_7e3", "cmd_reinterpret_7e3", src_tex, dst_tex, nil, nil, 0u,
                         destination->desc.width, destination->desc.height, 8u, 8u, 1u);
}

uint32_t op_cmd_convert_pwl(s_gpu_backend *gpu, s_gpu_image *source, s_gpu_image *destination, uint32_t encode)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || source == 0 || destination == 0)
        return 0u;
    id<MTLTexture> src_tex = helper_source_texture(source);
    id<MTLTexture> dst_tex = helper_dest_texture(destination);
    if (src_tex == nil || dst_tex == nil) {
        log_text(m, "metal: cmd_convert_pwl requires readable source and storage destination");
        return 0u;
    }
    const char *pipe_name = encode != 0u ? "pwl_encode" : "pwl_decode";
    return dispatch_helper_pass(m, pipe_name, "cmd_convert_pwl", src_tex, dst_tex, nil, nil, 0u,
                                destination->desc.width, destination->desc.height, 16u, 8u, 1u)
               ? 1u
               : 0u;
}

uint32_t op_cmd_downscale_image(s_gpu_backend *gpu, s_gpu_image *source, s_gpu_image *destination)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || source == 0 || destination == 0)
        return 0u;
    id<MTLTexture> src_tex = helper_source_texture(source);
    id<MTLTexture> dst_tex = helper_dest_texture(destination);
    if (src_tex == nil || dst_tex == nil) {
        log_text(m, "metal: cmd_downscale_image requires readable source and storage destination");
        return 0u;
    }
    if (source->desc.width < destination->desc.width || source->desc.height < destination->desc.height) {
        log_text(m, "metal: cmd_downscale_image source (%ux%u) smaller than destination (%ux%u)",
                 source->desc.width, source->desc.height, destination->desc.width, destination->desc.height);
        return 0u;
    }
    return dispatch_helper_pass(m, "resolve_downscale", "cmd_downscale_image", src_tex, dst_tex, nil, nil, 0u,
                                destination->desc.width, destination->desc.height, 8u, 8u, 1u)
               ? 1u
               : 0u;
}

uint32_t op_cmd_pack_depth_stencil(s_gpu_backend *gpu, s_gpu_image *source, s_gpu_image *destination,
                                   uint32_t float_depth)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || source == 0 || destination == 0)
        return 0u;
    if (!format_is_depth_stencil(source->desc.format) || source->sampled_view == nil ||
        (source->texture.usage & MTLTextureUsageShaderRead) == 0 ||
        destination->desc.format != k_gpu_format_r8g8b8a8_unorm || destination->desc.swizzle != 0u) {
        log_text(m, "metal: cmd_pack_depth_stencil needs a sampled depth/stencil image and an R8G8B8A8_UNORM "
                    "storage image with the identity view");
        return 0u;
    }
    id<MTLTexture> dst_tex = helper_dest_texture(destination);
    id<MTLTexture> stencil_tex = image_stencil_view(m, source);
    if (dst_tex == nil || stencil_tex == nil) {
        log_text(m, "metal: cmd_pack_depth_stencil missing storage destination or stencil view");
        return 0u;
    }
    const char *pipe_name = float_depth != 0u ? "depth_pack_20e4" : "depth_pack_unorm24";
    return dispatch_helper_pass(m, pipe_name, "cmd_pack_depth_stencil", source->sampled_view, dst_tex, stencil_tex,
                                nil, 0u, destination->desc.width, destination->desc.height, 8u, 8u, 1u)
               ? 1u
               : 0u;
}

void op_cmd_apply_display_gamma(s_gpu_backend *gpu, s_gpu_image *source, s_gpu_image *destination, s_gpu_buffer *ramp,
                                uint32_t ramp_offset)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || source == 0 || destination == 0 || ramp == 0 || ramp->buffer == nil)
        return;
    if (destination->desc.format != k_gpu_format_r8g8b8a8_unorm) {
        log_text(m, "metal: cmd_apply_display_gamma into an image that is not R8G8B8A8_UNORM");
        return;
    }
    if ((uint64_t)ramp_offset + GPU_DISPLAY_GAMMA_RAMP_SIZE > ramp->size) {
        log_text(m, "metal: cmd_apply_display_gamma ramp offset %u out of bounds (size %u)", ramp_offset, ramp->size);
        return;
    }
    id<MTLTexture> src_tex = helper_source_texture(source);
    id<MTLTexture> dst_tex = helper_dest_texture(destination);
    if (src_tex == nil || dst_tex == nil) {
        log_text(m, "metal: cmd_apply_display_gamma requires readable source and storage destination");
        return;
    }
    dispatch_helper_pass(m, "display_gamma", "cmd_apply_display_gamma", src_tex, dst_tex, nil, ramp->buffer,
                         ramp_offset, destination->desc.width, destination->desc.height, 32u, 4u, 2u);
}

uint32_t op_cmd_scale_image_rect(s_gpu_backend *gpu, s_gpu_image *source, s_gpu_image *destination,
                                 s_gpu_buffer *parameters, uint32_t parameters_offset, uint32_t width, uint32_t height)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || source == 0 || destination == 0 || parameters == 0 || parameters->buffer == nil || width == 0u ||
        height == 0u)
        return 0u;
    const char *pipe_name = 0;
    if (destination->desc.format == k_gpu_format_r16g16b16a16_sfloat) {
        pipe_name = "resolve_scale";
    } else if (destination->desc.format == k_gpu_format_r16g16_sfloat ||
               destination->desc.format == k_gpu_format_r32g32_sfloat ||
               destination->desc.format == k_gpu_format_r32g32b32a32_sfloat) {
        pipe_name = "resolve_scale_any";
    } else {
        return 0u;
    }
    if ((uint64_t)parameters_offset + GPU_SCALE_IMAGE_PARAMETERS_SIZE > parameters->size) {
        log_text(m, "metal: cmd_scale_image_rect parameters offset %u out of bounds (size %u)", parameters_offset,
                 parameters->size);
        return 0u;
    }
    id<MTLTexture> src_tex = helper_source_texture(source);
    id<MTLTexture> dst_tex = helper_dest_texture(destination);
    if (src_tex == nil || dst_tex == nil) {
        log_text(m, "metal: cmd_scale_image_rect requires readable source and storage destination");
        return 0u;
    }
    return dispatch_helper_pass(m, pipe_name, "cmd_scale_image_rect", src_tex, dst_tex, nil, parameters->buffer,
                                parameters_offset, width, height, 8u, 8u, 1u)
               ? 1u
               : 0u;
}

// ---- occlusion queries ----

void op_occlusion_end(s_gpu_backend *gpu)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0)
        return;
    if (m->recording != 0u)
        occlusion_suspend(m);
    m->occlusion_active = 0u;
}

int op_occlusion_begin(s_gpu_backend *gpu, uint32_t *out_serial, uint32_t *out_record)
{
    if (out_serial != 0)
        *out_serial = 0u;
    if (out_record != 0)
        *out_record = 0u;
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->recording == 0u || m->active_cb == nil)
        return 0;
    s_metal_frame &frame = m->frames[m->frame_index];
    if (frame.visibility_buf == nil || frame.occlusion_records >= k_metal_occlusion_records)
        return 0;
    op_occlusion_end(gpu);
    const uint32_t index = frame.occlusion_records++;
    frame.records[index].slot_count = 0u;
    m->occlusion_active = index + 1u;
    if (m->rendering != 0u && m->render_enc != nil)
        occlusion_resume(m);
    if (out_serial != 0)
        *out_serial = frame.serial;
    if (out_record != 0)
        *out_record = index;
    return 1;
}

int op_occlusion_result(s_gpu_backend *gpu, uint32_t serial, uint32_t record, uint64_t *out_samples)
{
    if (out_samples != 0)
        *out_samples = 0u;
    s_metal_state *m = mtl(gpu);
    if (m == 0 || serial == 0u)
        return 1;
    const uint32_t completed_serial = __atomic_load_n(&m->last_completed_serial, __ATOMIC_ACQUIRE);
    for (uint32_t i = 0u; i < m->frame_count; i++) {
        const s_metal_frame &frame = m->frames[i];
        if (frame.results_serial == serial && frame.serial != serial) {
            if (out_samples != 0)
                *out_samples = record < frame.result_count ? frame.results[record] : 0u;
            return 1;
        }
        if (frame.serial != serial)
            continue;
        if (m->recording != 0u && i == m->frame_index)
            return 0;
        const bool cb_done =
            (completed_serial >= serial) ||
            (frame.submitted_cb != nil &&
             (frame.submitted_cb.status == MTLCommandBufferStatusCompleted ||
              frame.submitted_cb.status == MTLCommandBufferStatusError));
        if (!cb_done)
            return 0;
        if (record >= frame.occlusion_records || frame.visibility_buf == nil ||
            frame.visibility_buf.contents == 0) {
            return 1;
        }
        if (out_samples != 0)
            *out_samples = sum_occlusion_record(m, frame, frame.records[record]);
        return 1;
    }
    return 1;
}

// ---- presentation (CAMetalLayer swapchain) ----

void op_swapchain_destroy(s_gpu_backend *gpu);

void release_swapchain_drawable_refs(s_metal_state *m)
{
    if (m == 0)
        return;
    m->current_drawable = nil;
    if (m->swapchain_image != 0) {
        m->swapchain_image->swizzled_view = nil;
        m->swapchain_image->array_view = nil;
        m->swapchain_image->stencil_view = nil;
        m->swapchain_image->sampled_view = nil;
        m->swapchain_image->view = nil;
        m->swapchain_image->texture = nil;
    }
}

void configure_metal_layer(s_metal_state *m, uint32_t width, uint32_t height, uint32_t vsync)
{
    if (m == 0 || m->layer == nil)
        return;
    m->layer.device = m->device;
    m->layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
    m->layer.framebufferOnly = NO;
    m->layer.drawableSize = CGSizeMake((CGFloat)width, (CGFloat)height);
    if (@available(macOS 10.13.2, *))
        m->layer.maximumDrawableCount = 3;
    if (@available(macOS 10.13, *))
        m->layer.displaySyncEnabled = (vsync != 0u) ? YES : NO;
}

gpu_result op_surface_create(s_gpu_backend *gpu, uint32_t window_system, void *display, uintptr_t window)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0)
        return k_gpu_error;

    const uint32_t clean_ws = window_system & ~METAL_CREATE_INFO_LAYER_FLAG;
    void *layer_ptr = (display != 0) ? display : (void *)window;

    if ((clean_ws == k_gpu_window_system_none || clean_ws == k_gpu_window_system_headless) && layer_ptr == 0) {
        op_swapchain_destroy(gpu);
        m->layer = nil;
        return k_gpu_ok;
    }

    if (layer_ptr == 0) {
        log_text(m, "metal: surface_create called without a CAMetalLayer pointer (ws=%u)", clean_ws);
        return k_gpu_unsupported;
    }

    @autoreleasepool {
        id obj = (__bridge id)layer_ptr;
        if (![obj isKindOfClass:[CAMetalLayer class]]) {
            log_text(m, "metal: surface_create pointer is not a CAMetalLayer (ws=%u)", clean_ws);
            return k_gpu_unsupported;
        }
        metal_gpu_backend_set_layer(gpu, layer_ptr);
        return k_gpu_ok;
    }
}

void op_surface_destroy(s_gpu_backend *gpu)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0)
        return;
    op_swapchain_destroy(gpu);
    m->layer = nil;
}

gpu_result op_swapchain_create(s_gpu_backend *gpu, uint32_t width, uint32_t height, uint32_t vsync)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->device == nil)
        return k_gpu_error;
    if (m->layer == nil) {
        log_text(m, "metal: swapchain_create without an attached CAMetalLayer");
        return k_gpu_surface_lost;
    }

    @autoreleasepool {
        if (m->swapchain_active)
            op_wait_idle(gpu);
        release_swapchain_drawable_refs(m);

        uint32_t w = width;
        uint32_t h = height;
        if (w == 0u || h == 0u) {
            CGSize existing = m->layer.drawableSize;
            if (existing.width > 0.0 && existing.height > 0.0) {
                w = (uint32_t)existing.width;
                h = (uint32_t)existing.height;
            } else {
                w = w == 0u ? 8u : w;
                h = h == 0u ? 8u : h;
            }
        }

        configure_metal_layer(m, w, h, vsync);
        m->swapchain_pixel_format = MTLPixelFormatBGRA8Unorm;
        m->swapchain_width = w;
        m->swapchain_height = h;
        m->swapchain_vsync = vsync;
        m->swapchain_active = true;
        m->drawable_presented = false;
        m->present_pending = false;
        return k_gpu_ok;
    }
}

void op_swapchain_destroy(s_gpu_backend *gpu)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0)
        return;
    @autoreleasepool {
        if (m->swapchain_active)
            op_wait_idle(gpu);
        release_swapchain_drawable_refs(m);
        if (m->swapchain_image != 0) {
            delete m->swapchain_image;
            m->swapchain_image = 0;
        }
        m->swapchain_active = false;
        m->swapchain_width = 0u;
        m->swapchain_height = 0u;
        m->drawable_presented = false;
        m->present_pending = false;
    }
}

gpu_result op_swapchain_acquire(s_gpu_backend *gpu, uint32_t *out_image_index)
{
    if (out_image_index != 0)
        *out_image_index = 0u;
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->device == nil)
        return k_gpu_error;
    if (m->layer == nil) {
        log_text(m, "metal: swapchain_acquire without an attached CAMetalLayer");
        return k_gpu_surface_lost;
    }
    if (!m->swapchain_active) {
        log_text(m, "metal: swapchain_acquire called before swapchain_create");
        return k_gpu_error;
    }

    if (m->current_drawable != nil && !m->drawable_presented) {
        if (out_image_index != 0)
            *out_image_index = 0u;
        return k_gpu_ok;
    }

    @autoreleasepool {
        release_swapchain_drawable_refs(m);

        struct timespec acq_t0, acq_t1;
        clock_gettime(CLOCK_MONOTONIC, &acq_t0);
        id<CAMetalDrawable> drawable = [m->layer nextDrawable];
        clock_gettime(CLOCK_MONOTONIC, &acq_t1);
        m->perf_acquire_ms +=
            ((double)(acq_t1.tv_sec - acq_t0.tv_sec) * 1000.0) + ((double)(acq_t1.tv_nsec - acq_t0.tv_nsec) * 1e-6);
        if (drawable == nil || drawable.texture == nil) {
            log_text(m, "metal: [CAMetalLayer nextDrawable] returned nil (timeout or headless surface)");
            return k_gpu_not_ready;
        }

        id<MTLTexture> tex = drawable.texture;
        if (m->swapchain_image == 0) {
            m->swapchain_image = new (std::nothrow) s_gpu_image{};
            if (m->swapchain_image == 0)
                return k_gpu_out_of_memory;
        }

        s_gpu_image *img = m->swapchain_image;
        img->texture = tex;
        img->view = [tex newTextureViewWithPixelFormat:tex.pixelFormat];
        if (img->view == nil)
            img->view = tex;
        img->sampled_view = img->view;
        img->stencil_view = nil;
        img->array_view = nil;
        img->swizzled_view = nil;
        img->swizzled_swizzle = 0u;
        img->pixel_format = tex.pixelFormat;
        img->desc = {};
        img->desc.view_type = k_gpu_view_2d;
        img->desc.format = (tex.pixelFormat == MTLPixelFormatBGRA8Unorm_sRGB)
                               ? k_gpu_format_b8g8r8a8_srgb
                               : k_gpu_format_b8g8r8a8_unorm;
        img->desc.width = (uint32_t)tex.width;
        img->desc.height = (uint32_t)tex.height;
        img->desc.depth = 1u;
        img->desc.mip_levels = 1u;
        img->desc.array_layers = 1u;
        img->desc.usage = k_gpu_image_color_attachment | k_gpu_image_transfer_dst |
                          k_gpu_image_transfer_src | k_gpu_image_sampled;

        m->current_drawable = drawable;
        m->drawable_presented = false;
        m->present_pending = false;
        if (out_image_index != 0)
            *out_image_index = 0u;
        return k_gpu_ok;
    }
}

bool ensure_metalfx_scaler(s_metal_state *m, uint32_t in_w, uint32_t in_h, uint32_t out_w, uint32_t out_h,
                           MTLPixelFormat in_fmt, MTLPixelFormat out_fmt)
{
    if (m == 0 || m->device == nil)
        return false;
    const char *env = getenv("HALO3_METALFX");
    if (env == 0 || strcmp(env, "0") == 0)
        return false;
    if (@available(macOS 13.0, *)) {
        if (!m->metalfx_checked) {
            m->metalfx_checked = true;
            dlopen("/System/Library/Frameworks/MetalFX.framework/MetalFX", RTLD_LAZY);
            Class desc_cls = NSClassFromString(@"MTLFXSpatialScalerDescriptor");
            m->metalfx_supported = (desc_cls != nil && [desc_cls supportsDevice:m->device]);
            if (m->metalfx_supported)
                log_text(m, "metal: MetalFX spatial scaler enabled");
        }
        if (!m->metalfx_supported)
            return false;
        if (m->metalfx_scaler == nil || m->metalfx_in_w != in_w || m->metalfx_in_h != in_h ||
            m->metalfx_out_w != out_w || m->metalfx_out_h != out_h ||
            m->metalfx_in_fmt != in_fmt || m->metalfx_out_fmt != out_fmt) {
            Class desc_cls = NSClassFromString(@"MTLFXSpatialScalerDescriptor");
            if (desc_cls == nil)
                return false;
            MTLFXSpatialScalerDescriptor *desc = [[desc_cls alloc] init];
            desc.inputWidth = in_w;
            desc.inputHeight = in_h;
            desc.outputWidth = out_w;
            desc.outputHeight = out_h;
            desc.colorTextureFormat = in_fmt;
            desc.outputTextureFormat = out_fmt;
            desc.colorProcessingMode = MTLFXSpatialScalerColorProcessingModePerceptual;
            id<MTLFXSpatialScaler> scaler = [desc newSpatialScalerWithDevice:m->device];
            if (scaler == nil) {
                m->metalfx_supported = false;
                return false;
            }
            m->metalfx_scaler = scaler;
            m->metalfx_out_tex = nil;
            m->metalfx_in_w = in_w;
            m->metalfx_in_h = in_h;
            m->metalfx_out_w = out_w;
            m->metalfx_out_h = out_h;
            m->metalfx_in_fmt = in_fmt;
            m->metalfx_out_fmt = out_fmt;
        }
        return true;
    }
    return false;
}

static void write_bgra_buffer_png(const void *ptr, uint32_t w, uint32_t h, uint32_t row_bytes,
                                  size_t total_bytes, NSString *outPath, bool show_toast)
{
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGDataProviderRef dp = CGDataProviderCreateWithData(NULL, ptr, total_bytes, NULL);
    CGImageRef cgImg = CGImageCreate(
        w, h, 8, 32, row_bytes, cs,
        (CGBitmapInfo)(kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little),
        dp, NULL, false, kCGRenderingIntentDefault);
    if (cgImg != NULL) {
        NSURL *url = [NSURL fileURLWithPath:outPath];
        CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL);
        if (dest != NULL) {
            CGImageDestinationAddImage(dest, cgImg, NULL);
            if (CGImageDestinationFinalize(dest)) {
                fprintf(stderr, "metal: saved screenshot -> %s\n", outPath.UTF8String);
                if (show_toast)
                    metal_set_toast("Saved PNG: %s", outPath.lastPathComponent.UTF8String);
            }
            CFRelease(dest);
        }
        CGImageRelease(cgImg);
    }
    if (dp != NULL)
        CGDataProviderRelease(dp);
    if (cs != NULL)
        CGColorSpaceRelease(cs);
}

static NSString *resolve_screenshot_dir(const char *subdir)
{
    char dir_buf[1024] = {};
    const char *custom_dir = getenv("HALO3_SCREENSHOT_DIR");
    if (custom_dir != 0 && custom_dir[0] != '\0') {
        snprintf(dir_buf, sizeof(dir_buf), "%s", custom_dir);
    } else if (const char *home = getenv("HOME")) {
        snprintf(dir_buf, sizeof(dir_buf), "%s/Library/Application Support/halo3/screenshots", home);
    }
    if (dir_buf[0] == '\0')
        return nil;
    NSString *dirPath = [NSString stringWithUTF8String:dir_buf];
    if (subdir != 0 && subdir[0] != '\0')
        dirPath = [dirPath stringByAppendingPathComponent:[NSString stringWithUTF8String:subdir]];
    [[NSFileManager defaultManager] createDirectoryAtPath:dirPath
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return dirPath;
}

void maybe_capture_swapchain_screenshot(s_metal_state *m, id<MTLTexture> tex, uint32_t sw, uint32_t sh,
                                        id<MTLTexture> ring_tex, uint32_t rw, uint32_t rh)
{
    if (m == 0 || m->active_cb == nil || tex == nil || sw == 0u || sh == 0u)
        return;

    const bool single_req = (__atomic_load_n(&g_metal_screenshot_requested, __ATOMIC_ACQUIRE) != 0 &&
                             __atomic_exchange_n(&g_metal_screenshot_requested, 0, __ATOMIC_ACQ_REL) != 0);
    uint32_t burst_rem = __atomic_load_n(&g_metal_burst_remaining, __ATOMIC_ACQUIRE);
    const bool ring_on = (__atomic_load_n(&g_metal_replay_ring_enabled, __ATOMIC_ACQUIRE) != 0);
    const bool ring_flush = (__atomic_load_n(&g_metal_replay_flush_requested, __ATOMIC_ACQUIRE) != 0 &&
                             __atomic_exchange_n(&g_metal_replay_flush_requested, 0, __ATOMIC_ACQ_REL) != 0);

    if (ring_flush && ring_on) {
        NSString *dirPath = resolve_screenshot_dir(0);
        if (dirPath != nil) {
            struct timespec ts_now;
            clock_gettime(CLOCK_REALTIME, &ts_now);
            struct tm tm_now;
            localtime_r(&ts_now.tv_sec, &tm_now);
            char bname[96];
            snprintf(bname, sizeof(bname), "replay_%04d%02d%02d_%02d%02d%02d",
                     tm_now.tm_year + 1900, tm_now.tm_mon + 1, tm_now.tm_mday,
                     tm_now.tm_hour, tm_now.tm_min, tm_now.tm_sec);
            NSString *replayDir = [dirPath stringByAppendingPathComponent:[NSString stringWithUTF8String:bname]];
            [[NSFileManager defaultManager] createDirectoryAtPath:replayDir
                                      withIntermediateDirectories:YES
                                                       attributes:nil
                                                            error:nil];
            uint32_t saved = 0u;
            for (uint32_t k = 0u; k < 120u; k++) {
                uint32_t idx = (m->replay_head + k) % 120u;
                if (!m->replay_ring[idx].valid || m->replay_ring[idx].staging == nil)
                    continue;
                id<MTLBuffer> buf = m->replay_ring[idx].staging;
                const uint32_t r_w = m->replay_ring[idx].w;
                const uint32_t r_h = m->replay_ring[idx].h;
                const uint32_t r_b = m->replay_ring[idx].row_bytes;
                const size_t t_b = m->replay_ring[idx].total_bytes;
                NSString *outPath = [replayDir stringByAppendingPathComponent:
                                                   [NSString stringWithFormat:@"frame_%03u.png", saved++]];
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                    @autoreleasepool {
                        write_bgra_buffer_png(buf.contents, r_w, r_h, r_b, t_b, outPath, false);
                    }
                });
            }
            metal_set_toast("Saved %u replay frames + trace", saved);
        }
    }

    if (!ring_on && m->replay_ring[0].staging != nil) {
        for (uint32_t k = 0u; k < 120u; k++) {
            m->replay_ring[k].staging = nil;
            m->replay_ring[k].valid = false;
        }
    }

    if (ring_on && ring_tex != nil && rw > 0u && rh > 0u) {
        const uint32_t r_row = ((rw * 4u) + 255u) & ~255u;
        const size_t r_tot = (size_t)r_row * (size_t)rh;
        uint32_t slot = m->replay_head % 120u;
        m->replay_head = (slot + 1u) % 120u;
        if (m->replay_ring[slot].staging == nil || m->replay_ring[slot].total_bytes != r_tot) {
            m->replay_ring[slot].staging =
                [m->device newBufferWithLength:r_tot options:MTLResourceStorageModeShared];
        }
        if (m->replay_ring[slot].staging != nil) {
            end_active_encoder(m);
            id<MTLBlitCommandEncoder> rblit = [m->active_cb blitCommandEncoder];
            if (rblit != nil) {
                [rblit copyFromTexture:ring_tex
                              sourceSlice:0
                              sourceLevel:0
                             sourceOrigin:MTLOriginMake(0, 0, 0)
                               sourceSize:MTLSizeMake(rw, rh, 1)
                                 toBuffer:m->replay_ring[slot].staging
                        destinationOffset:0
                   destinationBytesPerRow:r_row
                 destinationBytesPerImage:r_tot];
                [rblit endEncoding];
                m->replay_ring[slot].w = rw;
                m->replay_ring[slot].h = rh;
                m->replay_ring[slot].row_bytes = r_row;
                m->replay_ring[slot].total_bytes = r_tot;
                m->replay_ring[slot].valid = true;
            }
        }
    }

    const uint32_t row_bytes = ((sw * 4u) + 255u) & ~255u;
    const size_t total_bytes = (size_t)row_bytes * (size_t)sh;

    if (!single_req && burst_rem == 0u)
        return;

    NSString *outPath = nil;
    bool is_burst = false;
    if (burst_rem > 0u) {
        is_burst = true;
        if (g_metal_burst_dir[0] == '\0') {
            NSString *root = resolve_screenshot_dir(0);
            if (root != nil) {
                struct timespec ts_now;
                clock_gettime(CLOCK_REALTIME, &ts_now);
                struct tm tm_now;
                localtime_r(&ts_now.tv_sec, &tm_now);
                snprintf(g_metal_burst_dir, sizeof(g_metal_burst_dir), "%s/burst_%04d%02d%02d_%02d%02d%02d",
                         root.UTF8String, tm_now.tm_year + 1900, tm_now.tm_mon + 1, tm_now.tm_mday,
                         tm_now.tm_hour, tm_now.tm_min, tm_now.tm_sec);
                [[NSFileManager defaultManager]
                    createDirectoryAtPath:[NSString stringWithUTF8String:g_metal_burst_dir]
              withIntermediateDirectories:YES
                               attributes:nil
                                    error:nil];
                g_metal_burst_idx = 0u;
            }
        }
        if (g_metal_burst_dir[0] != '\0') {
            outPath = [NSString stringWithFormat:@"%s/frame_%03u.png", g_metal_burst_dir, g_metal_burst_idx++];
        }
        uint32_t next_rem = burst_rem - 1u;
        __atomic_store_n(&g_metal_burst_remaining, next_rem, __ATOMIC_RELEASE);
        if (next_rem == 0u) {
            metal_set_toast("Saved %u-frame burst PNGs", g_metal_burst_idx);
            g_metal_burst_dir[0] = '\0';
        }
    } else if (single_req) {
        NSString *dirPath = resolve_screenshot_dir(0);
        if (dirPath != nil) {
            struct timespec ts_now;
            clock_gettime(CLOCK_REALTIME, &ts_now);
            struct tm tm_now;
            localtime_r(&ts_now.tv_sec, &tm_now);
            char fname[128];
            snprintf(fname, sizeof(fname), "halo3_%04d%02d%02d_%02d%02d%02d_%03d.png",
                     tm_now.tm_year + 1900, tm_now.tm_mon + 1, tm_now.tm_mday,
                     tm_now.tm_hour, tm_now.tm_min, tm_now.tm_sec,
                     (int)(ts_now.tv_nsec / 1000000L));
            outPath = [dirPath stringByAppendingPathComponent:[NSString stringWithUTF8String:fname]];
        }
    }

    if (outPath == nil)
        return;

    end_active_encoder(m);
    id<MTLBuffer> staging = [m->device newBufferWithLength:total_bytes options:MTLResourceStorageModeShared];
    if (staging == nil)
        return;
    id<MTLBlitCommandEncoder> cap_blit = [m->active_cb blitCommandEncoder];
    if (cap_blit == nil)
        return;
    [cap_blit copyFromTexture:tex
                  sourceSlice:0
                  sourceLevel:0
                 sourceOrigin:MTLOriginMake(0, 0, 0)
                   sourceSize:MTLSizeMake(sw, sh, 1)
                     toBuffer:staging
            destinationOffset:0
       destinationBytesPerRow:row_bytes
     destinationBytesPerImage:total_bytes];
    [cap_blit endEncoding];
    NSString *finalPath = outPath;
    bool toast_on_save = !is_burst;
    [m->active_cb addCompletedHandler:^(id<MTLCommandBuffer> completed) {
        if (completed.error != nil)
            return;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            @autoreleasepool {
                write_bgra_buffer_png(staging.contents, sw, sh, row_bytes, total_bytes, finalPath, toast_on_save);
            }
        });
    }];
}

static void hud_draw_rect(uint32_t *px, int w, int h, int rx, int ry, int rw, int rh, uint32_t col)
{
    for (int y = ry; y < ry + rh; y++) {
        if (y < 0 || y >= h) continue;
        for (int x = rx; x < rx + rw; x++) {
            if (x < 0 || x >= w) continue;
            px[y * w + x] = col;
        }
    }
}

static void hud_draw_char(uint32_t *px, int w, int h, int x0, int y0, char ch, uint32_t col)
{
    // Compact 5x7 bitmap glyphs for ASCII 32..95 (lowercase mapped to uppercase).
    static const uint8_t k_font[64][5] = {
        {0x00,0x00,0x00,0x00,0x00},{0x00,0x00,0x5f,0x00,0x00},{0x00,0x07,0x00,0x07,0x00},{0x14,0x7f,0x14,0x7f,0x14},
        {0x24,0x2a,0x7f,0x2a,0x12},{0x23,0x13,0x08,0x64,0x62},{0x36,0x49,0x55,0x22,0x50},{0x00,0x05,0x03,0x00,0x00},
        {0x00,0x1c,0x22,0x41,0x00},{0x00,0x41,0x22,0x1c,0x00},{0x14,0x08,0x3e,0x08,0x14},{0x08,0x08,0x3e,0x08,0x08},
        {0x00,0x50,0x30,0x00,0x00},{0x08,0x08,0x08,0x08,0x08},{0x00,0x60,0x60,0x00,0x00},{0x20,0x10,0x08,0x04,0x02},
        {0x3e,0x51,0x49,0x45,0x3e},{0x00,0x42,0x7f,0x40,0x00},{0x42,0x61,0x51,0x49,0x46},{0x21,0x41,0x45,0x4b,0x31},
        {0x18,0x14,0x12,0x7f,0x10},{0x27,0x45,0x45,0x45,0x39},{0x3c,0x4a,0x49,0x49,0x30},{0x01,0x71,0x09,0x05,0x03},
        {0x36,0x49,0x49,0x49,0x36},{0x06,0x49,0x49,0x29,0x1e},{0x00,0x36,0x36,0x00,0x00},{0x00,0x56,0x36,0x00,0x00},
        {0x08,0x14,0x22,0x41,0x00},{0x14,0x14,0x14,0x14,0x14},{0x00,0x41,0x22,0x14,0x08},{0x02,0x01,0x51,0x09,0x06},
        {0x32,0x49,0x79,0x41,0x3e},{0x7e,0x11,0x11,0x11,0x7e},{0x7f,0x49,0x49,0x49,0x36},{0x3e,0x41,0x41,0x41,0x22},
        {0x7f,0x41,0x41,0x22,0x1c},{0x7f,0x49,0x49,0x49,0x41},{0x7f,0x09,0x09,0x09,0x01},{0x3e,0x41,0x49,0x49,0x7a},
        {0x7f,0x08,0x08,0x08,0x7f},{0x00,0x41,0x7f,0x41,0x00},{0x20,0x40,0x41,0x3f,0x01},{0x7f,0x08,0x14,0x22,0x41},
        {0x7f,0x40,0x40,0x40,0x40},{0x7f,0x02,0x0c,0x02,0x7f},{0x7f,0x04,0x08,0x10,0x7f},{0x3e,0x41,0x41,0x41,0x3e},
        {0x7f,0x09,0x09,0x09,0x06},{0x3e,0x41,0x51,0x21,0x5e},{0x7f,0x09,0x19,0x29,0x46},{0x46,0x49,0x49,0x49,0x31},
        {0x01,0x01,0x7f,0x01,0x01},{0x3f,0x40,0x40,0x40,0x3f},{0x1f,0x20,0x40,0x20,0x1f},{0x3f,0x40,0x38,0x40,0x3f},
        {0x63,0x14,0x08,0x14,0x63},{0x07,0x08,0x70,0x08,0x07},{0x61,0x51,0x49,0x45,0x43},{0x00,0x7f,0x41,0x41,0x00},
        {0x02,0x04,0x08,0x10,0x20},{0x00,0x41,0x41,0x7f,0x00},{0x04,0x02,0x01,0x02,0x04},{0x40,0x40,0x40,0x40,0x40},
    };
    if (ch >= 'a' && ch <= 'z') ch -= 32;
    if (ch < 32 || ch > 95) ch = ' ';
    const uint8_t *g = k_font[ch - 32];
    for (int cx = 0; cx < 5; cx++) {
        uint8_t bits = g[cx];
        for (int cy = 0; cy < 7; cy++) {
            if (bits & (1u << cy)) {
                int px_x = x0 + cx;
                int px_y = y0 + cy;
                if (px_x >= 0 && px_x < w && px_y >= 0 && px_y < h)
                    px[px_y * w + px_x] = col;
            }
        }
    }
}

static void hud_draw_str(uint32_t *px, int w, int h, int x, int y, const char *s, uint32_t col)
{
    for (int i = 0; s[i] != '\0'; i++)
        hud_draw_char(px, w, h, x + i * 6, y, s[i], col);
}

static bool ensure_debug_hud_pipeline(s_metal_state *m, MTLPixelFormat fmt)
{
    if (m->debug_hud_pso != nil)
        return true;
    static const char k_hud_msl[] =
        "#include <metal_stdlib>\n"
        "using namespace metal;\n"
        "struct VOut { float4 pos [[position]]; float2 uv; };\n"
        "vertex VOut hud_vs(uint vid [[vertex_id]]) {\n"
        "    float2 p[6] = { float2(0,0), float2(1,0), float2(0,1), float2(1,0), float2(1,1), float2(0,1) };\n"
        "    VOut o; o.uv = p[vid];\n"
        "    o.pos = float4(p[vid].x * 2.0 - 1.0, 1.0 - p[vid].y * 2.0, 0.0, 1.0);\n"
        "    return o;\n"
        "}\n"
        "fragment float4 hud_fs(VOut in [[stage_in]], texture2d<float> t [[texture(0)]]) {\n"
        "    constexpr sampler s(filter::nearest);\n"
        "    return t.sample(s, in.uv);\n"
        "}\n";
    NSError *err = nil;
    id<MTLLibrary> lib = [m->device newLibraryWithSource:[NSString stringWithUTF8String:k_hud_msl] options:nil error:&err];
    if (lib == nil)
        return false;
    MTLRenderPipelineDescriptor *rpd = [[MTLRenderPipelineDescriptor alloc] init];
    rpd.vertexFunction = [lib newFunctionWithName:@"hud_vs"];
    rpd.fragmentFunction = [lib newFunctionWithName:@"hud_fs"];
    rpd.colorAttachments[0].pixelFormat = fmt;
    rpd.colorAttachments[0].blendingEnabled = YES;
    rpd.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
    rpd.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    rpd.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
    rpd.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    m->debug_hud_pso = [m->device newRenderPipelineStateWithDescriptor:rpd error:&err];
    return m->debug_hud_pso != nil;
}

static void render_debug_hud_overlay(s_metal_state *m, id<MTLTexture> dst_tex, uint32_t sw, uint32_t sh)
{
    const bool ui_open = (__atomic_load_n(&g_metal_debug_ui_open, __ATOMIC_ACQUIRE) != 0);
    const uint64_t now = metal_now_ns();
    char toast[160] = {};
    char gip[128] = {};
    bool has_toast = false;
    pthread_mutex_lock(&g_metal_hud_mtx);
    if (now < g_metal_toast_until_ns && g_metal_toast_text[0] != '\0') {
        snprintf(toast, sizeof(toast), "%s", g_metal_toast_text);
        has_toast = true;
    }
    snprintf(gip, sizeof(gip), "%s", g_metal_gip_summary);
    pthread_mutex_unlock(&g_metal_hud_mtx);

    if (!ui_open && !has_toast)
        return;
    if (!ensure_debug_hud_pipeline(m, dst_tex.pixelFormat))
        return;

    const int hw = 390;
    const int hh = ui_open ? 170 : 28;
    if (m->debug_hud_tex == nil || (int)m->debug_hud_tex.width != hw || (int)m->debug_hud_tex.height != hh) {
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                                    width:(NSUInteger)hw
                                                                                   height:(NSUInteger)hh
                                                                                mipmapped:NO];
        td.usage = MTLTextureUsageShaderRead;
        td.storageMode = MTLStorageModeShared;
        m->debug_hud_tex = [m->device newTextureWithDescriptor:td];
    }
    if (m->debug_hud_tex == nil)
        return;

    m->debug_hud_pixels.assign((size_t)(hw * hh), 0xD8141820u); // RGBA translucent dark bg
    uint32_t *px = m->debug_hud_pixels.data();
    const uint32_t c_white = 0xFFF2F5F8u;
    const uint32_t c_cyan  = 0xFFFFD040u; // ABGR -> cyan/gold
    const uint32_t c_green = 0xFF60E870u;
    const uint32_t c_gray  = 0xFF9AA4B0u;

    if (!ui_open) {
        hud_draw_rect(px, hw, hh, 0, 0, hw, 2, c_cyan);
        hud_draw_str(px, hw, hh, 8, 10, toast, c_green);
    } else {
        hud_draw_rect(px, hw, hh, 0, 0, hw, 2, c_cyan);
        hud_draw_str(px, hw, hh, 8, 8, "HALO 3 METAL DEBUG UI  (F9 / BACK+Y)", c_cyan);
        char stats[128];
        const uint32_t vram_mb = (uint32_t)([m->device currentAllocatedSize] / (1024ull * 1024ull));
        const uint32_t pso_cnt = __atomic_load_n(&m->pipelines_created, __ATOMIC_RELAXED);
        const uint32_t vfx_err = __atomic_load_n(&g_metal_vfx_err_count, __ATOMIC_RELAXED);
        snprintf(stats, sizeof(stats), "FPS %.1f  GPU %.1fMS  VRAM %uMB  PSO %u  ERR %u",
                 m->perf_last_fps, (double)m->stats.gpu_frame_ms, vram_mb, pso_cnt, vfx_err);
        hud_draw_str(px, hw, hh, 8, 22, stats, c_gray);
        hud_draw_rect(px, hw, hh, 8, 34, hw - 16, 1, 0xFF3A4452u);

        const int sel = __atomic_load_n(&g_metal_debug_ui_sel, __ATOMIC_RELAXED);
        const bool ring_on = (__atomic_load_n(&g_metal_replay_ring_enabled, __ATOMIC_ACQUIRE) != 0);
        const bool vfx_on = (metal_vfx_diag_enabled() != 0);
        const bool gip_on = (__atomic_load_n(&g_metal_gip_mon_enabled, __ATOMIC_ACQUIRE) != 0);
        char rows[6][64];
        snprintf(rows[0], sizeof(rows[0]), "CAPTURE PNG+120F+TRACE    [F12 / SHARE]");
        snprintf(rows[1], sizeof(rows[1]), "%s", ring_on ? "SAVE REPLAY RING 120F     [F10]" : "BURST CAPTURE 30 FRAMES   [F10]");
        snprintf(rows[2], sizeof(rows[2]), "ROLLING REPLAY RING 120F: %s", ring_on ? "ON" : "OFF");
        snprintf(rows[3], sizeof(rows[3]), "CAPTURE .GPUTRACE (XCODE) [F11]");
        snprintf(rows[4], sizeof(rows[4]), "VFX SHADER DIAG LOG     : %s", vfx_on ? "ON" : "OFF");
        snprintf(rows[5], sizeof(rows[5]), "GIP SHARE MONITOR       : %s", gip_on ? "ON" : "OFF");

        for (int i = 0; i < 6; i++) {
            int ry = 42 + i * 16;
            if (i == sel)
                hud_draw_rect(px, hw, hh, 6, ry - 2, hw - 12, 12, 0xFF364860u);
            char line[72];
            snprintf(line, sizeof(line), "%c %s", (i == sel) ? '>' : ' ', rows[i]);
            hud_draw_str(px, hw, hh, 8, ry, line, (i == sel) ? c_cyan : c_white);
        }
        if (gip_on) {
            hud_draw_str(px, hw, hh, 8, 144, gip, c_green);
        } else if (has_toast) {
            hud_draw_str(px, hw, hh, 8, 144, toast, c_green);
        } else {
            hud_draw_str(px, hw, hh, 8, 144, "UP/DOWN: SELECT   ENTER/A: RUN   ESC/B: CLOSE", c_gray);
        }
    }

    [m->debug_hud_tex replaceRegion:MTLRegionMake2D(0, 0, (NSUInteger)hw, (NSUInteger)hh)
                       mipmapLevel:0
                         withBytes:px
                       bytesPerRow:(NSUInteger)(hw * 4)];

    end_active_encoder(m);
    MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
    rpd.colorAttachments[0].texture = dst_tex;
    rpd.colorAttachments[0].loadAction = MTLLoadActionLoad;
    rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLRenderCommandEncoder> enc = [m->active_cb renderCommandEncoderWithDescriptor:rpd];
    if (enc == nil)
        return;
    const double scale = (sw >= 1920u) ? 2.0 : 1.35;
    [enc setRenderPipelineState:m->debug_hud_pso];
    [enc setViewport:MTLViewport{ 18.0, 18.0, (double)hw * scale, (double)hh * scale, 0.0, 1.0 }];
    [enc setFragmentTexture:m->debug_hud_tex atIndex:0];
    [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:6];
    [enc endEncoding];
}

void op_cmd_blit_to_swapchain(s_gpu_backend *gpu, s_gpu_render_target *target)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->recording == 0 || m->active_cb == nil || target == 0 || target->color == 0)
        return;
    if (m->current_drawable == nil || m->swapchain_image == 0 || m->swapchain_image->texture == nil) {
        log_text(m, "metal: cmd_blit_to_swapchain called before swapchain_acquire");
        return;
    }

    @autoreleasepool {
        end_render_pass_if_active(m);

        s_gpu_image *src = target->color;
        s_gpu_image *dst = m->swapchain_image;
        const uint32_t sw = dst->desc.width != 0u ? dst->desc.width : m->swapchain_width;
        const uint32_t sh = dst->desc.height != 0u ? dst->desc.height : m->swapchain_height;
        const uint32_t tw = target->width != 0u ? target->width : src->desc.width;
        const uint32_t th = target->height != 0u ? target->height : src->desc.height;
        if (sw == 0u || sh == 0u || tw == 0u || th == 0u)
            return;

        if (sw == tw && sh == th && src->pixel_format == dst->pixel_format) {
            id<MTLBlitCommandEncoder> blit = ensure_blit_encoder(m, "cmd_blit_to_swapchain");
            if (blit == nil)
                return;
            [blit copyFromTexture:src->texture
                      sourceSlice:0
                      sourceLevel:0
                     sourceOrigin:MTLOriginMake(0, 0, 0)
                       sourceSize:MTLSizeMake(tw, th, 1)
                        toTexture:dst->texture
                 destinationSlice:0
                 destinationLevel:0
                destinationOrigin:MTLOriginMake(0, 0, 0)];
            maybe_capture_swapchain_screenshot(m, dst->texture, sw, sh, src->texture, tw, th);
            render_debug_hud_overlay(m, dst->texture, sw, sh);
            return;
        }

        // Preserve display aspect ratio (16:9 for Halo 3's 1152x640 9:5 back buffer, else target's own aspect).
        uint32_t dst_x = 0u, dst_y = 0u, dst_w = sw, dst_h = sh;
        const uint64_t aspect_num = ((uint64_t)tw * 5u == (uint64_t)th * 9u) ? 16u : (uint64_t)tw;
        const uint64_t aspect_den = ((uint64_t)tw * 5u == (uint64_t)th * 9u) ? 9u : (uint64_t)th;
        if ((uint64_t)sw * aspect_den > (uint64_t)sh * aspect_num) {
            dst_h = sh;
            dst_w = (uint32_t)(((uint64_t)sh * aspect_num + aspect_den / 2u) / aspect_den);
            if (dst_w == 0u)
                dst_w = 1u;
            if (dst_w > sw)
                dst_w = sw;
            dst_x = (sw - dst_w) / 2u;
        } else if ((uint64_t)sw * aspect_den < (uint64_t)sh * aspect_num) {
            dst_w = sw;
            dst_h = (uint32_t)(((uint64_t)sw * aspect_den + aspect_num / 2u) / aspect_num);
            if (dst_h == 0u)
                dst_h = 1u;
            if (dst_h > sh)
                dst_h = sh;
            dst_y = (sh - dst_h) / 2u;
        }

        end_active_encoder(m);
        id<MTLTexture> blit_src_tex = (src->sampled_view != nil ? src->sampled_view : src->texture);
        if (dst_w > tw && dst_h > th &&
            ensure_metalfx_scaler(m, tw, th, dst_w, dst_h, blit_src_tex.pixelFormat, dst->pixel_format)) {
            if (@available(macOS 13.0, *)) {
                m->metalfx_scaler.colorTexture = blit_src_tex;
                m->metalfx_scaler.inputContentWidth = tw;
                m->metalfx_scaler.inputContentHeight = th;
                const bool direct_dst = (dst_x == 0u && dst_y == 0u && dst_w == sw && dst_h == sh &&
                                         (dst->texture.usage & MTLTextureUsageShaderWrite) != 0);
                if (direct_dst) {
                    m->metalfx_scaler.outputTexture = dst->texture;
                    [m->metalfx_scaler encodeToCommandBuffer:m->active_cb];
                    maybe_capture_swapchain_screenshot(m, dst->texture, sw, sh, src->texture, tw, th);
                    render_debug_hud_overlay(m, dst->texture, sw, sh);
                    return;
                }
                if (m->metalfx_out_tex == nil || m->metalfx_out_tex.width != dst_w ||
                    m->metalfx_out_tex.height != dst_h || m->metalfx_out_tex.pixelFormat != dst->pixel_format) {
                    MTLTextureDescriptor *td =
                        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:dst->pixel_format
                                                                           width:dst_w
                                                                          height:dst_h
                                                                       mipmapped:NO];
                    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
                    td.storageMode = MTLStorageModePrivate;
                    m->metalfx_out_tex = [m->device newTextureWithDescriptor:td];
                }
                if (m->metalfx_out_tex != nil) {
                    m->metalfx_scaler.outputTexture = m->metalfx_out_tex;
                    [m->metalfx_scaler encodeToCommandBuffer:m->active_cb];
                    blit_src_tex = m->metalfx_out_tex;
                }
            }
        }
        if (!ensure_blit_pipeline(m, dst->pixel_format))
            return;

        MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
        rpd.colorAttachments[0].texture = dst->texture;
        rpd.colorAttachments[0].level = 0;
        rpd.colorAttachments[0].slice = 0;
        if (dst_w < sw || dst_h < sh) {
            rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
            rpd.colorAttachments[0].clearColor = MTLClearColorMake(0.0, 0.0, 0.0, 1.0);
        } else {
            rpd.colorAttachments[0].loadAction = MTLLoadActionDontCare;
        }
        rpd.colorAttachments[0].storeAction = MTLStoreActionStore;

        id<MTLRenderCommandEncoder> enc = [m->active_cb renderCommandEncoderWithDescriptor:rpd];
        if (enc == nil)
            return;
        [enc setRenderPipelineState:m->blit_pso];
        [enc setViewport:MTLViewport{ (double)dst_x, (double)dst_y, (double)dst_w, (double)dst_h, 0.0, 1.0 }];
        const float uv[4] = { 0.0f, 0.0f, 1.0f, 1.0f };
        [enc setVertexBytes:uv length:sizeof(uv) atIndex:0];
        [enc setFragmentTexture:blit_src_tex atIndex:0];
        [enc setFragmentSamplerState:m->blit_sampler atIndex:0];
        [enc drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [enc endEncoding];
        maybe_capture_swapchain_screenshot(m, dst->texture, sw, sh, src->texture, tw, th);
        render_debug_hud_overlay(m, dst->texture, sw, sh);
    }
}

gpu_result op_swapchain_present(s_gpu_backend *gpu)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->queue == nil)
        return k_gpu_error;
    if (m->layer == nil || !m->swapchain_active)
        return k_gpu_surface_lost;

    @autoreleasepool {
        if (m->recording != 0 && m->active_cb != nil && m->current_drawable != nil && !m->drawable_presented) {
            end_active_encoder(m);
            m->rendering = 0u;
            m->rendering_width = 0u;
            m->rendering_height = 0u;
            [m->active_cb presentDrawable:m->current_drawable];
            m->drawable_presented = true;
            m->present_pending = false;
            release_swapchain_drawable_refs(m);
            return k_gpu_ok;
        }
        if (m->present_pending) {
            m->present_pending = false;
            return k_gpu_ok;
        }
        if (m->recording == 0 && m->current_drawable != nil && !m->drawable_presented) {
            id<MTLCommandBuffer> cb = [m->queue commandBuffer];
            if (cb == nil)
                return k_gpu_error;
            [cb presentDrawable:m->current_drawable];
            [cb commit];
            m->drawable_presented = true;
            m->present_pending = false;
            release_swapchain_drawable_refs(m);
            return k_gpu_ok;
        }
        log_text(m, "metal: swapchain_present without an acquired drawable");
        return k_gpu_error;
    }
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

        {
            pthread_mutexattr_t attr;
            if (pthread_mutexattr_init(&attr) == 0) {
                pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE);
                m->has_compiler_mutex = (pthread_mutex_init(&m->compiler_mutex, &attr) == 0);
                pthread_mutexattr_destroy(&attr);
            }
            if (!m->has_compiler_mutex)
                m->has_compiler_mutex = (pthread_mutex_init(&m->compiler_mutex, 0) == 0);
            m->has_ds_cache_mutex = (pthread_mutex_init(&m->ds_cache_mutex, 0) == 0);
            m->has_live_buffers_mutex = (pthread_mutex_init(&m->live_buffers_mutex, 0) == 0);
    m->storage_fence = [m->device newFence];
    if (const char *pg = getenv("HALO3_PROFILE_GPU_FRAME"))
        m->profile_gpu_frame = (uint32_t)strtoul(pg, 0, 10);
        }

        id<MTLDevice> dev = select_metal_device(m, info);
        if (dev == nil) {
            log_text(m, "metal: failed to find a Metal GPU device");
            delete m;
            free(self);
            return k_gpu_unsupported;
        }
        m->device = dev;
        m->is_intel_gpu =
            (dev.name != nil && [dev.name rangeOfString:@"Intel" options:NSCaseInsensitiveSearch].location != NSNotFound);
        m->intel_visibility_counter_pair = m->is_intel_gpu;

        id<MTLCommandQueue> queue = [dev newCommandQueue];
        if (queue == nil) {
            log_text(m, "metal: failed to create MTLCommandQueue on %s", dev.name.UTF8String);
            delete m;
            free(self);
            return k_gpu_error;
        }
        m->queue = queue;
        init_binary_archive(m, dev, info);
        m->frame_count = resolve_frame_count(info);
        for (uint32_t i = 0; i < m->frame_count; i++) {
            m->frames[i].semaphore = dispatch_semaphore_create(1);
            if (m->frames[i].semaphore == nil) {
                log_text(m, "metal: failed to create frame semaphore %u", i);
                op_destroy(&self->base);
                return k_gpu_error;
            }
            m->frames[i].visibility_buf =
                [dev newBufferWithLength:(NSUInteger)k_metal_occlusion_slots * sizeof(uint64_t)
                                 options:MTLResourceStorageModeShared];
            if (m->frames[i].visibility_buf != nil && m->frames[i].visibility_buf.contents != 0) {
                memset(m->frames[i].visibility_buf.contents, 0,
                       (size_t)k_metal_occlusion_slots * sizeof(uint64_t));
            } else {
                log_text(m, "metal: failed to allocate occlusion visibility buffer %u", i);
            }
        }

        self->m = m;
        self->base.ops = &k_ops;
        self->base.frame_index_ptr = &m->frame_index;
        self->base.rendering_ptr = &m->rendering;
        self->base.rendering_width_ptr = &m->rendering_width;
        self->base.rendering_height_ptr = &m->rendering_height;

        populate_caps(&self->base.caps, dev, info);
        m->has_bda = (self->base.caps.buffer_device_address != 0u);

#if defined(HALO3_HAS_HELPERS_MSL) && HALO3_HAS_HELPERS_MSL
        compile_helper_pipelines(m);
#endif

        if (info != 0 && (info->window_system & METAL_CREATE_INFO_LAYER_FLAG) != 0u) {
            const struct s_metal_gpu_backend_create_info *minfo =
                (const struct s_metal_gpu_backend_create_info *)info;
            if (minfo->ca_metal_layer != 0)
                metal_gpu_backend_set_layer(&self->base, minfo->ca_metal_layer);
        }

        log_text(m, "metal: %s (Metal %u.%u, %s, argbuf tier %u, rwTier %u, BDA=%u, BC=%u, D24S8=%u)",
                 self->base.caps.device_name,
                 self->base.caps.api_major,
                 self->base.caps.api_minor,
                 dev.isLowPower ? "low-power" : "discrete",
                 (unsigned)dev.argumentBuffersSupport + 1u,
                 (unsigned)dev.readWriteTextureSupport,
                 self->base.caps.buffer_device_address,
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

void metal_gpu_backend_set_layer(s_gpu_backend *gpu, void *ca_metal_layer)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0)
        return;
    @autoreleasepool {
        if (ca_metal_layer == 0) {
            op_swapchain_destroy(gpu);
            m->layer = nil;
            return;
        }
        CAMetalLayer *new_layer = (__bridge CAMetalLayer *)ca_metal_layer;
        if (m->layer == new_layer)
            return;
        op_swapchain_destroy(gpu);
        m->layer = new_layer;
        m->layer.device = m->device;
        m->layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
        m->layer.framebufferOnly = NO;
    }
}

gpu_result metal_swapchain_resize(s_gpu_backend *gpu, uint32_t width, uint32_t height)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->layer == nil)
        return k_gpu_surface_lost;
    if (width == 0u || height == 0u)
        return k_gpu_ok;
    @autoreleasepool {
        if (m->swapchain_active)
            op_wait_idle(gpu);
        release_swapchain_drawable_refs(m);
        configure_metal_layer(m, width, height, m->swapchain_vsync);
        m->swapchain_width = width;
        m->swapchain_height = height;
        m->swapchain_active = true;
        return k_gpu_ok;
    }
}

s_gpu_image *metal_swapchain_current_image(s_gpu_backend *gpu)
{
    s_metal_state *m = mtl(gpu);
    if (m == 0 || m->current_drawable == nil || m->swapchain_image == 0 || m->swapchain_image->texture == nil)
        return 0;
    return m->swapchain_image;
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

gpu_shader metal_shader_create_msl(s_gpu_backend *gpu, const void *source, size_t size, const char *entry_point)
{
    return (gpu_shader)compile_msl_shader(mtl(gpu), source, size, entry_point);
}

void metal_shader_destroy(s_gpu_backend *gpu, gpu_shader shader)
{
    (void)gpu;
    if (shader == GPU_NULL_HANDLE)
        return;
    s_metal_shader *sh = (s_metal_shader *)shader;
    sh->default_function = nil;
    sh->functions.clear();
    sh->bindings.clear();
    sh->library = nil;
    delete sh;
}

void metal_shader_set_bindings(gpu_shader shader, const struct s_metal_binding_entry *entries, uint32_t count)
{
    if (shader == GPU_NULL_HANDLE)
        return;
    s_metal_shader *sh = (s_metal_shader *)shader;
    if (entries == 0 || count == 0u) {
        sh->bindings.clear();
        return;
    }
    sh->bindings.assign(entries, entries + count);
}

gpu_bind_layout metal_bind_layout_create(s_gpu_backend *gpu, const struct s_metal_bind_layout_entry *entries,
                                         uint32_t entry_count)
{
    (void)gpu;
    s_metal_bind_layout *layout = new (std::nothrow) s_metal_bind_layout{};
    if (layout == 0)
        return GPU_NULL_HANDLE;
    if (entries != 0 && entry_count > 0u) {
        layout->entries.assign(entries, entries + entry_count);
        std::sort(layout->entries.begin(), layout->entries.end(),
                  [](const s_metal_bind_layout_entry &a, const s_metal_bind_layout_entry &b) {
                      return a.binding < b.binding;
                  });
        for (const s_metal_bind_layout_entry &e : layout->entries) {
            if (e.type == k_gpu_binding_uniform_buffer_dynamic)
                layout->dynamic_buffer_count++;
        }
    }
    return (gpu_bind_layout)layout;
}

void metal_bind_layout_destroy(s_gpu_backend *gpu, gpu_bind_layout layout)
{
    (void)gpu;
    if (layout == GPU_NULL_HANDLE)
        return;
    delete (s_metal_bind_layout *)layout;
}

gpu_pipeline_layout metal_pipeline_layout_create(s_gpu_backend *gpu, const gpu_bind_layout *layouts,
                                                 uint32_t layout_count)
{
    (void)gpu;
    s_metal_pipeline_layout *pl = new (std::nothrow) s_metal_pipeline_layout{};
    if (pl == 0)
        return GPU_NULL_HANDLE;
    pl->set_count = layout_count <= 4u ? layout_count : 4u;
    for (uint32_t i = 0u; i < pl->set_count; i++)
        pl->sets[i] = (s_metal_bind_layout *)layouts[i];
    return (gpu_pipeline_layout)pl;
}

void metal_pipeline_layout_destroy(s_gpu_backend *gpu, gpu_pipeline_layout layout)
{
    (void)gpu;
    if (layout == GPU_NULL_HANDLE)
        return;
    delete (s_metal_pipeline_layout *)layout;
}

s_gpu_pipeline *metal_compute_pipeline_create(s_gpu_backend *gpu, gpu_shader module, const char *entry,
                                              gpu_pipeline_layout layout, uint32_t tg_x, uint32_t tg_y,
                                              uint32_t tg_z)
{
    gpu_pipeline_handle h = create_compute_handle_internal(mtl(gpu), module, entry, layout, tg_x, tg_y, tg_z);
    if (h == GPU_NULL_HANDLE)
        return 0;
    return op_pipeline_adopt(gpu, h, layout, k_gpu_bind_compute);
}

s_gpu_pipeline *metal_graphics_pipeline_create(s_gpu_backend *gpu, const struct s_gpu_shader_stage *stages,
                                               uint32_t stage_count, gpu_pipeline_layout layout,
                                               const struct s_gpu_graphics_state *state,
                                               uint32_t patch_control_points, uint32_t alpha_test_enable)
{
    return create_graphics_pipeline_internal(mtl(gpu), stages, stage_count, layout, state, patch_control_points,
                                             alpha_test_enable != 0u);
}

uint32_t metal_backend_helper_pipeline_count(const s_gpu_backend *gpu)
{
    if (gpu == 0)
        return 0u;
    const s_metal_state *m = mtl(gpu);
    if (m == 0)
        return 0u;
    return (uint32_t)m->helper_pipelines.size();
}

} // extern "C"
