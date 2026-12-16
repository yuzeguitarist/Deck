// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#include "DeckFuseSearchNEON.h"

// Disable C FMA contraction so the double-precision FuseSearch score matches
// Swift's strict IEEE-754 unfused multiply/add to 0 ULP across -O0..-O3.
#pragma STDC FP_CONTRACT OFF

#if defined(__aarch64__) || defined(__ARM_NEON)
#include <arm_neon.h>
#include <math.h>
#include <string.h>

#define DECK_ALIGN64 __attribute__((aligned(64)))

static const uint8_t kTabLfTbl[16] = {
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00,
};

static inline int is_byte_search_scalar(uint8_t b) {
    return ((uint8_t)(b - 0x20u) <= 0x5Eu) | (b == 0x09u) | (b == 0x0Au);
}

static inline uint8x16_t neon_is_byte_search(uint8x16_t v, uint8x16_t v20,
                                             uint8x16_t v5e, uint8x16_t tbl) {
    return vorrq_u8(vcleq_u8(vsubq_u8(v, v20), v5e), vqtbl1q_u8(tbl, v));
}

static inline uint64_t neon_movemask16_nibbles(uint8x16_t m) {
    uint8x8_t narrow = vshrn_n_u16(vreinterpretq_u16_u8(m), 4);
    uint64_t bits = vget_lane_u64(vreinterpret_u64_u8(narrow), 0);
    return bits & 0x1111111111111111ULL;
}

static inline size_t first_matched_lane(uint8x16_t m) {
    return (size_t)(__builtin_ctzll(neon_movemask16_nibbles(m)) >> 2);
}

static inline int is_simple_scalar(uint32_t value) {
    if (value < 0x80u) return is_byte_search_scalar((uint8_t)value);
    if (value >= 0xA0u && value <= 0xFFu) return 1;
    if (value >= 0x2010u && value <= 0x2027u) return 1;
    if (value >= 0x2030u && value <= 0x205Eu) return 1;
    if (value >= 0x3000u && value <= 0x3029u) return 1;
    if (value >= 0x3030u && value <= 0x303Fu) return 1;
    if (value >= 0x3041u && value <= 0x3096u) return 1;
    if (value >= 0x309Bu && value <= 0x30FFu) return 1;
    if (value >= 0x3400u && value <= 0x4DBFu) return 1;
    if (value >= 0x4E00u && value <= 0x9FFFu) return 1;
    if (value >= 0xFF01u && value <= 0xFF5Eu) return 1;
    return 0;
}

static inline int32_t validate_byte_search_ascii_tbl(const uint8_t *buf, size_t len) {
    if (len == 0) return 1;
    if (len < 16) {
        uint8_t ok = 1;
        for (size_t i = 0; i < len; ++i) ok &= (uint8_t)is_byte_search_scalar(buf[i]);
        return (int32_t)ok;
    }
    const uint8x16_t v20 = vdupq_n_u8(0x20u), v5e = vdupq_n_u8(0x5Eu), tbl = vld1q_u8(kTabLfTbl);
    uint8x16_t acc0 = vdupq_n_u8(0xFFu), acc1 = vdupq_n_u8(0xFFu);
    uint8x16_t acc2 = vdupq_n_u8(0xFFu), acc3 = vdupq_n_u8(0xFFu);
    size_t i = 0;
    while (i + 64 <= len) {
        size_t chunk_end = i + (((len - i) > 4096 ? 4096 : (len - i)) & ~(size_t)63u);
        while (i < chunk_end) {
            acc0 = vandq_u8(acc0, neon_is_byte_search(vld1q_u8(buf + i), v20, v5e, tbl));
            acc1 = vandq_u8(acc1, neon_is_byte_search(vld1q_u8(buf + i + 16), v20, v5e, tbl));
            acc2 = vandq_u8(acc2, neon_is_byte_search(vld1q_u8(buf + i + 32), v20, v5e, tbl));
            acc3 = vandq_u8(acc3, neon_is_byte_search(vld1q_u8(buf + i + 48), v20, v5e, tbl));
            i += 64;
        }
        if (vminvq_u8(vandq_u8(vandq_u8(acc0, acc1), vandq_u8(acc2, acc3))) == 0) return 0;
    }
    uint8x16_t acc = vandq_u8(vandq_u8(acc0, acc1), vandq_u8(acc2, acc3));
    while (i + 16 <= len) { acc = vandq_u8(acc, neon_is_byte_search(vld1q_u8(buf + i), v20, v5e, tbl)); i += 16; }
    if (i < len) acc = vandq_u8(acc, neon_is_byte_search(vld1q_u8(buf + len - 16), v20, v5e, tbl));
    return vminvq_u8(acc) != 0 ? 1 : 0;
}

DECK_ALIGN64
size_t deck_utf8_scalar_count_neon(const uint8_t *buf, size_t len) {
    size_t count = 0, i = 0;
    if (len >= 16) {
        const int8x16_t vneg64 = vdupq_n_s8(-64);
        while (i + 64 <= len) {
            size_t iters = (len - i) >> 6;
            if (iters > 60) iters = 60;
            uint8x16_t acc = vdupq_n_u8(0);
            for (size_t k = 0; k < iters; ++k) {
                acc = vsubq_u8(acc, vcgeq_s8(vld1q_s8((const int8_t *)(buf + i)), vneg64));
                acc = vsubq_u8(acc, vcgeq_s8(vld1q_s8((const int8_t *)(buf + i + 16)), vneg64));
                acc = vsubq_u8(acc, vcgeq_s8(vld1q_s8((const int8_t *)(buf + i + 32)), vneg64));
                acc = vsubq_u8(acc, vcgeq_s8(vld1q_s8((const int8_t *)(buf + i + 48)), vneg64));
                i += 64;
            }
            count += (size_t)vaddlvq_u8(acc);
        }
        if (i + 16 <= len) {
            uint8x16_t acc = vdupq_n_u8(0);
            while (i + 16 <= len) {
                acc = vsubq_u8(acc, vcgeq_s8(vld1q_s8((const int8_t *)(buf + i)), vneg64));
                i += 16;
            }
            count += (size_t)vaddlvq_u8(acc);
        }
    }
    for (; i < len; ++i) count += (size_t)((int8_t)buf[i] >= -64);
    return count;
}

