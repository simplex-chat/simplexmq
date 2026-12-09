#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <openssl/evp.h>
#include "sntrup761.h"

#define FULL_CASES 10
#define KAT_CASES 100

typedef struct {
  const char *name;
  const uint8_t *bytes;
  size_t size;
} value;

typedef struct {
  char *text;
  size_t size;
} buffer;

typedef struct {
  uint8_t key[32];
  uint8_t v[16];
} drbg;

static EVP_CIPHER_CTX *aes;

static void fail(const char *file, int n, const char *message) {
  fprintf(stderr, "%s, case %d: %s\n", file, n, message);
  exit(1);
}

static void append(buffer *b, const char *s, size_t n) {
  b->text = realloc(b->text, b->size + n + 1);
  if (b->text == NULL) {
    perror("realloc");
    exit(1);
  }
  memcpy(b->text + b->size, s, n);
  b->size += n;
  b->text[b->size] = '\0';
}

static void append_hex(buffer *b, const uint8_t *bytes, size_t size) {
  static const char digits[] = "0123456789ABCDEF";
  for (size_t i = 0; i < size; i++) {
    char h[2] = {digits[bytes[i] >> 4], digits[bytes[i] & 15]};
    append(b, h, 2);
  }
}

static void append_entry(buffer *b, int n, const value *values, size_t count) {
  char line[32];
  append(b, line, (size_t)snprintf(line, sizeof line, "count = %d\n", n));
  for (size_t i = 0; i < count; i++) {
    append(b, values[i].name, strlen(values[i].name));
    append(b, " = ", 3);
    append_hex(b, values[i].bytes, values[i].size);
    append(b, "\n", 1);
  }
  append(b, "\n", 1);
}

static buffer read_file(const char *dir, const char *name) {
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
  append(&stored, "", 0);
  while ((n = fread(chunk, 1, sizeof chunk, f)) > 0) append(&stored, chunk, n);
  fclose(f);
  return stored;
}

static void compare(const buffer *computed, const buffer *stored, const char *name) {
  size_t i = 0;
  while (i < computed->size && i < stored->size && computed->text[i] == stored->text[i]) i++;
  if (i < computed->size || i < stored->size) {
    fprintf(stderr, "%s: the computed text of %zu bytes differs from the file of %zu bytes at byte %zu\n", name, computed->size, stored->size, i);
    exit(1);
  }
}

static int hex_digit(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}

static const char *read_value(const char *p, const char *name, uint8_t *bytes, size_t size) {
  size_t length = strlen(name);
  if (strncmp(p, name, length) != 0 || strncmp(p + length, " = ", 3) != 0) return NULL;
  p += length + 3;
  for (size_t i = 0; i < size; i++, p += 2) {
    int high = hex_digit(p[0]);
    int low = high < 0 ? -1 : hex_digit(p[1]);
    if (low < 0) return NULL;
    bytes[i] = (uint8_t)(high << 4 | low);
  }
  return *p == '\n' ? p + 1 : NULL;
}

