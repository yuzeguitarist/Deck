// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#ifndef DECK_FUSE_SEARCH_NEON_H
#define DECK_FUSE_SEARCH_NEON_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Counts UTF-8 Unicode scalar lead bytes ((byte & 0xC0) != 0x80) in buf[0..len-1]
// using 4x16B (64B) unrolled ARM64 NEON signed comparison vcgeq_s8(v, -64) +
// 60-iteration uint8x16_t batched accumulation + vaddlvq_u8.
size_t deck_utf8_scalar_count_neon(const uint8_t *buf, size_t len);

// Classifies UTF-8 text matching FuseSearch.classifySimpleText bit-for-bit:
//   returns 2 : isSimple = true,  isASCII = true  (*out_scalar_count = len)
//   returns 1 : isSimple = true,  isASCII = false (*out_scalar_count = scalars)
//   returns 0 : isSimple = false, isASCII = false (*out_scalar_count = 0)
// Accelerates ALL byte-search ASCII (0x20..0x7E, 0x09 '\t', 0x0A '\n') in 64B
// unrolled NEON without dropping to scalar on tabs/newlines.
int32_t deck_fuse_classify_simple_neon(const uint8_t *buf,
                                       size_t len,
                                       size_t *out_scalar_count);

// Finds first occurrence of target byte in buf[0..len-1] using 4x16B NEON.
// Returns byte index >= 0 if found, or -1 if not found.
int64_t deck_fuse_find_byte_neon(const uint8_t *buf, size_t len, uint8_t target);

// Finds first occurrence of exact needle[0..needle_len-1] in hay[0..hay_len-1]
// using 4x16B NEON 2-byte anchor scan. Returns start byte index >= 0, or -1.
int64_t deck_fuse_find_exact_neon(const uint8_t *hay,
                                  size_t hay_len,
                                  const uint8_t *needle,
                                  size_t needle_len);

// Pure-ASCII NEON lowercasing for FuseSearch.prepareLowercasedText:
// Copies src[0..len-1] to dst[0..len-1] with 'A'..'Z' -> 'a'..'z' in 64B NEON.
// Returns 1 if all bytes were < 0x80 (pure ASCII, dst is complete), or 0 if
// any byte >= 0x80 was seen (caller falls back to String.lowercased()).
int32_t deck_ascii_lowercase_neon(const uint8_t *src,
                                  size_t len,
                                  uint8_t *dst);

// Fused ASCII byte-level fuzzy subsequence matcher matching FuseSearch's
// fuzzyMatchBytes / fuzzyMatch score and range semantics bit-for-bit, using
// NEON byte scanning + Lean-4-proved tight maxLastIdx pruning (with conservative
// +1 margin and exact IEEE-754 double threshold check at the end so boundary
// equality like (n=20, m=2, first=3, last=19, score==0.6) is never dropped).
// Returns:
//   1 : matched with score <= threshold; writes *out_score and (if
//       include_ranges != 0 and out_indices != NULL) matched byte indices[0..pat_len-1]
//   0 : no match or score > threshold
int32_t deck_fuse_fuzzy_match_bytes_neon(const uint8_t *hay,
                                         size_t hay_len,
                                         const uint8_t *pat,
                                         size_t pat_len,
                                         double threshold,
                                         int32_t include_ranges,
                                         int32_t *out_indices,
                                         double *out_score);

// Fused single-pass classify + ASCII exact/fuzzy search for FuseSearch.searchLowercased:
// Scans hay ONCE in 64B NEON to validate byte-search ASCII while finding pat[0].
// Return codes:
//   0 : hay is NOT simple UTF-8 (caller runs grapheme-aware searchCharacters)
//   1 : hay is simple non-ASCII UTF-8 (*out_scalar_count set; caller runs searchSimpleText)
//   3 : hay is pure ASCII simple text, and pattern did NOT match
//   4 : hay is pure ASCII simple text, exact match at *out_exact_start (score = 0.0)
//   5 : hay is pure ASCII simple text, fuzzy match (*out_score and optional out_indices set)
int32_t deck_fuse_search_ascii_or_classify_neon(const uint8_t *hay,
                                                size_t hay_len,
                                                const uint8_t *pat,
                                                size_t pat_len,
                                                double threshold,
                                                int32_t include_ranges,
                                                int32_t *out_indices,
                                                double *out_score,
                                                size_t *out_scalar_count,
                                                int64_t *out_exact_start);

// Compact output struct keeping deck_fuse_search_ascii_ranges_neon within
// ARM64's 8-register ABI (x0..x5 + d0, zero stack argument spills).
typedef struct DeckFuseMatchOutput {
    double score;
    size_t scalar_count;
    int64_t exact_start;
    size_t range_count;
} DeckFuseMatchOutput;

// Fused single-pass classify + ASCII exact/fuzzy search emitting pre-merged
// half-open [start, end) range pairs in out_range_pairs[2*r .. 2*r+1] and
// writing score/range_count/scalar_count/exact_start into *out.
int32_t deck_fuse_search_ascii_ranges_neon(const uint8_t *hay,
                                           size_t hay_len,
                                           const uint8_t *pat,
                                           size_t pat_len,
                                           double threshold,
                                           int32_t *out_range_pairs,
                                           DeckFuseMatchOutput *out);

// Direct zero-copy case-insensitive score-only ASCII matcher on RAW (un-lowercased)
// UTF-8 bytes, eliminating prepareLowercasedText copies and range allocations.
// Precondition: pat_lower[0..pat_len-1] is pre-lowercased valid byte-search ASCII
// (0x20..0x7E | 0x09 | 0x0A, no 'A'..'Z') with pat_len > 0.
// Return values:
//  -2.0 : hay contains any non-byte-search byte -> caller falls back to Unicode path
//  -1.0 : hay is pure byte-search ASCII and did NOT match within threshold
// >=0.0 : hay is pure byte-search ASCII and matched with exact IEEE-754 double score
//         (0.0 indicates an exact case-insensitive substring match)
double deck_fuse_score_ci_ascii_neon(const uint8_t *hay,
                                     size_t hay_len,
                                     const uint8_t *pat_lower,
                                     size_t pat_len,
                                     double threshold);

#ifdef __cplusplus
}
#endif

#endif // DECK_FUSE_SEARCH_NEON_H