DECK_ALIGN64
int32_t deck_fuse_classify_simple_neon(const uint8_t *buf, size_t len, size_t *out_scalar_count) {
    if (len == 0) { *out_scalar_count = 0; return 2; }
    const uint8x16_t v20 = vdupq_n_u8(0x20u), v5e = vdupq_n_u8(0x5Eu), tbl = vld1q_u8(kTabLfTbl);
    size_t i = 0;
    while (i + 64 <= len) {
        uint8x16_t ok01 = vandq_u8(neon_is_byte_search(vld1q_u8(buf + i), v20, v5e, tbl),
                                   neon_is_byte_search(vld1q_u8(buf + i + 16), v20, v5e, tbl));
        uint8x16_t ok23 = vandq_u8(neon_is_byte_search(vld1q_u8(buf + i + 32), v20, v5e, tbl),
                                   neon_is_byte_search(vld1q_u8(buf + i + 48), v20, v5e, tbl));
        if (__builtin_expect(vminvq_u8(vandq_u8(ok01, ok23)) == 0, 0)) break;
        i += 64;
    }
    while (i + 16 <= len) {
        if (__builtin_expect(vminvq_u8(neon_is_byte_search(vld1q_u8(buf + i), v20, v5e, tbl)) == 0, 0)) break;
        i += 16;
    }
    size_t scalars = i;
    int is_ascii = 1;
    while (i < len) {
        uint8_t b0 = buf[i];
        if (b0 < 0x80u) {
            if (!is_byte_search_scalar(b0)) { *out_scalar_count = 0; return 0; }
            i += 1; scalars += 1;
        } else if (b0 < 0xC2u) {
            *out_scalar_count = 0; return 0;
        } else if (b0 < 0xE0u) {
            if (i + 1 >= len) { *out_scalar_count = 0; return 0; }
            uint8_t b1 = buf[i + 1];
            if ((b1 & 0xC0u) != 0x80u) { *out_scalar_count = 0; return 0; }
            uint32_t scalar = ((uint32_t)(b0 & 0x1Fu) << 6) | (uint32_t)(b1 & 0x3Fu);
            if (!is_simple_scalar(scalar)) { *out_scalar_count = 0; return 0; }
            is_ascii = 0; i += 2; scalars += 1;
        } else if (b0 < 0xF0u) {
            if (i + 2 >= len) { *out_scalar_count = 0; return 0; }
            uint8_t b1 = buf[i + 1], b2 = buf[i + 2];
            if ((b1 & 0xC0u) != 0x80u || (b2 & 0xC0u) != 0x80u) { *out_scalar_count = 0; return 0; }
            uint32_t scalar = ((uint32_t)(b0 & 0x0Fu) << 12) | ((uint32_t)(b1 & 0x3Fu) << 6) | (uint32_t)(b2 & 0x3Fu);
            if (scalar < 0x800u || (scalar >= 0xD800u && scalar <= 0xDFFFu) || !is_simple_scalar(scalar)) {
                *out_scalar_count = 0; return 0;
            }
            is_ascii = 0; i += 3; scalars += 1;
        } else {
            *out_scalar_count = 0; return 0;
        }
    }
    *out_scalar_count = scalars;
    return is_ascii ? 2 : 1;
}

static inline __attribute__((always_inline)) int64_t
find_byte_neon_inline(const uint8_t *buf, size_t len, uint8_t target) {
    if (len == 0) return -1;
    if (len < 16) {
        for (size_t i = 0; i < len; ++i) if (buf[i] == target) return (int64_t)i;
        return -1;
    }
    const uint8x16_t vt = vdupq_n_u8(target);
    // Fuzzy next-character hits usually land within 0..15 bytes; check 16B first
    // before unrolling 64B (avoids 3 wasted loads + 3 cmeq + 3 orr per fuzzy step).
    {
        uint8x16_t m = vceqq_u8(vld1q_u8(buf), vt);
        if (vmaxvq_u8(m) != 0) return (int64_t)first_matched_lane(m);
    }
    size_t pos = 16;
    while (pos + 64 <= len) {
        uint8x16_t m0 = vceqq_u8(vld1q_u8(buf + pos), vt);
        uint8x16_t m1 = vceqq_u8(vld1q_u8(buf + pos + 16), vt);
        uint8x16_t m2 = vceqq_u8(vld1q_u8(buf + pos + 32), vt);
        uint8x16_t m3 = vceqq_u8(vld1q_u8(buf + pos + 48), vt);
        if (__builtin_expect(vmaxvq_u8(vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3))) != 0, 0)) {
            uint64_t mask;
            if ((mask = neon_movemask16_nibbles(m0)) != 0) return (int64_t)(pos + (size_t)(__builtin_ctzll(mask) >> 2));
            if ((mask = neon_movemask16_nibbles(m1)) != 0) return (int64_t)(pos + 16 + (size_t)(__builtin_ctzll(mask) >> 2));
            if ((mask = neon_movemask16_nibbles(m2)) != 0) return (int64_t)(pos + 32 + (size_t)(__builtin_ctzll(mask) >> 2));
            mask = neon_movemask16_nibbles(m3);
            return (int64_t)(pos + 48 + (size_t)(__builtin_ctzll(mask) >> 2));
        }
        pos += 64;
    }
    while (pos + 16 <= len) {
        uint8x16_t m = vceqq_u8(vld1q_u8(buf + pos), vt);
        if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) return (int64_t)(pos + first_matched_lane(m));
        pos += 16;
    }
    if (pos < len) {
        size_t tail = len - 16;
        uint8x16_t m = vceqq_u8(vld1q_u8(buf + tail), vt);
        if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) return (int64_t)(tail + first_matched_lane(m));
    }
    return -1;
}

