// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#include "DeckExactAsciiNEON.h"

#include <arm_neon.h>
#include <stdlib.h>

// Lookup table for ARM64 TBL (vqtbl1q_u8): returns 0xFF iff byte is 0x09 ('\t')
// or 0x0A ('\n'), and 0x00 for all other 254 byte values (TBL zeroes out-of-range
// indices >= 16).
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

static inline uint8x16_t neon_is_byte_search(uint8x16_t v,
                                             uint8x16_t v20,
                                             uint8x16_t v5e,
                                             uint8x16_t tbl_tab_lf) {
    uint8x16_t printable = vcleq_u8(vsubq_u8(v, v20), v5e);
    uint8x16_t tab_lf = vqtbl1q_u8(tbl_tab_lf, v);
    return vorrq_u8(printable, tab_lf);
}

// Extracts 16-lane match bitmask where bit (4 * k) is 1 iff lane k == 0xFF
// (precondition: every lane of m is either 0x00 or 0xFF).
static inline uint64_t neon_movemask16_nibbles(uint8x16_t m) {
    uint8x8_t narrow = vshrn_n_u16(vreinterpretq_u16_u8(m), 4);
    uint64_t bits = vget_lane_u64(vreinterpret_u64_u8(narrow), 0);
    return bits & 0x1111111111111111ULL;
}

static inline __attribute__((always_inline)) int32_t
validate_byte_search_ascii_inline(const uint8_t *buf, size_t len) {
    if (len == 0) {
        return 1;
    }

    if (len < 16) {
        uint8_t ok = 1;
        for (size_t i = 0; i < len; ++i) {
            ok &= (uint8_t)is_byte_search_scalar(buf[i]);
        }
        return (int32_t)ok;
    }

    const uint8x16_t v20 = vdupq_n_u8(0x20u);
    const uint8x16_t v5e = vdupq_n_u8(0x5Eu);
    const uint8x16_t tbl = vld1q_u8(kTabLfTbl);

    uint8x16_t acc0 = vdupq_n_u8(0xFFu);
    uint8x16_t acc1 = vdupq_n_u8(0xFFu);
    uint8x16_t acc2 = vdupq_n_u8(0xFFu);
    uint8x16_t acc3 = vdupq_n_u8(0xFFu);

    const uint8_t *p = buf;
    const uint8_t *end = buf + len;

    // 4x16B (64B = 1 M5 Pro L1D cache line) unrolled validation loop.
    // Check every 4 KiB to allow early exit on huge non-ASCII blobs while
    // keeping zero cross-domain GPR moves in the hot 64B inner loop.
    while ((size_t)(end - p) >= 64) {
        size_t chunk = (size_t)(end - p);
        if (chunk > 4096) {
            chunk = 4096;
        }
        const uint8_t *chunk_end = p + (chunk & ~(size_t)63u);
        while (p < chunk_end) {
            uint8x16_t v0 = vld1q_u8(p);
            uint8x16_t v1 = vld1q_u8(p + 16);
            uint8x16_t v2 = vld1q_u8(p + 32);
            uint8x16_t v3 = vld1q_u8(p + 48);
            p += 64;

            acc0 = vandq_u8(acc0, neon_is_byte_search(v0, v20, v5e, tbl));
            acc1 = vandq_u8(acc1, neon_is_byte_search(v1, v20, v5e, tbl));
            acc2 = vandq_u8(acc2, neon_is_byte_search(v2, v20, v5e, tbl));
            acc3 = vandq_u8(acc3, neon_is_byte_search(v3, v20, v5e, tbl));
        }
        uint8x16_t acc = vandq_u8(vandq_u8(acc0, acc1), vandq_u8(acc2, acc3));
        if (vminvq_u8(acc) == 0) {
            return 0;
        }
    }

    uint8x16_t acc = vandq_u8(vandq_u8(acc0, acc1), vandq_u8(acc2, acc3));
    while ((size_t)(end - p) >= 16) {
        uint8x16_t v = vld1q_u8(p);
        p += 16;
        acc = vandq_u8(acc, neon_is_byte_search(v, v20, v5e, tbl));
    }

    if (p < end) {
        // Overlapping 16-byte tail load (safe because len >= 16).
        uint8x16_t v = vld1q_u8(end - 16);
        acc = vandq_u8(acc, neon_is_byte_search(v, v20, v5e, tbl));
    }

    return vminvq_u8(acc) != 0 ? 1 : 0;
}

