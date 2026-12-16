// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#include "DeckLexicalNEON.h"

#if defined(__aarch64__) || defined(__ARM_NEON)
#include <arm_neon.h>
#include <stdlib.h>
#include <string.h>

#define DECK_ALIGN64 __attribute__((aligned(64)))

// Exhaustively verified against macOS 27.0 Foundation en_US_POSIX folding
// ([.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) for U+00C0..U+00FF.
static const uint8_t kLatin1Fold[64] = {
    'a', 'a', 'a', 'a', 'a', 'a', 0x00, 'c',
    'e', 'e', 'e', 'e', 'i', 'i', 'i',  'i',
    0x00, 'n', 'o', 'o', 'o', 'o', 'o', 0x00,
    0x00, 'u', 'u', 'u', 'u', 'y', 0x00, 0x00,
    'a', 'a', 'a', 'a', 'a', 'a', 0x00, 'c',
    'e', 'e', 'e', 'e', 'i', 'i', 'i',  'i',
    0x00, 'n', 'o', 'o', 'o', 'o', 'o', 0x00,
    0x00, 'u', 'u', 'u', 'u', 'y', 0x00, 'y',
};

static inline int is_ascii_ws_scalar(uint8_t b) {
    return ((uint8_t)(b - 9u) <= 4u) | (b == 32u);
}

static inline uint8_t lower_ascii_scalar(uint8_t b) {
    return ((uint8_t)(b - (uint8_t)'A') <= 25u) ? (uint8_t)(b | 0x20u) : b;
}

static inline int is_utf8_cont(uint8_t b) {
    return (b & 0xC0u) == 0x80u;
}

static inline int is_cjk_u4e00_u9fff(const uint8_t *buf, size_t i, size_t len) {
    if (i + 2 >= len) return 0;
    uint8_t b0 = buf[i], b1 = buf[i + 1], b2 = buf[i + 2];
    if (!is_utf8_cont(b2)) return 0;
    if (b0 == 0xE4u) return b1 >= 0xB8u && b1 <= 0xBFu;
    if (b0 >= 0xE5u && b0 <= 0xE9u) return is_utf8_cont(b1);
    return 0;
}

static inline int is_u3000(const uint8_t *buf, size_t i, size_t len) {
    return i + 2 < len && buf[i] == 0xE3u && buf[i + 1] == 0x80u && buf[i + 2] == 0x80u;
}

static inline int ascii_ci_equal_scalar(const uint8_t *a, const uint8_t *b_lower, size_t len) {
    for (size_t i = 0; i < len; ++i) {
        if (lower_ascii_scalar(a[i]) != b_lower[i]) return 0;
    }
    return 1;
}

static inline void trim_ascii_and_u3000(const uint8_t *src, size_t src_len,
                                        size_t *out_start, size_t *out_end) {
    size_t s = 0, e = src_len;
    while (s < e) {
        uint8_t b = src[s];
        if (is_ascii_ws_scalar(b)) ++s;
        else if (is_u3000(src, s, e)) s += 3;
        else break;
    }
    while (e > s) {
        uint8_t b = src[e - 1];
        if (is_ascii_ws_scalar(b)) --e;
        else if (b == 0x80u && e >= s + 3 && src[e - 3] == 0xE3u && src[e - 2] == 0x80u) e -= 3;
        else break;
    }
    *out_start = s;
    *out_end = e;
}

