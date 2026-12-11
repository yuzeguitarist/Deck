// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#include "DeckLexicalNEON.h"

#include <arm_neon.h>
#include <stdlib.h>
#include <string.h>

// Exhaustively verified against macOS 27.0 Foundation en_US_POSIX folding
// ([.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) for U+00C0..U+00FF
// (UTF-8: 0xC3, 0x80 + idx). Non-zero entries fold cleanly to a single lowercase
// ASCII byte; zero entries (Æ Ð × Ø Þ ß æ ð ÷ ø þ) return -1 to fall back to ICU.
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

// Checks whether buf[i..i+2] is a valid UTF-8 CJK Unified Ideograph
// (U+4E00..U+9FFF: 0xE4 0xB8..0xBF 0x80..0xBF or 0xE5..0xE9 0x80..0xBF 0x80..0xBF).
// All 20,992 codepoints in U+4E00..U+9FFF are invariant under en_US_POSIX
// [.caseInsensitive, .diacriticInsensitive, .widthInsensitive] folding, are not
// whitespace, and are non-combining single-Character scalars.
static inline int is_cjk_u4e00_u9fff(const uint8_t *buf, size_t i, size_t len) {
    if (i + 2 >= len) {
        return 0;
    }
    uint8_t b0 = buf[i];
    uint8_t b1 = buf[i + 1];
    uint8_t b2 = buf[i + 2];
    if (!is_utf8_cont(b2)) {
        return 0;
    }
    if (b0 == 0xE4u) {
        return b1 >= 0xB8u && b1 <= 0xBFu;
    }
    if (b0 >= 0xE5u && b0 <= 0xE9u) {
        return is_utf8_cont(b1);
    }
    return 0;
}

static inline int is_u3000(const uint8_t *buf, size_t i, size_t len) {
    return i + 2 < len && buf[i] == 0xE3u && buf[i + 1] == 0x80u &&
           buf[i + 2] == 0x80u;
}

static inline void trim_ascii_and_u3000(const uint8_t *src,
                                        size_t src_len,
                                        size_t *out_start,
                                        size_t *out_end) {
    size_t s = 0;
    size_t e = src_len;
    while (s < e) {
        uint8_t b = src[s];
        if (is_ascii_ws_scalar(b)) {
            ++s;
        } else if (is_u3000(src, s, e)) {
            s += 3;
        } else {
            break;
        }
    }
    while (e > s) {
        uint8_t b = src[e - 1];
        if (is_ascii_ws_scalar(b)) {
            --e;
        } else if (b == 0x80u && e >= s + 3 && src[e - 3] == 0xE3u &&
                   src[e - 2] == 0x80u) {
            e -= 3;
        } else {
            break;
        }
    }
    *out_start = s;
    *out_end = e;
}

// Tier 2 UTF-8 lexicalKey normalizer for already-trimmed slices containing
// ASCII + 53 1B-folding Latin-1 chars + CJK U+4E00..U+9FFF + U+3000.
// Also computes exact Swift Character count (counting \r\n as 1 grapheme).
// Returns normalized byte length (>= 0), or -1 if any unsupported codepoint
// appears or dst_cap is exceeded.
static int64_t normalize_trimmed_tier2_utf8(const uint8_t *buf,
                                            size_t len,
                                            uint8_t *dst,
                                            size_t dst_cap,
                                            size_t *out_char_count) {
    size_t i = 0;
    size_t out = 0;
    size_t chars = 0;
    uint8_t last_was_space = 0;

    while (i < len) {
        uint8_t b = buf[i];
        if (b < 0x80u) {
            // Track exact Character count (\r\n is 1 grapheme cluster).
            if (!(b == 0x0Au && i > 0 && buf[i - 1] == 0x0Du)) {
                ++chars;
            }
            if (is_ascii_ws_scalar(b)) {
                if (!last_was_space) {
                    if (out >= dst_cap) {
                        return -1;
                    }
                    dst[out++] = 0x20u;
                    last_was_space = 1u;
                }
            } else {
                if (out >= dst_cap) {
                    return -1;
                }
                dst[out++] = lower_ascii_scalar(b);
                last_was_space = 0u;
            }
            ++i;
        } else if (b == 0xC3u && i + 1 < len && is_utf8_cont(buf[i + 1])) {
            uint8_t folded = kLatin1Fold[buf[i + 1] - 0x80u];
            if (folded == 0x00u) {
                return -1;
            }
            if (out >= dst_cap) {
                return -1;
            }
            dst[out++] = folded;
            last_was_space = 0u;
            ++chars;
            i += 2;
        } else if (is_cjk_u4e00_u9fff(buf, i, len)) {
            if (out + 3 > dst_cap) {
                return -1;
            }
            dst[out++] = buf[i];
            dst[out++] = buf[i + 1];
            dst[out++] = buf[i + 2];
            last_was_space = 0u;
            ++chars;
            i += 3;
        } else if (is_u3000(buf, i, len)) {
            if (!last_was_space) {
                if (out >= dst_cap) {
                    return -1;
                }
                dst[out++] = 0x20u;
                last_was_space = 1u;
            }
            ++chars;
            i += 3;
        } else {
            return -1;
        }
    }

    if (out_char_count) {
        *out_char_count = chars;
    }
    return (int64_t)out;
}

