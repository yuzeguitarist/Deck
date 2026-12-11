// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#include "DeckFuseSearchNEON.h"

// Disable C FMA contraction so the double-precision FuseSearch score matches
// Swift's strict IEEE-754 unfused multiply/add to 0 ULP across -O0..-O3.
#pragma STDC FP_CONTRACT OFF

#include <arm_neon.h>
#include <math.h>
#include <string.h>

static const uint8_t kTabLfTbl[16] = {
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00,
};

static inline int is_byte_search_scalar(uint8_t b) {
    return ((uint8_t)(b - 0x20u) <= 0x5Eu) | (b == 0x09u) | (b == 0x0Au);
}

static inline uint8x16_t neon_is_byte_search(uint8x16_t v,
                                             uint8x16_t v20,
                                             uint8x16_t v5e,
                                             uint8x16_t tbl) {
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

// Exact mirror of FuseSearch.isSimpleScalar(_ value: UInt32) (FuseSearch.swift:62-75)
static inline int is_simple_scalar(uint32_t value) {
    if (value < 0x80u) {
        return is_byte_search_scalar((uint8_t)value);
    }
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

// 4x16B unrolled UTF-8 scalar count using signed comparison:
// (b & 0xC0) != 0x80  <=>  (int8_t)b >= -64.
// Batch up to 60 iterations per uint8x16_t flush: max lane sum = 60 * 4 = 240 <= 255!
size_t deck_utf8_scalar_count_neon(const uint8_t *buf, size_t len) {
    size_t count = 0;
    size_t i = 0;

    if (len >= 16) {
        const int8x16_t vneg64 = vdupq_n_s8(-64);

        while (i + 64 <= len) {
            size_t iters = (len - i) >> 6;
            if (iters > 60) {
                iters = 60;
            }
            uint8x16_t acc = vdupq_n_u8(0);
            for (size_t k = 0; k < iters; ++k) {
                uint8x16_t m0 =
                    vcgeq_s8(vld1q_s8((const int8_t *)(buf + i)), vneg64);
                uint8x16_t m1 =
                    vcgeq_s8(vld1q_s8((const int8_t *)(buf + i + 16)), vneg64);
                uint8x16_t m2 =
                    vcgeq_s8(vld1q_s8((const int8_t *)(buf + i + 32)), vneg64);
                uint8x16_t m3 =
                    vcgeq_s8(vld1q_s8((const int8_t *)(buf + i + 48)), vneg64);
                // Subtracting 0xFF adds +1; subtracting 0x00 adds 0.
                acc = vsubq_u8(acc, m0);
                acc = vsubq_u8(acc, m1);
                acc = vsubq_u8(acc, m2);
                acc = vsubq_u8(acc, m3);
                i += 64;
            }
            count += (size_t)vaddlvq_u8(acc);
        }

        if (i + 16 <= len) {
            uint8x16_t acc = vdupq_n_u8(0);
            while (i + 16 <= len) {
                uint8x16_t m =
                    vcgeq_s8(vld1q_s8((const int8_t *)(buf + i)), vneg64);
                acc = vsubq_u8(acc, m);
                i += 16;
            }
            count += (size_t)vaddlvq_u8(acc);
        }
    }

    for (; i < len; ++i) {
        count += (size_t)((int8_t)buf[i] >= -64);
    }
    return count;
}

int32_t deck_fuse_classify_simple_neon(const uint8_t *buf,
                                       size_t len,
                                       size_t *out_scalar_count) {
    if (len == 0) {
        *out_scalar_count = 0;
        return 2;
    }

    const uint8x16_t v20 = vdupq_n_u8(0x20u);
    const uint8x16_t v5e = vdupq_n_u8(0x5Eu);
    const uint8x16_t tbl = vld1q_u8(kTabLfTbl);

    size_t i = 0;

    // Fast path 1: pure byte-search ASCII (includes 0x20..0x7E, '\t', '\n')
    // scanned 64B (4x16B) per iteration.
    while (i + 64 <= len) {
        uint8x16_t v0 = vld1q_u8(buf + i);
        uint8x16_t v1 = vld1q_u8(buf + i + 16);
        uint8x16_t v2 = vld1q_u8(buf + i + 32);
        uint8x16_t v3 = vld1q_u8(buf + i + 48);

        uint8x16_t ok01 = vandq_u8(neon_is_byte_search(v0, v20, v5e, tbl),
                                   neon_is_byte_search(v1, v20, v5e, tbl));
        uint8x16_t ok23 = vandq_u8(neon_is_byte_search(v2, v20, v5e, tbl),
                                   neon_is_byte_search(v3, v20, v5e, tbl));
        if (__builtin_expect(vminvq_u8(vandq_u8(ok01, ok23)) == 0, 0)) {
            break;
        }
        i += 64;
    }

    while (i + 16 <= len) {
        uint8x16_t v = vld1q_u8(buf + i);
        if (__builtin_expect(
                vminvq_u8(neon_is_byte_search(v, v20, v5e, tbl)) == 0, 0)) {
            break;
        }
        i += 16;
    }

    // If remaining < 16 bytes are also valid byte-search ASCII, finish cleanly.
    size_t scalars = i;
    int is_ascii = 1;

    while (i < len) {
        // Re-enter 16B NEON whenever an ASCII run resumes inside mixed UTF-8 text.
        if (i + 16 <= len) {
            uint8x16_t v = vld1q_u8(buf + i);
            if (vminvq_u8(neon_is_byte_search(v, v20, v5e, tbl)) != 0) {
                i += 16;
                scalars += 16;
                continue;
            }
        }

        uint8_t lead = buf[i];
        if (lead < 0x80u) {
            if (!is_byte_search_scalar(lead)) {
                *out_scalar_count = 0;
                return 0;
            }
            i += 1;
            scalars += 1;
        } else {
            is_ascii = 0;
            uint32_t value;
            size_t step;
            if (lead >= 0xC2u && lead <= 0xDFu) {
                if (i + 2 > len) {
                    *out_scalar_count = 0;
                    return 0;
                }
                step = 2;
                value = ((uint32_t)(lead & 0x1Fu) << 6) |
                        (uint32_t)(buf[i + 1] & 0x3Fu);
            } else if (lead >= 0xE0u && lead <= 0xEFu) {
                if (i + 3 > len) {
                    *out_scalar_count = 0;
                    return 0;
                }
                step = 3;
                value = ((uint32_t)(lead & 0x0Fu) << 12) |
                        ((uint32_t)(buf[i + 1] & 0x3Fu) << 6) |
                        (uint32_t)(buf[i + 2] & 0x3Fu);
            } else {
                // 4-byte UTF-8 scalars (or invalid lead bytes) are never simple.
                *out_scalar_count = 0;
                return 0;
            }

            if (!is_simple_scalar(value)) {
                *out_scalar_count = 0;
                return 0;
            }
            i += step;
            scalars += 1;
        }
    }

    *out_scalar_count = scalars;
    return is_ascii ? 2 : 1;
}

int64_t deck_fuse_find_byte_neon(const uint8_t *buf, size_t len, uint8_t target) {
    if (len == 0) {
        return -1;
    }
    if (len < 16) {
        for (size_t i = 0; i < len; ++i) {
            if (buf[i] == target) {
                return (int64_t)i;
            }
        }
        return -1;
    }

    const uint8x16_t vt = vdupq_n_u8(target);
    size_t pos = 0;

    while (pos + 64 <= len) {
        uint8x16_t m0 = vceqq_u8(vld1q_u8(buf + pos), vt);
        uint8x16_t m1 = vceqq_u8(vld1q_u8(buf + pos + 16), vt);
        uint8x16_t m2 = vceqq_u8(vld1q_u8(buf + pos + 32), vt);
        uint8x16_t m3 = vceqq_u8(vld1q_u8(buf + pos + 48), vt);
        uint8x16_t mall = vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3));
        if (__builtin_expect(vmaxvq_u8(mall) != 0, 0)) {
            uint64_t mask;
            if ((mask = neon_movemask16_nibbles(m0)) != 0) {
                return (int64_t)(pos + (size_t)(__builtin_ctzll(mask) >> 2));
            }
            if ((mask = neon_movemask16_nibbles(m1)) != 0) {
                return (int64_t)(pos + 16 +
                                 (size_t)(__builtin_ctzll(mask) >> 2));
            }
            if ((mask = neon_movemask16_nibbles(m2)) != 0) {
                return (int64_t)(pos + 32 +
                                 (size_t)(__builtin_ctzll(mask) >> 2));
            }
            mask = neon_movemask16_nibbles(m3);
            return (int64_t)(pos + 48 + (size_t)(__builtin_ctzll(mask) >> 2));
        }
        pos += 64;
    }

    while (pos + 16 <= len) {
        uint8x16_t m = vceqq_u8(vld1q_u8(buf + pos), vt);
        if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) {
            uint64_t mask = neon_movemask16_nibbles(m);
            return (int64_t)(pos + (size_t)(__builtin_ctzll(mask) >> 2));
        }
        pos += 16;
    }

    if (pos < len) {
        size_t tail = len - 16;
        uint8x16_t m = vceqq_u8(vld1q_u8(buf + tail), vt);
        if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) {
            uint64_t mask = neon_movemask16_nibbles(m);
            return (int64_t)(tail + (size_t)(__builtin_ctzll(mask) >> 2));
        }
    }
    return -1;
}