static void full_entries(buffer *computed, const buffer *stored) {
  const char *p = stored->text;
  for (int n = 0; n < FULL_CASES; n++) {
    uint8_t random_keypair[SNTRUP761_KEYPAIR_RANDOM_SIZE], random_enc[SNTRUP761_ENC_RANDOM_SIZE];
    uint8_t random_enc_pk_arbitrary[SNTRUP761_ENC_RANDOM_SIZE], random_enc_pk_ones[SNTRUP761_ENC_RANDOM_SIZE];
    uint8_t pk_arbitrary[SNTRUP761_PUBLICKEY_SIZE], ct_arbitrary[SNTRUP761_CIPHERTEXT_SIZE];
    char count[32];
    size_t count_size = (size_t)snprintf(count, sizeof count, "count = %d\n", n);
    if (strncmp(p, count, count_size) != 0) fail("full.rsp", n, "the entry is missing");
    p += count_size;
    if ((p = read_value(p, "random_keypair", random_keypair, sizeof random_keypair)) == NULL
        || (p = read_value(p, "random_enc", random_enc, sizeof random_enc)) == NULL
        || (p = read_value(p, "random_enc_pk_arbitrary", random_enc_pk_arbitrary, sizeof random_enc_pk_arbitrary)) == NULL
        || (p = read_value(p, "random_enc_pk_ones", random_enc_pk_ones, sizeof random_enc_pk_ones)) == NULL
        || (p = read_value(p, "pk_arbitrary", pk_arbitrary, sizeof pk_arbitrary)) == NULL
        || (p = read_value(p, "ct_arbitrary", ct_arbitrary, sizeof ct_arbitrary)) == NULL)
      fail("full.rsp", n, "the random inputs are missing");
    if ((p = strstr(p, "\n\n")) == NULL) fail("full.rsp", n, "the entry does not end");
    p += 2;

    uint8_t pk[SNTRUP761_PUBLICKEY_SIZE], sk[SNTRUP761_SECRETKEY_SIZE];
    uint8_t ct[SNTRUP761_CIPHERTEXT_SIZE], ss[SNTRUP761_SIZE];
    uint8_t ct_pk_arbitrary[SNTRUP761_CIPHERTEXT_SIZE], ss_pk_arbitrary[SNTRUP761_SIZE];
    uint8_t ones_pk[SNTRUP761_PUBLICKEY_SIZE], ct_pk_ones[SNTRUP761_CIPHERTEXT_SIZE], ss_pk_ones[SNTRUP761_SIZE];
    memset(ones_pk, 0xff, sizeof ones_pk);
    if (sntrup761_keypair(pk, sk, random_keypair) != 0) fail("full.rsp", n, "key generation did not read exactly its randomness");
    if (sntrup761_enc(ct, ss, pk, random_enc) != 0) fail("full.rsp", n, "encapsulation did not read exactly its randomness");
    if (sntrup761_enc(ct_pk_arbitrary, ss_pk_arbitrary, pk_arbitrary, random_enc_pk_arbitrary) != 0) fail("full.rsp", n, "encapsulation to the arbitrary key did not read exactly its randomness");
    if (sntrup761_enc(ct_pk_ones, ss_pk_ones, ones_pk, random_enc_pk_ones) != 0) fail("full.rsp", n, "encapsulation to the 0xFF key did not read exactly its randomness");

    uint8_t dec[SNTRUP761_SIZE];
    sntrup761_dec(dec, ct, sk);
    if (memcmp(dec, ss, sizeof ss) != 0) fail("full.rsp", n, "decapsulation returned another key");

    uint8_t zero_ct[SNTRUP761_CIPHERTEXT_SIZE], ones_ct[SNTRUP761_CIPHERTEXT_SIZE], modified_ct[SNTRUP761_CIPHERTEXT_SIZE];
    memset(zero_ct, 0, sizeof zero_ct);
    memset(ones_ct, 0xff, sizeof ones_ct);
    memcpy(modified_ct, ct, sizeof ct);
    modified_ct[n * SNTRUP761_CIPHERTEXT_SIZE / 100] ^= 1;
    uint8_t dec_zero[SNTRUP761_SIZE], dec_ones[SNTRUP761_SIZE], dec_arbitrary[SNTRUP761_SIZE], dec_modified[SNTRUP761_SIZE], dec_other[SNTRUP761_SIZE];
    sntrup761_dec(dec_zero, zero_ct, sk);
    sntrup761_dec(dec_ones, ones_ct, sk);
    sntrup761_dec(dec_arbitrary, ct_arbitrary, sk);
    sntrup761_dec(dec_modified, modified_ct, sk);
    sntrup761_dec(dec_other, ct_pk_arbitrary, sk);

    const value values[] = {
      {"random_keypair", random_keypair, sizeof random_keypair},
      {"random_enc", random_enc, sizeof random_enc},
      {"random_enc_pk_arbitrary", random_enc_pk_arbitrary, sizeof random_enc_pk_arbitrary},
      {"random_enc_pk_ones", random_enc_pk_ones, sizeof random_enc_pk_ones},
      {"pk_arbitrary", pk_arbitrary, sizeof pk_arbitrary},
      {"ct_arbitrary", ct_arbitrary, sizeof ct_arbitrary},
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
    append_entry(computed, n, values, sizeof values / sizeof values[0]);
  }
}

static void increment(uint8_t *v) {
  for (int j = 15; j >= 0; j--)
    if (++v[j] != 0) break;
}

static void drbg_block(drbg *d, uint8_t *out) {
  int size;
  increment(d->v);
  if (EVP_EncryptInit_ex(aes, EVP_aes_256_ecb(), NULL, d->key, NULL) != 1 || EVP_CIPHER_CTX_set_padding(aes, 0) != 1
      || EVP_EncryptUpdate(aes, out, &size, d->v, 16) != 1 || size != 16) {
    fprintf(stderr, "AES-256 failed\n");
    exit(1);
  }
}

static void drbg_update(drbg *d, const uint8_t *provided) {
  uint8_t t[48];
  for (int i = 0; i < 3; i++) drbg_block(d, t + 16 * i);
  if (provided != NULL)
    for (int i = 0; i < 48; i++) t[i] ^= provided[i];
  memcpy(d->key, t, 32);
  memcpy(d->v, t + 32, 16);
}

static void drbg_init(drbg *d, const uint8_t *seed) {
  memset(d, 0, sizeof *d);
  drbg_update(d, seed);
}

static void drbg_bytes(drbg *d, uint8_t *out, size_t size) {
  uint8_t block[16];
  while (size > 0) {
    size_t n = size < 16 ? size : 16;
    drbg_block(d, block);
    memcpy(out, block, n);
    out += n;
    size -= n;
  }
  drbg_update(d, NULL);
}

static void kat_entries(buffer *computed) {
  uint8_t entropy[48];
  drbg seeds;
  for (int i = 0; i < 48; i++) entropy[i] = (uint8_t)i;
  drbg_init(&seeds, entropy);
  append(computed, "# kem/sntrup761\n\n", 17);
  for (int n = 0; n < KAT_CASES; n++) {
    uint8_t seed[48], random_keypair[SNTRUP761_KEYPAIR_RANDOM_SIZE], random_enc[SNTRUP761_ENC_RANDOM_SIZE];
    drbg d;
    drbg_bytes(&seeds, seed, sizeof seed);
    drbg_init(&d, seed);
    for (int i = 0; i < 2 * 761; i++) drbg_bytes(&d, random_keypair + 4 * i, 4);
    drbg_bytes(&d, random_keypair + 2 * 761 * 4, 191);
    for (int i = 0; i < 761; i++) drbg_bytes(&d, random_enc + 4 * i, 4);

    uint8_t pk[SNTRUP761_PUBLICKEY_SIZE], sk[SNTRUP761_SECRETKEY_SIZE];
    uint8_t ct[SNTRUP761_CIPHERTEXT_SIZE], ss[SNTRUP761_SIZE], dec[SNTRUP761_SIZE];
    if (sntrup761_keypair(pk, sk, random_keypair) != 0) fail("kat_kem.rsp", n, "key generation did not read exactly its randomness");
    if (sntrup761_enc(ct, ss, pk, random_enc) != 0) fail("kat_kem.rsp", n, "encapsulation did not read exactly its randomness");
    sntrup761_dec(dec, ct, sk);
    if (memcmp(dec, ss, sizeof ss) != 0) fail("kat_kem.rsp", n, "decapsulation returned another key");

    const value values[] = {
      {"seed", seed, sizeof seed},
      {"pk", pk, sizeof pk},
      {"sk", sk, sizeof sk},
      {"ct", ct, sizeof ct},
      {"ss", ss, sizeof ss},
    };
    append_entry(computed, n, values, sizeof values / sizeof values[0]);
  }
}

int main(int argc, char **argv) {
  if (argc != 2) {
    fprintf(stderr, "usage: %s <fixtures dir>\n", argv[0]);
    return 2;
  }
  if ((aes = EVP_CIPHER_CTX_new()) == NULL) {
    fprintf(stderr, "EVP_CIPHER_CTX_new failed\n");
    return 1;
  }
  buffer full = read_file(argv[1], "full.rsp");
  buffer kat = read_file(argv[1], "kat_kem.rsp");
  buffer computed_full = {NULL, 0};
  buffer computed_kat = {NULL, 0};
  full_entries(&computed_full, &full);
  kat_entries(&computed_kat);
  compare(&computed_full, &full, "full.rsp");
  compare(&computed_kat, &kat, "kat_kem.rsp");
  printf("%d cases match full.rsp and %d cases match kat_kem.rsp\n", FULL_CASES, KAT_CASES);
  return 0;
}
