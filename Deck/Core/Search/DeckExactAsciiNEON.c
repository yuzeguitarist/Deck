// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#include "DeckExactAsciiNEON.h"

#if defined(__aarch64__) || defined(__ARM_NEON)
#include <arm_neon.h>
#include <stdlib.h>

#define DECK_ALIGN64 __attribute__((aligned(64)))

static const uint8_t kTabLfTbl[16] = {
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00,
};

static inline int is_byte_search_scalar(uint8_t b) {
    return ((uint8_t)(b - 0x20u) <= 0x5Eu) | (b == 0x09u) | (b == 0x0Au);
}

static inline uint8_t lower_ascii_scalar(uint8_t b) {
    return ((uint8_t)(b - (uint8_t)'A') <= 25u) ? (uint8_t)(b | 0x20u) : b;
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

static inline __attribute__((always_inline)) int32_t
validate_byte_search_ascii_inline(const uint8_t *buf, size_t len) {
    if (len == 0) return 1;
    if (len < 16) {
        uint8_t ok = 1;
        for (size_t i = 0; i < len; ++i) ok &= (uint8_t)is_byte_search_scalar(buf[i]);
        return (int32_t)ok;
    }
    const uint8x16_t v20 = vdupq_n_u8(0x20u), v5e = vdupq_n_u8(0x5Eu), tbl = vld1q_u8(kTabLfTbl);
    uint8x16_t acc0 = vdupq_n_u8(0xFFu), acc1 = vdupq_n_u8(0xFFu);
    uint8x16_t acc2 = vdupq_n_u8(0xFFu), acc3 = vdupq_n_u8(0xFFu);
    const uint8_t *p = buf, *end = buf + len;
    while ((size_t)(end - p) >= 64) {
        size_t chunk = (size_t)(end - p);
        if (chunk > 4096) chunk = 4096;
        const uint8_t *chunk_end = p + (chunk & ~(size_t)63u);
        while (p < chunk_end) {
            acc0 = vandq_u8(acc0, neon_is_byte_search(vld1q_u8(p), v20, v5e, tbl));
            acc1 = vandq_u8(acc1, neon_is_byte_search(vld1q_u8(p + 16), v20, v5e, tbl));
            acc2 = vandq_u8(acc2, neon_is_byte_search(vld1q_u8(p + 32), v20, v5e, tbl));
            acc3 = vandq_u8(acc3, neon_is_byte_search(vld1q_u8(p + 48), v20, v5e, tbl));
            p += 64;
        }
        if (vminvq_u8(vandq_u8(vandq_u8(acc0, acc1), vandq_u8(acc2, acc3))) == 0) return 0;
    }
    uint8x16_t acc = vandq_u8(vandq_u8(acc0, acc1), vandq_u8(acc2, acc3));
    while ((size_t)(end - p) >= 16) { acc = vandq_u8(acc, neon_is_byte_search(vld1q_u8(p), v20, v5e, tbl)); p += 16; }
    if (p < end) acc = vandq_u8(acc, neon_is_byte_search(vld1q_u8(end - 16), v20, v5e, tbl));
    return vminvq_u8(acc) != 0 ? 1 : 0;
}

static __attribute__((noinline)) int32_t
validate_byte_search_ascii_cold(const uint8_t *buf, size_t len) {
    return validate_byte_search_ascii_inline(buf, len);
}

DECK_ALIGN64
int32_t deck_validate_byte_search_ascii_neon(const uint8_t *buf, size_t len) {
    return validate_byte_search_ascii_inline(buf, len);
}

DECK_ALIGN64
int64_t deck_exact_ascii_prepare_needle_neon(const uint8_t *query, size_t query_len,
                                             uint8_t *out_lower, size_t out_cap) {
    if (query_len == 0 || query_len > out_cap) return -1;
    if (query_len < 16) {
        uint8_t ok = 1;
        for (size_t i = 0; i < query_len; ++i) {
            uint8_t b = query[i];
            ok &= (uint8_t)is_byte_search_scalar(b);
            out_lower[i] = lower_ascii_scalar(b);
        }
        return ok ? (int64_t)query_len : -1;
    }
    const uint8x16_t v20 = vdupq_n_u8(0x20u), v5e = vdupq_n_u8(0x5Eu);
    const uint8x16_t vA = vdupq_n_u8((uint8_t)'A'), v25 = vdupq_n_u8(25u), tbl = vld1q_u8(kTabLfTbl);
    uint8x16_t valid_acc = vdupq_n_u8(0xFFu);
    size_t i = 0;
    for (; i + 16 <= query_len; i += 16) {
        uint8x16_t v = vld1q_u8(query + i);
        valid_acc = vandq_u8(valid_acc, neon_is_byte_search(v, v20, v5e, tbl));
        vst1q_u8(out_lower + i, vorrq_u8(v, vandq_u8(vcleq_u8(vsubq_u8(v, vA), v25), v20)));
    }
    if (i < query_len) {
        size_t tail = query_len - 16;
        uint8x16_t v = vld1q_u8(query + tail);
        valid_acc = vandq_u8(valid_acc, neon_is_byte_search(v, v20, v5e, tbl));
        vst1q_u8(out_lower + tail, vorrq_u8(v, vandq_u8(vcleq_u8(vsubq_u8(v, vA), v25), v20)));
    }
    return vminvq_u8(valid_acc) != 0 ? (int64_t)query_len : -1;
}

static inline __attribute__((always_inline)) int
verify_candidate_interior_impl(const uint8_t *hay_at_pos, const uint8_t *pat,
                               size_t pat_len, int pat_is_lowered) {
    for (size_t k = 1; k < pat_len; ++k) {
        uint8_t pb = pat_is_lowered ? pat[k] : lower_ascii_scalar(pat[k]);
        if (lower_ascii_scalar(hay_at_pos[k]) != pb) return 0;
    }
    return 1;
}

static inline __attribute__((always_inline)) int
check_mask_candidates_impl(const uint8_t *hay, size_t base_pos, uint8x16_t match_vec,
                           const uint8_t *pat, size_t pat_len, int pat_is_lowered) {
    uint64_t mask = neon_movemask16_nibbles(match_vec);
    while (mask != 0) {
        unsigned lane = (unsigned)(__builtin_ctzll(mask) >> 2);
        if (pat_len == 2 ||
            verify_candidate_interior_impl(hay + base_pos + lane, pat, pat_len, pat_is_lowered)) {
            return 1;
        }
        mask &= mask - 1;
    }
    return 0;
}

// Compact zero-spill leaf-friendly 64B NEON scan: zero stack buffer, zero
// ___stack_chk_guard, zero d8..d15 callee-save spills, 8-op min/max printable
// validation (0x20..0x7E) with 2 independent accumulator pairs.
static inline __attribute__((always_inline)) int32_t
exact_ascii_contains_core(const uint8_t *hay, size_t hay_len,
                          const uint8_t *pat, size_t pat_len, int pat_is_lowered) {
    if (hay_len < pat_len) {
        return validate_byte_search_ascii_cold(hay, hay_len) ? 0 : -1;
    }

    const uint8_t first = pat_is_lowered ? pat[0] : lower_ascii_scalar(pat[0]);
    const uint8_t first_mask_b = ((uint8_t)(first - (uint8_t)'a') <= 25u) ? 0x20u : 0x00u;
    const uint8x16_t vf = vdupq_n_u8(first);
    const uint8x16_t vf_mask = vdupq_n_u8(first_mask_b);

    if (pat_len == 1) {
        if (hay_len < 16) {
            uint8_t ok = 1;
            int found = 0;
            for (size_t i = 0; i < hay_len; ++i) {
                uint8_t b = hay[i];
                ok &= (uint8_t)is_byte_search_scalar(b);
                if ((uint8_t)(b | first_mask_b) == first) found = 1;
            }
            return ok ? found : -1;
        }
        uint8x16_t min0 = vdupq_n_u8(0xFFu), min1 = vdupq_n_u8(0xFFu);
        uint8x16_t max0 = vdupq_n_u8(0x00u), max1 = vdupq_n_u8(0x00u);
        size_t pos = 0;
        int found = 0;
        while (pos + 64 <= hay_len) {
            uint8x16_t v0 = vld1q_u8(hay + pos), v1 = vld1q_u8(hay + pos + 16);
            uint8x16_t v2 = vld1q_u8(hay + pos + 32), v3 = vld1q_u8(hay + pos + 48);
            min0 = vminq_u8(min0, vminq_u8(v0, v1));
            min1 = vminq_u8(min1, vminq_u8(v2, v3));
            max0 = vmaxq_u8(max0, vmaxq_u8(v0, v1));
            max1 = vmaxq_u8(max1, vmaxq_u8(v2, v3));
            uint8x16_t m0 = vceqq_u8(vorrq_u8(v0, vf_mask), vf);
            uint8x16_t m1 = vceqq_u8(vorrq_u8(v1, vf_mask), vf);
            uint8x16_t m2 = vceqq_u8(vorrq_u8(v2, vf_mask), vf);
            uint8x16_t m3 = vceqq_u8(vorrq_u8(v3, vf_mask), vf);
            pos += 64;
            if (vmaxvq_u8(vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3))) != 0) { found = 1; break; }
        }
        if (!found) {
            while (pos + 16 <= hay_len) {
                uint8x16_t v = vld1q_u8(hay + pos);
                min0 = vminq_u8(min0, v); max0 = vmaxq_u8(max0, v);
                pos += 16;
                if (vmaxvq_u8(vceqq_u8(vorrq_u8(v, vf_mask), vf)) != 0) { found = 1; break; }
            }
        }
        if (!found && pos < hay_len) {
            uint8x16_t v = vld1q_u8(hay + hay_len - 16);
            min0 = vminq_u8(min0, v); max0 = vmaxq_u8(max0, v);
            pos = hay_len;
            if (vmaxvq_u8(vceqq_u8(vorrq_u8(v, vf_mask), vf)) != 0) found = 1;
        }
        if (__builtin_expect((vminvq_u8(vminq_u8(min0, min1)) < 0x20u) ||
                             (vmaxvq_u8(vmaxq_u8(max0, max1)) > 0x7Eu), 0)) {
            if (!validate_byte_search_ascii_cold(hay, hay_len)) return -1;
        } else if (pos < hay_len && !validate_byte_search_ascii_cold(hay + pos, hay_len - pos)) {
            return -1;
        }
        return found;
    }

    size_t anchor2_off = pat_len - 1;
    uint8_t anchor2 = pat_is_lowered ? pat[anchor2_off] : lower_ascii_scalar(pat[anchor2_off]);
    if (anchor2 == first && pat_len > 2) {
        for (size_t k = pat_len - 2; k >= 1; --k) {
            uint8_t b = pat_is_lowered ? pat[k] : lower_ascii_scalar(pat[k]);
            if (b != first) { anchor2_off = k; anchor2 = b; break; }
        }
    }
    const uint8_t anchor2_mask_b = ((uint8_t)(anchor2 - (uint8_t)'a') <= 25u) ? 0x20u : 0x00u;
    const uint8x16_t va2 = vdupq_n_u8(anchor2);
    const uint8x16_t va2_mask = vdupq_n_u8(anchor2_mask_b);

    const size_t scan_limit = hay_len - pat_len + 1;
    if (scan_limit < 16) {
        int found = 0;
        for (size_t pos = 0; pos < scan_limit; ++pos) {
            if ((uint8_t)(hay[pos] | first_mask_b) == first &&
                (uint8_t)(hay[pos + anchor2_off] | anchor2_mask_b) == anchor2 &&
                (pat_len == 2 || verify_candidate_interior_impl(hay + pos, pat, pat_len, pat_is_lowered))) {
                found = 1;
                break;
            }
        }
        return validate_byte_search_ascii_cold(hay, hay_len) ? found : -1;
    }

    uint8x16_t min0 = vdupq_n_u8(0xFFu), min1 = vdupq_n_u8(0xFFu);
    uint8x16_t max0 = vdupq_n_u8(0x00u), max1 = vdupq_n_u8(0x00u);
    size_t pos = 0, validated_end = 0;
    int found = 0;

    while (pos + 64 <= scan_limit) {
        uint8x16_t v0 = vld1q_u8(hay + pos);
        uint8x16_t v1 = vld1q_u8(hay + pos + 16);
        uint8x16_t v2 = vld1q_u8(hay + pos + 32);
        uint8x16_t v3 = vld1q_u8(hay + pos + 48);

        min0 = vminq_u8(min0, vminq_u8(v0, v1));
        min1 = vminq_u8(min1, vminq_u8(v2, v3));
        max0 = vmaxq_u8(max0, vmaxq_u8(v0, v1));
        max1 = vmaxq_u8(max1, vmaxq_u8(v2, v3));

        uint8x16_t a0 = vld1q_u8(hay + pos + anchor2_off);
        uint8x16_t a1 = vld1q_u8(hay + pos + 16 + anchor2_off);
        uint8x16_t a2 = vld1q_u8(hay + pos + 32 + anchor2_off);
        uint8x16_t a3 = vld1q_u8(hay + pos + 48 + anchor2_off);

        uint8x16_t m0 = vandq_u8(vceqq_u8(vorrq_u8(v0, vf_mask), vf),
                                 vceqq_u8(vorrq_u8(a0, va2_mask), va2));
        uint8x16_t m1 = vandq_u8(vceqq_u8(vorrq_u8(v1, vf_mask), vf),
                                 vceqq_u8(vorrq_u8(a1, va2_mask), va2));
        uint8x16_t m2 = vandq_u8(vceqq_u8(vorrq_u8(v2, vf_mask), vf),
                                 vceqq_u8(vorrq_u8(a2, va2_mask), va2));
        uint8x16_t m3 = vandq_u8(vceqq_u8(vorrq_u8(v3, vf_mask), vf),
                                 vceqq_u8(vorrq_u8(a3, va2_mask), va2));

        validated_end = pos + 64;
        if (__builtin_expect(vmaxvq_u8(vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3))) != 0, 0)) {
            if (vmaxvq_u8(m0) != 0 && check_mask_candidates_impl(hay, pos, m0, pat, pat_len, pat_is_lowered)) { found = 1; break; }
            if (vmaxvq_u8(m1) != 0 && check_mask_candidates_impl(hay, pos + 16, m1, pat, pat_len, pat_is_lowered)) { found = 1; break; }
            if (vmaxvq_u8(m2) != 0 && check_mask_candidates_impl(hay, pos + 32, m2, pat, pat_len, pat_is_lowered)) { found = 1; break; }
            if (vmaxvq_u8(m3) != 0 && check_mask_candidates_impl(hay, pos + 48, m3, pat, pat_len, pat_is_lowered)) { found = 1; break; }
        }
        pos += 64;
    }

    if (!found) {
        while (pos + 16 <= scan_limit) {
            uint8x16_t v = vld1q_u8(hay + pos);
            min0 = vminq_u8(min0, v); max0 = vmaxq_u8(max0, v);
            uint8x16_t m = vandq_u8(vceqq_u8(vorrq_u8(v, vf_mask), vf),
                                    vceqq_u8(vorrq_u8(vld1q_u8(hay + pos + anchor2_off), va2_mask), va2));
            validated_end = pos + 16;
            if (__builtin_expect(vmaxvq_u8(m) != 0, 0) &&
                check_mask_candidates_impl(hay, pos, m, pat, pat_len, pat_is_lowered)) {
                found = 1; break;
            }
            pos += 16;
        }
    }

    if (!found && pos < scan_limit) {
        size_t tail_pos = scan_limit - 16;
        uint8x16_t v = vld1q_u8(hay + tail_pos);
        min0 = vminq_u8(min0, v); max0 = vmaxq_u8(max0, v);
        validated_end = scan_limit;
        uint8x16_t m = vandq_u8(vceqq_u8(vorrq_u8(v, vf_mask), vf),
                                vceqq_u8(vorrq_u8(vld1q_u8(hay + tail_pos + anchor2_off), va2_mask), va2));
        if (__builtin_expect(vmaxvq_u8(m) != 0, 0) &&
            check_mask_candidates_impl(hay, tail_pos, m, pat, pat_len, pat_is_lowered)) {
            found = 1;
        }
    }

    if (validated_end < hay_len && (hay_len - validated_end) <= 16 && hay_len >= 16) {
        uint8x16_t vtail = vld1q_u8(hay + hay_len - 16);
        min0 = vminq_u8(min0, vtail); max0 = vmaxq_u8(max0, vtail);
        validated_end = hay_len;
    }

    if (__builtin_expect((vminvq_u8(vminq_u8(min0, min1)) < 0x20u) ||
                         (vmaxvq_u8(vmaxq_u8(max0, max1)) > 0x7Eu), 0)) {
        if (!validate_byte_search_ascii_cold(hay, hay_len)) return -1;
    } else if (validated_end < hay_len) {
        if (!validate_byte_search_ascii_cold(hay + validated_end, hay_len - validated_end)) return -1;
    }
    return found;
}