int64_t deck_fuse_find_exact_neon(const uint8_t *hay,
                                  size_t hay_len,
                                  const uint8_t *needle,
                                  size_t needle_len) {
    if (needle_len == 0 || hay_len < needle_len) {
        return -1;
    }
    const uint8_t first = needle[0];
    if (needle_len == 1) {
        return deck_fuse_find_byte_neon(hay, hay_len, first);
    }

    size_t anchor2_off = needle_len - 1;
    uint8_t anchor2 = needle[anchor2_off];
    if (anchor2 == first && needle_len > 2) {
        for (size_t k = needle_len - 2; k >= 1; --k) {
            if (needle[k] != first) {
                anchor2_off = k;
                anchor2 = needle[k];
                break;
            }
        }
    }

    const size_t scan_limit = hay_len - needle_len + 1;
    if (scan_limit < 16) {
        for (size_t pos = 0; pos < scan_limit; ++pos) {
            if (hay[pos] == first && hay[pos + anchor2_off] == anchor2 &&
                (needle_len == 2 ||
                 memcmp(hay + pos + 1, needle + 1, needle_len - 1) == 0)) {
                return (int64_t)pos;
            }
        }
        return -1;
    }

    const uint8x16_t vf = vdupq_n_u8(first);
    const uint8x16_t va2 = vdupq_n_u8(anchor2);
    size_t pos = 0;

    while (pos + 64 <= scan_limit) {
        uint8x16_t m0 =
            vandq_u8(vceqq_u8(vld1q_u8(hay + pos), vf),
                     vceqq_u8(vld1q_u8(hay + pos + anchor2_off), va2));
        uint8x16_t m1 =
            vandq_u8(vceqq_u8(vld1q_u8(hay + pos + 16), vf),
                     vceqq_u8(vld1q_u8(hay + pos + 16 + anchor2_off), va2));
        uint8x16_t m2 =
            vandq_u8(vceqq_u8(vld1q_u8(hay + pos + 32), vf),
                     vceqq_u8(vld1q_u8(hay + pos + 32 + anchor2_off), va2));
        uint8x16_t m3 =
            vandq_u8(vceqq_u8(vld1q_u8(hay + pos + 48), vf),
                     vceqq_u8(vld1q_u8(hay + pos + 48 + anchor2_off), va2));
        uint8x16_t mall = vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3));
        if (__builtin_expect(vmaxvq_u8(mall) != 0, 0)) {
            uint8x16_t ms[4] = {m0, m1, m2, m3};
            for (size_t c = 0; c < 4; ++c) {
                if (vmaxvq_u8(ms[c]) == 0) {
                    continue;
                }
                uint64_t mask = neon_movemask16_nibbles(ms[c]);
                while (mask != 0) {
                    unsigned lane = (unsigned)(__builtin_ctzll(mask) >> 2);
                    size_t cand = pos + c * 16 + lane;
                    if (needle_len == 2 ||
                        memcmp(hay + cand + 1, needle + 1, needle_len - 1) ==
                            0) {
                        return (int64_t)cand;
                    }
                    mask &= mask - 1;
                }
            }
        }
        pos += 64;
    }

    while (pos + 16 <= scan_limit) {
        uint8x16_t m =
            vandq_u8(vceqq_u8(vld1q_u8(hay + pos), vf),
                     vceqq_u8(vld1q_u8(hay + pos + anchor2_off), va2));
        if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) {
            uint64_t mask = neon_movemask16_nibbles(m);
            while (mask != 0) {
                unsigned lane = (unsigned)(__builtin_ctzll(mask) >> 2);
                size_t cand = pos + lane;
                if (needle_len == 2 ||
                    memcmp(hay + cand + 1, needle + 1, needle_len - 1) == 0) {
                    return (int64_t)cand;
                }
                mask &= mask - 1;
            }
        }
        pos += 16;
    }

    if (pos < scan_limit) {
        size_t tail = scan_limit - 16;
        uint8x16_t m =
            vandq_u8(vceqq_u8(vld1q_u8(hay + tail), vf),
                     vceqq_u8(vld1q_u8(hay + tail + anchor2_off), va2));
        if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) {
            uint64_t mask = neon_movemask16_nibbles(m);
            while (mask != 0) {
                unsigned lane = (unsigned)(__builtin_ctzll(mask) >> 2);
                size_t cand = tail + lane;
                if (needle_len == 2 ||
                    memcmp(hay + cand + 1, needle + 1, needle_len - 1) == 0) {
                    return (int64_t)cand;
                }
                mask &= mask - 1;
            }
        }
    }
    return -1;
}

