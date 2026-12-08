#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "simplex_sntrup761.h"
#include "sha256.h"
#include "shake256.h"

#define CASES 100
#define FULL_CASES 3
#define ARBITRARY_OFFSET (SNTRUP761_KEYPAIR_RANDOM_SIZE + 3 * SNTRUP761_ENC_RANDOM_SIZE)
#define CASE_BYTES (ARBITRARY_OFFSET + SNTRUP761_PUBLICKEY_SIZE + SNTRUP761_CIPHERTEXT_SIZE)

typedef struct {
  const char *name;
  const uint8_t *bytes;
  size_t size;
} value;

typedef struct {
  char *text;
  size_t size;
} buffer;

static void fail(int n, const char *message) {
  fprintf(stderr, "case %d: %s\n", n, message);
  exit(1);
}

static void append(buffer *b, const char *s, size_t n) {
  b->text = realloc(b->text, b->size + n);
  if (b->text == NULL) {
    perror("realloc");
    exit(1);
  }
  memcpy(b->text + b->size, s, n);
  b->size += n;
}

static void append_hex(buffer *b, const uint8_t *bytes, size_t size) {
  static const char digits[] = "0123456789ABCDEF";
  for (size_t i = 0; i < size; i++) {
    char h[2] = {digits[bytes[i] >> 4], digits[bytes[i] & 15]};
    append(b, h, 2);
  }
}

static void append_entry(buffer *b, int n, const value *values, size_t count, int hashed) {
  char line[32];
  append(b, line, (size_t)snprintf(line, sizeof line, "count = %d\n", n));
  for (size_t i = 0; i < count; i++) {
    append(b, values[i].name, strlen(values[i].name));
    append(b, " = ", 3);
    if (hashed) {
      uint8_t digest[32];
      sha256_t sha;
      sha256_init(&sha);
      sha256_update(&sha, values[i].bytes, values[i].size);
      sha256_finalize(&sha, digest);
      append_hex(b, digest, sizeof digest);
    } else {
      append_hex(b, values[i].bytes, values[i].size);
    }
    append(b, "\n", 1);
  }
  append(b, "\n", 1);
}

static void compare(const buffer *computed, const char *dir, const char *name) {
  char path[4096];
  snprintf(path, sizeof path, "%s/%s", dir, name);
  FILE *f = fopen(path, "rb");
  if (f == NULL) {
    perror(path);
    exit(1);
  }
  buffer stored = {NULL, 0};
  char chunk[65536];
  size_t n;
  while ((n = fread(chunk, 1, sizeof chunk, f)) > 0) append(&stored, chunk, n);
  fclose(f);
  size_t i = 0;
  while (i < computed->size && i < stored.size && computed->text[i] == stored.text[i]) i++;
  if (i < computed->size || i < stored.size) {
    fprintf(stderr, "%s: the computed text of %zu bytes differs from the file of %zu bytes at byte %zu\n", path, computed->size, stored.size, i);
    exit(1);
  }
  free(stored.text);
}