// Tier 2 UTF-8 folding WITHOUT whitespace collapse (matches String.folding
// with [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], en_US_POSIX).
// Note: U+3000 stays 0xE3 0x80 0x80 under Foundation folding (does NOT become 0x20).
// Returns folded byte length (>= 0), or -1 if unsupported codepoint or cap exceeded.
static int64_t fold_tier2_utf8(const uint8_t *buf,
                               size_t len,
                               uint8_t *dst,
                               size_t dst_cap,
                               size_t *out_char_count) {
    size_t i = 0;
    size_t out = 0;
    size_t chars = 0;

    while (i < len) {
        uint8_t b = buf[i];
        if (b < 0x80u) {
            if (!(b == 0x0Au && i > 0 && buf[i - 1] == 0x0Du)) {
                ++chars;
            }
            if (out >= dst_cap) {
                return -1;
            }
            dst[out++] = lower_ascii_scalar(b);
            ++i;
        } else if (b == 0xC3u && i + 1 < len && is_utf8_cont(buf[i + 1])) {
            uint8_t folded = kLatin1Fold[buf[i + 1] - 0x80u];
            if (folded == 0x00u) {
                return -1;
            }
            if (out >= dst_cap) {
                return -1;
            }
            dst[out++] = folded;
            ++chars;
            i += 2;
        } else if (is_cjk_u4e00_u9fff(buf, i, len) || is_u3000(buf, i, len)) {
            if (out + 3 > dst_cap) {
                return -1;
            }
            dst[out++] = buf[i];
            dst[out++] = buf[i + 1];
            dst[out++] = buf[i + 2];
            ++chars;
            i += 3;
        } else {
            return -1;
        }
    }

    if (out_char_count) {
        *out_char_count = chars;
    }
    return (int64_t)out;
}