static int64_t normalize_trimmed_tier2_utf8(const uint8_t *buf, size_t len,
                                            uint8_t *dst, size_t dst_cap,
                                            size_t *out_char_count,
                                            int *out_collapsed_ws) {
    size_t i = 0, out = 0, chars = 0;
    uint8_t last_was_space = 0;
    int collapsed = 0;

    while (i < len) {
        uint8_t b = buf[i];
        if (b < 0x80u) {
            if (!(b == 0x0Au && i > 0 && buf[i - 1] == 0x0Du)) ++chars;
            if (is_ascii_ws_scalar(b)) {
                if (b != 0x20u || last_was_space) collapsed = 1;
                if (!last_was_space) {
                    if (out >= dst_cap) return -1;
                    dst[out++] = 0x20u;
                    last_was_space = 1u;
                }
            } else {
                if (out >= dst_cap) return -1;
                dst[out++] = lower_ascii_scalar(b);
                last_was_space = 0u;
            }
            ++i;
        } else if (b == 0xC3u && i + 1 < len && is_utf8_cont(buf[i + 1])) {
            uint8_t folded = kLatin1Fold[buf[i + 1] - 0x80u];
            if (folded == 0x00u || out >= dst_cap) return -1;
            dst[out++] = folded;
            last_was_space = 0u;
            ++chars;
            i += 2;
        } else if (is_cjk_u4e00_u9fff(buf, i, len)) {
            if (out + 3 > dst_cap) return -1;
            dst[out++] = buf[i];
            dst[out++] = buf[i + 1];
            dst[out++] = buf[i + 2];
            last_was_space = 0u;
            ++chars;
            i += 3;
        } else if (is_u3000(buf, i, len)) {
            collapsed = 1;
            if (!last_was_space) {
                if (out >= dst_cap) return -1;
                dst[out++] = 0x20u;
                last_was_space = 1u;
            }
            ++chars;
            i += 3;
        } else {
            return -1;
        }
    }
    if (out_char_count) *out_char_count = chars;
    if (out_collapsed_ws) *out_collapsed_ws = collapsed;
    return (int64_t)out;
}

static int64_t fold_tier2_utf8(const uint8_t *buf, size_t len, uint8_t *dst,
                               size_t dst_cap, size_t *out_char_count,
                               int *out_is_pure_ascii) {
    size_t i = 0, out = 0, chars = 0;
    int pure_ascii = 1;
    while (i < len) {
        uint8_t b = buf[i];
        if (b < 0x80u) {
            if (!(b == 0x0Au && i > 0 && buf[i - 1] == 0x0Du)) ++chars;
            if (out >= dst_cap) return -1;
            dst[out++] = lower_ascii_scalar(b);
            ++i;
        } else if (b == 0xC3u && i + 1 < len && is_utf8_cont(buf[i + 1])) {
            uint8_t folded = kLatin1Fold[buf[i + 1] - 0x80u];
            if (folded == 0x00u || out >= dst_cap) return -1;
            dst[out++] = folded;
            ++chars;
            i += 2;
        } else if (is_cjk_u4e00_u9fff(buf, i, len) || is_u3000(buf, i, len)) {
            pure_ascii = 0;
            if (out + 3 > dst_cap) return -1;
            dst[out++] = buf[i];
            dst[out++] = buf[i + 1];
            dst[out++] = buf[i + 2];
            ++chars;
            i += 3;
        } else {
            return -1;
        }
    }
    if (out_char_count) *out_char_count = chars;
    if (out_is_pure_ascii) *out_is_pure_ascii = pure_ascii;
    return (int64_t)out;
}

