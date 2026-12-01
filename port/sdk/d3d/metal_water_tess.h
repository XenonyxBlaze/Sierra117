#ifndef PORT_D3D_METAL_WATER_TESS_H
#define PORT_D3D_METAL_WATER_TESS_H

/*
 * Metal 3 hardware water tessellation helpers for Halo 3 (`shaders\water`):
 *   - Converts per-patch float[4] (edge0..2, inside), float[3] (edge0..2), or
 *     Xenos `water_tessellation` (module 1038) uint32[3] factor buffers into
 *     `MTLTriangleTessellationFactorsHalf` (8 bytes per patch).
 *   - Configures `MTLRenderPipelineDescriptor` for module 1036
 *     (`[[ patch(triangle, 0) ]]`, zero control points, BDA vertex fetch).
 *   - Compiles and dispatches the native MSL factor-conversion compute kernel.
 */

#include <stddef.h>
#include <stdint.h>

#ifdef __OBJC__
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#endif

#define METAL_WATER_TESS_MAX_FACTOR   16u
#define METAL_WATER_TESS_FACTOR_BYTES 8u
#define METAL_WATER_TESS_ENTRY_POINT  "water_tess_factors"

enum e_metal_water_tess_input_mode {
    k_metal_water_tess_input_float4 = 0,      /* float[4]/patch: (edge0, edge1, edge2, inside) */
    k_metal_water_tess_input_float3 = 1,      /* float[3]/patch: (edge0, edge1, edge2), inside = min */
    k_metal_water_tess_input_xenos_u32x3 = 2, /* Xenos 1038 uint32[3]/patch: endian-swap + 1.0f, inside = min */
};

enum e_metal_water_tess_endian {
    k_metal_water_tess_endian_none = 0,
    k_metal_water_tess_endian_8in16 = 1,
    k_metal_water_tess_endian_8in32 = 2,
    k_metal_water_tess_endian_16in32 = 3,
};

struct s_metal_water_tess_params {
    uint32_t patch_count;
    uint32_t input_mode;  /* e_metal_water_tess_input_mode */
    uint32_t endian_mode; /* e_metal_water_tess_endian (used for xenos_u32x3) */
    uint32_t remap_edges; /* 0 = direct (e0, e1, e2); 1 = Xenos (e1, e2, e0) for gl_TessCoord.zyx */
    float min_factor;     /* clamped to [1.0f, 16.0f] */
    float max_factor;     /* clamped to [min_factor, 16.0f] */
    uint32_t _pad0;
    uint32_t _pad1;
};

#ifdef __cplusplus
static_assert(sizeof(struct s_metal_water_tess_params) == 32u,
              "s_metal_water_tess_params must match MSL MetalWaterTessParams (32 bytes)");

inline constexpr char k_metal_water_tess_factors_msl[] = R"(
#include <metal_stdlib>
using namespace metal;

struct MetalWaterTessParams
{
    uint patch_count;
    uint input_mode;
    uint endian_mode;
    uint remap_edges;
    float min_factor;
    float max_factor;
    uint _pad0;
    uint _pad1;
};

static inline uint xenos_swap_u32(uint w, uint endian_mode)
{
    if (endian_mode == 1u) {
        return ((w & 0x00ff00ffu) << 8u) | ((w >> 8u) & 0x00ff00ffu);
    }
    if (endian_mode == 2u) {
        uint s8 = ((w & 0x00ff00ffu) << 8u) | ((w >> 8u) & 0x00ff00ffu);
        return (s8 << 16u) | (s8 >> 16u);
    }
    if (endian_mode == 3u) {
        return (w << 16u) | (w >> 16u);
    }
    return w;
}

static inline float clamp_tess_factor(float v, float lo, float hi)
{
    if (isnan(v))
        return lo;
    return fast::clamp(v, lo, hi);
}

kernel void water_tess_factors(const device uint *src_words [[buffer(0)]],
                               device MTLTriangleTessellationFactorsHalf *dst_factors [[buffer(1)]],
                               constant MetalWaterTessParams &params [[buffer(2)]],
                               uint tid [[thread_position_in_grid]])
{
    if (tid >= params.patch_count)
        return;

    float lo = clamp_tess_factor(params.min_factor, 1.0f, 16.0f);
    float hi = clamp_tess_factor(params.max_factor, lo, 16.0f);

    float e0 = lo;
    float e1 = lo;
    float e2 = lo;
    float inside = lo;

    if (params.input_mode == 0u) {
        uint base = tid * 4u;
        e0 = clamp_tess_factor(as_type<float>(src_words[base + 0u]), lo, hi);
        e1 = clamp_tess_factor(as_type<float>(src_words[base + 1u]), lo, hi);
        e2 = clamp_tess_factor(as_type<float>(src_words[base + 2u]), lo, hi);
        inside = clamp_tess_factor(as_type<float>(src_words[base + 3u]), lo, hi);
    } else if (params.input_mode == 1u) {
        uint base = tid * 3u;
        e0 = clamp_tess_factor(as_type<float>(src_words[base + 0u]), lo, hi);
        e1 = clamp_tess_factor(as_type<float>(src_words[base + 1u]), lo, hi);
        e2 = clamp_tess_factor(as_type<float>(src_words[base + 2u]), lo, hi);
        inside = fast::min(fast::min(e0, e1), e2);
    } else {
        uint base = tid * 3u;
        float f0 = as_type<float>(xenos_swap_u32(src_words[base + 0u], params.endian_mode)) + 1.0f;
        float f1 = as_type<float>(xenos_swap_u32(src_words[base + 1u], params.endian_mode)) + 1.0f;
        float f2 = as_type<float>(xenos_swap_u32(src_words[base + 2u], params.endian_mode)) + 1.0f;
        e0 = clamp_tess_factor(f0, lo, hi);
        e1 = clamp_tess_factor(f1, lo, hi);
        e2 = clamp_tess_factor(f2, lo, hi);
        inside = fast::min(fast::min(e0, e1), e2);
    }

    if (params.remap_edges != 0u) {
        dst_factors[tid].edgeTessellationFactor[0] = half(e1);
        dst_factors[tid].edgeTessellationFactor[1] = half(e2);
        dst_factors[tid].edgeTessellationFactor[2] = half(e0);
    } else {
        dst_factors[tid].edgeTessellationFactor[0] = half(e0);
        dst_factors[tid].edgeTessellationFactor[1] = half(e1);
        dst_factors[tid].edgeTessellationFactor[2] = half(e2);
    }
    dst_factors[tid].insideTessellationFactor = half(inside);
}
)";
#endif /* __cplusplus */