int32_t deck_ascii_lowercase_neon(const uint8_t *src,
                                  size_t len,
                                  uint8_t *dst) {
    if (len == 0) {
        return 1;
    }
    if (len < 16) {
        uint8_t or_acc = 0;
        for (size_t i = 0; i < len; ++i) {
            uint8_t b = src[i];
            or_acc |= b;
            dst[i] = ((uint8_t)(b - (uint8_t)'A') <= 25u) ? (uint8_t)(b | 0x20u)
                                                          : b;
        }
        return (or_acc & 0x80u) == 0 ? 1 : 0;
    }

    const uint8x16_t vA = vdupq_n_u8((uint8_t)'A');
    const uint8x16_t v25 = vdupq_n_u8(25u);
    const uint8x16_t v20 = vdupq_n_u8(0x20u);

    uint8x16_t or0 = vdupq_n_u8(0), or1 = vdupq_n_u8(0), or2 = vdupq_n_u8(0),
               or3 = vdupq_n_u8(0);

    size_t i = 0;
    while (i + 64 <= len) {
        uint8x16_t v0 = vld1q_u8(src + i);
        uint8x16_t v1 = vld1q_u8(src + i + 16);
        uint8x16_t v2 = vld1q_u8(src + i + 32);
        uint8x16_t v3 = vld1q_u8(src + i + 48);

        or0 = vorrq_u8(or0, v0);
        or1 = vorrq_u8(or1, v1);
        or2 = vorrq_u8(or2, v2);
        or3 = vorrq_u8(or3, v3);

        uint8x16_t l0 = vorrq_u8(v0, vandq_u8(vcleq_u8(vsubq_u8(v0, vA), v25), v20));
        uint8x16_t l1 = vorrq_u8(v1, vandq_u8(vcleq_u8(vsubq_u8(v1, vA), v25), v20));
        uint8x16_t l2 = vorrq_u8(v2, vandq_u8(vcleq_u8(vsubq_u8(v2, vA), v25), v20));
        uint8x16_t l3 = vorrq_u8(v3, vandq_u8(vcleq_u8(vsubq_u8(v3, vA), v25), v20));

        vst1q_u8(dst + i, l0);
        vst1q_u8(dst + i + 16, l1);
        vst1q_u8(dst + i + 32, l2);
        vst1q_u8(dst + i + 48, l3);
        i += 64;
    }

    uint8x16_t or_acc = vorrq_u8(vorrq_u8(or0, or1), vorrq_u8(or2, or3));
    while (i + 16 <= len) {
        uint8x16_t v = vld1q_u8(src + i);
        or_acc = vorrq_u8(or_acc, v);
        uint8x16_t lo = vorrq_u8(v, vandq_u8(vcleq_u8(vsubq_u8(v, vA), v25), v20));
        vst1q_u8(dst + i, lo);
        i += 16;
    }

    if (i < len) {
        size_t tail = len - 16;
        uint8x16_t v = vld1q_u8(src + tail);
        or_acc = vorrq_u8(or_acc, v);
        uint8x16_t lo = vorrq_u8(v, vandq_u8(vcleq_u8(vsubq_u8(v, vA), v25), v20));
        vst1q_u8(dst + tail, lo);
    }

    return (vmaxvq_u8(or_acc) & 0x80u) == 0 ? 1 : 0;
}

