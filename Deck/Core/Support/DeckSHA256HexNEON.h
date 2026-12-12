// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#ifndef DECK_SHA256_HEX_NEON_H
#define DECK_SHA256_HEX_NEON_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Encodes a 32-byte SHA-256 digest into 64 lowercase ASCII hex bytes
// ("0123456789abcdef") using ARM64 NEON vqtbl1q_u8 + vzip1q_u8/vzip2q_u8.
// Zero branches, zero loops, zero heap allocations (~18 ARM64 instructions).
// Caller provides a 64-byte destination buffer (e.g. String(unsafeUninitializedCapacity: 64)).
void deck_sha256_hex_32_neon(const uint8_t digest[32], uint8_t out_hex[64]);

// General lowercase ASCII hex encoder for arbitrary byte buffers:
// writes exactly (2 * len) bytes to out_hex.
void deck_hex_encode_lower_neon(const uint8_t *src,
                                size_t len,
                                uint8_t *out_hex);

#ifdef __cplusplus
}
#endif

#endif // DECK_SHA256_HEX_NEON_H