int32_t deck_validate_byte_search_ascii_neon(const uint8_t *buf, size_t len) {
    return validate_byte_search_ascii_inline(buf, len);
}

int64_t deck_exact_ascii_prepare_needle_neon(const uint8_t *query,
                                             size_t query_len,
                                             uint8_t *out_lower,
                                             size_t out_cap) {
    if (query_len == 0 || query_len > out_cap) {
        return -1;
    }

    if (query_len < 16) {
        uint8_t ok = 1;
        for (size_t i = 0; i < query_len; ++i) {
            uint8_t b = query[i];
            ok &= (uint8_t)is_byte_search_scalar(b);
            out_lower[i] = lower_ascii_scalar(b);
        }
        return ok ? (int64_t)query_len : -1;
    }

    const uint8x16_t v20 = vdupq_n_u8(0x20u);
    const uint8x16_t v5e = vdupq_n_u8(0x5Eu);
    const uint8x16_t vA = vdupq_n_u8((uint8_t)'A');
    const uint8x16_t v25 = vdupq_n_u8(25u);
    const uint8x16_t tbl = vld1q_u8(kTabLfTbl);

    uint8x16_t valid_acc = vdupq_n_u8(0xFFu);
    size_t i = 0;
    for (; i + 16 <= query_len; i += 16) {
        uint8x16_t v = vld1q_u8(query + i);
        valid_acc = vandq_u8(valid_acc, neon_is_byte_search(v, v20, v5e, tbl));
        uint8x16_t is_up = vcleq_u8(vsubq_u8(v, vA), v25);
        uint8x16_t lo = vorrq_u8(v, vandq_u8(is_up, v20));
        vst1q_u8(out_lower + i, lo);
    }
    if (i < query_len) {
        size_t tail = query_len - 16;
        uint8x16_t v = vld1q_u8(query + tail);
        valid_acc = vandq_u8(valid_acc, neon_is_byte_search(v, v20, v5e, tbl));
        uint8x16_t is_up = vcleq_u8(vsubq_u8(v, vA), v25);
        uint8x16_t lo = vorrq_u8(v, vandq_u8(is_up, v20));
        vst1q_u8(out_lower + tail, lo);
    }

    return vminvq_u8(valid_acc) != 0 ? (int64_t)query_len : -1;
}

static inline __attribute__((always_inline)) int
verify_candidate_interior(const uint8_t *hay_at_pos,
                          const uint8_t *needle_lower,
                          size_t needle_len) {
    // Lane 0 (and anchor2) already matched case-insensitively, so start at 1.
    for (size_t k = 1; k < needle_len; ++k) {
        if (lower_ascii_scalar(hay_at_pos[k]) != needle_lower[k]) {
            return 0;
        }
    }
    return 1;
}

static inline __attribute__((always_inline)) int
check_mask_candidates(const uint8_t *hay,
                      size_t base_pos,
                      uint8x16_t match_vec,
                      const uint8_t *needle_lower,
                      size_t needle_len) {
    uint64_t mask = neon_movemask16_nibbles(match_vec);
    while (mask != 0) {
        unsigned lane = (unsigned)(__builtin_ctzll(mask) >> 2);
        if (verify_candidate_interior(hay + base_pos + lane, needle_lower,
                                      needle_len)) {
            return 1;
        }
        mask &= mask - 1;
    }
    return 0;
}