static inline int32_t fuse_fuzzy_from_first_neon(const uint8_t *hay,
                                                 size_t hay_len,
                                                 const uint8_t *pat,
                                                 size_t pat_len,
                                                 size_t first,
                                                 double threshold,
                                                 int32_t include_ranges,
                                                 int32_t *out_indices,
                                                 double *out_score) {
    if (first + pat_len > hay_len) {
        return 0;
    }
    if (include_ranges && out_indices) {
        out_indices[0] = (int32_t)first;
    }

    // Compute safe upper bound on last matched index from actual `first`
    // (Lean 4 FusePruning theorem: 10*n*score = 2*n + 5*last - 2*first + 5 - 7*m).
    // Add +1 safety margin to guarantee IEEE-754 rounding never drops an exact
    // score == threshold hit (e.g. n=20, m=2, first=3, last=19 -> score==0.6).
    double denom = (double)hay_len;
    double max_last_d =
        floor(((threshold - 0.2) * 2.0 * denom) + 0.4 * (double)first +
              1.4 * (double)pat_len - 1.0) +
        1.0;
    // Guard NaN threshold cleanly: `!(max_last_d >= ...)` rejects NaN without UB!
    if (!(max_last_d >= (double)(first + pat_len - 1))) {
        return 0;
    }
    size_t max_last = (max_last_d >= (double)(hay_len - 1))
                          ? (hay_len - 1)
                          : (size_t)max_last_d;

    size_t offset = first + 1;
    for (size_t k = 1; k < pat_len; ++k) {
        size_t rem_after = pat_len - 1 - k;
        if (offset + rem_after > max_last) {
            return 0;
        }
        size_t search_len = (max_last - rem_after) - offset + 1;
        int64_t hit = deck_fuse_find_byte_neon(hay + offset, search_len, pat[k]);
        if (hit < 0) {
            return 0;
        }
        size_t idx = offset + (size_t)hit;
        if (include_ranges && out_indices) {
            out_indices[k] = (int32_t)idx;
        }
        offset = idx + 1;
    }

    // Exact IEEE-754 double formula verbatim from FuseSearch.swift:332-339
    size_t total_distance = offset - first - pat_len;
    double consecutive_bonus = 1.0 - ((double)total_distance / denom);
    double start_bonus = 1.0 - ((double)first / denom);
    double coverage_ratio = (double)pat_len / denom;
    double score =
        1.0 - (consecutive_bonus * 0.5 + start_bonus * 0.3 + coverage_ratio * 0.2);

    if (score > threshold) {
        return 0;
    }
    *out_score = score;
    return 1;
}

