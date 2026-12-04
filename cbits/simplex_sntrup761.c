#include <string.h>
#include "simplex_sntrup761.h"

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

#include "sntrup761/sntrup761.c"

int simplex_sntrup761_keypair(uint8_t *pk, uint8_t *sk, const uint8_t *random) {
  random_next = random;
  random_left = SNTRUP761_KEYPAIR_RANDOM_SIZE;
  crypto_kem_sntrup761_keypair(pk, sk);
  return random_left == 0 ? 0 : -1;
}

void simplex_sntrup761_enc(uint8_t *c, uint8_t *k, const uint8_t *pk, const uint8_t *random) {
  random_next = random;
  random_left = SNTRUP761_ENC_RANDOM_SIZE;
  crypto_kem_sntrup761_enc(c, k, pk);
}

void simplex_sntrup761_dec(uint8_t *k, const uint8_t *c, const uint8_t *sk) {
  crypto_kem_sntrup761_dec(k, c, sk);
}
