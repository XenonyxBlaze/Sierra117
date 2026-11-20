#ifndef PORT_D3D_METAL_RECT_EXPAND_H
#define PORT_D3D_METAL_RECT_EXPAND_H

/*
 * Geometry-shader-free Xenos primitive expansion helpers for Metal 3:
 *   - D3DPT_RECTLIST: given 3 corner vertices per rectangle, finds the longest
 *     diagonal edge (a-b), mirrors the opposite right-angle corner (c) as
 *     d = a + b - c across position and attributes, and emits a 6-index
 *     2-triangle quad (c, a, d, c, d, b) preserving the input winding.
 *   - D3DPT_TRIANGLEFAN: expands non-indexed and indexed triangle fans
 *     (including optional primitive restart) into triangle-list indices.
 */

#include <stddef.h>
#include <stdint.h>
#include <string.h>

enum e_metal_rect_attr_kind {
    k_metal_rect_attr_f32 = 0,
    k_metal_rect_attr_u8 = 1,
    k_metal_rect_attr_i8 = 2,
    k_metal_rect_attr_u16 = 3,
    k_metal_rect_attr_i16 = 4,
    k_metal_rect_attr_u32 = 5,
    k_metal_rect_attr_copy = 6,
};

inline uint32_t metal_rect_expanded_vertex_count(uint32_t rect_count)
{
    return rect_count * 4u;
}

inline uint32_t metal_rect_expanded_index_count(uint32_t rect_count)
{
    return rect_count * 6u;
}

inline uint32_t metal_fan_expanded_index_count(uint32_t vertex_count)
{
    return vertex_count >= 3u ? (vertex_count - 2u) * 3u : 0u;
}

inline float metal_rect_dist_sq(const float *p, const float *q, uint32_t components)
{
    const uint32_t n = components > 3u ? 3u : components;
    float sum = 0.0f;
    for (uint32_t i = 0u; i < n; i++) {
        const float d = q[i] - p[i];
        sum += d * d;
    }
    return sum;
}

/* Given 3 corner positions (p0, p1, p2), identifies the longest diagonal edge (a, b)
 * and the opposite right-angle corner c such that (c, a, b) keeps cyclic order of (0, 1, 2). */
inline void metal_rect_find_diagonal(const float *p0, const float *p1, const float *p2,
                                     uint32_t pos_components,
                                     uint32_t *out_a, uint32_t *out_b, uint32_t *out_c)
{
    const float d01 = metal_rect_dist_sq(p0, p1, pos_components);
    const float d12 = metal_rect_dist_sq(p1, p2, pos_components);
    const float d20 = metal_rect_dist_sq(p2, p0, pos_components);

    if (d01 >= d12 && d01 >= d20) {
        *out_a = 0u;
        *out_b = 1u;
        *out_c = 2u;
    } else if (d12 >= d20) {
        *out_a = 1u;
        *out_b = 2u;
        *out_c = 0u;
    } else {
        *out_a = 2u;
        *out_b = 0u;
        *out_c = 1u;
    }
}

/* Extrapolates a float vector attribute for the 4th corner: d = a + b - c. */
inline void metal_rect_extrapolate_f32(const float *a, const float *b, const float *c,
                                       float *out_d, uint32_t float_count)
{
    for (uint32_t i = 0u; i < float_count; i++)
        out_d[i] = a[i] + b[i] - c[i];
}

inline int32_t metal_rect_clamp_i32(int64_t v, int64_t lo, int64_t hi)
{
    return (int32_t)(v < lo ? lo : (v > hi ? hi : v));
}

/* Extrapolates a single vertex element (d = a + b - c) in host byte layout.
 * Equal elements across all 3 corners are copied verbatim. */
