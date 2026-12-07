#include <string.h>
#include "simplex_sntrup761.h"
#include "sha512.h"

static const uint8_t *random_next;
static long long random_left;

static void draw_random(void *x, size_t n) {
  if ((long long)n <= random_left) {
    memcpy(x, random_next, n);
    random_next += n;
  } else {
    memset(x, 0, n);
  }
  random_left -= (long long)n;
}

static void zero_bytes(void *x, size_t n) {
  volatile uint8_t *b = x;
  while (n-- > 0) *b++ = 0;
}

#define INCLUDES_H
#define crypto_api_h
#define USE_SNTRUP761X25519

typedef int16_t crypto_int16;
typedef int32_t crypto_int32;
typedef int64_t crypto_int64;
typedef uint32_t crypto_uint32;

#define crypto_kem_sntrup761_PUBLICKEYBYTES SNTRUP761_PUBLICKEY_SIZE
#define crypto_kem_sntrup761_CIPHERTEXTBYTES SNTRUP761_CIPHERTEXT_SIZE

#define randombytes draw_random
#define explicit_bzero zero_bytes

static volatile crypto_int16 crypto_int16_optblocker;
static volatile crypto_int32 crypto_int32_optblocker;
static volatile crypto_int64 crypto_int64_optblocker;

static int crypto_kem_sntrup761_keypair(unsigned char *pk, unsigned char *sk);
static int crypto_kem_sntrup761_enc(unsigned char *c, unsigned char *k, const unsigned char *pk);
static int crypto_kem_sntrup761_dec(unsigned char *k, const unsigned char *c, const unsigned char *sk);

#include "openssh-portable/sntrup761.c"

int simplex_sntrup761_keypair(uint8_t *pk, uint8_t *sk, const uint8_t *random) {
  random_next = random;
  random_left = SNTRUP761_KEYPAIR_RANDOM_SIZE;
  crypto_kem_sntrup761_keypair(pk, sk);
  return random_left == 0 ? 0 : -1;
}

int simplex_sntrup761_enc(uint8_t *c, uint8_t *k, const uint8_t *pk, const uint8_t *random) {
  random_next = random;
  random_left = SNTRUP761_ENC_RANDOM_SIZE;
  crypto_kem_sntrup761_enc(c, k, pk);
  return random_left == 0 ? 0 : -1;
}

void simplex_sntrup761_dec(uint8_t *k, const uint8_t *c, const uint8_t *sk) {
  crypto_kem_sntrup761_dec(k, c, sk);
}
