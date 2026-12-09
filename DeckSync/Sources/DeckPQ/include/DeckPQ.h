// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// The algorithms that CryptoKit does not have on every system that Deck supports. They come from
// the projects in `upstream/`, unchanged. This header is the only way to them.
//
// No function makes random numbers itself. `coins` has to come from SecRandomCopyBytes, except in
// the tests with known answers. All functions return 0 when they succeed.

#ifndef DECKPQ_H
#define DECKPQ_H

#include <stddef.h>
#include <stdint.h>

#define DECKPQ_MLKEM1024_PUBLIC_KEY 1568
#define DECKPQ_MLKEM1024_SECRET_KEY 3168
#define DECKPQ_MLKEM1024_CIPHERTEXT 1568
#define DECKPQ_MLKEM1024_SHARED 32
#define DECKPQ_MLKEM1024_KEYPAIR_COINS 64
#define DECKPQ_MLKEM1024_ENCAPSULATE_COINS 32

int deckpq_mlkem1024_keypair(uint8_t *public_key, uint8_t *secret_key, const uint8_t *coins);
int deckpq_mlkem1024_encapsulate(uint8_t *ciphertext, uint8_t *shared, const uint8_t *public_key, const uint8_t *coins);
int deckpq_mlkem1024_decapsulate(uint8_t *shared, const uint8_t *ciphertext, const uint8_t *secret_key);

#define DECKPQ_FRODO1344_PUBLIC_KEY 21520
#define DECKPQ_FRODO1344_SECRET_KEY 43088
#define DECKPQ_FRODO1344_CIPHERTEXT 21696
#define DECKPQ_FRODO1344_SHARED 32
#define DECKPQ_FRODO1344_KEYPAIR_COINS 112
#define DECKPQ_FRODO1344_ENCAPSULATE_COINS 96

// FrodoKEM-1344-AES, the standard version with a salt in every ciphertext.
int deckpq_frodo1344_keypair(uint8_t *public_key, uint8_t *secret_key, const uint8_t *coins);
int deckpq_frodo1344_encapsulate(uint8_t *ciphertext, uint8_t *shared, const uint8_t *public_key, const uint8_t *coins);
int deckpq_frodo1344_decapsulate(uint8_t *shared, const uint8_t *ciphertext, const uint8_t *secret_key);

#define DECKPQ_MLDSA87_PUBLIC_KEY 2592
#define DECKPQ_MLDSA87_SECRET_KEY 4896
#define DECKPQ_MLDSA87_SIGNATURE 4627
#define DECKPQ_MLDSA87_KEYPAIR_COINS 32
#define DECKPQ_MLDSA87_SIGN_COINS 32

int deckpq_mldsa87_keypair(uint8_t *public_key, uint8_t *secret_key, const uint8_t *coins);
int deckpq_mldsa87_sign(uint8_t *signature, const uint8_t *message, size_t message_length, const uint8_t *context, size_t context_length,
                        const uint8_t *secret_key, const uint8_t *coins);
int deckpq_mldsa87_verify(const uint8_t *signature, size_t signature_length, const uint8_t *message, size_t message_length, const uint8_t *context,
                          size_t context_length, const uint8_t *public_key);

#define DECKPQ_SLHDSA256F_PUBLIC_KEY 64
#define DECKPQ_SLHDSA256F_SECRET_KEY 128
#define DECKPQ_SLHDSA256F_SIGNATURE 49856
#define DECKPQ_SLHDSA256F_KEYPAIR_COINS 96
#define DECKPQ_SLHDSA256F_SIGN_COINS 32

// SLH-DSA-SHA2-256f.
int deckpq_slhdsa256f_keypair(uint8_t *public_key, uint8_t *secret_key, const uint8_t *coins);
int deckpq_slhdsa256f_sign(uint8_t *signature, const uint8_t *message, size_t message_length, const uint8_t *context, size_t context_length,
                           const uint8_t *secret_key, const uint8_t *coins);
int deckpq_slhdsa256f_verify(const uint8_t *signature, size_t signature_length, const uint8_t *message, size_t message_length, const uint8_t *context,
                             size_t context_length, const uint8_t *public_key);

// Overwrites secrets. The compiler does not leave it out.
void deckpq_clear(void *bytes, size_t length);

#endif