inline void metal_rect_extrapolate_attr_bytes(uint32_t attr_kind, const uint8_t *a, const uint8_t *b,
                                              const uint8_t *c, uint8_t *out_d, uint32_t byte_size)
{
    if (byte_size == 0u)
        return;
    if (memcmp(a, b, byte_size) == 0 && memcmp(a, c, byte_size) == 0) {
        memcpy(out_d, a, byte_size);
        return;
    }

    switch (attr_kind) {
    case k_metal_rect_attr_f32:
        for (uint32_t i = 0u; i + 4u <= byte_size; i += 4u) {
            float fa, fb, fc;
            memcpy(&fa, a + i, 4u);
            memcpy(&fb, b + i, 4u);
            memcpy(&fc, c + i, 4u);
            const float fd = fa + fb - fc;
            memcpy(out_d + i, &fd, 4u);
        }
        return;
    case k_metal_rect_attr_u8:
        for (uint32_t i = 0u; i < byte_size; i++) {
            const int64_t r = (int64_t)a[i] + (int64_t)b[i] - (int64_t)c[i];
            out_d[i] = (uint8_t)metal_rect_clamp_i32(r, 0, 255);
        }
        return;
    case k_metal_rect_attr_i8:
        for (uint32_t i = 0u; i < byte_size; i++) {
            const int64_t r = (int64_t)(int8_t)a[i] + (int64_t)(int8_t)b[i] - (int64_t)(int8_t)c[i];
            out_d[i] = (uint8_t)(int8_t)metal_rect_clamp_i32(r, -128, 127);
        }
        return;
    case k_metal_rect_attr_u16:
        for (uint32_t i = 0u; i + 2u <= byte_size; i += 2u) {
            uint16_t ua, ub, uc;
            memcpy(&ua, a + i, 2u);
            memcpy(&ub, b + i, 2u);
            memcpy(&uc, c + i, 2u);
            const int64_t r = (int64_t)ua + (int64_t)ub - (int64_t)uc;
            const uint16_t ud = (uint16_t)metal_rect_clamp_i32(r, 0, 65535);
            memcpy(out_d + i, &ud, 2u);
        }
        return;
    case k_metal_rect_attr_i16:
        for (uint32_t i = 0u; i + 2u <= byte_size; i += 2u) {
            int16_t sa, sb, sc;
            memcpy(&sa, a + i, 2u);
            memcpy(&sb, b + i, 2u);
            memcpy(&sc, c + i, 2u);
            const int64_t r = (int64_t)sa + (int64_t)sb - (int64_t)sc;
            const int16_t sd = (int16_t)metal_rect_clamp_i32(r, -32768, 32767);
            memcpy(out_d + i, &sd, 2u);
        }
        return;
    case k_metal_rect_attr_u32:
        for (uint32_t i = 0u; i + 4u <= byte_size; i += 4u) {
            uint32_t ua, ub, uc;
            memcpy(&ua, a + i, 4u);
            memcpy(&ub, b + i, 4u);
            memcpy(&uc, c + i, 4u);
            const uint32_t ud = ua + ub - uc;
            memcpy(out_d + i, &ud, 4u);
        }
        return;
    case k_metal_rect_attr_copy:
    default:
        memcpy(out_d, a, byte_size);
        return;
    }
}

/* Emits 6 triangle-list indices for one expanded rectangle quad: (c, a, d, c, d, b). */
inline void metal_rect_emit_quad_indices(uint32_t base_vertex,
                                         uint32_t a, uint32_t b, uint32_t c, uint32_t d,
                                         uint32_t *out_indices)
{
    out_indices[0] = base_vertex + c;
    out_indices[1] = base_vertex + a;
    out_indices[2] = base_vertex + d;
    out_indices[3] = base_vertex + c;
    out_indices[4] = base_vertex + d;
    out_indices[5] = base_vertex + b;
}

/* Expands a stream of float-attribute D3DPT_RECTLIST vertices (3 vertices per rect) into
 * 4-vertex quads in dst_vertices and 6-index 2-triangle lists in dst_indices.
 * Returns the number of indices written (6 * (vertex_count / 3)). */
