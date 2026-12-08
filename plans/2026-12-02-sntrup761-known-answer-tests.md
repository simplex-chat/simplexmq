# sntrup761 known-answer tests, fixtures and implicit rejection tests

## Problem

The sntrup761 tests check round trips, encodings and key generation with a degenerate RNG; none compares the implementation with the published reference vectors. A replacement of the C code cannot be compared with the current code, which made the secret keys that existing connections store.

## Solution

- Regenerate the 100 known-answer tests of the NTRU Prime round 3 submission (ntruprime-20201007, `KAT/kem/sntrup761/kat_kem.rsp`) through the C functions, with the NIST AES-256 CTR DRBG as the randomness callback, and compare the SHA-256 of the regenerated file with that of the published file.
- Record the outputs of the current code (`cbits/sntrup761.c`, blob `487e84b4`) in `tests/fixtures/sntrup761/`, in the known-answer format:
  - Case n, from 0 to 99, takes its bytes from SHAKE256 of the ASCII text `sntrup761 <n>`, 17,608 bytes, in this order:
    - 6,279 bytes of randomness for key generation: g and f, each 761 values of 4 bytes, then rho, 191 bytes;
    - 3 × 3,044 bytes of randomness for three encapsulations, each 761 values of 4 bytes: to `pk`, to the arbitrary public key, and to the public key of 1,158 0xFF bytes;
    - an arbitrary public key, 1,158 bytes;
    - an arbitrary ciphertext, 1,039 bytes.
  - The randomness of each operation is one byte stream: the randomness callback of the current code draws it in order, and a wrapper that passes one buffer per operation passes it whole.
  - Each case has its public key `pk` and secret key `sk`; the ciphertexts and shared keys of the three encapsulations (`ct` and `ss`, `ct_pk_arbitrary` and `ss_pk_arbitrary`, `ct_pk_ones` and `ss_pk_ones`); and the keys that decapsulation with `sk` returns for 1,039 zero bytes (`dec_zero`), 1,039 0xFF bytes (`dec_ones`), the arbitrary ciphertext (`dec_arbitrary`), `ct` with byte ⌊1039·n/100⌋ xor 1 (`dec_modified`) and `ct_pk_arbitrary`, a ciphertext made for another key (`dec_other`).
  - `hashes.rsp` holds the SHA-256 of each value of cases 0 to 99, `full.rsp` the values of cases 0 to 2.
- Regenerate both files and compare them with the committed files; the operations of each case read exactly its first 15,411 bytes.
- Decapsulate `ct` and the ciphertexts of `dec_*` with the secret keys of `full.rsp`, which the current code made, in the format that `ratchets.ratchet_state` and `ratchets.pq_priv_kem` store.
- Check that decapsulation of a modified ciphertext, of all-zero and all-0xFF ciphertexts, and of a ciphertext for another key returns the implicit rejection key of the specification.
- Check that decapsulation of arbitrary ciphertexts under arbitrary secret keys returns the implicit rejection key.
- State this coverage in the crypto registry.

```mermaid
flowchart LR
  R["SHAKE256 of 'sntrup761 n'<br/>17,608 bytes"] -->|"6,279 bytes"| KG["key generation"]
  R -->|"3 × 3,044 bytes"| ENC["encapsulations"]
  R -->|"1,158 bytes"| APK["arbitrary public key"]
  R -->|"1,039 bytes"| ACT["arbitrary ciphertext"]
  KG -->|pk| ENC
  APK --> ENC
  ONES["public key of 0xFF bytes"] --> ENC
  KG -->|sk| DEC["decapsulation"]
  ENC -->|"ct, ct_pk_arbitrary"| DEC
  ENC -->|ct| MOD["ct, byte ⌊1039·n/100⌋ xor 1"]
  C["1,039 zero bytes<br/>1,039 0xFF bytes"] --> DEC
  ACT --> DEC
  MOD --> DEC
  KG & ENC & DEC --> E["case n: pk, sk,<br/>ct, ss, ct_pk_arbitrary, ss_pk_arbitrary, ct_pk_ones, ss_pk_ones,<br/>dec_zero, dec_ones, dec_arbitrary, dec_modified, dec_other"]
  E -->|"SHA-256 of each value, cases 0 to 99"| H["hashes.rsp"]
  E -->|"values, cases 0 to 2"| F["full.rsp"]
  F -->|"sk and ciphertexts"| S["decapsulation with the stored secret keys"]
```

## Acceptance

- `/Core tests/Encryption tests/sntrup761/` passes in the full build (x86-64 entries, GHC 8.10.7 and 9.6.3).
