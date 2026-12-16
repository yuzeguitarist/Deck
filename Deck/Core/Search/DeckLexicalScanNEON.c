// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#include "DeckLexicalNEON.h"

#if defined(__aarch64__) || defined(__ARM_NEON)
#include <arm_neon.h>
#include <stdlib.h>
#include <string.h>

#define DECK_ALIGN64 __attribute__((aligned(64)))

static inline uint8_t lower_ascii_scalar(uint8_t b) {
    return ((uint8_t)(b - (uint8_t)'A') <= 25u) ? (uint8_t)(b | 0x20u) : b;
}

static inline uint64_t neon_movemask16_nibbles(uint8x16_t m) {
    uint8x8_t narrow = vshrn_n_u16(vreinterpretq_u16_u8(m), 4);
    uint64_t bits = vget_lane_u64(vreinterpret_u64_u8(narrow), 0);
    return bits & 0x1111111111111111ULL;
}

static inline __attribute__((always_inline)) int32_t
is_ascii_inline(const uint8_t *buf, size_t len) {
    if (len == 0) return 1;
    if (len < 16) {
        uint8_t acc = 0;
        for (size_t i = 0; i < len; ++i) acc |= buf[i];
        return (acc & 0x80u) == 0 ? 1 : 0;
    }
    const uint8_t *p = buf, *end = buf + len;
    uint8x16_t or0 = vdupq_n_u8(0), or1 = vdupq_n_u8(0);
    uint8x16_t or2 = vdupq_n_u8(0), or3 = vdupq_n_u8(0);
    while ((size_t)(end - p) >= 64) {
        size_t chunk = (size_t)(end - p);
        if (chunk > 4096) chunk = 4096;
        const uint8_t *chunk_end = p + (chunk & ~(size_t)63u);
        while (p < chunk_end) {
            or0 = vorrq_u8(or0, vld1q_u8(p));
            or1 = vorrq_u8(or1, vld1q_u8(p + 16));
            or2 = vorrq_u8(or2, vld1q_u8(p + 32));
            or3 = vorrq_u8(or3, vld1q_u8(p + 48));
            p += 64;
        }
        if ((vmaxvq_u8(vorrq_u8(vorrq_u8(or0, or1), vorrq_u8(or2, or3))) & 0x80u) != 0) return 0;
    }
    uint8x16_t acc = vorrq_u8(vorrq_u8(or0, or1), vorrq_u8(or2, or3));
    while ((size_t)(end - p) >= 16) { acc = vorrq_u8(acc, vld1q_u8(p)); p += 16; }
    if (p < end) acc = vorrq_u8(acc, vld1q_u8(end - 16));
    return (vmaxvq_u8(acc) & 0x80u) == 0 ? 1 : 0;
}

DECK_ALIGN64
int32_t deck_is_ascii_neon(const uint8_t *buf, size_t len) {
    return is_ascii_inline(buf, len);
}