DECK_ALIGN64
int64_t deck_fuse_find_byte_neon(const uint8_t *buf, size_t len, uint8_t target) {
    return find_byte_neon_inline(buf, len, target);
}

static inline __attribute__((always_inline)) int
verify_exact_interior(const uint8_t *hay_at_pos, const uint8_t *needle, size_t needle_len) {
    for (size_t k = 1; k < needle_len; ++k) {
        if (hay_at_pos[k] != needle[k]) return 0;
    }
    return 1;
}

static inline __attribute__((always_inline)) int64_t
check_exact_mask(const uint8_t *hay, size_t base_pos, uint8x16_t m,
                 const uint8_t *needle, size_t needle_len) {
    uint64_t mask = neon_movemask16_nibbles(m);
    while (mask != 0) {
        size_t cand = base_pos + (size_t)(__builtin_ctzll(mask) >> 2);
        if (needle_len == 2 || verify_exact_interior(hay + cand, needle, needle_len)) {
            return (int64_t)cand;
        }
        mask &= mask - 1;
    }
    return -1;
}

static inline __attribute__((always_inline)) int64_t
find_exact_neon_inline(const uint8_t *hay, size_t hay_len,
                       const uint8_t *needle, size_t needle_len) {
    if (needle_len == 0 || hay_len < needle_len) return -1;
    const uint8_t first = needle[0];
    if (needle_len == 1) return find_byte_neon_inline(hay, hay_len, first);

    size_t anchor2_off = needle_len - 1;
    uint8_t anchor2 = needle[anchor2_off];
    if (anchor2 == first && needle_len > 2) {
        for (size_t k = needle_len - 2; k >= 1; --k) {
            if (needle[k] != first) { anchor2_off = k; anchor2 = needle[k]; break; }
        }
    }

    const size_t scan_limit = hay_len - needle_len + 1;
    if (scan_limit < 16) {
        for (size_t pos = 0; pos < scan_limit; ++pos) {
            if (hay[pos] == first && hay[pos + anchor2_off] == anchor2 &&
                (needle_len == 2 || verify_exact_interior(hay + pos, needle, needle_len))) {
                return (int64_t)pos;
            }
        }
        return -1;
    }

    const uint8x16_t vf = vdupq_n_u8(first), va2 = vdupq_n_u8(anchor2);
    size_t pos = 0;
    while (pos + 64 <= scan_limit) {
        uint8x16_t m0 = vandq_u8(vceqq_u8(vld1q_u8(hay + pos), vf),
                                 vceqq_u8(vld1q_u8(hay + pos + anchor2_off), va2));
        uint8x16_t m1 = vandq_u8(vceqq_u8(vld1q_u8(hay + pos + 16), vf),
                                 vceqq_u8(vld1q_u8(hay + pos + 16 + anchor2_off), va2));
        uint8x16_t m2 = vandq_u8(vceqq_u8(vld1q_u8(hay + pos + 32), vf),
                                 vceqq_u8(vld1q_u8(hay + pos + 32 + anchor2_off), va2));
        uint8x16_t m3 = vandq_u8(vceqq_u8(vld1q_u8(hay + pos + 48), vf),
                                 vceqq_u8(vld1q_u8(hay + pos + 48 + anchor2_off), va2));
        if (__builtin_expect(vmaxvq_u8(vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3))) != 0, 0)) {
            int64_t hit;
            if (vmaxvq_u8(m0) && (hit = check_exact_mask(hay, pos, m0, needle, needle_len)) >= 0) return hit;
            if (vmaxvq_u8(m1) && (hit = check_exact_mask(hay, pos + 16, m1, needle, needle_len)) >= 0) return hit;
            if (vmaxvq_u8(m2) && (hit = check_exact_mask(hay, pos + 32, m2, needle, needle_len)) >= 0) return hit;
            if (vmaxvq_u8(m3) && (hit = check_exact_mask(hay, pos + 48, m3, needle, needle_len)) >= 0) return hit;
        }
        pos += 64;
    }

    while (pos + 16 <= scan_limit) {
        uint8x16_t m = vandq_u8(vceqq_u8(vld1q_u8(hay + pos), vf),
                                vceqq_u8(vld1q_u8(hay + pos + anchor2_off), va2));
        if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) {
            int64_t hit = check_exact_mask(hay, pos, m, needle, needle_len);
            if (hit >= 0) return hit;
        }
        pos += 16;
    }
    if (pos < scan_limit) {
        size_t tail = scan_limit - 16;
        uint8x16_t m = vandq_u8(vceqq_u8(vld1q_u8(hay + tail), vf),
                                vceqq_u8(vld1q_u8(hay + tail + anchor2_off), va2));
        if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) {
            int64_t hit = check_exact_mask(hay, tail, m, needle, needle_len);
            if (hit >= 0) return hit;
        }
    }
    return -1;
}

DECK_ALIGN64
int64_t deck_fuse_find_exact_neon(const uint8_t *hay, size_t hay_len,
                                  const uint8_t *needle, size_t needle_len) {
    return find_exact_neon_inline(hay, hay_len, needle, needle_len);
}

