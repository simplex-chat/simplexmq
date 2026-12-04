#include <stdint.h>
#include "../sha512.h"

typedef int16_t crypto_int16;
typedef int32_t crypto_int32;
typedef int64_t crypto_int64;
typedef uint32_t crypto_uint32;

#define crypto_kem_sntrup761_PUBLICKEYBYTES 1158
#define crypto_kem_sntrup761_CIPHERTEXTBYTES 1039

#define randombytes draw_random
#define explicit_bzero zero_bytes

static volatile crypto_int16 crypto_int16_optblocker;
static volatile crypto_int32 crypto_int32_optblocker;
static volatile crypto_int64 crypto_int64_optblocker;

static int crypto_kem_sntrup761_keypair(unsigned char *pk, unsigned char *sk);
static int crypto_kem_sntrup761_enc(unsigned char *c, unsigned char *k, const unsigned char *pk);
static int crypto_kem_sntrup761_dec(unsigned char *k, const unsigned char *c, const unsigned char *sk);
