/*
 * Derived from public domain source, written by (in alphabetical order):
 * - Daniel J. Bernstein
 * - Chitchanok Chuengsatiansup
 * - Tanja Lange
 * - Christine van Vredendaal
 */

#include "sntrup761.h"

static const unsigned char *random_next;
static long long random_left;

static void
draw_random (void *dst, long long length)
{
  if (length <= random_left)
    {
      memcpy (dst, random_next, length);
      random_next += length;
    }
  else
    memset (dst, 0, length);
  random_left -= length;
}

#include "libntruprime/simplex_libntruprime/kem_sntrup761_factored/kem.c"

int
sntrup761_keypair (unsigned char *pk, unsigned char *sk,
                   const unsigned char *random)
{
  random_next = random;
  random_left = SNTRUP761_KEYPAIR_RANDOM_SIZE;
  crypto_kem_keypair (pk, sk);
  return random_left == 0 ? 0 : -1;
}

void
sntrup761_enc (unsigned char *c, unsigned char *k, const unsigned char *pk,
               const unsigned char *random)
{
  random_next = random;
  random_left = SNTRUP761_ENC_RANDOM_SIZE;
  crypto_kem_enc (c, k, pk);
}

void
sntrup761_dec (unsigned char *k, const unsigned char *c, const unsigned char *sk)
{
  crypto_kem_dec (k, c, sk);
}
