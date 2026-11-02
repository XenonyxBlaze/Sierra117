#ifndef PORT_D3D_METAL_BACKEND_H
#define PORT_D3D_METAL_BACKEND_H

/*
 * Native Metal 3 GPU backend for macOS (x86_64 / arm64) implementing the
 * port/sdk/d3d/gpu_backend.h seam over id<MTLDevice> and id<MTLCommandQueue>.
 */

#include "gpu_backend.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Backend kind identifier (extends e_gpu_backend_kind in gpu_backend.h). */
#define k_gpu_backend_metal 3u

/* Shader pack module format for Metal Shading Language ("MSL " little-endian). */
#define SHADER_PACK_MODULE_FORMAT_MSL 0x204c534du

/* Creates and initializes a Metal 3 GPU backend instance.
 * Selection honors HALO3_METAL_DEVICE=<index> (falling back to info->device_index,
 * then discrete GPU -> integrated GPU -> MTLCreateSystemDefaultDevice()). */
gpu_result metal_gpu_backend_create(const struct s_gpu_backend_create_info *info,
                                    s_gpu_backend **out_backend);

/* Destroys a Metal GPU backend created by metal_gpu_backend_create. */
void metal_gpu_backend_destroy(s_gpu_backend *gpu);

/* Translates an e_gpu_format value into its runtime MTLPixelFormat (as uint32_t),
 * accounting for device capabilities such as Depth24Stencil8 and BC compression. */
uint32_t metal_pixel_format_from_gpu(const s_gpu_backend *gpu, uint32_t format);

/* Dynamic state helpers for Metal 3 render command encoders. */
void metal_cmd_set_blend_constants(s_gpu_backend *gpu, const float constants[4]);
void metal_cmd_set_stencil_reference(s_gpu_backend *gpu, uint32_t front_ref, uint32_t back_ref);
void metal_cmd_set_depth_bias(s_gpu_backend *gpu, float constant_factor, float slope_factor, float clamp);

#ifdef __cplusplus
}
#endif

#endif /* PORT_D3D_METAL_BACKEND_H */