int32_t deck_fuse_fuzzy_match_bytes_neon(const uint8_t *hay,
                                         size_t hay_len,
                                         const uint8_t *pat,
                                         size_t pat_len,
                                         double threshold,
                                         int32_t include_ranges,
                                         int32_t *out_indices,
                                         double *out_score) {
    if (pat_len == 0 || hay_len < pat_len) {
        return 0;
    }

    size_t max_first = hay_len - pat_len;
    int64_t rel = deck_fuse_find_byte_neon(hay, max_first + 1, pat[0]);
    if (rel < 0) {
        return 0;
    }
    return fuse_fuzzy_from_first_neon(hay, hay_len, pat, pat_len, (size_t)rel,
                                      threshold, include_ranges, out_indices,
                                      out_score);
}

int32_t deck_fuse_search_ascii_or_classify_neon(const uint8_t *hay,
                                                size_t hay_len,
                                                const uint8_t *pat,
                                                size_t pat_len,
                                                double threshold,
                                                int32_t include_ranges,
                                                int32_t *out_indices,
                                                double *out_score,
                                                size_t *out_scalar_count,
                                                int64_t *out_exact_start) {
    if (hay_len == 0) {
        *out_scalar_count = 0;
        return 3;
    }

    const uint8x16_t v20 = vdupq_n_u8(0x20u);
    const uint8x16_t v5e = vdupq_n_u8(0x5Eu);
    const uint8x16_t tbl = vld1q_u8(kTabLfTbl);
    const int has_pat = (pat != NULL && pat_len > 0);
    const uint8_t first_byte = has_pat ? pat[0] : 0;
    const uint8x16_t vf = vdupq_n_u8(first_byte);

    size_t i = 0;
    int64_t first_pos = -1;

    // Phase 1: Fused 64B NEON loop while pat[0] has not been found yet.
    if (has_pat) {
        while (i + 64 <= hay_len) {
            uint8x16_t v0 = vld1q_u8(hay + i);
            uint8x16_t v1 = vld1q_u8(hay + i + 16);
            uint8x16_t v2 = vld1q_u8(hay + i + 32);
            uint8x16_t v3 = vld1q_u8(hay + i + 48);

            uint8x16_t ok01 = vandq_u8(neon_is_byte_search(v0, v20, v5e, tbl),
                                       neon_is_byte_search(v1, v20, v5e, tbl));
            uint8x16_t ok23 = vandq_u8(neon_is_byte_search(v2, v20, v5e, tbl),
                                       neon_is_byte_search(v3, v20, v5e, tbl));
            if (__builtin_expect(vminvq_u8(vandq_u8(ok01, ok23)) == 0, 0)) {
                goto scalar_tail;
            }
            uint8x16_t m0 = vceqq_u8(v0, vf);
            uint8x16_t m1 = vceqq_u8(v1, vf);
            uint8x16_t m2 = vceqq_u8(v2, vf);
            uint8x16_t m3 = vceqq_u8(v3, vf);
            if (__builtin_expect(
                    vmaxvq_u8(vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3))) != 0,
                    0)) {
                if (vmaxvq_u8(m0)) {
                    first_pos = (int64_t)(i + first_matched_lane(m0));
                } else if (vmaxvq_u8(m1)) {
                    first_pos = (int64_t)(i + 16 + first_matched_lane(m1));
                } else if (vmaxvq_u8(m2)) {
                    first_pos = (int64_t)(i + 32 + first_matched_lane(m2));
                } else {
                    first_pos = (int64_t)(i + 48 + first_matched_lane(m3));
                }
                i += 64;
                break;
            }
            i += 64;
        }
    }

    // Phase 2: Pure 64B NEON validation once first_pos is found (or no ASCII pat).
    while (i + 64 <= hay_len) {
        uint8x16_t v0 = vld1q_u8(hay + i);
        uint8x16_t v1 = vld1q_u8(hay + i + 16);
        uint8x16_t v2 = vld1q_u8(hay + i + 32);
        uint8x16_t v3 = vld1q_u8(hay + i + 48);
        uint8x16_t ok01 = vandq_u8(neon_is_byte_search(v0, v20, v5e, tbl),
                                   neon_is_byte_search(v1, v20, v5e, tbl));
        uint8x16_t ok23 = vandq_u8(neon_is_byte_search(v2, v20, v5e, tbl),
                                   neon_is_byte_search(v3, v20, v5e, tbl));
        if (__builtin_expect(vminvq_u8(vandq_u8(ok01, ok23)) == 0, 0)) {
            break;
        }
        i += 64;
    }