DECK_ALIGN64
int32_t deck_ascii_lowercase_neon(const uint8_t *src, size_t len, uint8_t *dst) {
    if (len == 0) return 1;
    if (__builtin_expect((src[0] & 0x80u) != 0, 0)) return 0;
    if (len < 16) {
        uint8_t or_acc = 0;
        for (size_t i = 0; i < len; ++i) {
            uint8_t b = src[i];
            or_acc |= b;
            dst[i] = ((uint8_t)(b - (uint8_t)'A') <= 25u) ? (uint8_t)(b | 0x20u) : b;
        }
        return (or_acc & 0x80u) == 0 ? 1 : 0;
    }
    const uint8x16_t vA = vdupq_n_u8((uint8_t)'A'), v25 = vdupq_n_u8(25u), v20 = vdupq_n_u8(0x20u);
    uint8x16_t or0 = vdupq_n_u8(0), or1 = vdupq_n_u8(0), or2 = vdupq_n_u8(0), or3 = vdupq_n_u8(0);
    size_t i = 0;
    while (i + 64 <= len) {
        uint8x16_t v0 = vld1q_u8(src + i), v1 = vld1q_u8(src + i + 16);
        uint8x16_t v2 = vld1q_u8(src + i + 32), v3 = vld1q_u8(src + i + 48);
        or0 = vorrq_u8(or0, v0); or1 = vorrq_u8(or1, v1);
        or2 = vorrq_u8(or2, v2); or3 = vorrq_u8(or3, v3);
        vst1q_u8(dst + i, vorrq_u8(v0, vandq_u8(vcleq_u8(vsubq_u8(v0, vA), v25), v20)));
        vst1q_u8(dst + i + 16, vorrq_u8(v1, vandq_u8(vcleq_u8(vsubq_u8(v1, vA), v25), v20)));
        vst1q_u8(dst + i + 32, vorrq_u8(v2, vandq_u8(vcleq_u8(vsubq_u8(v2, vA), v25), v20)));
        vst1q_u8(dst + i + 48, vorrq_u8(v3, vandq_u8(vcleq_u8(vsubq_u8(v3, vA), v25), v20)));
        i += 64;
    }
    uint8x16_t or_acc = vorrq_u8(vorrq_u8(or0, or1), vorrq_u8(or2, or3));
    while (i + 16 <= len) {
        uint8x16_t v = vld1q_u8(src + i);
        or_acc = vorrq_u8(or_acc, v);
        vst1q_u8(dst + i, vorrq_u8(v, vandq_u8(vcleq_u8(vsubq_u8(v, vA), v25), v20)));
        i += 16;
    }
    if (i < len) {
        size_t tail = len - 16;
        uint8x16_t v = vld1q_u8(src + tail);
        or_acc = vorrq_u8(or_acc, v);
        vst1q_u8(dst + tail, vorrq_u8(v, vandq_u8(vcleq_u8(vsubq_u8(v, vA), v25), v20)));
    }
    return (vmaxvq_u8(or_acc) & 0x80u) == 0 ? 1 : 0;
}

static inline int32_t fuse_fuzzy_from_first_neon(const uint8_t *hay, size_t hay_len,
                                                 const uint8_t *pat, size_t pat_len,
                                                 size_t first, double threshold,
                                                 int32_t include_ranges, int32_t *out_indices,
                                                 double *out_score) {
    if (first + pat_len > hay_len) return 0;
    if (include_ranges && out_indices) out_indices[0] = (int32_t)first;
    double denom = (double)hay_len;
    double max_last_d = floor(((threshold - 0.2) * 2.0 * denom) + 0.4 * (double)first +
                              1.4 * (double)pat_len - 1.0) + 1.0;
    if (!(max_last_d >= (double)(first + pat_len - 1))) return 0;
    size_t max_last = (max_last_d >= (double)(hay_len - 1)) ? (hay_len - 1) : (size_t)max_last_d;

    size_t offset = first + 1;
    for (size_t k = 1; k < pat_len; ++k) {
        size_t rem_after = pat_len - 1 - k;
        if (offset + rem_after > max_last) return 0;
        int64_t hit = find_byte_neon_inline(hay + offset, (max_last - rem_after) - offset + 1, pat[k]);
        if (hit < 0) return 0;
        size_t idx = offset + (size_t)hit;
        if (include_ranges && out_indices) out_indices[k] = (int32_t)idx;
        offset = idx + 1;
    }
    double consecutive_bonus = 1.0 - ((double)(offset - first - pat_len) / denom);
    double start_bonus = 1.0 - ((double)first / denom);
    double coverage_ratio = (double)pat_len / denom;
    double score = 1.0 - (consecutive_bonus * 0.5 + start_bonus * 0.3 + coverage_ratio * 0.2);
    if (score > threshold) return 0;
    *out_score = score;
    return 1;
}

static inline int32_t fuse_fuzzy_from_first_ranges_neon(const uint8_t *hay, size_t hay_len,
                                                        const uint8_t *pat, size_t pat_len,
                                                        size_t first, double threshold,
                                                        int32_t *out_range_pairs,
                                                        DeckFuseMatchOutput *out) {
    if (first + pat_len > hay_len) return 0;
    double denom = (double)hay_len;
    double max_last_d = floor(((threshold - 0.2) * 2.0 * denom) + 0.4 * (double)first +
                              1.4 * (double)pat_len - 1.0) + 1.0;
    if (!(max_last_d >= (double)(first + pat_len - 1))) return 0;
    size_t max_last = (max_last_d >= (double)(hay_len - 1)) ? (hay_len - 1) : (size_t)max_last_d;

    int32_t r_start = (int32_t)first, r_end = (int32_t)first;
    size_t r_count = 0;
    size_t offset = first + 1;
    for (size_t k = 1; k < pat_len; ++k) {
        size_t rem_after = pat_len - 1 - k;
        if (offset + rem_after > max_last) return 0;
        int64_t hit = find_byte_neon_inline(hay + offset, (max_last - rem_after) - offset + 1, pat[k]);
        if (hit < 0) return 0;
        size_t idx = offset + (size_t)hit;
        int32_t iv = (int32_t)idx;
        if (iv == r_end + 1) {
            r_end = iv;
        } else {
            out_range_pairs[r_count * 2] = r_start;
            out_range_pairs[r_count * 2 + 1] = r_end + 1;
            r_count += 1;
            r_start = iv;
            r_end = iv;
        }
        offset = idx + 1;
    }
    double consecutive_bonus = 1.0 - ((double)(offset - first - pat_len) / denom);
    double start_bonus = 1.0 - ((double)first / denom);
    double coverage_ratio = (double)pat_len / denom;
    double score = 1.0 - (consecutive_bonus * 0.5 + start_bonus * 0.3 + coverage_ratio * 0.2);
    if (score > threshold) return 0;
    out_range_pairs[r_count * 2] = r_start;
    out_range_pairs[r_count * 2 + 1] = r_end + 1;
    out->range_count = r_count + 1;
    out->score = score;
    return 1;
}