inline uint32_t metal_rect_expand_float_vertices(const float *src_vertices, uint32_t vertex_count,
                                                 uint32_t stride_floats, uint32_t pos_offset_floats,
                                                 uint32_t pos_components, float *dst_vertices,
                                                 uint32_t *dst_indices)
{
    if (src_vertices == 0 || dst_vertices == 0 || dst_indices == 0 || stride_floats == 0u ||
        pos_offset_floats + pos_components > stride_floats) {
        return 0u;
    }

    const uint32_t rect_count = vertex_count / 3u;
    const size_t vtx_bytes = (size_t)stride_floats * sizeof(float);

    for (uint32_t r = 0u; r < rect_count; r++) {
        const float *v0 = src_vertices + (size_t)(r * 3u + 0u) * stride_floats;
        const float *v1 = src_vertices + (size_t)(r * 3u + 1u) * stride_floats;
        const float *v2 = src_vertices + (size_t)(r * 3u + 2u) * stride_floats;

        uint32_t ia = 0u, ib = 1u, ic = 2u;
        metal_rect_find_diagonal(v0 + pos_offset_floats, v1 + pos_offset_floats, v2 + pos_offset_floats,
                                 pos_components, &ia, &ib, &ic);

        float *out_base = dst_vertices + (size_t)(r * 4u) * stride_floats;
        memcpy(out_base + 0u * stride_floats, v0, vtx_bytes);
        memcpy(out_base + 1u * stride_floats, v1, vtx_bytes);
        memcpy(out_base + 2u * stride_floats, v2, vtx_bytes);

        const float *corners[3] = { v0, v1, v2 };
        metal_rect_extrapolate_f32(corners[ia], corners[ib], corners[ic],
                                   out_base + 3u * stride_floats, stride_floats);

        metal_rect_emit_quad_indices(r * 4u, ia, ib, ic, 3u, dst_indices + (size_t)(r * 6u));
    }

    return rect_count * 6u;
}

/* Expands a non-indexed triangle fan [first_vertex, first_vertex + vertex_count) into a triangle list.
 * Emits (i + 1, i + 2, 0) + first_vertex to match Xenos/Vulkan provoking vertex and winding.
 * Returns the number of indices written. */
inline uint32_t metal_fan_expand_indices(uint32_t first_vertex, uint32_t vertex_count, uint32_t *out_indices)
{
    if (out_indices == 0 || vertex_count < 3u)
        return 0u;
    uint32_t n = 0u;
    for (uint32_t i = 0u; i + 2u < vertex_count; i++) {
        out_indices[n++] = first_vertex + i + 1u;
        out_indices[n++] = first_vertex + i + 2u;
        out_indices[n++] = first_vertex;
    }
    return n;
}

/* Expands a 32-bit indexed triangle fan (with optional primitive restart) into triangle-list indices.
 * Returns the number of indices written. */
inline uint32_t metal_fan_expand_indexed_u32(const uint32_t *src_indices, uint32_t count,
                                             bool restart_enable, uint32_t restart_index,
                                             uint32_t *out_indices)
{
    if (src_indices == 0 || out_indices == 0 || count < 3u)
        return 0u;
    uint32_t n = 0u, hub = 0u, previous = 0u, seen = 0u;
    for (uint32_t i = 0u; i < count; i++) {
        const uint32_t v = src_indices[i];
        if (restart_enable && v == restart_index) {
            seen = 0u;
            continue;
        }
        if (seen == 0u) {
            hub = v;
        } else if (seen >= 2u) {
            out_indices[n++] = previous;
            out_indices[n++] = v;
            out_indices[n++] = hub;
        }
        previous = v;
        seen++;
    }
    return n;
}

/* Expands a 16-bit indexed triangle fan (with optional primitive restart) into 32-bit triangle-list indices.
 * Returns the number of indices written. */
