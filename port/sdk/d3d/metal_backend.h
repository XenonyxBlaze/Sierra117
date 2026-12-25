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

/* Renderer selection identifier (extends e_gpu_renderer in gpu_backend.h). */
#define k_gpu_renderer_metal 3u

/* Window system identifier for Cocoa/Metal CAMetalLayer surfaces (extends e_gpu_window_system). */
#define k_gpu_window_system_cocoa 6u
#define k_gpu_window_system_metal 6u

/* Optional extended create-info flag indicating s_metal_gpu_backend_create_info is passed
 * so metal_gpu_backend_create can attach ca_metal_layer at creation time. */
#define METAL_CREATE_INFO_LAYER_FLAG 0x80000000u

struct s_metal_gpu_backend_create_info {
    struct s_gpu_backend_create_info base;
    void *ca_metal_layer;
};

/* Shader pack module format for Metal Shading Language ("MSL " little-endian). */
#define SHADER_PACK_MODULE_FORMAT_MSL 0x204c534du

/* Creates and initializes a Metal 3 GPU backend instance.
 * Selection honors HALO3_METAL_DEVICE=<index> (falling back to info->device_index,
 * then discrete GPU -> integrated GPU -> MTLCreateSystemDefaultDevice()). */
gpu_result metal_gpu_backend_create(const struct s_gpu_backend_create_info *info,
                                    s_gpu_backend **out_backend);

/* Destroys a Metal GPU backend created by metal_gpu_backend_create. */
void metal_gpu_backend_destroy(s_gpu_backend *gpu);

/* Attaches or replaces the CAMetalLayer* (void *) used for swapchain presentation. */
void metal_gpu_backend_set_layer(s_gpu_backend *gpu, void *ca_metal_layer);

/* Resizes an active CAMetalLayer swapchain without tearing down the surface. */
gpu_result metal_swapchain_resize(s_gpu_backend *gpu, uint32_t width, uint32_t height);

/* Returns the s_gpu_image wrapping the currently acquired CAMetalDrawable texture, or NULL. */
s_gpu_image *metal_swapchain_current_image(s_gpu_backend *gpu);

/* Translates an e_gpu_format value into its runtime MTLPixelFormat (as uint32_t),
 * accounting for device capabilities such as Depth24Stencil8 and BC compression. */
uint32_t metal_pixel_format_from_gpu(const s_gpu_backend *gpu, uint32_t format);

/* Dynamic state helpers for Metal 3 render command encoders. */
void metal_cmd_set_blend_constants(s_gpu_backend *gpu, const float constants[4]);

/* Requests a PNG screenshot of the next presented swapchain frame (thread-safe). */
void metal_request_screenshot(void);

/* Requests a burst PNG capture of the next frame_count frames (or flushes the rolling replay ring if active). */
void metal_request_burst_capture(uint32_t frame_count);

/* Requests a programmatic Xcode Metal GPU trace (.gputrace) of the next full frame. */
void metal_request_gpu_trace(void);

/* In-game Debug & Capture UI overlay controls (F9 / controller Back+Y). */
int metal_debug_ui_is_open(void);
void metal_debug_ui_toggle(void);
void metal_debug_ui_nav(int action); /* 0=up, 1=down, 2=activate, 3=close */
void metal_debug_set_gip_info(const char *summary);
void metal_cmd_set_stencil_reference(s_gpu_backend *gpu, uint32_t front_ref, uint32_t back_ref);
void metal_cmd_set_depth_bias(s_gpu_backend *gpu, float constant_factor, float slope_factor, float clamp);

/* Standalone MSL shader compilation, bind-layout, and compute pipeline helpers. */
struct s_metal_bind_layout_entry {
    uint32_t binding;
    uint32_t type;   /* e_gpu_binding_type */
    uint32_t stages; /* e_gpu_stage bitmask (0 = all stages) */
    uint32_t count;  /* array element count (0 or 1 = 1) */
};

/* Per-shader binding remap table entry: maps Vulkan (set, binding) to spirv-cross's
 * compacted MSL [[buffer(N)]], [[texture(N)]], or [[sampler(N)]] slot index. */
enum e_metal_binding_kind {
    k_metal_binding_buffer = 0,
    k_metal_binding_texture = 1,
    k_metal_binding_sampler = 2,
};

struct s_metal_binding_entry {
    uint8_t set;
    uint16_t binding;
    uint8_t kind; /* e_metal_binding_kind */
    uint16_t metal_index;
};

gpu_shader metal_shader_create_msl(s_gpu_backend *gpu, const void *source, size_t size, const char *entry_point);
void metal_shader_destroy(s_gpu_backend *gpu, gpu_shader shader);
void metal_shader_set_bindings(gpu_shader shader, const struct s_metal_binding_entry *entries, uint32_t count);

gpu_bind_layout metal_bind_layout_create(s_gpu_backend *gpu, const struct s_metal_bind_layout_entry *entries,
                                         uint32_t entry_count);
void metal_bind_layout_destroy(s_gpu_backend *gpu, gpu_bind_layout layout);

gpu_pipeline_layout metal_pipeline_layout_create(s_gpu_backend *gpu, const gpu_bind_layout *layouts,
                                                 uint32_t layout_count);
void metal_pipeline_layout_destroy(s_gpu_backend *gpu, gpu_pipeline_layout layout);

s_gpu_pipeline *metal_compute_pipeline_create(s_gpu_backend *gpu, gpu_shader module, const char *entry,
                                              gpu_pipeline_layout layout, uint32_t tg_x, uint32_t tg_y,
                                              uint32_t tg_z);

/* Creates a graphics pipeline with an explicit [[function_constant(0)]] (alpha_test_enable)
 * specialization flag for the fragment stage (0 = false, nonzero = true). */
s_gpu_pipeline *metal_graphics_pipeline_create(s_gpu_backend *gpu, const struct s_gpu_shader_stage *stages,
                                               uint32_t stage_count, gpu_pipeline_layout layout,
                                               const struct s_gpu_graphics_state *state,
                                               uint32_t patch_control_points, uint32_t alpha_test_enable);

/* Returns the number of precompiled helper compute pipelines cached on the Metal backend. */
uint32_t metal_backend_helper_pipeline_count(const s_gpu_backend *gpu);

#ifdef __cplusplus
}
#endif

#endif /* PORT_D3D_METAL_BACKEND_H */