DECK_ALIGN64
int32_t deck_is_ascii_and_no_cr_neon(const uint8_t *buf, size_t len) {
    if (len == 0) return 1;
    if (len < 16) {
        uint8_t or_acc = 0, has_cr = 0;
        for (size_t i = 0; i < len; ++i) {
            uint8_t b = buf[i];
            or_acc |= b;
            has_cr |= (b == 0x0Du);
        }
        if ((or_acc & 0x80u) != 0) return -1;
        return has_cr ? 0 : 1;
    }
    const uint8x16_t vcr = vdupq_n_u8(0x0Du);
    uint8x16_t or0 = vdupq_n_u8(0), or1 = vdupq_n_u8(0);
    uint8x16_t cr0 = vdupq_n_u8(0), cr1 = vdupq_n_u8(0);
    size_t i = 0;
    while (i + 64 <= len) {
        uint8x16_t v0 = vld1q_u8(buf + i), v1 = vld1q_u8(buf + i + 16);
        uint8x16_t v2 = vld1q_u8(buf + i + 32), v3 = vld1q_u8(buf + i + 48);
        or0 = vorrq_u8(or0, vorrq_u8(v0, v1));
        or1 = vorrq_u8(or1, vorrq_u8(v2, v3));
        cr0 = vorrq_u8(cr0, vorrq_u8(vceqq_u8(v0, vcr), vceqq_u8(v1, vcr)));
        cr1 = vorrq_u8(cr1, vorrq_u8(vceqq_u8(v2, vcr), vceqq_u8(v3, vcr)));
        i += 64;
    }
    uint8x16_t or_acc = vorrq_u8(or0, or1);
    uint8x16_t cr_acc = vorrq_u8(cr0, cr1);
    while (i + 16 <= len) {
        uint8x16_t v = vld1q_u8(buf + i);
        or_acc = vorrq_u8(or_acc, v);
        cr_acc = vorrq_u8(cr_acc, vceqq_u8(v, vcr));
        i += 16;
    }
    if (i < len) {
        uint8x16_t v = vld1q_u8(buf + len - 16);
        or_acc = vorrq_u8(or_acc, v);
        cr_acc = vorrq_u8(cr_acc, vceqq_u8(v, vcr));
    }
    if ((vmaxvq_u8(or_acc) & 0x80u) != 0) return -1;
    return vmaxvq_u8(cr_acc) != 0 ? 0 : 1;
}

DECK_ALIGN64
int32_t deck_has_byte_neon(const uint8_t *buf, size_t len, uint8_t target) {
    if (len < 16) {
        for (size_t i = 0; i < len; ++i) if (buf[i] == target) return 1;
        return 0;
    }
    const uint8x16_t vt = vdupq_n_u8(target);
    size_t pos = 0;
    while (pos + 64 <= len) {
        uint8x16_t m0 = vceqq_u8(vld1q_u8(buf + pos), vt);
        uint8x16_t m1 = vceqq_u8(vld1q_u8(buf + pos + 16), vt);
        uint8x16_t m2 = vceqq_u8(vld1q_u8(buf + pos + 32), vt);
        uint8x16_t m3 = vceqq_u8(vld1q_u8(buf + pos + 48), vt);
        if (vmaxvq_u8(vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3))) != 0) return 1;
        pos += 64;
    }
    while (pos + 16 <= len) {
        if (vmaxvq_u8(vceqq_u8(vld1q_u8(buf + pos), vt)) != 0) return 1;
        pos += 16;
    }
    if (pos < len) {
        if (vmaxvq_u8(vceqq_u8(vld1q_u8(buf + len - 16), vt)) != 0) return 1;
    }
    return 0;
}

static __attribute__((noinline)) int32_t
check_exact_quad(const uint8_t *hay, size_t pos, uint8x16_t m0, uint8x16_t m1,
                 uint8x16_t m2, uint8x16_t m3, const uint8_t *needle, size_t needle_len) {
    uint8x16_t ms[4] = {m0, m1, m2, m3};
    for (size_t c = 0; c < 4; ++c) {
        if (vmaxvq_u8(ms[c]) == 0) continue;
        uint64_t mask = neon_movemask16_nibbles(ms[c]);
        while (mask != 0) {
            unsigned lane = (unsigned)(__builtin_ctzll(mask) >> 2);
            if (needle_len == 2 || memcmp(hay + pos + c * 16 + lane + 1, needle + 1, needle_len - 1) == 0) {
                return 1;
            }
            mask &= mask - 1;
        }
    }
    return 0;
}

