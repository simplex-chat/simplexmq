/*
 * Derived from public domain source, written by (in alphabetical order):
 * - Daniel J. Bernstein
 * - Chitchanok Chuengsatiansup
 * - Tanja Lange
 * - Christine van Vredendaal
 */

#ifndef SNTRUP761_H
#define SNTRUP761_H

#include <string.h>
#include <stdint.h>

#define SNTRUP761_SECRETKEY_SIZE 1763
#define SNTRUP761_PUBLICKEY_SIZE 1158
#define SNTRUP761_CIPHERTEXT_SIZE 1039
#define SNTRUP761_SIZE 32
#define SNTRUP761_KEYPAIR_RANDOM_SIZE 6279
#define SNTRUP761_ENC_RANDOM_SIZE 3044

/* returns 0 on success, -1 if the random buffer was not drawn exactly */
int
sntrup761_keypair (uint8_t *pk, uint8_t *sk,
                   const uint8_t *random);

void
sntrup761_enc (uint8_t *c, uint8_t *k, const uint8_t *pk,
               const uint8_t *random);

void
sntrup761_dec (uint8_t *k, const uint8_t *c, const uint8_t *sk);

#endif /* SNTRUP761_H */
