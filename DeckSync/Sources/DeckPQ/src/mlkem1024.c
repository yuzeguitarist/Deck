// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// ML-KEM-1024 from mlkem-native, as one portable C file without its assembly.

#define MLK_CONFIG_PARAMETER_SET 1024
#define MLK_CONFIG_NAMESPACE_PREFIX deckpq_upstream_mlkem1024
#define MLK_CONFIG_NO_RANDOMIZED_API
#define MLK_CONFIG_INTERNAL_API_QUALIFIER static
#define MLK_CONFIG_EXTERNAL_API_QUALIFIER static

#pragma clang diagnostic ignored "-Wunused-function"

#include "../upstream/mlkem-native/mlkem/mlkem_native.c"
#include "../upstream/mlkem-native/mlkem/mlkem_native.h"

#include "DeckPQ.h"

_Static_assert(MLKEM_PUBLICKEYBYTES(1024) == DECKPQ_MLKEM1024_PUBLIC_KEY, "public key");
_Static_assert(MLKEM_SECRETKEYBYTES(1024) == DECKPQ_MLKEM1024_SECRET_KEY, "secret key");
_Static_assert(MLKEM_CIPHERTEXTBYTES(1024) == DECKPQ_MLKEM1024_CIPHERTEXT, "ciphertext");

int deckpq_mlkem1024_keypair(uint8_t *public_key, uint8_t *secret_key, const uint8_t *coins) {
    return deckpq_upstream_mlkem1024_keypair_derand(public_key, secret_key, coins);
}

int deckpq_mlkem1024_encapsulate(uint8_t *ciphertext, uint8_t *shared, const uint8_t *public_key, const uint8_t *coins) {
    return deckpq_upstream_mlkem1024_enc_derand(ciphertext, shared, public_key, coins);
}

int deckpq_mlkem1024_decapsulate(uint8_t *shared, const uint8_t *ciphertext, const uint8_t *secret_key) {
    return deckpq_upstream_mlkem1024_dec(shared, ciphertext, secret_key);
}