// 64B + 16B NEON ASCII normalizer — ZERO store-to-load forwarding hazard (never
// reads dst[out - 1] inside the loop; derives last_was_space from buf[i - 1] only
// on slow scalar transitions or loop exit).
DECK_ALIGN64
static int64_t normalize_trimmed_fast(const uint8_t *restrict buf, size_t len,
                                      uint8_t *restrict dst, size_t dst_cap,
                                      size_t *out_char_count,
                                      int *out_was_pure_ascii,
                                      int *out_collapsed_ws) {
    if (len == 0) {
        if (out_char_count) *out_char_count = 0;
        if (out_was_pure_ascii) *out_was_pure_ascii = 1;
        if (out_collapsed_ws) *out_collapsed_ws = 0;
        return 0;
    }

    size_t i = 0, out = 0;
    uint8_t last_was_space = 0;
    int collapsed = 0;

    if (len >= 16) {
        const uint8x16_t v9 = vdupq_n_u8(9u), v4 = vdupq_n_u8(4u), vsp = vdupq_n_u8(0x20u);
        const uint8x16_t vA = vdupq_n_u8((uint8_t)'A'), v25 = vdupq_n_u8(25u);
        uint8x16_t prev_is_sp = vdupq_n_u8(0);
        uint8x16_t or0 = vdupq_n_u8(0), or1 = vdupq_n_u8(0);

        // 4x16B (64B) unrolled loop: 1 cross-domain UMAXV check per 64B, zero STLF stalls.
        while (i + 64 <= len && out + 64 <= dst_cap) {
            uint8x16_t v0 = vld1q_u8(buf + i), v1 = vld1q_u8(buf + i + 16);
            uint8x16_t v2 = vld1q_u8(buf + i + 32), v3 = vld1q_u8(buf + i + 48);
            or0 = vorrq_u8(or0, vorrq_u8(v0, v1));
            or1 = vorrq_u8(or1, vorrq_u8(v2, v3));

            uint8x16_t sp0 = vceqq_u8(v0, vsp), sp1 = vceqq_u8(v1, vsp);
            uint8x16_t sp2 = vceqq_u8(v2, vsp), sp3 = vceqq_u8(v3, vsp);

            uint8x16_t nc0 = vorrq_u8(vcleq_u8(vsubq_u8(v0, v9), v4), vandq_u8(sp0, vextq_u8(prev_is_sp, sp0, 15)));
            uint8x16_t nc1 = vorrq_u8(vcleq_u8(vsubq_u8(v1, v9), v4), vandq_u8(sp1, vextq_u8(sp0, sp1, 15)));
            uint8x16_t nc2 = vorrq_u8(vcleq_u8(vsubq_u8(v2, v9), v4), vandq_u8(sp2, vextq_u8(sp1, sp2, 15)));
            uint8x16_t nc3 = vorrq_u8(vcleq_u8(vsubq_u8(v3, v9), v4), vandq_u8(sp3, vextq_u8(sp2, sp3, 15)));

            if (__builtin_expect(vmaxvq_u8(vorrq_u8(vorrq_u8(nc0, nc1), vorrq_u8(nc2, nc3))) == 0, 1)) {
                vst1q_u8(dst + out, vorrq_u8(v0, vandq_u8(vcleq_u8(vsubq_u8(v0, vA), v25), vsp)));
                vst1q_u8(dst + out + 16, vorrq_u8(v1, vandq_u8(vcleq_u8(vsubq_u8(v1, vA), v25), vsp)));
                vst1q_u8(dst + out + 32, vorrq_u8(v2, vandq_u8(vcleq_u8(vsubq_u8(v2, vA), v25), vsp)));
                vst1q_u8(dst + out + 48, vorrq_u8(v3, vandq_u8(vcleq_u8(vsubq_u8(v3, vA), v25), vsp)));
                out += 64;
                prev_is_sp = sp3;
                i += 64;
            } else {
                break;
            }
        }

        uint8x16_t or_acc = vorrq_u8(or0, or1);
        last_was_space = (i > 0 && buf[i - 1] == 0x20u) ? 1u : 0u;
        prev_is_sp = vdupq_n_u8(last_was_space ? 0xFFu : 0x00u);

        while (i + 16 <= len) {
            uint8x16_t v = vld1q_u8(buf + i);
            or_acc = vorrq_u8(or_acc, v);
            uint8x16_t is_ctrl_ws = vcleq_u8(vsubq_u8(v, v9), v4);
            uint8x16_t is_sp = vceqq_u8(v, vsp);
            uint8x16_t needs_collapse = vorrq_u8(is_ctrl_ws, vandq_u8(is_sp, vextq_u8(prev_is_sp, is_sp, 15)));

            if (__builtin_expect(vmaxvq_u8(needs_collapse) == 0, 1)) {
                if (out + 16 > dst_cap) return -1;
                vst1q_u8(dst + out, vorrq_u8(v, vandq_u8(vcleq_u8(vsubq_u8(v, vA), v25), vsp)));
                out += 16;
                prev_is_sp = is_sp;
                i += 16;
            } else {
                collapsed = 1;
                last_was_space = (out > 0 && buf[i - 1] == 0x20u) ? 1u : last_was_space;
                // Re-derive exact last_was_space if previous block was fast-copied.
                if (i > 0 && out > 0) {
                    last_was_space = is_ascii_ws_scalar(buf[i - 1]) ? 1u : 0u;
                }
                for (size_t k = 0; k < 16; ++k) {
                    uint8_t b = buf[i + k];
                    if (b >= 0x80u) {
                        if (out_was_pure_ascii) *out_was_pure_ascii = 0;
                        return normalize_trimmed_tier2_utf8(buf, len, dst, dst_cap, out_char_count, out_collapsed_ws);
                    }
                    if (is_ascii_ws_scalar(b)) {
                        if (!last_was_space) {
                            if (out >= dst_cap) return -1;
                            dst[out++] = 0x20u;
                            last_was_space = 1u;
                        }
                    } else {
                        if (out >= dst_cap) return -1;
                        dst[out++] = lower_ascii_scalar(b);
                        last_was_space = 0u;
                    }
                }
                prev_is_sp = vdupq_n_u8(last_was_space ? 0xFFu : 0x00u);
                i += 16;
            }
        }

        if ((vmaxvq_u8(or_acc) & 0x80u) != 0) {
            if (out_was_pure_ascii) *out_was_pure_ascii = 0;
            return normalize_trimmed_tier2_utf8(buf, len, dst, dst_cap, out_char_count, out_collapsed_ws);
        }
        if (i > 0) last_was_space = is_ascii_ws_scalar(buf[i - 1]) ? 1u : 0u;
    }

    for (; i < len; ++i) {
        uint8_t b = buf[i];
        if (b >= 0x80u) {
            if (out_was_pure_ascii) *out_was_pure_ascii = 0;
            return normalize_trimmed_tier2_utf8(buf, len, dst, dst_cap, out_char_count, out_collapsed_ws);
        }
        if (is_ascii_ws_scalar(b)) {
            if (b != 0x20u || last_was_space) collapsed = 1;
            if (!last_was_space) {
                if (out >= dst_cap) return -1;
                dst[out++] = 0x20u;
                last_was_space = 1u;
            }
        } else {
            if (out >= dst_cap) return -1;
            dst[out++] = lower_ascii_scalar(b);
            last_was_space = 0u;
        }
    }

    if (out_was_pure_ascii) *out_was_pure_ascii = 1;
    if (out_char_count) *out_char_count = len;
    if (out_collapsed_ws) *out_collapsed_ws = collapsed;
    return (int64_t)out;
}