int32_t deck_exact_ascii_contains_prepared_neon(const uint8_t *hay,
                                                size_t hay_len,
                                                const uint8_t *needle_lower,
                                                size_t needle_len) {
    if (needle_len == 0) {
        return -1;
    }
    if (hay_len < needle_len) {
        return validate_byte_search_ascii_inline(hay, hay_len) ? 0 : -1;
    }

    const uint8x16_t v20 = vdupq_n_u8(0x20u);
    const uint8x16_t v5e = vdupq_n_u8(0x5Eu);

    const uint8_t first = needle_lower[0];
    const uint8_t first_mask_b =
        ((uint8_t)(first - (uint8_t)'a') <= 25u) ? 0x20u : 0x00u;
    const uint8x16_t vf = vdupq_n_u8(first);
    const uint8x16_t vf_mask = vdupq_n_u8(first_mask_b);

    // Special case: 1-byte needle (no second anchor load needed).
    if (needle_len == 1) {
        if (hay_len < 16) {
            uint8_t ok = 1;
            int found = 0;
            for (size_t i = 0; i < hay_len; ++i) {
                uint8_t b = hay[i];
                ok &= (uint8_t)is_byte_search_scalar(b);
                if ((uint8_t)(b | first_mask_b) == first) {
                    found = 1;
                }
            }
            return ok ? found : -1;
        }

        uint8x16_t valid_acc = vdupq_n_u8(0xFFu);
        size_t pos = 0;
        int found = 0;

        while (pos + 64 <= hay_len) {
            uint8x16_t v0 = vld1q_u8(hay + pos);
            uint8x16_t v1 = vld1q_u8(hay + pos + 16);
            uint8x16_t v2 = vld1q_u8(hay + pos + 32);
            uint8x16_t v3 = vld1q_u8(hay + pos + 48);

            // Printable-only fast accumulator (0x20..0x7E is a strict subset of
            // isByteSearchCharacter; if any byte is outside 0x20..0x7E — e.g.
            // '\t', '\n', '\r', or non-ASCII — the epilogue validates with TBL).
            uint8x16_t ok01 = vandq_u8(vcleq_u8(vsubq_u8(v0, v20), v5e),
                                       vcleq_u8(vsubq_u8(v1, v20), v5e));
            uint8x16_t ok23 = vandq_u8(vcleq_u8(vsubq_u8(v2, v20), v5e),
                                       vcleq_u8(vsubq_u8(v3, v20), v5e));
            valid_acc = vandq_u8(valid_acc, vandq_u8(ok01, ok23));

            uint8x16_t m0 = vceqq_u8(vorrq_u8(v0, vf_mask), vf);
            uint8x16_t m1 = vceqq_u8(vorrq_u8(v1, vf_mask), vf);
            uint8x16_t m2 = vceqq_u8(vorrq_u8(v2, vf_mask), vf);
            uint8x16_t m3 = vceqq_u8(vorrq_u8(v3, vf_mask), vf);
            uint8x16_t mall = vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3));

            pos += 64;
            if (vmaxvq_u8(mall) != 0) {
                found = 1;
                break;
            }
        }

        if (!found) {
            while (pos + 16 <= hay_len) {
                uint8x16_t v = vld1q_u8(hay + pos);
                valid_acc = vandq_u8(valid_acc, vcleq_u8(vsubq_u8(v, v20), v5e));
                uint8x16_t m = vceqq_u8(vorrq_u8(v, vf_mask), vf);
                pos += 16;
                if (vmaxvq_u8(m) != 0) {
                    found = 1;
                    break;
                }
            }
        }

        if (!found && pos < hay_len) {
            uint8x16_t v = vld1q_u8(hay + hay_len - 16);
            valid_acc = vandq_u8(valid_acc, vcleq_u8(vsubq_u8(v, v20), v5e));
            uint8x16_t m = vceqq_u8(vorrq_u8(v, vf_mask), vf);
            pos = hay_len;
            if (vmaxvq_u8(m) != 0) {
                found = 1;
            }
        }

        if (vminvq_u8(valid_acc) == 0) {
            // Re-validate full haystack with \t/\n support (55 GB/s NEON TBL).
            if (!validate_byte_search_ascii_inline(hay, hay_len)) {
                return -1;
            }
        } else if (pos < hay_len &&
                   !validate_byte_search_ascii_inline(hay + pos, hay_len - pos)) {
            return -1;
        }
        return found;
    }

    // General case: needle_len >= 2.
    // Pick second anchor: default to last byte; if last == first, scan
    // backwards for a distinct byte to avoid degenerate false positives on
    // repeated characters like "baaaaab".
    size_t anchor2_off = needle_len - 1;
    uint8_t anchor2 = needle_lower[anchor2_off];
    if (anchor2 == first && needle_len > 2) {
        for (size_t k = needle_len - 2; k >= 1; --k) {
            if (needle_lower[k] != first) {
                anchor2_off = k;
                anchor2 = needle_lower[k];
                break;
            }
        }
    }
    const uint8_t anchor2_mask_b =
        ((uint8_t)(anchor2 - (uint8_t)'a') <= 25u) ? 0x20u : 0x00u;
    const uint8x16_t va2 = vdupq_n_u8(anchor2);
    const uint8x16_t va2_mask = vdupq_n_u8(anchor2_mask_b);

    // Valid match start positions are [0 .. scan_limit - 1].
    const size_t scan_limit = hay_len - needle_len + 1;

    if (scan_limit < 16) {
        // Short scan window: check scalar positions, validate whole haystack
        // with NEON (if hay_len >= 16) or scalar.
        int found = 0;
        for (size_t pos = 0; pos < scan_limit; ++pos) {
            if ((uint8_t)(hay[pos] | first_mask_b) == first &&
                (uint8_t)(hay[pos + anchor2_off] | anchor2_mask_b) == anchor2) {
                if (verify_candidate_interior(hay + pos, needle_lower,
                                              needle_len)) {
                    found = 1;
                    break;
                }
            }
        }
        if (!validate_byte_search_ascii_inline(hay, hay_len)) {
            return -1;
        }
        return found;
    }

    uint8x16_t valid_acc = vdupq_n_u8(0xFFu);
    size_t pos = 0;
    size_t validated_end = 0;
    int found = 0;

    // 4x16B (64B) unrolled fused printable-ASCII validate + 2-byte anchor scan.
    // Checking 0x20..0x7E (strict subset of isByteSearchCharacter) eliminates
    // 8 NEON ops/64B (TBL + ORR x4) on the common printable path; if any byte
    // falls outside 0x20..0x7E (e.g. '\t', '\n', '\r', UTF-8), the epilogue
    // runs the full 55 GB/s TBL validator.
    while (pos + 64 <= scan_limit) {
        uint8x16_t v0 = vld1q_u8(hay + pos);
        uint8x16_t v1 = vld1q_u8(hay + pos + 16);
        uint8x16_t v2 = vld1q_u8(hay + pos + 32);
        uint8x16_t v3 = vld1q_u8(hay + pos + 48);

        uint8x16_t ok01 = vandq_u8(vcleq_u8(vsubq_u8(v0, v20), v5e),
                                   vcleq_u8(vsubq_u8(v1, v20), v5e));
        uint8x16_t ok23 = vandq_u8(vcleq_u8(vsubq_u8(v2, v20), v5e),
                                   vcleq_u8(vsubq_u8(v3, v20), v5e));
        valid_acc = vandq_u8(valid_acc, vandq_u8(ok01, ok23));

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

        uint8x16_t mall = vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3));
        validated_end = pos + 64;

        if (__builtin_expect(vmaxvq_u8(mall) != 0, 0)) {
            if (vmaxvq_u8(m0) != 0 &&
                check_mask_candidates(hay, pos, m0, needle_lower, needle_len)) {
                found = 1;
                break;
            }
            if (vmaxvq_u8(m1) != 0 &&
                check_mask_candidates(hay, pos + 16, m1, needle_lower,
                                      needle_len)) {
                found = 1;
                break;
            }
            if (vmaxvq_u8(m2) != 0 &&
                check_mask_candidates(hay, pos + 32, m2, needle_lower,
                                      needle_len)) {
                found = 1;
                break;
            }
            if (vmaxvq_u8(m3) != 0 &&
                check_mask_candidates(hay, pos + 48, m3, needle_lower,
                                      needle_len)) {
                found = 1;
                break;
            }
        }
        pos += 64;
    }

    // 1x16B loop for remaining full 16B blocks in scan_limit.
    if (!found) {
        while (pos + 16 <= scan_limit) {
            uint8x16_t v = vld1q_u8(hay + pos);
            valid_acc = vandq_u8(valid_acc, vcleq_u8(vsubq_u8(v, v20), v5e));

            uint8x16_t a = vld1q_u8(hay + pos + anchor2_off);
            uint8x16_t m = vandq_u8(vceqq_u8(vorrq_u8(v, vf_mask), vf),
                                    vceqq_u8(vorrq_u8(a, va2_mask), va2));
            validated_end = pos + 16;

            if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) {
                if (check_mask_candidates(hay, pos, m, needle_lower,
                                          needle_len)) {
                    found = 1;
                    break;
                }
            }
            pos += 16;
        }
    }

    // Overlapping 16B tail for remaining < 16 start positions (safe: scan_limit >= 16).
    if (!found && pos < scan_limit) {
        size_t tail_pos = scan_limit - 16;
        uint8x16_t v = vld1q_u8(hay + tail_pos);
        valid_acc = vandq_u8(valid_acc, vcleq_u8(vsubq_u8(v, v20), v5e));
        validated_end = scan_limit;

        uint8x16_t a = vld1q_u8(hay + tail_pos + anchor2_off);
        uint8x16_t m = vandq_u8(vceqq_u8(vorrq_u8(v, vf_mask), vf),
                                vceqq_u8(vorrq_u8(a, va2_mask), va2));
        if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) {
            if (check_mask_candidates(hay, tail_pos, m, needle_lower,
                                      needle_len)) {
                found = 1;
            }
        }
    }

    // Fast overlapping 16B suffix printable check when remaining tail is <= 16 bytes.
    if (validated_end < hay_len && (hay_len - validated_end) <= 16 &&
        hay_len >= 16) {
        uint8x16_t vtail = vld1q_u8(hay + hay_len - 16);
        valid_acc = vandq_u8(valid_acc, vcleq_u8(vsubq_u8(vtail, v20), v5e));
        validated_end = hay_len;
    }

    // If any byte fell outside 0x20..0x7E, re-validate full haystack with \t/\n
    // TBL support; otherwise only validate any unvisited >16B suffix.
    if (__builtin_expect(vminvq_u8(valid_acc) == 0, 0)) {
        if (!validate_byte_search_ascii_inline(hay, hay_len)) {
            return -1;
        }
    } else if (validated_end < hay_len) {
        if (!validate_byte_search_ascii_inline(hay + validated_end,
                                               hay_len - validated_end)) {
            return -1;
        }
    }
    return found;
}

int32_t deck_exact_ascii_contains_neon(const uint8_t *hay,
                                       size_t hay_len,
                                       const uint8_t *query,
                                       size_t query_len) {
    if (query_len == 0) {
        return -1;
    }
    uint8_t stack_buf[256];
    uint8_t *needle = stack_buf;
    if (query_len > sizeof(stack_buf)) {
        needle = (uint8_t *)malloc(query_len);
        if (!needle) {
            return -1;
        }
    }

    int64_t nlen = deck_exact_ascii_prepare_needle_neon(query, query_len,
                                                        needle, query_len);
    int32_t res = -1;
    if (nlen > 0) {
        res = deck_exact_ascii_contains_prepared_neon(hay, hay_len, needle,
                                                      (size_t)nlen);
    }

    if (needle != stack_buf) {
        free(needle);
    }
    return res;
}
