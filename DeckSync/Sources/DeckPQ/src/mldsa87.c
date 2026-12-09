// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// ML-DSA-87 from mldsa-native, as one portable C file without its assembly.

#define MLD_CONFIG_PARAMETER_SET 87
#define MLD_CONFIG_NAMESPACE_PREFIX deckpq_upstream_mldsa87
#define MLD_CONFIG_NO_RANDOMIZED_API
#define MLD_CONFIG_INTERNAL_API_QUALIFIER static
#define MLD_CONFIG_EXTERNAL_API_QUALIFIER static

#pragma clang diagnostic ignored "-Wunused-function"

#include "../upstream/mldsa-native/mldsa/mldsa_native.c"
#include "../upstream/mldsa-native/mldsa/mldsa_native.h"

#include "DeckPQ.h"

#include <string.h>

_Static_assert(MLDSA_PUBLICKEYBYTES(87) == DECKPQ_MLDSA87_PUBLIC_KEY, "public key");
_Static_assert(MLDSA_SECRETKEYBYTES(87) == DECKPQ_MLDSA87_SECRET_KEY, "secret key");
_Static_assert(MLDSA_BYTES(87) == DECKPQ_MLDSA87_SIGNATURE, "signature");

int deckpq_mldsa87_keypair(uint8_t *public_key, uint8_t *secret_key, const uint8_t *coins) {
    return deckpq_upstream_mldsa87_keypair_internal(public_key, secret_key, coins);
}

int deckpq_mldsa87_sign(uint8_t *signature, const uint8_t *message, size_t message_length, const uint8_t *context, size_t context_length,
                        const uint8_t *secret_key, const uint8_t *coins) {
    // FIPS 204, algorithm 2: a message without a hash, and the context.
    uint8_t prefix[2 + 255];
    if (context_length > 255) return -1;
    prefix[0] = 0;
    prefix[1] = (uint8_t)context_length;
    if (context_length > 0) memcpy(prefix + 2, context, context_length);
    return deckpq_upstream_mldsa87_signature_internal(signature, message, message_length, prefix, 2 + context_length, coins, secret_key, 0);
}

int deckpq_mldsa87_verify(const uint8_t *signature, size_t signature_length, const uint8_t *message, size_t message_length, const uint8_t *context,
                          size_t context_length, const uint8_t *public_key) {
    if (signature_length != DECKPQ_MLDSA87_SIGNATURE) return -1;
    return deckpq_upstream_mldsa87_verify(signature, message, message_length, context, context_length, public_key);
}