DECK_ALIGN64
int64_t deck_lexical_key_ascii_neon(const uint8_t *restrict src, size_t src_len,
                                    uint8_t *restrict dst, size_t dst_cap) {
    size_t s = 0, e = 0;
    trim_ascii_and_u3000(src, src_len, &s, &e);
    return normalize_trimmed_fast(src + s, e - s, dst, dst_cap, NULL, NULL, NULL);
}

static int32_t normalize_and_match_key(const uint8_t *tptr, size_t tlen,
                                       const uint8_t *qkey, size_t qkey_len,
                                       int check_equal,
                                       int *out_was_ascii, int *out_collapsed_ws) {
    uint8_t stack_buf[512];
    uint8_t *norm = stack_buf;
    if (tlen > sizeof(stack_buf)) {
        norm = (uint8_t *)malloc(tlen);
        if (!norm) return -1;
    }
    int64_t nlen = normalize_trimmed_fast(tptr, tlen, norm, tlen, NULL, out_was_ascii, out_collapsed_ws);
    int32_t res = -1;
    if (nlen >= 0) {
        size_t nl = (size_t)nlen;
        if (check_equal && nl == qkey_len && memcmp(norm, qkey, qkey_len) == 0) {
            res = 2;
        } else if (qkey_len > 0 && nl >= qkey_len &&
                   deck_ascii_contains_exact_neon(norm, nl, qkey, qkey_len)) {
            res = 1;
        } else {
            res = 0;
        }
    }
    if (norm != stack_buf) free(norm);
    return res;
}