#ifdef __OBJC__

inline void metal_water_tess_configure_rpd(MTLRenderPipelineDescriptor *rpd)
{
    if (rpd == nil)
        return;
    rpd.tessellationPartitionMode = MTLTessellationPartitionModeFractionalEven;
    rpd.maxTessellationFactor = METAL_WATER_TESS_MAX_FACTOR;
    rpd.tessellationFactorScaleEnabled = NO;
    rpd.tessellationFactorFormat = MTLTessellationFactorFormatHalf;
    rpd.tessellationControlPointIndexType = MTLTessellationControlPointIndexTypeNone;
    rpd.tessellationFactorStepFunction = MTLTessellationFactorStepFunctionPerPatch;
    rpd.tessellationOutputWindingOrder = MTLWindingClockwise;
    rpd.inputPrimitiveTopology = MTLPrimitiveTopologyClassUnspecified;
}

inline id<MTLComputePipelineState> metal_water_tess_compile_kernel(id<MTLDevice> dev, NSError **err)
{
    if (err != 0)
        *err = nil;
    if (dev == nil)
        return nil;

    NSString *src = [[NSString alloc] initWithBytes:k_metal_water_tess_factors_msl
                                             length:sizeof(k_metal_water_tess_factors_msl) - 1u
                                           encoding:NSUTF8StringEncoding];
    if (src == nil)
        return nil;

    MTLCompileOptions *opts = [[MTLCompileOptions alloc] init];
    if ([dev supportsFamily:MTLGPUFamilyMetal3])
        opts.languageVersion = MTLLanguageVersion3_0;

    NSError *local_err = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:src options:opts error:&local_err];
    if (lib == nil) {
        if (err != 0)
            *err = local_err;
        return nil;
    }

    id<MTLFunction> fn = [lib newFunctionWithName:@METAL_WATER_TESS_ENTRY_POINT];
    if (fn == nil)
        return nil;

    id<MTLComputePipelineState> pso = [dev newComputePipelineStateWithFunction:fn error:&local_err];
    if (pso == nil && err != 0)
        *err = local_err;
    return pso;
}

inline void metal_water_tess_dispatch_factors_params(id<MTLComputeCommandEncoder> enc,
                                                     id<MTLComputePipelineState> pso,
                                                     id<MTLBuffer> src_buffer,
                                                     NSUInteger src_offset,
                                                     id<MTLBuffer> dst_buffer,
                                                     NSUInteger dst_offset,
                                                     const struct s_metal_water_tess_params *params)
{
    if (enc == nil || pso == nil || src_buffer == nil || dst_buffer == nil || params == 0 ||
        params->patch_count == 0u) {
        return;
    }

    [enc setComputePipelineState:pso];
    [enc setBuffer:src_buffer offset:src_offset atIndex:0u];
    [enc setBuffer:dst_buffer offset:dst_offset atIndex:1u];
    [enc setBytes:params length:sizeof(*params) atIndex:2u];

    const NSUInteger max_tg = pso.maxTotalThreadsPerThreadgroup;
    const NSUInteger tg_x = max_tg >= 64u ? 64u : (max_tg > 0u ? max_tg : 1u);
    const NSUInteger groups_x = ((NSUInteger)params->patch_count + tg_x - 1u) / tg_x;
    [enc dispatchThreadgroups:MTLSizeMake(groups_x, 1u, 1u)
        threadsPerThreadgroup:MTLSizeMake(tg_x, 1u, 1u)];
}

inline void metal_water_tess_dispatch_factors(id<MTLComputeCommandEncoder> enc,
                                              id<MTLComputePipelineState> pso,
                                              id<MTLBuffer> src_buffer,
                                              NSUInteger src_offset,
                                              id<MTLBuffer> dst_buffer,
                                              NSUInteger dst_offset,
                                              uint32_t patch_count,
                                              uint32_t input_mode
#ifdef __cplusplus
                                              = k_metal_water_tess_input_float4
#endif
                                              ,
                                              uint32_t endian_mode
#ifdef __cplusplus
                                              = k_metal_water_tess_endian_none
#endif
                                              ,
                                              uint32_t remap_edges
#ifdef __cplusplus
                                              = 0u
#endif
                                              ,
                                              float min_factor
#ifdef __cplusplus
                                              = 1.0f
#endif
                                              ,
                                              float max_factor
#ifdef __cplusplus
                                              = 16.0f
#endif
)
{
    struct s_metal_water_tess_params params = {};
    params.patch_count = patch_count;
    params.input_mode = input_mode;
    params.endian_mode = endian_mode;
    params.remap_edges = remap_edges;
    params.min_factor = min_factor;
    params.max_factor = max_factor;
    metal_water_tess_dispatch_factors_params(enc, pso, src_buffer, src_offset, dst_buffer, dst_offset, &params);
}

#endif /* __OBJC__ */

#endif /* PORT_D3D_METAL_WATER_TESS_H */