DECK_ALIGN64
int32_t deck_exact_ascii_contains_prepared_neon(const uint8_t *hay, size_t hay_len,
                                                const uint8_t *needle_lower, size_t needle_len) {
    if (needle_len == 0) return -1;
    return exact_ascii_contains_core(hay, hay_len, needle_lower, needle_len, 1);
}

static __attribute__((noinline)) int32_t
deck_exact_ascii_contains_long_query_neon(const uint8_t *hay, size_t hay_len,
                                          const uint8_t *query, size_t query_len) {
    uint8_t stack_buf[256];
    uint8_t *needle = stack_buf;
    if (query_len > sizeof(stack_buf)) {
        needle = (uint8_t *)malloc(query_len);
        if (!needle) return -1;
    }
    int64_t nlen = deck_exact_ascii_prepare_needle_neon(query, query_len, needle, query_len);
    int32_t res = -1;
    if (nlen > 0) res = deck_exact_ascii_contains_prepared_neon(hay, hay_len, needle, (size_t)nlen);
    if (needle != stack_buf) free(needle);
    return res;
}

DECK_ALIGN64
int32_t deck_exact_ascii_contains_neon(const uint8_t *hay, size_t hay_len,
                                       const uint8_t *query, size_t query_len) {
    if (query_len == 0) return -1;
    if (__builtin_expect(query_len > 16, 0)) {
        return deck_exact_ascii_contains_long_query_neon(hay, hay_len, query, query_len);
    }
    uint8_t ok = 1;
    for (size_t i = 0; i < query_len; ++i) ok &= (uint8_t)is_byte_search_scalar(query[i]);
    if (__builtin_expect(!ok, 0)) return -1;
    return exact_ascii_contains_core(hay, hay_len, query, query_len, 0);
}
#endif