static __attribute__((noinline)) int32_t
fold_and_contains_tier2_helper(const uint8_t *text, size_t text_len,
                               const uint8_t *needle, size_t needle_len) {
    uint8_t stack_buf[512];
    uint8_t *folded = stack_buf;
    if (text_len > sizeof(stack_buf)) {
        folded = (uint8_t *)malloc(text_len);
        if (!folded) return -1;
    }
    int64_t flen = fold_tier2_utf8(text, text_len, folded, text_len, NULL, NULL);
    int32_t hit = -1;
    if (flen >= 0) {
        hit = ((size_t)flen >= needle_len &&
               deck_ascii_contains_exact_neon(folded, (size_t)flen, needle, needle_len)) ? 1 : 0;
    }
    if (folded != stack_buf) free(folded);
    return hit;
}

DECK_ALIGN64
int32_t deck_lexical_key_match_ascii_neon(const uint8_t *text, size_t text_len,
                                          const uint8_t *qkey, size_t qkey_len) {
    size_t s = 0, e = 0;
    trim_ascii_and_u3000(text, text_len, &s, &e);
    size_t tlen = e - s;
    const uint8_t *tptr = text + s;
    if (tlen == 0) return qkey_len == 0 ? 2 : 0;

    if (deck_is_ascii_neon(tptr, tlen)) {
        if (qkey_len == 0 || tlen < qkey_len || !deck_is_ascii_neon(qkey, qkey_len)) return 0;
    }
    return normalize_and_match_key(tptr, tlen, qkey, qkey_len, 1, NULL, NULL);
}

DECK_ALIGN64
int32_t deck_lexical_equals_ascii_neon(const uint8_t *text, size_t text_len,
                                       const uint8_t *qkey, size_t qkey_len,
                                       size_t qkey_char_count) {
    size_t s = 0, e = 0;
    trim_ascii_and_u3000(text, text_len, &s, &e);
    size_t tlen = e - s;
    const uint8_t *tptr = text + s;
    if (tlen == 0) return 0;

    size_t a = qkey_char_count * 4, b = qkey_char_count + 64;
    size_t exact_limit = a > b ? a : b;

    if (tlen > exact_limit) {
        int32_t ac = deck_is_ascii_and_no_cr_neon(tptr, tlen);
        if (ac == 1) return 0;
        if (ac == 0) return -1;
    } else if (deck_is_ascii_neon(tptr, tlen)) {
        if (qkey_len == 0 || tlen < qkey_len || !deck_is_ascii_neon(qkey, qkey_len)) return 0;
    }

    uint8_t stack_buf[512];
    uint8_t *norm = stack_buf;
    if (tlen > sizeof(stack_buf)) {
        norm = (uint8_t *)malloc(tlen);
        if (!norm) return -1;
    }
    size_t char_count = 0;
    int was_ascii = 0;
    int64_t nlen = normalize_trimmed_fast(tptr, tlen, norm, tlen, &char_count, &was_ascii, NULL);
    int32_t res = -1;
    if (nlen >= 0) {
        if (!was_ascii && char_count > exact_limit) res = 0;
        else if ((size_t)nlen == qkey_len && memcmp(norm, qkey, qkey_len) == 0) res = 1;
        else res = 0;
    }
    if (norm != stack_buf) free(norm);
    return res;
}