inline uint32_t metal_fan_expand_indexed_u16(const uint16_t *src_indices, uint32_t count,
                                             bool restart_enable, uint16_t restart_index,
                                             uint32_t *out_indices)
{
    if (src_indices == 0 || out_indices == 0 || count < 3u)
        return 0u;
    uint32_t n = 0u, hub = 0u, previous = 0u, seen = 0u;
    for (uint32_t i = 0u; i < count; i++) {
        const uint16_t v = src_indices[i];
        if (restart_enable && v == restart_index) {
            seen = 0u;
            continue;
        }
        if (seen == 0u) {
            hub = (uint32_t)v;
        } else if (seen >= 2u) {
            out_indices[n++] = previous;
            out_indices[n++] = (uint32_t)v;
            out_indices[n++] = hub;
        }
        previous = (uint32_t)v;
        seen++;
    }
    return n;
}

/* ---- Xenos D3DDECLTYPE helpers for CPU RECTLIST expansion ---- */

inline float metal_rect_f16_to_f32(uint16_t h)
{
    const uint32_t sign = (uint32_t)(h & 0x8000u) << 16;
    const uint32_t exp = (uint32_t)((h >> 10) & 0x1fu);
    uint32_t mant = (uint32_t)(h & 0x03ffu);
    uint32_t bits;
    if (exp == 0u) {
        if (mant == 0u) {
            bits = sign;
        } else {
            uint32_t e = 127u - 14u;
            while ((mant & 0x0400u) == 0u) {
                mant <<= 1;
                e--;
            }
            mant &= 0x03ffu;
            bits = sign | (e << 23) | (mant << 13);
        }
    } else if (exp == 31u) {
        bits = sign | 0x7f800000u | (mant << 13);
    } else {
        bits = sign | ((exp + (127u - 15u)) << 23) | (mant << 13);
    }
    float out;
    memcpy(&out, &bits, 4u);
    return out;
}

inline uint16_t metal_rect_f32_to_f16(float f)
{
    uint32_t bits;
    memcpy(&bits, &f, 4u);
    const uint16_t sign = (uint16_t)((bits >> 16) & 0x8000u);
    const uint32_t abs_bits = bits & 0x7fffffffu;
    if (abs_bits > 0x7f800000u) {
        return (uint16_t)(sign | 0x7e00u | (uint16_t)((abs_bits >> 13) & 0x03ffu));
    }
    if (abs_bits >= 0x47800000u) {
        return (uint16_t)(sign | 0x7c00u);
    }
    if (abs_bits < 0x38800000u) {
        if (abs_bits < 0x33000000u)
            return sign;
        const uint32_t shift = 113u - (abs_bits >> 23);
        const uint32_t mant = 0x00800000u | (abs_bits & 0x007fffffu);
        const uint32_t round_bit = 1u << (shift + 12u);
        uint32_t val = mant >> (shift + 13u);
        if ((mant & (round_bit - 1u)) > 0u || (val & 1u) != 0u) {
            if ((mant & round_bit) != 0u)
                val++;
        }
        return (uint16_t)(sign | val);
    }
    const uint32_t exp = ((abs_bits >> 23) - 112u) << 10;
    const uint32_t mant = (abs_bits >> 13) & 0x03ffu;
    const uint32_t rem = abs_bits & 0x1fffu;
    uint16_t res = (uint16_t)(sign | exp | mant);
    if (rem > 0x1000u || (rem == 0x1000u && (res & 1u) != 0u))
        res++;
    return res;
}

inline void metal_rect_extrapolate_f16(const uint8_t *a, const uint8_t *b, const uint8_t *c,
                                       uint8_t *out_d, uint32_t byte_size)
{
    for (uint32_t i = 0u; i + 2u <= byte_size; i += 2u) {
        uint16_t ha, hb, hc;
        memcpy(&ha, a + i, 2u);
        memcpy(&hb, b + i, 2u);
        memcpy(&hc, c + i, 2u);
        const float fd = metal_rect_f16_to_f32(ha) + metal_rect_f16_to_f32(hb) - metal_rect_f16_to_f32(hc);
        const uint16_t hd = metal_rect_f32_to_f16(fd);
        memcpy(out_d + i, &hd, 2u);
    }
}