scalar_tail:
    while (i + 16 <= hay_len) {
        uint8x16_t v = vld1q_u8(hay + i);
        if (__builtin_expect(
                vminvq_u8(neon_is_byte_search(v, v20, v5e, tbl)) == 0, 0)) {
            break;
        }
        if (first_pos < 0 && has_pat) {
            uint8x16_t m = vceqq_u8(v, vf);
            if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) {
                first_pos = (int64_t)(i + first_matched_lane(m));
            }
        }
        i += 16;
    }

    // Check remaining scalar tail; if non-ASCII appears, delegate cleanly to classify.
    while (i < hay_len) {
        uint8_t b = hay[i];
        if (__builtin_expect(!is_byte_search_scalar(b), 0)) {
            size_t tail_scalars = 0;
            int32_t tail_kind =
                deck_fuse_classify_simple_neon(hay + i, hay_len - i, &tail_scalars);
            if (tail_kind == 0) {
                *out_scalar_count = 0;
                return 0;
            }
            *out_scalar_count = i + tail_scalars;
            return 1;
        }
        if (first_pos < 0 && has_pat && b == first_byte) {
            first_pos = (int64_t)i;
        }
        i += 1;
    }

    // Pure byte-search ASCII text verified across entire buffer!
    *out_scalar_count = hay_len;
    if (!has_pat || first_pos < 0) {
        return 3;
    }

    size_t fp = (size_t)first_pos;
    if (pat_len == 1) {
        *out_exact_start = first_pos;
        return 4;
    }
    if (hay_len - fp >= pat_len) {
        int64_t rel = deck_fuse_find_exact_neon(hay + fp, hay_len - fp, pat, pat_len);
        if (rel >= 0) {
            *out_exact_start = first_pos + rel;
            return 4;
        }
    }

    if (fuse_fuzzy_from_first_neon(hay, hay_len, pat, pat_len, fp, threshold,
                                   include_ranges, out_indices, out_score)) {
        return 5;
    }
    return 3;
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
        for (size_t i = 0; i < len; ++i) {
            if ((buf[i] | mask) == target_lower) return (int64_t)i;
        }
        return -1;
    }

    const uint8x16_t vt = vdupq_n_u8(target_lower);
    const uint8x16_t vm = vdupq_n_u8(mask);
    size_t pos = 0;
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
    for (size_t k = 1; k < pat_len; ++k) {
        if (lower_ascii_scalar(hay[pos + k]) != pat_lower[k]) return 0;
    }
    return 1;
}

