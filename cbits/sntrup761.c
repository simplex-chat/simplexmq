/*
 * Derived from public domain source, written by (in alphabetical order):
 * - Daniel J. Bernstein
 * - Chitchanok Chuengsatiansup
 * - Tanja Lange
 * - Christine van Vredendaal
 */

#include "sntrup761.h"

#include <stdlib.h>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#else
#include <pthread.h>
#endif

struct random_buffer
{
  const unsigned char *next;
  long long left;
};

#ifdef _WIN32
static INIT_ONCE random_key_once = INIT_ONCE_STATIC_INIT;
static DWORD random_key;

static BOOL CALLBACK
create_random_key (PINIT_ONCE once, PVOID parameter, PVOID *context)
{
  random_key = TlsAlloc ();
  return random_key != TLS_OUT_OF_INDEXES;
}

static void
set_random_buffer (struct random_buffer *buffer)
{
  if (!InitOnceExecuteOnce (&random_key_once, create_random_key, NULL, NULL)
      || !TlsSetValue (random_key, buffer))
    abort ();
}

static struct random_buffer *
get_random_buffer (void)
{
  return TlsGetValue (random_key);
}
#else
static pthread_once_t random_key_once = PTHREAD_ONCE_INIT;
static pthread_key_t random_key;
static int random_key_created;

static void
create_random_key (void)
{
  random_key_created = pthread_key_create (&random_key, NULL) == 0;
}

static void
set_random_buffer (struct random_buffer *buffer)
{
  if (pthread_once (&random_key_once, create_random_key) != 0 || !random_key_created
      || pthread_setspecific (random_key, buffer) != 0)
    abort ();
}

static struct random_buffer *
get_random_buffer (void)
{
  return pthread_getspecific (random_key);
}
#endif

static void
draw_random (void *dst, long long length)
{
  struct random_buffer *buffer = get_random_buffer ();
  if (!buffer)
    abort ();
  if (length <= buffer->left)
    {
      memcpy (dst, buffer->next, length);
      buffer->next += length;
    }
  else
    memset (dst, 0, length);
  buffer->left -= length;
}

#include "libntruprime/simplex_libntruprime/kem_sntrup761_factored/kem.c"

int
sntrup761_keypair (unsigned char *pk, unsigned char *sk,
                   const unsigned char *random)
{
  struct random_buffer buffer = { random, SNTRUP761_KEYPAIR_RANDOM_SIZE };
  set_random_buffer (&buffer);
  crypto_kem_keypair (pk, sk);
  set_random_buffer (NULL);
  return buffer.left == 0 ? 0 : -1;
}

void
sntrup761_enc (unsigned char *c, unsigned char *k, const unsigned char *pk,
               const unsigned char *random)
{
  struct random_buffer buffer = { random, SNTRUP761_ENC_RANDOM_SIZE };
  set_random_buffer (&buffer);
  crypto_kem_enc (c, k, pk);
  set_random_buffer (NULL);
}

void
sntrup761_dec (unsigned char *k, const unsigned char *c, const unsigned char *sk)
{
  crypto_kem_dec (k, c, sk);
}