inline int64_t metal_rect_clamp_i64(int64_t v, int64_t lo, int64_t hi)
{
    return v < lo ? lo : (v > hi ? hi : v);
}

inline void metal_rect_extrapolate_packed32(uint32_t format, bool is_signed, const uint8_t *a, const uint8_t *b,
                                            const uint8_t *c, uint8_t *out_d)
{
    static const uint8_t k_offsets_2_10_10_10[4] = { 0u, 10u, 20u, 30u };
    static const uint8_t k_widths_2_10_10_10[4] = { 10u, 10u, 10u, 2u };
    static const uint8_t k_offsets_10_11_11[4] = { 0u, 11u, 22u, 0u };
    static const uint8_t k_widths_10_11_11[4] = { 11u, 11u, 10u, 0u };
    static const uint8_t k_offsets_11_11_10[4] = { 0u, 10u, 21u, 0u };
    static const uint8_t k_widths_11_11_10[4] = { 10u, 11u, 11u, 0u };

    const uint8_t *offsets = format == 7u ? k_offsets_2_10_10_10
                           : format == 16u ? k_offsets_10_11_11 : k_offsets_11_11_10;
    const uint8_t *widths = format == 7u ? k_widths_2_10_10_10
                          : format == 16u ? k_widths_10_11_11 : k_widths_11_11_10;

    uint32_t wa, wb, wc;
    memcpy(&wa, a, 4u);
    memcpy(&wb, b, 4u);
    memcpy(&wc, c, 4u);

    uint32_t wd = 0u;
    for (uint32_t comp = 0u; comp < 4u; comp++) {
        const uint32_t w = widths[comp];
        if (w == 0u)
            continue;
        const uint32_t off = offsets[comp];
        const uint32_t mask = (1u << w) - 1u;
        if (is_signed) {
            const uint32_t sign_bit = 1u << (w - 1u);
            const auto sext = [&](uint32_t raw) -> int64_t {
                const uint32_t u = (raw >> off) & mask;
                return (u & sign_bit) != 0u ? (int64_t)(int32_t)(u | ~mask) : (int64_t)u;
            };
            const int64_t lo = -(int64_t)sign_bit;
            const int64_t hi = (int64_t)sign_bit - 1;
            const int64_t res = metal_rect_clamp_i64(sext(wa) + sext(wb) - sext(wc), lo, hi);
            wd |= ((uint32_t)res & mask) << off;
        } else {
            const int64_t va = (int64_t)((wa >> off) & mask);
            const int64_t vb = (int64_t)((wb >> off) & mask);
            const int64_t vc = (int64_t)((wc >> off) & mask);
            const int64_t res = metal_rect_clamp_i64(va + vb - vc, 0, (int64_t)mask);
            wd |= ((uint32_t)res & mask) << off;
        }
    }
    memcpy(out_d, &wd, 4u);
}

/* Decodes host-order Xenos vertex element XY coordinates to float for diagonal detection. */
inline bool metal_rect_decode_xy(uint32_t d3d_type, const uint8_t *elem, float out_xy[2])
{
    if (elem == 0 || out_xy == 0)
        return false;
    const uint32_t format = d3d_type & 0x3fu;
    const bool is_signed = ((d3d_type >> 8) & 1u) != 0u;
    switch (format) {
    case 37u: /* 32_32_FLOAT */
    case 57u: /* 32_32_32_FLOAT */
    case 38u: /* 32_32_32_32_FLOAT */
        memcpy(out_xy, elem, 8u);
        return true;
    case 31u: /* 16_16_FLOAT */
    case 32u: /* 16_16_16_16_FLOAT */ {
        uint16_t h[2];
        memcpy(h, elem, 4u);
        out_xy[0] = metal_rect_f16_to_f32(h[0]);
        out_xy[1] = metal_rect_f16_to_f32(h[1]);
        return true;
    }
    case 25u: /* 16_16 */
    case 26u: /* 16_16_16_16 */ {
        uint16_t h[2];
        memcpy(h, elem, 4u);
        out_xy[0] = is_signed ? (float)(int16_t)h[0] : (float)h[0];
        out_xy[1] = is_signed ? (float)(int16_t)h[1] : (float)h[1];
        return true;
    }
    case 34u: /* 32_32 */
    case 35u: /* 32_32_32_32 */ {
        uint32_t w[2];
        memcpy(w, elem, 8u);
        out_xy[0] = is_signed ? (float)(int32_t)w[0] : (float)w[0];
        out_xy[1] = is_signed ? (float)(int32_t)w[1] : (float)w[1];
        return true;
    }
    default:
        return false;
    }
}