DECK_ALIGN64
int32_t deck_fuse_fuzzy_match_bytes_neon(const uint8_t *hay, size_t hay_len,
                                         const uint8_t *pat, size_t pat_len,
                                         double threshold, int32_t include_ranges,
                                         int32_t *out_indices, double *out_score) {
    if (pat_len == 0 || hay_len < pat_len) return 0;
    int64_t rel = find_byte_neon_inline(hay, hay_len - pat_len + 1, pat[0]);
    if (rel < 0) return 0;
    return fuse_fuzzy_from_first_neon(hay, hay_len, pat, pat_len, (size_t)rel,
                                      threshold, include_ranges, out_indices, out_score);
}

// Deferred 4-accumulator printable-ASCII scan + optional pat[0] anchor find.
// Fast early exit when hay[0] >= 0x80 (CJK/UTF-8 leading byte avoids double scan!);
// zero TBL and zero per-64B UMINV stalls on printable ASCII (0x20..0x7E).
static inline __attribute__((always_inline)) int32_t
fuse_scan_ascii_and_first(const uint8_t *hay, size_t hay_len,
                          const uint8_t *pat, size_t pat_len,
                          size_t *out_scalar_count, int64_t *out_first_pos) {
    if (__builtin_expect((hay[0] & 0x80u) != 0, 0)) {
        return deck_fuse_classify_simple_neon(hay, hay_len, out_scalar_count);
    }
    const int has_pat = (pat != NULL && pat_len > 0);
    const uint8_t first_byte = has_pat ? pat[0] : 0;
    const uint8x16_t vf = vdupq_n_u8(first_byte);
    uint8x16_t min0 = vdupq_n_u8(0xFFu), min1 = vdupq_n_u8(0xFFu);
    uint8x16_t max0 = vdupq_n_u8(0x00u), max1 = vdupq_n_u8(0x00u);
    size_t i = 0;
    int64_t first_pos = -1;

    if (has_pat) {
        while (i + 64 <= hay_len) {
            uint8x16_t v0 = vld1q_u8(hay + i), v1 = vld1q_u8(hay + i + 16);
            uint8x16_t v2 = vld1q_u8(hay + i + 32), v3 = vld1q_u8(hay + i + 48);
            min0 = vminq_u8(min0, vminq_u8(v0, v1));
            min1 = vminq_u8(min1, vminq_u8(v2, v3));
            max0 = vmaxq_u8(max0, vmaxq_u8(v0, v1));
            max1 = vmaxq_u8(max1, vmaxq_u8(v2, v3));
            uint8x16_t m0 = vceqq_u8(v0, vf), m1 = vceqq_u8(v1, vf);
            uint8x16_t m2 = vceqq_u8(v2, vf), m3 = vceqq_u8(v3, vf);
            if (__builtin_expect(vmaxvq_u8(vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3))) != 0, 0)) {
                if (vmaxvq_u8(m0)) first_pos = (int64_t)(i + first_matched_lane(m0));
                else if (vmaxvq_u8(m1)) first_pos = (int64_t)(i + 16 + first_matched_lane(m1));
                else if (vmaxvq_u8(m2)) first_pos = (int64_t)(i + 32 + first_matched_lane(m2));
                else first_pos = (int64_t)(i + 48 + first_matched_lane(m3));
                i += 64;
                break;
            }
            i += 64;
        }
    }

    while (i + 64 <= hay_len) {
        size_t chunk_end = i + (((hay_len - i) > 4096 ? 4096 : (hay_len - i)) & ~(size_t)63u);
        while (i < chunk_end) {
            uint8x16_t v0 = vld1q_u8(hay + i), v1 = vld1q_u8(hay + i + 16);
            uint8x16_t v2 = vld1q_u8(hay + i + 32), v3 = vld1q_u8(hay + i + 48);
            min0 = vminq_u8(min0, vminq_u8(v0, v1));
            min1 = vminq_u8(min1, vminq_u8(v2, v3));
            max0 = vmaxq_u8(max0, vmaxq_u8(v0, v1));
            max1 = vmaxq_u8(max1, vmaxq_u8(v2, v3));
            i += 64;
        }
        if (__builtin_expect(vmaxvq_u8(vmaxq_u8(max0, max1)) > 0x7Eu, 0)) {
            return deck_fuse_classify_simple_neon(hay, hay_len, out_scalar_count);
        }
    }

    while (i + 16 <= hay_len) {
        uint8x16_t v = vld1q_u8(hay + i);
        min0 = vminq_u8(min0, v); max0 = vmaxq_u8(max0, v);
        if (first_pos < 0 && has_pat) {
            uint8x16_t m = vceqq_u8(v, vf);
            if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) first_pos = (int64_t)(i + first_matched_lane(m));
        }
        i += 16;
    }

    uint8_t tail_min = 0xFFu, tail_max = 0x00u;
    while (i < hay_len) {
        uint8_t b = hay[i];
        if (b < tail_min) tail_min = b;
        if (b > tail_max) tail_max = b;
        if (first_pos < 0 && has_pat && b == first_byte) first_pos = (int64_t)i;
        i += 1;
    }

    uint8_t min_all = vminvq_u8(vminq_u8(min0, min1));
    uint8_t max_all = vmaxvq_u8(vmaxq_u8(max0, max1));
    if (tail_min < min_all) min_all = tail_min;
    if (tail_max > max_all) max_all = tail_max;

    if (__builtin_expect((min_all < 0x20u) || (max_all > 0x7Eu), 0)) {
        int32_t kind = deck_fuse_classify_simple_neon(hay, hay_len, out_scalar_count);
        if (kind != 2) return kind;
    } else {
        *out_scalar_count = hay_len;
    }
    *out_first_pos = first_pos;
    return 2;
}