// Normalizes an already-trimmed slice buf[0..len-1] (where buf[0] and
// buf[len-1] are guaranteed non-whitespace) into dst[0..out_len-1].
// Runs Tier 1 16B NEON ASCII fast path first; seamlessly delegates to Tier 2
// UTF-8 (Latin-1 + CJK + U+3000) if a non-ASCII byte is encountered.
static int64_t normalize_trimmed_fast(const uint8_t *restrict buf,
                                      size_t len,
                                      uint8_t *restrict dst,
                                      size_t dst_cap,
                                      size_t *out_char_count,
                                      int *out_was_pure_ascii) {
    if (len == 0) {
        if (out_char_count) {
            *out_char_count = 0;
        }
        if (out_was_pure_ascii) {
            *out_was_pure_ascii = 1;
        }
        return 0;
    }

    size_t i = 0;
    size_t out = 0;
    uint8_t last_was_space = 0;

    if (len >= 16) {
        const uint8x16_t v9 = vdupq_n_u8(9u);
        const uint8x16_t v4 = vdupq_n_u8(4u);
        const uint8x16_t vsp = vdupq_n_u8(0x20u);
        const uint8x16_t vA = vdupq_n_u8((uint8_t)'A');
        const uint8x16_t v25 = vdupq_n_u8(25u);

        uint8x16_t prev_is_sp = vdupq_n_u8(0);
        uint8x16_t or_acc = vdupq_n_u8(0);

        while (i + 16 <= len) {
            uint8x16_t v = vld1q_u8(buf + i);
            or_acc = vorrq_u8(or_acc, v);

            uint8x16_t is_ctrl_ws = vcleq_u8(vsubq_u8(v, v9), v4);
            uint8x16_t is_sp = vceqq_u8(v, vsp);
            uint8x16_t prev_sp = vextq_u8(prev_is_sp, is_sp, 15);
            uint8x16_t needs_collapse =
                vorrq_u8(is_ctrl_ws, vandq_u8(is_sp, prev_sp));

            if (__builtin_expect(vmaxvq_u8(needs_collapse) == 0, 1)) {
                if (out + 16 > dst_cap) {
                    return -1;
                }
                uint8x16_t is_up = vcleq_u8(vsubq_u8(v, vA), v25);
                uint8x16_t lo = vorrq_u8(v, vandq_u8(is_up, vsp));
                vst1q_u8(dst + out, lo);
                out += 16;
                last_was_space = (dst[out - 1] == 0x20u) ? 1u : 0u;
                prev_is_sp = is_sp;
                i += 16;
            } else {
                for (size_t k = 0; k < 16; ++k) {
                    uint8_t b = buf[i + k];
                    if (b >= 0x80u) {
                        if (out_was_pure_ascii) {
                            *out_was_pure_ascii = 0;
                        }
                        return normalize_trimmed_tier2_utf8(
                            buf, len, dst, dst_cap, out_char_count);
                    }
                    if (is_ascii_ws_scalar(b)) {
                        if (!last_was_space) {
                            if (out >= dst_cap) {
                                return -1;
                            }
                            dst[out++] = 0x20u;
                            last_was_space = 1u;
                        }
                    } else {
                        if (out >= dst_cap) {
                            return -1;
                        }
                        dst[out++] = lower_ascii_scalar(b);
                        last_was_space = 0u;
                    }
                }
                prev_is_sp = vdupq_n_u8(last_was_space ? 0xFFu : 0x00u);
                i += 16;
            }
        }

        if ((vmaxvq_u8(or_acc) & 0x80u) != 0) {
            if (out_was_pure_ascii) {
                *out_was_pure_ascii = 0;
            }
            return normalize_trimmed_tier2_utf8(buf, len, dst, dst_cap,
                                                out_char_count);
        }
    }

    for (; i < len; ++i) {
        uint8_t b = buf[i];
        if (b >= 0x80u) {
            if (out_was_pure_ascii) {
                *out_was_pure_ascii = 0;
            }
            return normalize_trimmed_tier2_utf8(buf, len, dst, dst_cap,
                                                out_char_count);
        }
        if (is_ascii_ws_scalar(b)) {
            if (!last_was_space) {
                if (out >= dst_cap) {
                    return -1;
                }
                dst[out++] = 0x20u;
                last_was_space = 1u;
            }
        } else {
            if (out >= dst_cap) {
                return -1;
            }
            dst[out++] = lower_ascii_scalar(b);
            last_was_space = 0u;
        }
    }

    if (out_was_pure_ascii) {
        *out_was_pure_ascii = 1;
    }
    if (out_char_count) {
        *out_char_count = len; // Exact unless \r\n is present (checked by caller).
    }
    return (int64_t)out;
}

int64_t deck_lexical_key_ascii_neon(const uint8_t *restrict src,
                                    size_t src_len,
                                    uint8_t *restrict dst,
                                    size_t dst_cap) {
    size_t s = 0, e = 0;
    trim_ascii_and_u3000(src, src_len, &s, &e);
    return normalize_trimmed_fast(src + s, e - s, dst, dst_cap, NULL, NULL);
}