/* Extrapolates one host-order Xenos vertex element (d = a + b - c).
 * Returns false (and copies `a`) only for truly unsupported Xenos vertex formats. */
inline bool metal_rect_extrapolate_xenos_element(uint32_t d3d_type, const uint8_t *a, const uint8_t *b,
                                                 const uint8_t *c, uint8_t *out_d, uint32_t byte_size)
{
    if (byte_size == 0u)
        return true;
    if (memcmp(a, b, byte_size) == 0 && memcmp(a, c, byte_size) == 0) {
        memcpy(out_d, a, byte_size);
        return true;
    }

    const uint32_t format = d3d_type & 0x3fu;
    const bool is_signed = ((d3d_type >> 8) & 1u) != 0u;
    switch (format) {
    case 36u: /* 32_FLOAT */
    case 37u: /* 32_32_FLOAT */
    case 57u: /* 32_32_32_FLOAT */
    case 38u: /* 32_32_32_32_FLOAT */
        metal_rect_extrapolate_attr_bytes(k_metal_rect_attr_f32, a, b, c, out_d, byte_size);
        return true;
    case 31u: /* 16_16_FLOAT */
    case 32u: /* 16_16_16_16_FLOAT */
        metal_rect_extrapolate_f16(a, b, c, out_d, byte_size);
        return true;
    case 6u: /* 8_8_8_8 */
        metal_rect_extrapolate_attr_bytes(is_signed ? k_metal_rect_attr_i8 : k_metal_rect_attr_u8,
                                          a, b, c, out_d, byte_size);
        return true;
    case 25u: /* 16_16 */
    case 26u: /* 16_16_16_16 */
        metal_rect_extrapolate_attr_bytes(is_signed ? k_metal_rect_attr_i16 : k_metal_rect_attr_u16,
                                          a, b, c, out_d, byte_size);
        return true;
    case 33u: /* 32 */
    case 34u: /* 32_32 */
    case 35u: /* 32_32_32_32 */
        for (uint32_t i = 0u; i + 4u <= byte_size; i += 4u) {
            uint32_t ua, ub, uc;
            memcpy(&ua, a + i, 4u);
            memcpy(&ub, b + i, 4u);
            memcpy(&uc, c + i, 4u);
            uint32_t ud;
            if (is_signed) {
                const int64_t r = (int64_t)(int32_t)ua + (int64_t)(int32_t)ub - (int64_t)(int32_t)uc;
                ud = (uint32_t)(int32_t)metal_rect_clamp_i64(r, (int64_t)INT32_MIN, (int64_t)INT32_MAX);
            } else {
                const int64_t r = (int64_t)ua + (int64_t)ub - (int64_t)uc;
                ud = (uint32_t)metal_rect_clamp_i64(r, 0, (int64_t)UINT32_MAX);
            }
            memcpy(out_d + i, &ud, 4u);
        }
        return true;
    case 7u:  /* 2_10_10_10 */
    case 16u: /* 10_11_11 */
    case 17u: /* 11_11_10 */
        if (byte_size >= 4u) {
            metal_rect_extrapolate_packed32(format, is_signed, a, b, c, out_d);
            return true;
        }
        memcpy(out_d, a, byte_size);
        return false;
    default:
        memcpy(out_d, a, byte_size);
        return false;
    }
}

#endif /* PORT_D3D_METAL_RECT_EXPAND_H */