DECK_ALIGN64
int32_t deck_fuse_search_ascii_or_classify_neon(const uint8_t *hay, size_t hay_len,
                                                const uint8_t *pat, size_t pat_len,
                                                double threshold, int32_t include_ranges,
                                                int32_t *out_indices, double *out_score,
                                                size_t *out_scalar_count, int64_t *out_exact_start) {
    if (hay_len == 0) { *out_scalar_count = 0; return 3; }
    int64_t first_pos = -1;
    int32_t kind = fuse_scan_ascii_and_first(hay, hay_len, pat, pat_len, out_scalar_count, &first_pos);
    if (kind != 2) return kind;
    if (pat == NULL || pat_len == 0 || first_pos < 0) return 3;

    size_t fp = (size_t)first_pos;
    if (pat_len == 1) { *out_exact_start = first_pos; return 4; }
    if (hay_len - fp >= pat_len) {
        int64_t rel = find_exact_neon_inline(hay + fp, hay_len - fp, pat, pat_len);
        if (rel >= 0) { *out_exact_start = first_pos + rel; return 4; }
    }
    return fuse_fuzzy_from_first_neon(hay, hay_len, pat, pat_len, fp, threshold,
                                      include_ranges, out_indices, out_score) ? 5 : 3;
}

DECK_ALIGN64
int32_t deck_fuse_search_ascii_ranges_neon(const uint8_t *hay, size_t hay_len,
                                           const uint8_t *pat, size_t pat_len,
                                           double threshold, int32_t *out_range_pairs,
                                           DeckFuseMatchOutput *out) {
    if (hay_len == 0) { out->scalar_count = 0; return 3; }
    int64_t first_pos = -1;
    int32_t kind = fuse_scan_ascii_and_first(hay, hay_len, pat, pat_len, &out->scalar_count, &first_pos);
    if (kind != 2) return kind;
    if (pat == NULL || pat_len == 0 || first_pos < 0) return 3;

    size_t fp = (size_t)first_pos;
    if (pat_len == 1) { out->exact_start = first_pos; return 4; }
    if (hay_len - fp >= pat_len) {
        int64_t rel = find_exact_neon_inline(hay + fp, hay_len - fp, pat, pat_len);
        if (rel >= 0) { out->exact_start = first_pos + rel; return 4; }
    }
    return fuse_fuzzy_from_first_ranges_neon(hay, hay_len, pat, pat_len, fp, threshold,
                                             out_range_pairs, out) ? 5 : 3;
}

static inline uint8_t lower_ascii_scalar(uint8_t b) {
    return ((uint8_t)(b - (uint8_t)'A') <= 25u) ? (uint8_t)(b | 0x20u) : b;
}

static inline uint8_t ci_mask_for_lower(uint8_t lower_b) {
    return ((uint8_t)(lower_b - (uint8_t)'a') <= 25u) ? 0x20u : 0x00u;
}

static inline int64_t find_byte_ci_neon(const uint8_t *buf, size_t len, uint8_t target_lower) {
    if (len == 0) return -1;
    const uint8_t mask = ci_mask_for_lower(target_lower);
    if (len < 16) {
        for (size_t i = 0; i < len; ++i) if ((buf[i] | mask) == target_lower) return (int64_t)i;
        return -1;
    }
    const uint8x16_t vt = vdupq_n_u8(target_lower), vm = vdupq_n_u8(mask);
    {
        uint8x16_t m = vceqq_u8(vorrq_u8(vld1q_u8(buf), vm), vt);
        if (vmaxvq_u8(m) != 0) return (int64_t)first_matched_lane(m);
    }
    size_t pos = 16;
    while (pos + 64 <= len) {
        uint8x16_t m0 = vceqq_u8(vorrq_u8(vld1q_u8(buf + pos), vm), vt);
        uint8x16_t m1 = vceqq_u8(vorrq_u8(vld1q_u8(buf + pos + 16), vm), vt);
        uint8x16_t m2 = vceqq_u8(vorrq_u8(vld1q_u8(buf + pos + 32), vm), vt);
        uint8x16_t m3 = vceqq_u8(vorrq_u8(vld1q_u8(buf + pos + 48), vm), vt);
        if (__builtin_expect(vmaxvq_u8(vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3))) != 0, 0)) {
            if (vmaxvq_u8(m0)) return (int64_t)(pos + first_matched_lane(m0));
            if (vmaxvq_u8(m1)) return (int64_t)(pos + 16 + first_matched_lane(m1));
            if (vmaxvq_u8(m2)) return (int64_t)(pos + 32 + first_matched_lane(m2));
            return (int64_t)(pos + 48 + first_matched_lane(m3));
        }
        pos += 64;
    }
    while (pos + 16 <= len) {
        uint8x16_t m = vceqq_u8(vorrq_u8(vld1q_u8(buf + pos), vm), vt);
        if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) return (int64_t)(pos + first_matched_lane(m));
        pos += 16;
    }
    if (pos < len) {
        size_t tail = len - 16;
        uint8x16_t m = vceqq_u8(vorrq_u8(vld1q_u8(buf + tail), vm), vt);
        if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) return (int64_t)(tail + first_matched_lane(m));
    }
    return -1;
}