int32_t deck_lexical_key_match_ascii_neon(const uint8_t *text,
                                          size_t text_len,
                                          const uint8_t *qkey,
                                          size_t qkey_len) {
    size_t s = 0, e = 0;
    trim_ascii_and_u3000(text, text_len, &s, &e);
    size_t tlen = e - s;
    const uint8_t *tptr = text + s;

    if (tlen == 0) {
        return qkey_len == 0 ? 2 : 0;
    }

    // Fast reject: if text is pure ASCII and (qkey is empty, non-ASCII, or
    // longer than tlen), normalized ASCII key cannot equal or contain qkey.
    int text_is_ascii = deck_is_ascii_neon(tptr, tlen);
    if (text_is_ascii) {
        if (qkey_len == 0 || tlen < qkey_len || !deck_is_ascii_neon(qkey, qkey_len)) {
            return 0;
        }
    }

    uint8_t stack_buf[1024];
    uint8_t *norm = stack_buf;
    if (tlen > sizeof(stack_buf)) {
        norm = (uint8_t *)malloc(tlen);
        if (!norm) {
            return -1;
        }
    }

    int64_t nlen =
        normalize_trimmed_fast(tptr, tlen, norm, tlen, NULL, NULL);
    int32_t res = -1;
    if (nlen >= 0) {
        size_t nl = (size_t)nlen;
        if (nl == qkey_len && memcmp(norm, qkey, qkey_len) == 0) {
            res = 2;
        } else if (qkey_len > 0 && nl >= qkey_len &&
                   deck_ascii_contains_exact_neon(norm, nl, qkey, qkey_len)) {
            res = 1;
        } else {
            res = 0;
        }
    }

    if (norm != stack_buf) {
        free(norm);
    }
    return res;
}

int32_t deck_lexical_equals_ascii_neon(const uint8_t *text,
                                       size_t text_len,
                                       const uint8_t *qkey,
                                       size_t qkey_len,
                                       size_t qkey_char_count) {
    size_t s = 0, e = 0;
    trim_ascii_and_u3000(text, text_len, &s, &e);
    size_t tlen = e - s;
    const uint8_t *tptr = text + s;

    if (tlen == 0) {
        return 0;
    }

    size_t a = qkey_char_count * 4;
    size_t b = qkey_char_count + 64;
    size_t exact_limit = a > b ? a : b;

    if (deck_is_ascii_neon(tptr, tlen)) {
        if (tlen > exact_limit) {
            if (deck_has_byte_neon(tptr, tlen, 0x0Du)) {
                return -1;
            }
            return 0;
        }
        if (qkey_len == 0 || tlen < qkey_len || !deck_is_ascii_neon(qkey, qkey_len)) {
            return 0;
        }
    }

    uint8_t stack_buf[1024];
    uint8_t *norm = stack_buf;
    if (tlen > sizeof(stack_buf)) {
        norm = (uint8_t *)malloc(tlen);
        if (!norm) {
            return -1;
        }
    }

    size_t char_count = 0;
    int was_ascii = 0;
    int64_t nlen = normalize_trimmed_fast(tptr, tlen, norm, tlen, &char_count,
                                          &was_ascii);
    int32_t res = -1;
    if (nlen >= 0) {
        if (!was_ascii && char_count > exact_limit) {
            res = 0;
        } else if ((size_t)nlen == qkey_len &&
                   memcmp(norm, qkey, qkey_len) == 0) {
            res = 1;
        } else {
            res = 0;
        }
    }

    if (norm != stack_buf) {
        free(norm);
    }
    return res;
}

