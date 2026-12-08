# sntrup761 known-answer tests, fixtures and implicit rejection tests

## Problem

The sntrup761 tests check round trips, encodings and key generation with a degenerate RNG; none compares the implementation with the published reference vectors. A replacement of the C code cannot be compared with the current code, which made the secret keys that existing connections store.

## Solution

- Regenerate the 100 known-answer tests of the NTRU Prime round 3 submission (ntruprime-20201007, `KAT/kem/sntrup761/kat_kem.rsp`) through the C functions, with the NIST AES-256 CTR DRBG as the randomness callback, and compare the SHA-256 of the regenerated file with that of the published file.
- Record the outputs of the current code (`cbits/sntrup761.c`) in `tests/fixtures/sntrup761/`, in the known-answer format:
  - Case n, from 0 to 99, draws its randomness from SHAKE256 of the ASCII text `sntrup761 <n>`, 10,362 bytes. Key generation reads the first 6,279 bytes: g and f, each 761 values of 4 bytes, then rho, 191 bytes. Encapsulation reads the next 3,044 bytes: 761 values of 4 bytes. The last 1,039 bytes are an arbitrary ciphertext. A wrapper that passes one buffer per operation passes these bytes.
  - Each case has its public key `pk`, secret key `sk`, ciphertext `ct` and shared key `ss`, and the keys that decapsulation with `sk` returns for 1,039 zero bytes (`ss_zero`), 1,039 0xFF bytes (`ss_ones`), the arbitrary ciphertext (`ss_arbitrary`) and `ct` with byte ⌊1039·n/100⌋ xor 1 (`ss_modified`).
  - `hashes.rsp` holds the SHA-256 of each value of cases 0 to 99, `full.rsp` the values of cases 0 to 2.
- Regenerate both files and compare them with the committed files; key generation and encapsulation of each case read exactly its first 9,323 bytes.
- Decapsulate the ciphertexts of `full.rsp` with its secret keys, which the current code made, in the format that `ratchets.ratchet_state` and `ratchets.pq_priv_kem` store.
- Check that decapsulation of a modified ciphertext, of all-zero and all-0xFF ciphertexts, and of a ciphertext for another key returns the implicit rejection key of the specification.
- Check that decapsulation of arbitrary ciphertexts under arbitrary secret keys returns the implicit rejection key.
- State this coverage in the crypto registry.

```mermaid
flowchart LR
  R["SHAKE256 of 'sntrup761 n'<br/>10,362 bytes"] -->|"bytes 0 to 6,278"| KG["key generation"]
  R -->|"bytes 6,279 to 9,322"| ENC["encapsulation"]
  R -->|"bytes 9,323 to 10,361"| ARB["arbitrary ciphertext"]
  KG -->|pk| ENC
  KG -->|sk| DEC["decapsulation"]
  ENC -->|ct| DEC
  ENC -->|ct| MOD["ct, byte ⌊1039·n/100⌋ xor 1"]
  C["1,039 zero bytes<br/>1,039 0xFF bytes"] --> DEC
  ARB --> DEC
  MOD --> DEC
  KG & ENC & DEC --> E["case n: pk, sk, ct, ss,<br/>ss_zero, ss_ones, ss_arbitrary, ss_modified"]
  E -->|"SHA-256 of each value, cases 0 to 99"| H["hashes.rsp"]
  E -->|"values, cases 0 to 2"| F["full.rsp"]
  F -->|"sk, ct"| S["decapsulation with the stored secret keys"]
```

## Acceptance

- `/Core tests/Encryption tests/sntrup761/` passes in the full build (x86-64 entries, GHC 8.10.7 and 9.6.3).
