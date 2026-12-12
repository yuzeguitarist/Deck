// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#ifndef DECK_EXACT_ASCII_NEON_H
#define DECK_EXACT_ASCII_NEON_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Return codes for deck_exact_ascii_contains* functions:
//   -1 : non-byte-search character encountered (or empty query); caller must
//        fall back to Foundation's locale/grapheme-aware comparison.
//    0 : all bytes are valid byte-search ASCII and query was NOT found.
//    1 : all bytes are valid byte-search ASCII and query WAS found.
//
// Valid byte-search ASCII matches FuseSearch.isByteSearchCharacter:
//   (0x20 <= b <= 0x7E) || b == 0x09 || b == 0x0A
// (Notably excludes 0x0D '\r' because CRLF is a single grapheme, all other
// C0 controls, 0x7F DEL, and all UTF-8 bytes >= 0x80.)

// Validates that every byte in buf[0..len-1] is a byte-search ASCII character.
// Returns 1 if all bytes are valid, 0 if any byte is invalid.
int32_t deck_validate_byte_search_ascii_neon(const uint8_t *buf, size_t len);

// Validates and lowercases query[0..query_len-1] into out_lower[0..query_len-1].
// Returns:
//   -1 : query_len == 0, out_cap < query_len, or any byte is invalid.
//  >=1 : number of bytes written (= query_len).
int64_t deck_exact_ascii_prepare_needle_neon(const uint8_t *query,
                                             size_t query_len,
                                             uint8_t *out_lower,
                                             size_t out_cap);

// Searches hay[0..hay_len-1] for a pre-validated, pre-lowercased needle.
// Guarantees full validation of hay (including bytes after a match!) so
// trailing combining marks or CR/non-ASCII bytes still return -1.
// Precondition: needle_len > 0 and needle_lower contains only lowered valid
// byte-search ASCII bytes (no 'A'..'Z').
int32_t deck_exact_ascii_contains_prepared_neon(const uint8_t *hay,
                                                size_t hay_len,
                                                const uint8_t *needle_lower,
                                                size_t needle_len);

// One-shot entry point matching SearchService.asciiCaseInsensitiveContains:
// validates & lowers query on the stack (<=256B, heap fallback for longer),
// then scans and validates hay.
int32_t deck_exact_ascii_contains_neon(const uint8_t *hay,
                                       size_t hay_len,
                                       const uint8_t *query,
                                       size_t query_len);

#ifdef __cplusplus
}
#endif

#endif // DECK_EXACT_ASCII_NEON_H