int32_t deck_lexical_contains_ascii_neon(const uint8_t *text,
                                         size_t text_len,
                                         const uint8_t *qkey,
                                         size_t qkey_len,
                                         size_t qkey_char_count,
                                         const uint8_t *folded_query,
                                         size_t folded_query_len,
                                         int32_t folded_query_is_ascii) {
    if (text_len == 0) {
        return 0;
    }
    if (folded_query_len == 0) {
        return -1;
    }

    size_t a = qkey_char_count * 8;
    size_t b = qkey_char_count + 128;
    size_t fallback_limit = a > b ? a : b;

    // Tier 1: pure-ASCII direct NEON scan (64B unrolled).
    if (folded_query_is_ascii) {
        int32_t direct = deck_lexical_ci_contains_ascii_neon(
            text, text_len, folded_query, folded_query_len);
        if (direct == 1) {
            return 1;
        }
        if (direct == 0) {
            // text is confirmed pure ASCII and did not contain folded_query directly.
            if (text_len > fallback_limit) {
                if (deck_has_byte_neon(text, text_len, 0x0Du)) {
                    return -1;
                }
                return 0;
            }
            if (qkey_len == 0 || !deck_is_ascii_neon(qkey, qkey_len)) {
                return 0;
            }
            size_t s = 0, e = 0;
            trim_ascii_and_u3000(text, text_len, &s, &e);
            size_t tlen = e - s;
            if (tlen < qkey_len) {
                return 0;
            }
            uint8_t stack_buf[1024];
            uint8_t *norm = stack_buf;
            if (tlen > sizeof(stack_buf)) {
                norm = (uint8_t *)malloc(tlen);
                if (!norm) {
                    return -1;
                }
            }
            int64_t nlen =
                normalize_trimmed_fast(text + s, tlen, norm, tlen, NULL, NULL);
            int32_t res = 0;
            if (nlen >= 0 && (size_t)nlen >= qkey_len) {
                res = deck_ascii_contains_exact_neon(norm, (size_t)nlen, qkey,
                                                     qkey_len);
            }
            if (norm != stack_buf) {
                free(norm);
            }
            return res;
        }
        // direct == -1: text contains >= 0x80; fall through to Tier 2 UTF-8!
    } else {
        // Non-ASCII folded query (e.g. CJK): if text is pure ASCII and qkey is
        // non-ASCII, pure ASCII can never match!
        if (qkey_len > 0 && !deck_is_ascii_neon(qkey, qkey_len) &&
            deck_is_ascii_neon(text, text_len)) {
            return 0;
        }
    }

    // Tier 2: UTF-8 fast path for ASCII + 53 Latin-1 + CJK U+4E00..U+9FFF + U+3000.
    uint8_t stack_buf[1024];
    uint8_t *folded = stack_buf;
    if (text_len > sizeof(stack_buf)) {
        folded = (uint8_t *)malloc(text_len);
        if (!folded) {
            return -1;
        }
    }

    size_t char_count = 0;
    int64_t flen =
        fold_tier2_utf8(text, text_len, folded, text_len, &char_count);
    if (flen < 0) {
        if (folded != stack_buf) {
            free(folded);
        }
        return -1;
    }

    if ((size_t)flen >= folded_query_len &&
        deck_ascii_contains_exact_neon(folded, (size_t)flen, folded_query,
                                       folded_query_len)) {
        if (folded != stack_buf) {
            free(folded);
        }
        return 1;
    }

    if (char_count > fallback_limit || qkey_len == 0) {
        if (folded != stack_buf) {
            free(folded);
        }
        return 0;
    }

    // Collapse whitespace in-place on trimmed text using Tier 2 normalizer.
    size_t s = 0, e = 0;
    trim_ascii_and_u3000(text, text_len, &s, &e);
    int64_t nlen =
        normalize_trimmed_tier2_utf8(text + s, e - s, folded, text_len, NULL);
    int32_t res = -1;
    if (nlen >= 0) {
        res = ((size_t)nlen >= qkey_len &&
               deck_ascii_contains_exact_neon(folded, (size_t)nlen, qkey,
                                              qkey_len))
                  ? 1
                  : 0;
    }

    if (folded != stack_buf) {
        free(folded);
    }
    return res;
}

