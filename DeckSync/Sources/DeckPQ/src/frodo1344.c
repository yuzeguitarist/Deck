// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

// FrodoKEM-1344-AES from the library of its authors, as one file. The matrix comes from AES of
// CommonCrypto, which uses the instructions of the processor.

#include <CommonCrypto/CommonCrypto.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "DeckPQ.h"

#define NIX
#define _FAST_GENERIC_
#define _AES128_FOR_A_
#if defined(__aarch64__) || defined(__arm__)
#define _ARM_
#elif !defined(_AMD64_)
#define _AMD64_
#endif

#define AES128_ECB_enc_sch deckpq_upstream_AES128_ECB_enc_sch
#define AES128_free_schedule deckpq_upstream_AES128_free_schedule
#define AES128_load_schedule deckpq_upstream_AES128_load_schedule
#define CDF_TABLE deckpq_upstream_CDF_TABLE
#define CDF_TABLE_LEN deckpq_upstream_CDF_TABLE_LEN
#define clear_bytes deckpq_upstream_clear_bytes
#define crypto_kem_dec_Frodo1344 deckpq_upstream_crypto_kem_dec_Frodo1344
#define crypto_kem_enc_Frodo1344 deckpq_upstream_crypto_kem_enc_Frodo1344
#define crypto_kem_keypair_Frodo1344 deckpq_upstream_crypto_kem_keypair_Frodo1344
#define cshake128_simple deckpq_upstream_cshake128_simple
#define cshake128_simple_absorb deckpq_upstream_cshake128_simple_absorb
#define cshake128_simple_squeezeblocks deckpq_upstream_cshake128_simple_squeezeblocks
#define cshake256_simple deckpq_upstream_cshake256_simple
#define cshake256_simple_absorb deckpq_upstream_cshake256_simple_absorb
#define cshake256_simple_squeezeblocks deckpq_upstream_cshake256_simple_squeezeblocks
#define ct_select deckpq_upstream_ct_select
#define ct_verify deckpq_upstream_ct_verify
#define frodo_add deckpq_upstream_frodo_add
#define frodo_key_decode deckpq_upstream_frodo_key_decode
#define frodo_key_encode deckpq_upstream_frodo_key_encode
#define frodo_mul_add_as_plus_e deckpq_upstream_frodo_mul_add_as_plus_e
#define frodo_mul_add_sa_plus_e deckpq_upstream_frodo_mul_add_sa_plus_e
#define frodo_mul_add_sb_plus_e deckpq_upstream_frodo_mul_add_sb_plus_e
#define frodo_mul_bs deckpq_upstream_frodo_mul_bs
#define frodo_pack deckpq_upstream_frodo_pack
#define frodo_sample_n deckpq_upstream_frodo_sample_n
#define frodo_sub deckpq_upstream_frodo_sub
#define frodo_unpack deckpq_upstream_frodo_unpack
#define randombytes deckpq_upstream_randombytes
#define sha3_256 deckpq_upstream_sha3_256
#define sha3_512 deckpq_upstream_sha3_512
#define shake128 deckpq_upstream_shake128
#define shake128_absorb deckpq_upstream_shake128_absorb
#define shake128_squeezeblocks deckpq_upstream_shake128_squeezeblocks
#define shake256 deckpq_upstream_shake256
#define shake256_absorb deckpq_upstream_shake256_absorb
#define shake256_squeezeblocks deckpq_upstream_shake256_squeezeblocks
#define KeccakF1600_StatePermute deckpq_upstream_KeccakF1600_StatePermute

// The library reads pairs of 16-bit numbers as one of 32 bits. The compiler may otherwise expect that
// nobody does that.
typedef uint32_t __attribute__((may_alias)) deckpq_aliasing_uint32_t;
#define uint32_t deckpq_aliasing_uint32_t

#pragma clang diagnostic ignored "-Wunused-function"
#pragma clang diagnostic ignored "-Wunused-variable"
#pragma clang diagnostic ignored "-Wsign-compare"

#include "../upstream/PQCrypto-LWEKE/FrodoKEM/src/frodo1344.c"
#include "../upstream/PQCrypto-LWEKE/FrodoKEM/src/util.c"
#include "../upstream/PQCrypto-LWEKE/common/sha3/fips202.c"

#undef uint32_t

_Static_assert(CRYPTO_PUBLICKEYBYTES == DECKPQ_FRODO1344_PUBLIC_KEY, "public key");
_Static_assert(CRYPTO_SECRETKEYBYTES == DECKPQ_FRODO1344_SECRET_KEY, "secret key");
_Static_assert(CRYPTO_CIPHERTEXTBYTES == DECKPQ_FRODO1344_CIPHERTEXT, "ciphertext");
_Static_assert(CRYPTO_BYTES == DECKPQ_FRODO1344_SHARED, "shared secret");

// The functions of the library do not say when AES fails, and take their random numbers themselves.
static _Thread_local int has_failed;
static _Thread_local const uint8_t *coins_left;
static _Thread_local unsigned long long coins_count;

int randombytes(unsigned char *target, unsigned long long count) {
    if (count > coins_count) return 1;
    memcpy(target, coins_left, (size_t)count);
    coins_left += count;
    coins_count -= count;
    return 0;
}

// A schedule of the library has room for 176 bytes. Here it holds the reference to a cryptor.
void AES128_load_schedule(const uint8_t *key, uint8_t *schedule) {
    CCCryptorRef cryptor = NULL;
    if (CCCryptorCreateWithMode(kCCEncrypt, kCCModeECB, kCCAlgorithmAES, ccNoPadding, NULL, key, kCCKeySizeAES128, NULL, 0, 0, 0, &cryptor) != kCCSuccess) {
        cryptor = NULL;
        has_failed = 1;
    }
    memcpy(schedule, &cryptor, sizeof cryptor);
}

void AES128_ECB_enc_sch(const uint8_t *plaintext, const size_t length, const uint8_t *schedule, uint8_t *ciphertext) {
    CCCryptorRef cryptor;
    memcpy(&cryptor, schedule, sizeof cryptor);
    size_t moved = 0;
    if (cryptor == NULL || CCCryptorUpdate(cryptor, plaintext, length, ciphertext, length, &moved) != kCCSuccess || moved != length) has_failed = 1;
}

void AES128_free_schedule(uint8_t *schedule) {
    CCCryptorRef cryptor;
    memcpy(&cryptor, schedule, sizeof cryptor);
    if (cryptor != NULL) CCCryptorRelease(cryptor);
}

static int finish(int status) {
    coins_left = NULL;
    coins_count = 0;
    return status != 0 || has_failed ? -1 : 0;
}

int deckpq_frodo1344_keypair(uint8_t *public_key, uint8_t *secret_key, const uint8_t *coins) {
    has_failed = 0;
    coins_left = coins;
    coins_count = DECKPQ_FRODO1344_KEYPAIR_COINS;
    return finish(crypto_kem_keypair_Frodo1344(public_key, secret_key));
}

int deckpq_frodo1344_encapsulate(uint8_t *ciphertext, uint8_t *shared, const uint8_t *public_key, const uint8_t *coins) {
    has_failed = 0;
    coins_left = coins;
    coins_count = DECKPQ_FRODO1344_ENCAPSULATE_COINS;
    return finish(crypto_kem_enc_Frodo1344(ciphertext, shared, public_key));
}

int deckpq_frodo1344_decapsulate(uint8_t *shared, const uint8_t *ciphertext, const uint8_t *secret_key) {
    has_failed = 0;
    return finish(crypto_kem_dec_Frodo1344(shared, ciphertext, secret_key));
}