#define DECK_LEX_EXACT_64_EXT(OFF)                                                     \
    do {                                                                               \
        if (pos + 64 <= scan_limit && pos + 80 <= hay_len) {                           \
            uint8x16_t v0 = vld1q_u8(hay + pos);                                       \
            while (pos + 64 <= scan_limit && pos + 80 <= hay_len) {                    \
                uint8x16_t v1 = vld1q_u8(hay + pos + 16);                              \
                uint8x16_t v2 = vld1q_u8(hay + pos + 32);                              \
                uint8x16_t v3 = vld1q_u8(hay + pos + 48);                              \
                uint8x16_t v4 = vld1q_u8(hay + pos + 64);                              \
                uint8x16_t m0 = vandq_u8(vceqq_u8(v0, vf), vceqq_u8(vextq_u8(v0, v1, (OFF)), va2)); \
                uint8x16_t m1 = vandq_u8(vceqq_u8(v1, vf), vceqq_u8(vextq_u8(v1, v2, (OFF)), va2)); \
                uint8x16_t m2 = vandq_u8(vceqq_u8(v2, vf), vceqq_u8(vextq_u8(v2, v3, (OFF)), va2)); \
                uint8x16_t m3 = vandq_u8(vceqq_u8(v3, vf), vceqq_u8(vextq_u8(v3, v4, (OFF)), va2)); \
                if (__builtin_expect(vmaxvq_u8(vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3))) != 0, 0)) { \
                    if (check_exact_quad(hay, pos, m0, m1, m2, m3, needle, needle_len)) return 1; \
                }                                                                      \
                v0 = v4;                                                               \
                pos += 64;                                                             \
            }                                                                          \
        }                                                                              \
    } while (0)

DECK_ALIGN64
int32_t deck_ascii_contains_exact_neon(const uint8_t *hay, size_t hay_len,
                                       const uint8_t *needle, size_t needle_len) {
    if (needle_len == 0 || hay_len < needle_len) return 0;
    const uint8_t first = needle[0];
    if (needle_len == 1) return deck_has_byte_neon(hay, hay_len, first);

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
                (needle_len == 2 || memcmp(hay + pos + 1, needle + 1, needle_len - 1) == 0)) {
                return 1;
            }
        }
        return 0;
    }

    const uint8x16_t vf = vdupq_n_u8(first), va2 = vdupq_n_u8(anchor2);
    size_t pos = 0;
    switch (anchor2_off) {
    case 1: DECK_LEX_EXACT_64_EXT(1); break;
    case 2: DECK_LEX_EXACT_64_EXT(2); break;
    case 3: DECK_LEX_EXACT_64_EXT(3); break;
    case 4: DECK_LEX_EXACT_64_EXT(4); break;
    case 5: DECK_LEX_EXACT_64_EXT(5); break;
    case 6: DECK_LEX_EXACT_64_EXT(6); break;
    case 7: DECK_LEX_EXACT_64_EXT(7); break;
    default:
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
                if (check_exact_quad(hay, pos, m0, m1, m2, m3, needle, needle_len)) return 1;
            }
            pos += 64;
        }
        break;
    }

    while (pos + 16 <= scan_limit) {
        uint8x16_t m = vandq_u8(vceqq_u8(vld1q_u8(hay + pos), vf),
                                vceqq_u8(vld1q_u8(hay + pos + anchor2_off), va2));
        if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) {
            uint64_t mask = neon_movemask16_nibbles(m);
            while (mask != 0) {
                unsigned lane = (unsigned)(__builtin_ctzll(mask) >> 2);
                if (needle_len == 2 || memcmp(hay + pos + lane + 1, needle + 1, needle_len - 1) == 0) return 1;
                mask &= mask - 1;
            }
        }
        pos += 16;
    }
    if (pos < scan_limit) {
        size_t tail = scan_limit - 16;
        uint8x16_t m = vandq_u8(vceqq_u8(vld1q_u8(hay + tail), vf),
                                vceqq_u8(vld1q_u8(hay + tail + anchor2_off), va2));
        if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) {
            uint64_t mask = neon_movemask16_nibbles(m);
            while (mask != 0) {
                unsigned lane = (unsigned)(__builtin_ctzll(mask) >> 2);
                if (needle_len == 2 || memcmp(hay + tail + lane + 1, needle + 1, needle_len - 1) == 0) return 1;
                mask &= mask - 1;
            }
        }
    }
    return 0;
}