int main(int argc, char **argv) {
  if (argc != 2) {
    fprintf(stderr, "usage: %s <fixtures dir>\n", argv[0]);
    return 2;
  }
  buffer hashes = {NULL, 0};
  buffer full = {NULL, 0};
  for (int n = 0; n < CASES; n++) {
    static uint8_t random[CASE_BYTES];
    char seed[32];
    size_t seed_size = (size_t)snprintf(seed, sizeof seed, "sntrup761 %d", n);
    shake256_t shake;
    shake256_init(&shake);
    shake256_update(&shake, seed, seed_size);
    shake256_finalize(&shake, random, sizeof random);
    const uint8_t *arbitrary_pk = random + ARBITRARY_OFFSET;
    const uint8_t *arbitrary_ct = arbitrary_pk + SNTRUP761_PUBLICKEY_SIZE;

    uint8_t pk[SNTRUP761_PUBLICKEY_SIZE], sk[SNTRUP761_SECRETKEY_SIZE];
    uint8_t ct[SNTRUP761_CIPHERTEXT_SIZE], ss[SNTRUP761_SIZE];
    uint8_t ct_pk_arbitrary[SNTRUP761_CIPHERTEXT_SIZE], ss_pk_arbitrary[SNTRUP761_SIZE];
    uint8_t ones_pk[SNTRUP761_PUBLICKEY_SIZE], ct_pk_ones[SNTRUP761_CIPHERTEXT_SIZE], ss_pk_ones[SNTRUP761_SIZE];
    const uint8_t *r = random;
    memset(ones_pk, 0xff, sizeof ones_pk);
    if (simplex_sntrup761_keypair(pk, sk, r) != 0) fail(n, "key generation did not read exactly its randomness");
    r += SNTRUP761_KEYPAIR_RANDOM_SIZE;
    if (simplex_sntrup761_enc(ct, ss, pk, r) != 0) fail(n, "encapsulation did not read exactly its randomness");
    r += SNTRUP761_ENC_RANDOM_SIZE;
    if (simplex_sntrup761_enc(ct_pk_arbitrary, ss_pk_arbitrary, arbitrary_pk, r) != 0) fail(n, "encapsulation to the arbitrary key did not read exactly its randomness");
    r += SNTRUP761_ENC_RANDOM_SIZE;
    if (simplex_sntrup761_enc(ct_pk_ones, ss_pk_ones, ones_pk, r) != 0) fail(n, "encapsulation to the 0xFF key did not read exactly its randomness");

    uint8_t dec[SNTRUP761_SIZE];
    simplex_sntrup761_dec(dec, ct, sk);
    if (memcmp(dec, ss, sizeof ss) != 0) fail(n, "decapsulation returned another key");

    uint8_t zero_ct[SNTRUP761_CIPHERTEXT_SIZE], ones_ct[SNTRUP761_CIPHERTEXT_SIZE], modified_ct[SNTRUP761_CIPHERTEXT_SIZE];
    memset(zero_ct, 0, sizeof zero_ct);
    memset(ones_ct, 0xff, sizeof ones_ct);
    memcpy(modified_ct, ct, sizeof ct);
    modified_ct[n * SNTRUP761_CIPHERTEXT_SIZE / 100] ^= 1;
    uint8_t dec_zero[SNTRUP761_SIZE], dec_ones[SNTRUP761_SIZE], dec_arbitrary[SNTRUP761_SIZE], dec_modified[SNTRUP761_SIZE], dec_other[SNTRUP761_SIZE];
    simplex_sntrup761_dec(dec_zero, zero_ct, sk);
    simplex_sntrup761_dec(dec_ones, ones_ct, sk);
    simplex_sntrup761_dec(dec_arbitrary, arbitrary_ct, sk);
    simplex_sntrup761_dec(dec_modified, modified_ct, sk);
    simplex_sntrup761_dec(dec_other, ct_pk_arbitrary, sk);

    const value values[] = {
      {"pk", pk, sizeof pk},
      {"sk", sk, sizeof sk},
      {"ct", ct, sizeof ct},
      {"ss", ss, sizeof ss},
      {"ct_pk_arbitrary", ct_pk_arbitrary, sizeof ct_pk_arbitrary},
      {"ss_pk_arbitrary", ss_pk_arbitrary, sizeof ss_pk_arbitrary},
      {"ct_pk_ones", ct_pk_ones, sizeof ct_pk_ones},
      {"ss_pk_ones", ss_pk_ones, sizeof ss_pk_ones},
      {"dec_zero", dec_zero, sizeof dec_zero},
      {"dec_ones", dec_ones, sizeof dec_ones},
      {"dec_arbitrary", dec_arbitrary, sizeof dec_arbitrary},
      {"dec_modified", dec_modified, sizeof dec_modified},
      {"dec_other", dec_other, sizeof dec_other},
    };
    size_t count = sizeof values / sizeof values[0];
    append_entry(&hashes, n, values, count, 1);
    if (n < FULL_CASES) append_entry(&full, n, values, count, 0);
  }
  compare(&hashes, argv[1], "hashes.rsp");
  compare(&full, argv[1], "full.rsp");
  printf("%d cases match hashes.rsp and %d cases match full.rsp\n", CASES, FULL_CASES);
  return 0;
}