static inline int check_ci_mask(const uint8_t *hay, size_t base_pos, uint8x16_t mask,
                                const uint8_t *pat_lower, size_t pat_len) {
    uint64_t bits = neon_movemask16_nibbles(mask);
    while (bits != 0) {
        size_t lane = (size_t)(__builtin_ctzll(bits) >> 2);
        if (pat_len == 2 || verify_ci_interior(hay, base_pos + lane, pat_lower, pat_len)) return 1;
        bits &= ~(0xFULL << (lane << 2));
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

double deck_fuse_score_ci_ascii_neon(const uint8_t *hay, size_t hay_len,
                                     const uint8_t *pat_lower, size_t pat_len, double threshold) {
    if (pat_len == 0 || hay_len == 0) return -1.0;

    const uint8x16_t v20 = vdupq_n_u8(0x20u), v5e = vdupq_n_u8(0x5Eu), tbl = vld1q_u8(kTabLfTbl);
    const uint8_t first = pat_lower[0], first_mask = ci_mask_for_lower(first);
    const uint8x16_t vf = vdupq_n_u8(first), vfm = vdupq_n_u8(first_mask);
    size_t i = 0;
    int64_t first_pos = -1;

    // Phase 1: Fused 64B NEON ASCII validation + case-insensitive pat[0] locate.
    while (i + 64 <= hay_len) {
        uint8x16_t v0 = vld1q_u8(hay + i), v1 = vld1q_u8(hay + i + 16);
        uint8x16_t v2 = vld1q_u8(hay + i + 32), v3 = vld1q_u8(hay + i + 48);
        uint8x16_t ok01 = vandq_u8(neon_is_byte_search(v0, v20, v5e, tbl), neon_is_byte_search(v1, v20, v5e, tbl));
        uint8x16_t ok23 = vandq_u8(neon_is_byte_search(v2, v20, v5e, tbl), neon_is_byte_search(v3, v20, v5e, tbl));
        if (__builtin_expect(vminvq_u8(vandq_u8(ok01, ok23)) == 0, 0)) return -2.0;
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

    // Phase 2: Pure 64B NEON validation for the remainder after first_pos is known.
    while (i + 64 <= hay_len) {
        uint8x16_t ok01 = vandq_u8(neon_is_byte_search(vld1q_u8(hay + i), v20, v5e, tbl),
                                   neon_is_byte_search(vld1q_u8(hay + i + 16), v20, v5e, tbl));
        uint8x16_t ok23 = vandq_u8(neon_is_byte_search(vld1q_u8(hay + i + 32), v20, v5e, tbl),
                                   neon_is_byte_search(vld1q_u8(hay + i + 48), v20, v5e, tbl));
        if (__builtin_expect(vminvq_u8(vandq_u8(ok01, ok23)) == 0, 0)) return -2.0;
        i += 64;
    }

    while (i + 16 <= hay_len) {
        uint8x16_t v = vld1q_u8(hay + i);
        if (__builtin_expect(vminvq_u8(neon_is_byte_search(v, v20, v5e, tbl)) == 0, 0)) return -2.0;
        if (first_pos < 0) {
            uint8x16_t m = vceqq_u8(vorrq_u8(v, vfm), vf);
            if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) first_pos = (int64_t)(i + first_matched_lane(m));
        }
        i += 16;
    }

    while (i < hay_len) {
        uint8_t b = hay[i];
        if (__builtin_expect(!is_byte_search_scalar(b), 0)) return -2.0;
        if (first_pos < 0 && (b | first_mask) == first) first_pos = (int64_t)i;
        i += 1;
    }

    if (first_pos < 0) return -1.0;
    size_t fp = (size_t)first_pos;
    if (pat_len == 1) return 0.0;
    if (hay_len - fp < pat_len) return -1.0;
    if (find_exact_ci_neon(hay + fp, hay_len - fp, pat_lower, pat_len)) return 0.0;

    // Exact Lean-4 maxLastIdx pruned case-insensitive subsequence scan.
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
