// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#ifndef DECK_LEXICAL_ASCII_NEON_H
#define DECK_LEXICAL_ASCII_NEON_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Fast 4x16B (64B) unrolled NEON pure-ASCII check (all bytes < 0x80).
// Returns 1 if every byte in buf[0..len-1] is < 0x80, else 0.
int32_t deck_is_ascii_neon(const uint8_t *buf, size_t len);
int32_t deck_has_byte_neon(const uint8_t *buf, size_t len, uint8_t target);
// Fused 64B NEON check: returns 1 if pure ASCII with no 0x0D ('\r'), 0 if pure
// ASCII containing 0x0D, or -1 if any byte >= 0x80.
int32_t deck_is_ascii_and_no_cr_neon(const uint8_t *buf, size_t len);

// Fast 4x16B (64B) unrolled NEON exact byte substring search for two already-
// normalized (e.g. lowercased) byte slices. Returns 1 if found, 0 if not.
// Empty needle returns 0 (matching Swift String.contains("") == false).
int32_t deck_ascii_contains_exact_neon(const uint8_t *hay,
                                       size_t hay_len,
                                       const uint8_t *needle,
                                       size_t needle_len);

// Fast 4x16B (64B) unrolled NEON case-insensitive pure-ASCII substring search.
// Unlike exact_ascii_neon, ALL ASCII bytes 0x00..0x7F are valid (matching
// String.range(of:options:[.caseInsensitive,.diacriticInsensitive,.widthInsensitive],
// locale: en_US_POSIX) on pure ASCII).
// Precondition: needle_lower is pure ASCII (all bytes < 0x80, no 'A'..'Z').
// Returns:
//   -1 : hay contains any non-ASCII byte (>= 0x80) -> caller falls back to ICU
//    0 : hay is pure ASCII and needle_lower was NOT found (or needle_len == 0)
//    1 : hay is pure ASCII and needle_lower WAS found
int32_t deck_lexical_ci_contains_ascii_neon(const uint8_t *hay,
                                            size_t hay_len,
                                            const uint8_t *needle_lower,
                                            size_t needle_len);

// Computes SemanticSearchService.lexicalKey(text):
//   - Tier 1 (NEON 16B/64B): pure ASCII (0x00..0x7F) after leading/trailing
//     ASCII whitespace (9..13, 32) & U+3000 trim.
//   - Tier 2 (zero-ICU UTF-8): ASCII + 53 1B-folding Latin-1 Supplement chars
//     (U+00C0..U+00FF excl. Æ/Ð/×/Ø/Þ/ß/æ/ð/÷/ø/þ) + CJK Unified Ideographs
//     (U+4E00..U+9FFF) + U+3000 ideographic space.
//   - Returns -1 on any other UTF-8 sequence (combining marks, fullwidth Latin,
//     Hangul/Kana, non-ASCII punctuation/spaces) or if dst_cap is insufficient,
//     signaling caller to fall back to Foundation ICU.
// Non-aliasing precondition: src and dst MUST NOT overlap (restrict).
int64_t deck_lexical_key_ascii_neon(const uint8_t *restrict src,
                                    size_t src_len,
                                    uint8_t *restrict dst,
                                    size_t dst_cap);

// Zero-allocation match of lexicalKey(text) against a precomputed queryKey:
//   -1 : outside Tier 1/2 fast alphabet -> caller falls back to Foundation
//    0 : normalized key neither equals nor contains qkey
//    1 : normalized key contains qkey (not equal)
//    2 : normalized key equals qkey
int32_t deck_lexical_key_match_ascii_neon(const uint8_t *text,
                                          size_t text_len,
                                          const uint8_t *qkey,
                                          size_t qkey_len);

// Exact fast path for SemanticSearchService.lexicalEquals(text, queryKey:):
// Applies exactLimit = max(qkey_chars * 4, qkey_chars + 64) on trimmed text.
// Returns -1 (fallback to Foundation), 0 (false), or 1 (true).
int32_t deck_lexical_equals_ascii_neon(const uint8_t *text,
                                       size_t text_len,
                                       const uint8_t *qkey,
                                       size_t qkey_len,
                                       size_t qkey_char_count);

// Exact fast path for SemanticSearchService.lexicalContains(text, queryKey:, rawQuery:):
// Precondition: folded_query is the en_US_POSIX [.caseInsensitive,
// .diacriticInsensitive, .widthInsensitive] folding of (rawQuery.isEmpty ? qkey : rawQuery).
// Pass folded_query_is_ascii = 1 if folded_query contains only bytes < 0x80.
// Returns -1 (fallback to Foundation), 0 (false), or 1 (true).
int32_t deck_lexical_contains_ascii_neon(const uint8_t *text,
                                         size_t text_len,
                                         const uint8_t *qkey,
                                         size_t qkey_len,
                                         size_t qkey_char_count,
                                         const uint8_t *folded_query,
                                         size_t folded_query_len,
                                         int32_t folded_query_is_ascii);

// Fused single-call fast path for SemanticSearchService.lexicalMatchStrength:
// Eliminates redundant Swift->C crossings and double normalization of text/title.
// Returns:
//   -1 : any field fell outside the Tier 1/2 fast alphabet -> caller falls back
//  0..4: exact SemanticSearchService.lexicalMatchStrength score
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
                                         int32_t folded_query_is_ascii);

// Single-call raw-query entry point: folds raw_query inside C (skipping folding
// completely when raw_query == qkey) so callers avoid Swift-side temp allocations.
int32_t deck_lexical_match_strength_raw_neon(const uint8_t *text,
                                             size_t text_len,
                                             const uint8_t *title,
                                             size_t title_len,
                                             const uint8_t *app,
                                             size_t app_len,
                                             const uint8_t *qkey,
                                             size_t qkey_len,
                                             size_t qkey_char_count,
                                             int32_t qkey_is_ascii,
                                             const uint8_t *raw_query,
                                             size_t raw_query_len);

#ifdef __cplusplus
}
#endif

#endif // DECK_LEXICAL_ASCII_NEON_H