int32_t deck_lexical_match_strength_neon(const uint8_t *text,
                                         size_t text_len,
                                         const uint8_t *title,
                                         size_t title_len,
                                         const uint8_t *app,
                                         size_t app_len,
                                         const uint8_t *qkey,
                                         size_t qkey_len,
                                         size_t qkey_char_count,
                                         const uint8_t *folded_query,
                                         size_t folded_query_len,
                                         int32_t folded_query_is_ascii) {
    if (qkey_len == 0) {
        return 0;
    }

    int32_t qkey_is_ascii = deck_is_ascii_neon(qkey, qkey_len);
    int same_title_text = (title_len == text_len) &&
                          (title == text ||
                           (title_len > 0 && memcmp(title, text, title_len) == 0));

    // Step 1: Evaluate titleKey == qkey and titleKey.contains(qkey).
    // If title == text, reuse this exact match result to skip lexicalEquals!
    size_t ts = 0, te = 0;
    trim_ascii_and_u3000(title, title_len, &ts, &te);
    size_t tlen = te - ts;
    const uint8_t *tptr = title + ts;

    int32_t title_rc = 0; // 0=none, 1=contains, 2=equals
    if (tlen > 0) {
        if (!qkey_is_ascii && deck_is_ascii_neon(tptr, tlen)) {
            title_rc = 0;
        } else {
            uint8_t stack_buf[1024];
            uint8_t *norm = stack_buf;
            if (tlen > sizeof(stack_buf)) {
                norm = (uint8_t *)malloc(tlen);
                if (!norm) {
                    return -1;
                }
            }
            int64_t nlen =
                normalize_trimmed_fast(tptr, tlen, norm, tlen, NULL, NULL);
            if (nlen < 0) {
                if (norm != stack_buf) {
                    free(norm);
                }
                return -1;
            }
            size_t nl = (size_t)nlen;
            if (nl == qkey_len && memcmp(norm, qkey, qkey_len) == 0) {
                title_rc = 2;
            } else if (nl >= qkey_len &&
                       deck_ascii_contains_exact_neon(norm, nl, qkey, qkey_len)) {
                title_rc = 1;
            }
            if (norm != stack_buf) {
                free(norm);
            }
        }
    }

    if (title_rc == 2) {
        return 4;
    }

    // Step 2: lexicalEquals(text, queryKey:)
    // If title == text and titleKey != qkey, lexicalEquals(text) is GUARANTEED false!
    if (!same_title_text) {
        int32_t eq_rc = deck_lexical_equals_ascii_neon(
            text, text_len, qkey, qkey_len, qkey_char_count);
        if (eq_rc < 0) {
            return -1;
        }
        if (eq_rc == 1) {
            return 4;
        }
    }

    if (title_rc == 1) {
        return 3;
    }

    // Step 3: lexicalContains(text, queryKey:, rawQuery:)
    // Optimization when same_title_text: we ALREADY know lexicalKey(text) does NOT
    // contain qkey (title_rc == 0), so we ONLY need the direct range(of: folded_query)
    // check! (No second normalization needed!)
    if (same_title_text) {
        if (text_len > 0) {
            if (folded_query_len == 0) {
                return -1;
            }
            if (folded_query_is_ascii) {
                int32_t d = deck_lexical_ci_contains_ascii_neon(
                    text, text_len, folded_query, folded_query_len);
                if (d == 1) {
                    return 2;
                }
                if (d < 0) {
                    // Non-ASCII text in Tier 2: check direct folded substring only
                    uint8_t stack_buf[1024];
                    uint8_t *folded = stack_buf;
                    if (text_len > sizeof(stack_buf)) {
                        folded = (uint8_t *)malloc(text_len);
                        if (!folded) {
                            return -1;
                        }
                    }
                    int64_t flen =
                        fold_tier2_utf8(text, text_len, folded, text_len, NULL);
                    int32_t hit = -1;
                    if (flen >= 0) {
                        hit = ((size_t)flen >= folded_query_len &&
                               deck_ascii_contains_exact_neon(
                                   folded, (size_t)flen, folded_query,
                                   folded_query_len))
                                  ? 1
                                  : 0;
                    }
                    if (folded != stack_buf) {
                        free(folded);
                    }
                    if (hit < 0) {
                        return -1;
                    }
                    if (hit == 1) {
                        return 2;
                    }
                }
            } else {
                // Non-ASCII folded query
                if (!(!qkey_is_ascii && deck_is_ascii_neon(text, text_len))) {
                    uint8_t stack_buf[1024];
                    uint8_t *folded = stack_buf;
                    if (text_len > sizeof(stack_buf)) {
                        folded = (uint8_t *)malloc(text_len);
                        if (!folded) {
                            return -1;
                        }
                    }
                    int64_t flen =
                        fold_tier2_utf8(text, text_len, folded, text_len, NULL);
                    int32_t hit = -1;
                    if (flen >= 0) {
                        hit = ((size_t)flen >= folded_query_len &&
                               deck_ascii_contains_exact_neon(
                                   folded, (size_t)flen, folded_query,
                                   folded_query_len))
                                  ? 1
                                  : 0;
                    }
                    if (folded != stack_buf) {
                        free(folded);
                    }
                    if (hit < 0) {
                        return -1;
                    }
                    if (hit == 1) {
                        return 2;
                    }
                }
            }
        }
    } else {
        int32_t cont_rc = deck_lexical_contains_ascii_neon(
            text, text_len, qkey, qkey_len, qkey_char_count, folded_query,
            folded_query_len, folded_query_is_ascii);
        if (cont_rc < 0) {
            return -1;
        }
        if (cont_rc == 1) {
            return 2;
        }
    }

    // Step 4: appKey.contains(qkey)
    int32_t app_rc =
        deck_lexical_key_match_ascii_neon(app, app_len, qkey, qkey_len);
    if (app_rc < 0) {
        return -1;
    }
    return app_rc >= 1 ? 1 : 0;
}