static inline __attribute__((always_inline)) int
verify_ci_interior(const uint8_t *hay_at_pos, const uint8_t *needle_lower, size_t needle_len) {
    for (size_t k = 1; k < needle_len; ++k) {
        if (lower_ascii_scalar(hay_at_pos[k]) != needle_lower[k]) return 0;
    }
    return 1;
}

static __attribute__((noinline)) int32_t
check_ci_quad(const uint8_t *hay, size_t pos, uint8x16_t m0, uint8x16_t m1,
              uint8x16_t m2, uint8x16_t m3, const uint8_t *needle_lower, size_t needle_len) {
    uint8x16_t ms[4] = {m0, m1, m2, m3};
    for (size_t c = 0; c < 4; ++c) {
        if (vmaxvq_u8(ms[c]) == 0) continue;
        uint64_t mask = neon_movemask16_nibbles(ms[c]);
        while (mask != 0) {
            unsigned lane = (unsigned)(__builtin_ctzll(mask) >> 2);
            if (needle_len == 2 || verify_ci_interior(hay + pos + c * 16 + lane, needle_lower, needle_len)) {
                return 1;
            }
            mask &= mask - 1;
        }
    }
    return 0;
}

#define DECK_LEX_CI_64_EXT(OFF)                                                        \
    do {                                                                               \
        if (pos + 64 <= scan_limit && pos + 80 <= hay_len) {                           \
            uint8x16_t v0 = vld1q_u8(hay + pos);                                       \
            while (pos + 64 <= scan_limit && pos + 80 <= hay_len) {                    \
                uint8x16_t v1 = vld1q_u8(hay + pos + 16);                              \
                uint8x16_t v2 = vld1q_u8(hay + pos + 32);                              \
                uint8x16_t v3 = vld1q_u8(hay + pos + 48);                              \
                uint8x16_t v4 = vld1q_u8(hay + pos + 64);                              \
                or0 = vorrq_u8(or0, vorrq_u8(v0, v1));                                 \
                or1 = vorrq_u8(or1, vorrq_u8(v2, v3));                                 \
                uint8x16_t m0 = vandq_u8(vceqq_u8(vorrq_u8(v0, vf_mask), vf),          \
                                         vceqq_u8(vorrq_u8(vextq_u8(v0, v1, (OFF)), va2_mask), va2)); \
                uint8x16_t m1 = vandq_u8(vceqq_u8(vorrq_u8(v1, vf_mask), vf),          \
                                         vceqq_u8(vorrq_u8(vextq_u8(v1, v2, (OFF)), va2_mask), va2)); \
                uint8x16_t m2 = vandq_u8(vceqq_u8(vorrq_u8(v2, vf_mask), vf),          \
                                         vceqq_u8(vorrq_u8(vextq_u8(v2, v3, (OFF)), va2_mask), va2)); \
                uint8x16_t m3 = vandq_u8(vceqq_u8(vorrq_u8(v3, vf_mask), vf),          \
                                         vceqq_u8(vorrq_u8(vextq_u8(v3, v4, (OFF)), va2_mask), va2)); \
                checked_end = pos + 64;                                                \
                if (__builtin_expect(vmaxvq_u8(vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3))) != 0, 0)) { \
                    if (check_ci_quad(hay, pos, m0, m1, m2, m3, needle_lower, needle_len)) { \
                        found = 1; break;                                              \
                    }                                                                  \
                }                                                                      \
                v0 = v4;                                                               \
                pos += 64;                                                             \
            }                                                                          \
        }                                                                              \
    } while (0)