static inline int verify_ci_interior(const uint8_t *hay, size_t pos, const uint8_t *pat_lower, size_t pat_len) {
    for (size_t k = 1; k < pat_len; ++k) if (lower_ascii_scalar(hay[pos + k]) != pat_lower[k]) return 0;
    return 1;
}

static inline int check_ci_mask(const uint8_t *hay, size_t base_pos, uint8x16_t mask,
                                const uint8_t *pat_lower, size_t pat_len) {
    uint64_t bits = neon_movemask16_nibbles(mask);
    while (bits != 0) {
        size_t lane = (size_t)(__builtin_ctzll(bits) >> 2);
        if (pat_len == 2 || verify_ci_interior(hay, base_pos + lane, pat_lower, pat_len)) return 1;
        bits &= bits - 1;
    }
    return 0;
}

static inline int find_exact_ci_neon(const uint8_t *hay, size_t hay_len, const uint8_t *pat_lower, size_t pat_len) {
    if (pat_len == 0 || hay_len < pat_len) return 0;
    const uint8_t first = pat_lower[0], first_mask = ci_mask_for_lower(first);
    if (pat_len == 1) return find_byte_ci_neon(hay, hay_len, first) >= 0;

    size_t anchor2_off = pat_len - 1;
    uint8_t anchor2 = pat_lower[anchor2_off];
    if (anchor2 == first && pat_len > 2) {
        for (size_t k = pat_len - 2; k >= 1; --k) {
            if (pat_lower[k] != first) { anchor2_off = k; anchor2 = pat_lower[k]; break; }
        }
    }
    const uint8_t anchor2_mask = ci_mask_for_lower(anchor2);
    const size_t scan_limit = hay_len - pat_len + 1;
    if (scan_limit < 16) {
        for (size_t pos = 0; pos < scan_limit; ++pos) {
            if ((hay[pos] | first_mask) == first &&
                (hay[pos + anchor2_off] | anchor2_mask) == anchor2 &&
                (pat_len == 2 || verify_ci_interior(hay, pos, pat_lower, pat_len))) {
                return 1;
            }
        }
        return 0;
    }
    const uint8x16_t vf = vdupq_n_u8(first), vfm = vdupq_n_u8(first_mask);
    const uint8x16_t va2 = vdupq_n_u8(anchor2), va2m = vdupq_n_u8(anchor2_mask);
    size_t pos = 0;
    while (pos + 64 <= scan_limit) {
        uint8x16_t m0 = vandq_u8(vceqq_u8(vorrq_u8(vld1q_u8(hay + pos), vfm), vf),
                                 vceqq_u8(vorrq_u8(vld1q_u8(hay + pos + anchor2_off), va2m), va2));
        uint8x16_t m1 = vandq_u8(vceqq_u8(vorrq_u8(vld1q_u8(hay + pos + 16), vfm), vf),
                                 vceqq_u8(vorrq_u8(vld1q_u8(hay + pos + 16 + anchor2_off), va2m), va2));
        uint8x16_t m2 = vandq_u8(vceqq_u8(vorrq_u8(vld1q_u8(hay + pos + 32), vfm), vf),
                                 vceqq_u8(vorrq_u8(vld1q_u8(hay + pos + 32 + anchor2_off), va2m), va2));
        uint8x16_t m3 = vandq_u8(vceqq_u8(vorrq_u8(vld1q_u8(hay + pos + 48), vfm), vf),
                                 vceqq_u8(vorrq_u8(vld1q_u8(hay + pos + 48 + anchor2_off), va2m), va2));
        if (__builtin_expect(vmaxvq_u8(vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3))) != 0, 0)) {
            if (vmaxvq_u8(m0) && check_ci_mask(hay, pos, m0, pat_lower, pat_len)) return 1;
            if (vmaxvq_u8(m1) && check_ci_mask(hay, pos + 16, m1, pat_lower, pat_len)) return 1;
            if (vmaxvq_u8(m2) && check_ci_mask(hay, pos + 32, m2, pat_lower, pat_len)) return 1;
            if (vmaxvq_u8(m3) && check_ci_mask(hay, pos + 48, m3, pat_lower, pat_len)) return 1;
        }
        pos += 64;
    }
    while (pos + 16 <= scan_limit) {
        uint8x16_t m = vandq_u8(vceqq_u8(vorrq_u8(vld1q_u8(hay + pos), vfm), vf),
                                vceqq_u8(vorrq_u8(vld1q_u8(hay + pos + anchor2_off), va2m), va2));
        if (__builtin_expect(vmaxvq_u8(m) != 0, 0) && check_ci_mask(hay, pos, m, pat_lower, pat_len)) return 1;
        pos += 16;
    }
    if (pos < scan_limit) {
        size_t tail = scan_limit - 16;
        uint8x16_t m = vandq_u8(vceqq_u8(vorrq_u8(vld1q_u8(hay + tail), vfm), vf),
                                vceqq_u8(vorrq_u8(vld1q_u8(hay + tail + anchor2_off), va2m), va2));
        if (__builtin_expect(vmaxvq_u8(m) != 0, 0) && check_ci_mask(hay, tail, m, pat_lower, pat_len)) return 1;
    }
    return 0;
}