DECK_ALIGN64
int32_t deck_lexical_contains_ascii_neon(const uint8_t *text, size_t text_len,
                                         const uint8_t *qkey, size_t qkey_len,
                                         size_t qkey_char_count,
                                         const uint8_t *folded_query, size_t folded_query_len,
                                         int32_t folded_query_is_ascii) {
    if (text_len == 0) return 0;
    if (folded_query_len == 0) return -1;

    size_t a = qkey_char_count * 8, b = qkey_char_count + 128;
    size_t fallback_limit = a > b ? a : b;

    if (folded_query_is_ascii) {
        int32_t direct = deck_lexical_ci_contains_ascii_neon(text, text_len, folded_query, folded_query_len);
        if (direct == 1) return 1;
        if (direct == 0) {
            if (text_len > fallback_limit) {
                return deck_has_byte_neon(text, text_len, 0x0Du) ? -1 : 0;
            }
            if (qkey_len == 0 || !deck_is_ascii_neon(qkey, qkey_len)) return 0;
            size_t s = 0, e = 0;
            trim_ascii_and_u3000(text, text_len, &s, &e);
            size_t tlen = e - s;
            if (tlen < qkey_len) return 0;
            int32_t rc = normalize_and_match_key(text + s, tlen, qkey, qkey_len, 0, NULL, NULL);
            return rc < 0 ? -1 : (rc >= 1 ? 1 : 0);
        }
    } else {
        if (qkey_len > 0 && !deck_is_ascii_neon(qkey, qkey_len) && deck_is_ascii_neon(text, text_len)) {
            return 0;
        }
    }

    uint8_t stack_buf[512];
    uint8_t *folded = stack_buf;
    if (text_len > sizeof(stack_buf)) {
        folded = (uint8_t *)malloc(text_len);
        if (!folded) return -1;
    }
    size_t char_count = 0;
    int64_t flen = fold_tier2_utf8(text, text_len, folded, text_len, &char_count, NULL);
    if (flen < 0) { if (folded != stack_buf) free(folded); return -1; }
    if ((size_t)flen >= folded_query_len &&
        deck_ascii_contains_exact_neon(folded, (size_t)flen, folded_query, folded_query_len)) {
        if (folded != stack_buf) free(folded);
        return 1;
    }
    if (char_count > fallback_limit || qkey_len == 0) {
        if (folded != stack_buf) free(folded);
        return 0;
    }
    size_t s = 0, e = 0;
    trim_ascii_and_u3000(text, text_len, &s, &e);
    int64_t nlen = normalize_trimmed_tier2_utf8(text + s, e - s, folded, text_len, NULL, NULL);
    int32_t res = -1;
    if (nlen >= 0) {
        res = ((size_t)nlen >= qkey_len &&
               deck_ascii_contains_exact_neon(folded, (size_t)nlen, qkey, qkey_len)) ? 1 : 0;
    }
    if (folded != stack_buf) free(folded);
    return res;
}

static inline int is_canonical_qkey_ws(const uint8_t *qkey, size_t qkey_len) {
    if (qkey_len == 0) return 1;
    if (is_ascii_ws_scalar(qkey[0]) || is_ascii_ws_scalar(qkey[qkey_len - 1])) return 0;
    if (is_u3000(qkey, 0, qkey_len) ||
        (qkey_len >= 3 && qkey[qkey_len - 3] == 0xE3u && qkey[qkey_len - 2] == 0x80u && qkey[qkey_len - 1] == 0x80u)) {
        return 0;
    }
    for (size_t i = 0; i < qkey_len; ++i) {
        uint8_t b = qkey[i];
        if (is_ascii_ws_scalar(b)) {
            if (b != 0x20u || (i > 0 && qkey[i - 1] == 0x20u)) return 0;
        } else if (is_u3000(qkey, i, qkey_len)) {
            return 0;
        }
    }
    return 1;
}

