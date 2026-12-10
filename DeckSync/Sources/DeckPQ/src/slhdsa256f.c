// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// SLH-DSA-SHA2-256f from slhdsa-c, as one file. Its functions get names of their own, because another
// library in the app may have some with the same ones.

#define sha2_224 deckpq_upstream_sha2_224
#define sha2_224_init deckpq_upstream_sha2_224_init
#define sha2_256 deckpq_upstream_sha2_256
#define sha2_256_compress deckpq_upstream_sha2_256_compress
#define sha2_256_copy deckpq_upstream_sha2_256_copy
#define sha2_256_final_len deckpq_upstream_sha2_256_final_len
#define sha2_256_final_pad deckpq_upstream_sha2_256_final_pad
#define sha2_256_init deckpq_upstream_sha2_256_init
#define sha2_256_update deckpq_upstream_sha2_256_update
#define sha2_384 deckpq_upstream_sha2_384
#define sha2_384_init deckpq_upstream_sha2_384_init
#define sha2_512 deckpq_upstream_sha2_512
#define sha2_512_224 deckpq_upstream_sha2_512_224
#define sha2_512_224_init deckpq_upstream_sha2_512_224_init
#define sha2_512_256 deckpq_upstream_sha2_512_256
#define sha2_512_256_init deckpq_upstream_sha2_512_256_init
#define sha2_512_compress deckpq_upstream_sha2_512_compress
#define sha2_512_copy deckpq_upstream_sha2_512_copy
#define sha2_512_final_len deckpq_upstream_sha2_512_final_len
#define sha2_512_final_pad deckpq_upstream_sha2_512_final_pad
#define sha2_512_init deckpq_upstream_sha2_512_init
#define sha2_512_update deckpq_upstream_sha2_512_update
#define slh_alg_id deckpq_upstream_slh_alg_id
#define slh_dsa_sha2_128f deckpq_upstream_slh_dsa_sha2_128f
#define slh_dsa_sha2_128s deckpq_upstream_slh_dsa_sha2_128s
#define slh_dsa_sha2_192f deckpq_upstream_slh_dsa_sha2_192f
#define slh_dsa_sha2_192s deckpq_upstream_slh_dsa_sha2_192s
#define slh_dsa_sha2_256f deckpq_upstream_slh_dsa_sha2_256f
#define slh_dsa_sha2_256s deckpq_upstream_slh_dsa_sha2_256s
#define slh_keygen deckpq_upstream_slh_keygen
#define slh_keygen_internal deckpq_upstream_slh_keygen_internal
#define slh_pk_sz deckpq_upstream_slh_pk_sz
#define slh_sig_sz deckpq_upstream_slh_sig_sz
#define slh_sign deckpq_upstream_slh_sign
#define slh_sign_internal deckpq_upstream_slh_sign_internal
#define slh_sk_sz deckpq_upstream_slh_sk_sz
#define slh_verify deckpq_upstream_slh_verify
#define slh_verify_internal deckpq_upstream_slh_verify_internal

#pragma clang diagnostic ignored "-Wshorten-64-to-32"

#include "../upstream/slhdsa-c/sha2_256.c"
#include "../upstream/slhdsa-c/sha2_512.c"
#include "../upstream/slhdsa-c/slh_sha2.c"
#include "../upstream/slhdsa-c/slh_dsa.c"

#include "DeckPQ.h"

int deckpq_slhdsa256f_keypair(uint8_t *public_key, uint8_t *secret_key, const uint8_t *coins) {
    return slh_keygen_internal(secret_key, public_key, coins, coins + 32, coins + 64, &slh_dsa_sha2_256f);
}

int deckpq_slhdsa256f_sign(uint8_t *signature, const uint8_t *message, size_t message_length, const uint8_t *context, size_t context_length,
                           const uint8_t *secret_key, const uint8_t *coins) {
    size_t length = slh_sign(signature, message, message_length, context, context_length, secret_key, coins, &slh_dsa_sha2_256f);
    return length == DECKPQ_SLHDSA256F_SIGNATURE ? 0 : -1;
}

int deckpq_slhdsa256f_verify(const uint8_t *signature, size_t signature_length, const uint8_t *message, size_t message_length, const uint8_t *context,
                             size_t context_length, const uint8_t *public_key) {
    return slh_verify(message, message_length, signature, signature_length, context, context_length, public_key, &slh_dsa_sha2_256f) == 1 ? 0 : -1;
}

void deckpq_clear(void *bytes, size_t length) { slh_zeroize(bytes, length); }
