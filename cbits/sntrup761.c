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

#define crypto_sort crypto_sort_int32
#include "libntruprime/crypto_sort/int32/portable4/sort.c"
#undef crypto_sort

#define crypto_sort crypto_sort_uint32
#include "libntruprime/crypto_sort/uint32/useint32/sort.c"
#undef crypto_sort

#include "crypto_verify_1039.h"
#define crypto_verify crypto_verify_1039
#define crypto_verify_BYTES crypto_verify_1039_BYTES
#include "libntruprime/crypto_verify/1039/ref/verify.c"
#undef crypto_verify
#undef crypto_verify_BYTES

#define crypto_decode crypto_decode_int16
#include "libntruprime/crypto_decode/int16/ref/decode.c"
#undef crypto_decode

#define crypto_decode crypto_decode_761xint16
#include "libntruprime/crypto_decode/761xint16/ref/decode.c"
#undef crypto_decode

#define crypto_decode crypto_decode_761xint32
#include "libntruprime/crypto_decode/761xint32/ref/decode.c"
#undef crypto_decode

#define crypto_decode crypto_decode_761x3
#include "libntruprime/crypto_decode/761x3/ref/decode.c"
#undef crypto_decode

#include "crypto_decode_761x1531.h"
#define crypto_decode crypto_decode_761x1531
#define crypto_decode_STRBYTES crypto_decode_761x1531_STRBYTES
#include "libntruprime/crypto_decode/761x1531/int16/decode.c"
#undef crypto_decode
#undef crypto_decode_STRBYTES

#include "crypto_decode_761x4591.h"
#define crypto_decode crypto_decode_761x4591
#define crypto_decode_STRBYTES crypto_decode_761x4591_STRBYTES
#define mullo mullo_761x4591
#define mulhi mulhi_761x4591
#include "libntruprime/crypto_decode/761x4591/int16/decode.c"
#undef crypto_decode
#undef crypto_decode_STRBYTES
#undef mullo
#undef mulhi

#define crypto_encode crypto_encode_int16
#include "libntruprime/crypto_encode/int16/ref/encode.c"
#undef crypto_encode

#define crypto_encode crypto_encode_761xint16
#include "libntruprime/crypto_encode/761xint16/ref/encode.c"
#undef crypto_encode

#define crypto_encode crypto_encode_761x3
#include "libntruprime/crypto_encode/761x3/ref/encode.c"
#undef crypto_encode

#define crypto_encode crypto_encode_761xfreeze3
#include "libntruprime/crypto_encode/761xfreeze3/ref/encode.c"
#undef crypto_encode

#define crypto_encode crypto_encode_761x1531
#include "libntruprime/crypto_encode/761x1531/portable/encode.c"
#undef crypto_encode

#define crypto_encode crypto_encode_761x1531round
#include "libntruprime/crypto_encode/761x1531round/ref/encode.c"
#undef crypto_encode

#define crypto_encode crypto_encode_761x4591
#include "libntruprime/crypto_encode/761x4591/portable/encode.c"
#undef crypto_encode

#undef params_H
#define crypto_core crypto_core_inv3sntrup761
#include "libntruprime/crypto_core/inv3sntrup761/bits64/recip.c"
#undef crypto_core

#undef params_H
#define crypto_core crypto_core_invsntrup761
#include "libntruprime/crypto_core/invsntrup761/portable/recip.c"
#undef crypto_core

#undef params_H
#define crypto_core crypto_core_mult3sntrup761
#define F3_freeze F3_freeze_mult3sntrup761
#include "libntruprime/crypto_core/mult3sntrup761/compact/mult.c"
#undef crypto_core
#undef F3_freeze

#undef params_H
#define crypto_core crypto_core_multsntrup761
#define Fq_freeze Fq_freeze_multsntrup761
#include "libntruprime/crypto_core/multsntrup761/compact/mult.c"
#undef crypto_core
#undef Fq_freeze

#define crypto_core crypto_core_scale3sntrup761
#include "libntruprime/crypto_core/scale3sntrup761/ref/core.c"
#undef crypto_core

#define crypto_core crypto_core_weightsntrup761
#include "libntruprime/crypto_core/weightsntrup761/ref/weight.c"
#undef crypto_core

#define crypto_core crypto_core_wforcesntrup761
#include "libntruprime/crypto_core/wforcesntrup761/simpler/wforce.c"
#undef crypto_core

#undef params_H
#include "libntruprime/crypto_kem/sntrup761/factored/kem.c"

#include "libntruprime/cryptoint/int8_optblocker.c"
#include "libntruprime/cryptoint/int16_optblocker.c"
#include "libntruprime/cryptoint/int32_optblocker.c"
#include "libntruprime/cryptoint/int64_optblocker.c"
#include "libntruprime/cryptoint/uint8_optblocker.c"
#include "libntruprime/cryptoint/uint16_optblocker.c"
#include "libntruprime/cryptoint/uint32_optblocker.c"
#include "libntruprime/cryptoint/uint64_optblocker.c"

int
sntrup761_keypair (unsigned char *pk, unsigned char *sk,
                   const unsigned char *random)
{
  random_next = random;
  random_left = SNTRUP761_KEYPAIR_RANDOM_SIZE;
  crypto_kem_keypair (pk, sk);
  return random_left == 0 ? 0 : -1;
}

int
sntrup761_enc (unsigned char *c, unsigned char *k, const unsigned char *pk,
               const unsigned char *random)
{
  random_next = random;
  random_left = SNTRUP761_ENC_RANDOM_SIZE;
  crypto_kem_enc (c, k, pk);
  return random_left == 0 ? 0 : -1;
}

void
sntrup761_dec (unsigned char *k, const unsigned char *c, const unsigned char *sk)
{
  crypto_kem_dec (k, c, sk);
}