static inline int32_t
lexical_match_strength_core(const uint8_t *text, size_t text_len,
                            const uint8_t *title, size_t title_len,
                            const uint8_t *app, size_t app_len,
                            const uint8_t *qkey, size_t qkey_len,
                            size_t qkey_char_count,
                            const uint8_t *folded_query, size_t folded_query_len,
                            int32_t folded_query_is_ascii,
                            int fq_eq_qkey,
                            int32_t qkey_is_ascii) {
    const int32_t qkey_has_space = qkey_is_ascii ? deck_has_byte_neon(qkey, qkey_len, 0x20u) : 0;
    const int same_title_text = (title_len == text_len) &&
                                (title == text || (title_len > 0 && memcmp(title, text, title_len) == 0));

    // Step 1: Evaluate titleKey == qkey and titleKey.contains(qkey).
    size_t ts = 0, te = 0;
    trim_ascii_and_u3000(title, title_len, &ts, &te);
    size_t tlen = te - ts;
    const uint8_t *tptr = title + ts;

    int32_t title_rc = 0;
    int title_was_ascii = 1;
    int title_collapsed_ws = 0;

    if (tlen > 0) {
        if (qkey_is_ascii && !qkey_has_space) {
            // Zero-copy spaceless ASCII fast path (proven exact for pure ASCII trimmed slices).
            if (tlen == qkey_len && deck_is_ascii_neon(tptr, tlen)) {
                title_rc = ascii_ci_equal_scalar(tptr, qkey, tlen) ? 2 : 0;
            } else {
                int32_t direct = deck_lexical_ci_contains_ascii_neon(tptr, tlen, qkey, qkey_len);
                if (direct >= 0) {
                    title_rc = direct;
                } else {
                    title_rc = normalize_and_match_key(tptr, tlen, qkey, qkey_len, 1,
                                                       &title_was_ascii, &title_collapsed_ws);
                    if (title_rc < 0) return -1;
                }
            }
        } else if ((!qkey_is_ascii || tlen < qkey_len) && deck_is_ascii_neon(tptr, tlen)) {
            title_rc = 0;
        } else {
            title_rc = normalize_and_match_key(tptr, tlen, qkey, qkey_len, 1,
                                               &title_was_ascii, &title_collapsed_ws);
            if (title_rc < 0) return -1;
        }
    }

    if (title_rc == 2) return 4;

    // Step 2: lexicalEquals(text, queryKey:)
    if (!same_title_text) {
        int32_t eq_rc = deck_lexical_equals_ascii_neon(text, text_len, qkey, qkey_len, qkey_char_count);
        if (eq_rc < 0) return -1;
        if (eq_rc == 1) return 4;
    }

    if (title_rc == 1) return 3;

    // Step 3: lexicalContains(text, queryKey:, rawQuery:)
    // Mathematical shortcut when same_title_text && title_rc == 0 && fq_eq_qkey:
    // If !title_collapsed_ws OR qkey is canonical (trimmed, single-space only),
    // fold(text) containing qkey implies lexicalKey(text) contains qkey (contradicting title_rc == 0).
    if (same_title_text) {
        int can_skip_step3 = fq_eq_qkey &&
                             (!title_collapsed_ws || !qkey_has_space || is_canonical_qkey_ws(qkey, qkey_len));
        if (!can_skip_step3 && text_len > 0) {
            if (folded_query_len == 0) return -1;
            if (folded_query_is_ascii && title_was_ascii) {
                int32_t d = deck_lexical_ci_contains_ascii_neon(text, text_len, folded_query, folded_query_len);
                if (d == 1) return 2;
                if (d < 0) {
                    int32_t hit = fold_and_contains_tier2_helper(text, text_len, folded_query, folded_query_len);
                    if (hit < 0) return -1;
                    if (hit == 1) return 2;
                }
            } else if (!(title_was_ascii && !qkey_is_ascii)) {
                int32_t hit = fold_and_contains_tier2_helper(text, text_len, folded_query, folded_query_len);
                if (hit < 0) return -1;
                if (hit == 1) return 2;
            }
        }
    } else {
        int32_t cont_rc = deck_lexical_contains_ascii_neon(
            text, text_len, qkey, qkey_len, qkey_char_count,
            folded_query, folded_query_len, folded_query_is_ascii);
        if (cont_rc < 0) return -1;
        if (cont_rc == 1) return 2;
    }

    // Step 4: appKey.contains(qkey) — fast inline reject for short ASCII app names (e.g. "Safari").
    if (app_len == 0) return 0;
    size_t as = 0, ae = 0;
    trim_ascii_and_u3000(app, app_len, &as, &ae);
    size_t alen = ae - as;
    if (alen == 0) return 0;
    const uint8_t *aptr = app + as;

    if (alen < 16) {
        uint8_t or_b = 0;
        for (size_t k = 0; k < alen; ++k) or_b |= aptr[k];
        if ((or_b & 0x80u) == 0) {
            if (!qkey_is_ascii || alen < qkey_len) return 0;
            if (!qkey_has_space) {
                return deck_lexical_ci_contains_ascii_neon(aptr, alen, qkey, qkey_len) == 1 ? 1 : 0;
            }
        }
    } else if ((!qkey_is_ascii || alen < qkey_len) && deck_is_ascii_neon(aptr, alen)) {
        return 0;
    } else if (qkey_is_ascii && !qkey_has_space) {
        int32_t direct = deck_lexical_ci_contains_ascii_neon(aptr, alen, qkey, qkey_len);
        if (direct >= 0) return direct;
    }

    int32_t app_rc = normalize_and_match_key(aptr, alen, qkey, qkey_len, 0, NULL, NULL);
    return app_rc < 0 ? -1 : (app_rc >= 1 ? 1 : 0);
}