DECK_ALIGN64
int32_t deck_lexical_ci_contains_ascii_neon(const uint8_t *hay, size_t hay_len,
                                            const uint8_t *needle_lower, size_t needle_len) {
    if (needle_len == 0 || hay_len < needle_len) {
        return is_ascii_inline(hay, hay_len) ? 0 : -1;
    }

    const uint8_t first = needle_lower[0];
    const uint8_t first_mask_b = ((uint8_t)(first - (uint8_t)'a') <= 25u) ? 0x20u : 0x00u;
    const uint8x16_t vf = vdupq_n_u8(first), vf_mask = vdupq_n_u8(first_mask_b);

    if (needle_len == 1) {
        if (hay_len < 16) {
            uint8_t or_acc = 0;
            int found = 0;
            for (size_t i = 0; i < hay_len; ++i) {
                uint8_t b = hay[i];
                or_acc |= b;
                if ((uint8_t)(b | first_mask_b) == first) found = 1;
            }
            return (or_acc & 0x80u) == 0 ? found : -1;
        }
        uint8x16_t or_acc = vdupq_n_u8(0);
        size_t pos = 0;
        int found = 0;
        while (pos + 64 <= hay_len) {
            uint8x16_t v0 = vld1q_u8(hay + pos), v1 = vld1q_u8(hay + pos + 16);
            uint8x16_t v2 = vld1q_u8(hay + pos + 32), v3 = vld1q_u8(hay + pos + 48);
            or_acc = vorrq_u8(or_acc, vorrq_u8(vorrq_u8(v0, v1), vorrq_u8(v2, v3)));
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
                or_acc = vorrq_u8(or_acc, v);
                pos += 16;
                if (vmaxvq_u8(vceqq_u8(vorrq_u8(v, vf_mask), vf)) != 0) { found = 1; break; }
            }
        }
        if (!found && pos < hay_len) {
            uint8x16_t v = vld1q_u8(hay + hay_len - 16);
            or_acc = vorrq_u8(or_acc, v);
            pos = hay_len;
            if (vmaxvq_u8(vceqq_u8(vorrq_u8(v, vf_mask), vf)) != 0) found = 1;
        }
        if ((vmaxvq_u8(or_acc) & 0x80u) != 0) return -1;
        if (pos < hay_len && !is_ascii_inline(hay + pos, hay_len - pos)) return -1;
        return found;
    }

    size_t anchor2_off = needle_len - 1;
    uint8_t anchor2 = needle_lower[anchor2_off];
    if (anchor2 == first && needle_len > 2) {
        for (size_t k = needle_len - 2; k >= 1; --k) {
            if (needle_lower[k] != first) { anchor2_off = k; anchor2 = needle_lower[k]; break; }
        }
    }
    const uint8_t anchor2_mask_b = ((uint8_t)(anchor2 - (uint8_t)'a') <= 25u) ? 0x20u : 0x00u;
    const uint8x16_t va2 = vdupq_n_u8(anchor2), va2_mask = vdupq_n_u8(anchor2_mask_b);

    const size_t scan_limit = hay_len - needle_len + 1;
    if (scan_limit < 16) {
        if (!is_ascii_inline(hay, hay_len)) return -1;
        for (size_t pos = 0; pos < scan_limit; ++pos) {
            if ((uint8_t)(hay[pos] | first_mask_b) == first &&
                (uint8_t)(hay[pos + anchor2_off] | anchor2_mask_b) == anchor2 &&
                (needle_len == 2 || verify_ci_interior(hay + pos, needle_lower, needle_len))) {
                return 1;
            }
        }
        return 0;
    }

    uint8x16_t or0 = vdupq_n_u8(0), or1 = vdupq_n_u8(0);
    size_t pos = 0, checked_end = 0;
    int found = 0;

    switch (anchor2_off) {
    case 1: DECK_LEX_CI_64_EXT(1); break;
    case 2: DECK_LEX_CI_64_EXT(2); break;
    case 3: DECK_LEX_CI_64_EXT(3); break;
    case 4: DECK_LEX_CI_64_EXT(4); break;
    case 5: DECK_LEX_CI_64_EXT(5); break;
    case 6: DECK_LEX_CI_64_EXT(6); break;
    case 7: DECK_LEX_CI_64_EXT(7); break;
    default:
        while (pos + 64 <= scan_limit) {
            uint8x16_t v0 = vld1q_u8(hay + pos), v1 = vld1q_u8(hay + pos + 16);
            uint8x16_t v2 = vld1q_u8(hay + pos + 32), v3 = vld1q_u8(hay + pos + 48);
            or0 = vorrq_u8(or0, vorrq_u8(v0, v1));
            or1 = vorrq_u8(or1, vorrq_u8(v2, v3));
            uint8x16_t m0 = vandq_u8(vceqq_u8(vorrq_u8(v0, vf_mask), vf),
                                     vceqq_u8(vorrq_u8(vld1q_u8(hay + pos + anchor2_off), va2_mask), va2));
            uint8x16_t m1 = vandq_u8(vceqq_u8(vorrq_u8(v1, vf_mask), vf),
                                     vceqq_u8(vorrq_u8(vld1q_u8(hay + pos + 16 + anchor2_off), va2_mask), va2));
            uint8x16_t m2 = vandq_u8(vceqq_u8(vorrq_u8(v2, vf_mask), vf),
                                     vceqq_u8(vorrq_u8(vld1q_u8(hay + pos + 32 + anchor2_off), va2_mask), va2));
            uint8x16_t m3 = vandq_u8(vceqq_u8(vorrq_u8(v3, vf_mask), vf),
                                     vceqq_u8(vorrq_u8(vld1q_u8(hay + pos + 48 + anchor2_off), va2_mask), va2));
            checked_end = pos + 64;
            if (__builtin_expect(vmaxvq_u8(vorrq_u8(vorrq_u8(m0, m1), vorrq_u8(m2, m3))) != 0, 0)) {
                if (check_ci_quad(hay, pos, m0, m1, m2, m3, needle_lower, needle_len)) {
                    found = 1; break;
                }
            }
            pos += 64;
        }
        break;
    }

    uint8x16_t or_acc = vorrq_u8(or0, or1);
    if (!found) {
        while (pos + 16 <= scan_limit) {
            uint8x16_t v = vld1q_u8(hay + pos);
            or_acc = vorrq_u8(or_acc, v);
            uint8x16_t m = vandq_u8(vceqq_u8(vorrq_u8(v, vf_mask), vf),
                                    vceqq_u8(vorrq_u8(vld1q_u8(hay + pos + anchor2_off), va2_mask), va2));
            checked_end = pos + 16;
            if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) {
                uint64_t mask = neon_movemask16_nibbles(m);
                while (mask != 0) {
                    unsigned lane = (unsigned)(__builtin_ctzll(mask) >> 2);
                    if (needle_len == 2 || verify_ci_interior(hay + pos + lane, needle_lower, needle_len)) {
                        found = 1; break;
                    }
                    mask &= mask - 1;
                }
                if (found) break;
            }
            pos += 16;
        }
    }
    if (!found && pos < scan_limit) {
        size_t tail = scan_limit - 16;
        uint8x16_t v = vld1q_u8(hay + tail);
        or_acc = vorrq_u8(or_acc, v);
        checked_end = scan_limit;
        uint8x16_t m = vandq_u8(vceqq_u8(vorrq_u8(v, vf_mask), vf),
                                vceqq_u8(vorrq_u8(vld1q_u8(hay + tail + anchor2_off), va2_mask), va2));
        if (__builtin_expect(vmaxvq_u8(m) != 0, 0)) {
            uint64_t mask = neon_movemask16_nibbles(m);
            while (mask != 0) {
                unsigned lane = (unsigned)(__builtin_ctzll(mask) >> 2);
                if (needle_len == 2 || verify_ci_interior(hay + tail + lane, needle_lower, needle_len)) {
                    found = 1; break;
                }
                mask &= mask - 1;
            }
        }
    }

    if ((vmaxvq_u8(or_acc) & 0x80u) != 0) return -1;
    if (checked_end < hay_len && !is_ascii_inline(hay + checked_end, hay_len - checked_end)) return -1;
    return found;
}
#endif
