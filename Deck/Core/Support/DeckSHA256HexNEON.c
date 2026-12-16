// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

#include "DeckSHA256HexNEON.h"

#if defined(__aarch64__) || defined(__ARM_NEON)
#include <arm_neon.h>

#define DECK_ALIGN64 __attribute__((aligned(64)))

static const uint8_t kHexDigits[16] = {
    '0', '1', '2', '3', '4', '5', '6', '7',
    '8', '9', 'a', 'b', 'c', 'd', 'e', 'f',
};

DECK_ALIGN64
void deck_sha256_hex_32_neon(const uint8_t digest[32], uint8_t out_hex[64]) {
    const uint8x16_t tbl = vld1q_u8(kHexDigits);
    const uint8x16_t mask_lo = vdupq_n_u8(0x0Fu);

    uint8x16_t v0 = vld1q_u8(digest);
    uint8x16_t v1 = vld1q_u8(digest + 16);

    uint8x16_t hi0 = vqtbl1q_u8(tbl, vshrq_n_u8(v0, 4));
    uint8x16_t lo0 = vqtbl1q_u8(tbl, vandq_u8(v0, mask_lo));
    uint8x16_t hi1 = vqtbl1q_u8(tbl, vshrq_n_u8(v1, 4));
    uint8x16_t lo1 = vqtbl1q_u8(tbl, vandq_u8(v1, mask_lo));

    vst1q_u8(out_hex, vzip1q_u8(hi0, lo0));
    vst1q_u8(out_hex + 16, vzip2q_u8(hi0, lo0));
    vst1q_u8(out_hex + 32, vzip1q_u8(hi1, lo1));
    vst1q_u8(out_hex + 48, vzip2q_u8(hi1, lo1));
}

DECK_ALIGN64
void deck_hex_encode_lower_neon(const uint8_t *src,
                                size_t len,
                                uint8_t *out_hex) {
    const uint8x16_t tbl = vld1q_u8(kHexDigits);
    const uint8x16_t mask_lo = vdupq_n_u8(0x0Fu);

    size_t i = 0;
    for (; i + 32 <= len; i += 32) {
        uint8x16_t v0 = vld1q_u8(src + i);
        uint8x16_t v1 = vld1q_u8(src + i + 16);

        uint8x16_t hi0 = vqtbl1q_u8(tbl, vshrq_n_u8(v0, 4));
        uint8x16_t lo0 = vqtbl1q_u8(tbl, vandq_u8(v0, mask_lo));
        uint8x16_t hi1 = vqtbl1q_u8(tbl, vshrq_n_u8(v1, 4));
        uint8x16_t lo1 = vqtbl1q_u8(tbl, vandq_u8(v1, mask_lo));

        uint8_t *dst = out_hex + (i << 1);
        vst1q_u8(dst, vzip1q_u8(hi0, lo0));
        vst1q_u8(dst + 16, vzip2q_u8(hi0, lo0));
        vst1q_u8(dst + 32, vzip1q_u8(hi1, lo1));
        vst1q_u8(dst + 48, vzip2q_u8(hi1, lo1));
    }

    if (i + 16 <= len) {
        uint8x16_t v = vld1q_u8(src + i);
        uint8x16_t hi = vqtbl1q_u8(tbl, vshrq_n_u8(v, 4));
        uint8x16_t lo = vqtbl1q_u8(tbl, vandq_u8(v, mask_lo));
        uint8_t *dst = out_hex + (i << 1);
        vst1q_u8(dst, vzip1q_u8(hi, lo));
        vst1q_u8(dst + 16, vzip2q_u8(hi, lo));
        i += 16;
    }

    for (; i < len; ++i) {
        uint8_t b = src[i];
        out_hex[i * 2] = kHexDigits[b >> 4];
        out_hex[i * 2 + 1] = kHexDigits[b & 0x0Fu];
    }
}
#endif