DECK_ALIGN64
int32_t deck_lexical_match_strength_neon(const uint8_t *text, size_t text_len,
                                         const uint8_t *title, size_t title_len,
                                         const uint8_t *app, size_t app_len,
                                         const uint8_t *qkey, size_t qkey_len,
                                         size_t qkey_char_count,
                                         const uint8_t *folded_query, size_t folded_query_len,
                                         int32_t folded_query_is_ascii) {
    if (qkey_len == 0) return 0;
    int32_t qkey_is_ascii = deck_is_ascii_neon(qkey, qkey_len);
    int fq_eq_qkey = (folded_query_len == qkey_len) &&
                     (folded_query == qkey || memcmp(folded_query, qkey, qkey_len) == 0);
    return lexical_match_strength_core(text, text_len, title, title_len, app, app_len,
                                       qkey, qkey_len, qkey_char_count,
                                       folded_query, folded_query_len, folded_query_is_ascii,
                                       fq_eq_qkey, qkey_is_ascii);
}

static __attribute__((noinline)) int32_t
lexical_match_strength_fold_raw_slow(const uint8_t *text, size_t text_len,
                                     const uint8_t *title, size_t title_len,
                                     const uint8_t *app, size_t app_len,
                                     const uint8_t *qkey, size_t qkey_len,
                                     size_t qkey_char_count, int32_t qkey_is_ascii,
                                     const uint8_t *raw_query, size_t raw_query_len) {
    uint8_t fq_stack[256];
    uint8_t *fq = fq_stack;
    if (raw_query_len > sizeof(fq_stack)) {
        fq = (uint8_t *)malloc(raw_query_len);
        if (!fq) return -1;
    }
    int fq_is_ascii = 1;
    int64_t flen = fold_tier2_utf8(raw_query, raw_query_len, fq, raw_query_len, NULL, &fq_is_ascii);
    int32_t res = -1;
    if (flen >= 0) {
        size_t f_len = (size_t)flen;
        int fq_eq_qkey = (f_len == qkey_len) && (memcmp(fq, qkey, qkey_len) == 0);
        res = lexical_match_strength_core(text, text_len, title, title_len, app, app_len,
                                          qkey, qkey_len, qkey_char_count,
                                          fq, f_len, fq_is_ascii, fq_eq_qkey, qkey_is_ascii);
    }
    if (fq != fq_stack) free(fq);
    return res;
}

DECK_ALIGN64
int32_t deck_lexical_match_strength_raw_neon(const uint8_t *text, size_t text_len,
                                             const uint8_t *title, size_t title_len,
                                             const uint8_t *app, size_t app_len,
                                             const uint8_t *qkey, size_t qkey_len,
                                             size_t qkey_char_count,
                                             int32_t qkey_is_ascii,
                                             const uint8_t *raw_query, size_t raw_query_len) {
    if (qkey_len == 0) return 0;
    if (raw_query_len == 0 ||
        (raw_query_len == qkey_len &&
         (raw_query == qkey || memcmp(raw_query, qkey, qkey_len) == 0))) {
        return lexical_match_strength_core(text, text_len, title, title_len, app, app_len,
                                           qkey, qkey_len, qkey_char_count,
                                           qkey, qkey_len, qkey_is_ascii, 1, qkey_is_ascii);
    }
    return lexical_match_strength_fold_raw_slow(text, text_len, title, title_len, app, app_len,
                                                qkey, qkey_len, qkey_char_count, qkey_is_ascii,
                                                raw_query, raw_query_len);
}
#endif