DECK_ALIGN64
double deck_fuse_score_ci_ascii_neon(const uint8_t *hay, size_t hay_len,
                                     const uint8_t *pat_lower, size_t pat_len, double threshold) {
    if (pat_len == 0 || hay_len == 0) return -1.0;
    if (__builtin_expect((hay[0] & 0x80u) != 0, 0)) return -2.0;

    const uint8_t first = pat_lower[0], first_mask = ci_mask_for_lower(first);
    const uint8x16_t vf = vdupq_n_u8(first), vfm = vdupq_n_u8(first_mask);
    uint8x16_t min0 = vdupq_n_u8(0xFFu), min1 = vdupq_n_u8(0xFFu);
    uint8x16_t max0 = vdupq_n_u8(0x00u), max1 = vdupq_n_u8(0x00u);
    uint8_t tail_min = 0xFFu, tail_max = 0x00u;
    size_t i = 0;
    int64_t first_pos = -1;

    while (i + 64 <= hay_len) {
        uint8x16_t v0 = vld1q_u8(hay + i), v1 = vld1q_u8(hay + i + 16);
        uint8x16_t v2 = vld1q_u8(hay + i + 32), v3 = vld1q_u8(hay + i + 48);
        min0 = vminq_u8(min0, vminq_u8(v0, v1));
        min1 = vminq_u8(min1, vminq_u8(v2, v3));
        max0 = vmaxq_u8(max0, vmaxq_u8(v0, v1));
        max1 = vmaxq_u8(max1, vmaxq_u8(v2, v3));
        uint8x16_t m0 = vceqq_u8(vorrq_u8(v0, vfm), vf), m1 = vceqq_u8(vorrq_u8(v1, vfm), vf);
        uint8x16_t m2 = vceqq_u8(vorrq_u8(v2, vfm), vf), m3 = vceqq_u8(vorrq_u8(v3, vfm), vf);
        if (__builtin_expect(vmaxvq_u8(vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3))) != 0, 0)) {
            if (vmaxvq_u8(m0)) first_pos = (int64_t)(i + first_matched_lane(m0));
            else if (vmaxvq_u8(m1)) first_pos = (int64_t)(i + 16 + first_matched_lane(m1));
            else if (vmaxvq_u8(m2)) first_pos = (int64_t)(i + 32 + first_matched_lane(m2));
            else first_pos = (int64_t)(i + 48 + first_matched_lane(m3));
            i += 64;
            break;
        }
        i += 64;
    }

    while (i + 64 <= hay_len) {
        size_t chunk_end = i + (((hay_len - i) > 4096 ? 4096 : (hay_len - i)) & ~(size_t)63u);
        while (i < chunk_end) {
            uint8x16_t v0 = vld1q_u8(hay + i), v1 = vld1q_u8(hay + i + 16);
            uint8x16_t v2 = vld1q_u8(hay + i + 32), v3 = vld1q_u8(hay + i + 48);
            min0 = vminq_u8(min0, vminq_u8(v0, v1));
            min1 = vminq_u8(min1, vminq_u8(v2, v3));
            max0 = vmaxq_u8(max0, vmaxq_u8(v0, v1));
            max1 = vmaxq_u8(max1, vmaxq_u8(v2, v3));
            i += 64;
        }
        if (__builtin_expect(vmaxvq_u8(vmaxq_u8(max0, max1)) > 0x7Eu, 0)) return -2.0;
    }

    while (i + 16 <= hay_len) {
        uint8x16_t v = vld1q_u8(hay + i);
        min0 = vminq_u8(min0, v); max0 = vmaxq_u8(max0, v);
        if (first_pos < 0) {
            uint8x16_t m = vceqq_u8(vorrq_u8(v, vfm), vf);
            if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) first_pos = (int64_t)(i + first_matched_lane(m));
        }
        i += 16;
    }

    while (i < hay_len) {
        uint8_t b = hay[i];
        if (b < tail_min) tail_min = b;
        if (b > tail_max) tail_max = b;
        if (first_pos < 0 && (b | first_mask) == first) first_pos = (int64_t)i;
        i += 1;
    }

    uint8_t min_all = vminvq_u8(vminq_u8(min0, min1));
    uint8_t max_all = vmaxvq_u8(vmaxq_u8(max0, max1));
    if (tail_min < min_all) min_all = tail_min;
    if (tail_max > max_all) max_all = tail_max;

    if (__builtin_expect((min_all < 0x20u) || (max_all > 0x7Eu), 0)) {
        if (!validate_byte_search_ascii_tbl(hay, hay_len)) return -2.0;
    }

    if (first_pos < 0) return -1.0;
    size_t fp = (size_t)first_pos;
    if (pat_len == 1) return 0.0;
    if (hay_len - fp < pat_len) return -1.0;
    if (find_exact_ci_neon(hay + fp, hay_len - fp, pat_lower, pat_len)) return 0.0;

    double denom = (double)hay_len;
    double max_last_d = floor(((threshold - 0.2) * 2.0 * denom) + 0.4 * (double)fp + 1.4 * (double)pat_len - 1.0) + 1.0;
    if (!(max_last_d >= (double)(fp + pat_len - 1))) return -1.0;
    size_t max_last = (max_last_d >= (double)(hay_len - 1)) ? (hay_len - 1) : (size_t)max_last_d;

    size_t offset = fp + 1;
    for (size_t k = 1; k < pat_len; ++k) {
        size_t rem_after = pat_len - 1 - k;
        if (offset + rem_after > max_last) return -1.0;
        int64_t hit = find_byte_ci_neon(hay + offset, (max_last - rem_after) - offset + 1, pat_lower[k]);
        if (hit < 0) return -1.0;
        offset = offset + (size_t)hit + 1;
    }

    double consecutive_bonus = 1.0 - ((double)(offset - fp - pat_len) / denom);
    double start_bonus = 1.0 - ((double)fp / denom);
    double coverage_ratio = (double)pat_len / denom;
    double score = 1.0 - (consecutive_bonus * 0.5 + start_bonus * 0.3 + coverage_ratio * 0.2);
    return (score <= threshold) ? score : -1.0;
}
#endif
