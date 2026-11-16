#ifndef PORT_SHADERS_SHADER_PACK_MSL_BRIDGE_H
#define PORT_SHADERS_SHADER_PACK_MSL_BRIDGE_H

/*
 * Thread-safe singleton runtime cache bridging `.h3msl` MSL shader packs
 * (shader_pack_msl.h) to Metal backend binding descriptors (metal_backend.h).
 */

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

struct s_metal_binding_entry;

/* Opens and validates an `.h3msl` pack at h3msl_path, replacing any previously
 * open pack and clearing cached entries. Returns 0 on success, < 0 on failure. */
int shader_pack_msl_bridge_open(const char *h3msl_path);

/* Attempts to open the `.h3msl` pack named by the HALO3_SHADER_PACK_MSL
 * environment variable. If unset or empty, leaves existing state untouched and
 * returns 0 if already open or -1 if closed. Returns 0 on open success, < 0 on failure. */
int shader_pack_msl_bridge_try_env(void);

/* Closes the currently open pack (if any) and frees all cached MSL strings and
 * converted binding tables. Safe to call when already closed. */
void shader_pack_msl_bridge_close(void);

/* Returns 1 if an `.h3msl` pack is currently open, 0 otherwise. */
int shader_pack_msl_bridge_is_open(void);

/* Retrieves (and caches on first access) the inflated NUL-terminated MSL 3.0
 * source, stage (e_h3msl_stage), alpha-test specialization flag, and converted
 * s_metal_binding_entry array for module_index.
 * Any output pointer may be NULL if that field is not needed.
 * Returned pointers remain valid until shader_pack_msl_bridge_close() or a
 * subsequent shader_pack_msl_bridge_open(). Returns 0 on success, < 0 on error. */
int shader_pack_msl_bridge_get_module(uint32_t module_index,
                                      const char **out_msl,
                                      size_t *out_size,
                                      uint32_t *out_stage,
                                      uint32_t *out_has_alpha_test,
                                      const struct s_metal_binding_entry **out_bindings,
                                      uint32_t *out_binding_count);

#ifdef __cplusplus
}
#endif

#endif /* PORT_SHADERS_SHADER_PACK_MSL_BRIDGE_H */
