# sntrup761 known-answer tests, fixtures and implicit rejection tests

## Problem

The sntrup761 tests check round trips, encodings and key generation with a degenerate RNG; none compares the implementation with the published reference vectors. A replacement of the C code cannot be compared with the current code, which made the secret keys that existing connections store. The current code draws its randomness through a callback into Haskell, 4 bytes per call, so a replacement with another randomness interface changes the bindings and the tests with it.

## Solution

- Pass the randomness of each operation as one buffer, so that the bindings and the tests stay as they are when the C code is replaced:
  - `sntrup761_keypair` and `sntrup761_enc` of `cbits/sntrup761.h` take a buffer of 6,279 or 3,044 bytes. The draws of the current code are served from the buffer in order, and a draw beyond it is filled with zero bytes. Both functions return 0 only when exactly the whole buffer was drawn.
  - `sntrup761KeypairWith` and `sntrup761EncWith` take the randomness as a function, with one request per operation; `sntrup761Keypair` and `sntrup761Enc` pass ChaChaDRG to them. A key pair is accepted only with 0, after at most 10 attempts; an encapsulation with −1 fails with an error, and randomness of a wrong size fails both. Key generation and encapsulation are called under one lock, so that the C code may keep the position in the buffer in static variables.
- Regenerate the 100 known-answer tests of the NTRU Prime round 3 submission (ntruprime-20201007, `KAT/kem/sntrup761/kat_kem.rsp`) through `sntrup761KeypairWith` and `sntrup761EncWith`, and compare the SHA-256 of the regenerated file with that of the published file. The NIST AES-256 CTR DRBG serves each request as the draws of the reference implementation: 1,522 draws of 4 bytes and one of 191 bytes for key generation, 761 draws of 4 bytes for encapsulation.
- Record the outputs of the current code (`cbits/sntrup761.c`, blob `487e84b4`) in `tests/fixtures/sntrup761/`, in the known-answer format:
  - Case n, from 0 to 99, takes its bytes from SHAKE256 of the ASCII text `sntrup761 <n>`, 17,608 bytes, in this order:
    - 6,279 bytes of randomness for key generation: g and f, each 761 values of 4 bytes, then rho, 191 bytes;
    - 3 × 3,044 bytes of randomness for three encapsulations, each 761 values of 4 bytes: to `pk`, to the arbitrary public key, and to the public key of 1,158 0xFF bytes;
    - an arbitrary public key, 1,158 bytes;
    - an arbitrary ciphertext, 1,039 bytes.
  - The randomness of each operation is one request to the randomness function, served from the stream in order.
  - Each case has its public key `pk` and secret key `sk`; the ciphertexts and shared keys of the three encapsulations (`ct` and `ss`, `ct_pk_arbitrary` and `ss_pk_arbitrary`, `ct_pk_ones` and `ss_pk_ones`); and the keys that decapsulation with `sk` returns for 1,039 zero bytes (`dec_zero`), 1,039 0xFF bytes (`dec_ones`), the arbitrary ciphertext (`dec_arbitrary`), `ct` with byte ⌊1039·n/100⌋ xor 1 (`dec_modified`) and `ct_pk_arbitrary`, a ciphertext made for another key (`dec_other`).
  - `hashes.rsp` holds the SHA-256 of each value of cases 0 to 99, `full.rsp` the values of cases 0 to 2.
- Regenerate both files and compare them with the committed files; the operations of each case read exactly its first 15,411 bytes. Generate the values of 16 cases in concurrent threads and compare them with the values generated in one thread.
- Regenerate both files in C, through the functions of `cbits/sntrup761.h`, on x86-64, i686 and armv7 as Arm and as Thumb code, in steps of the ubuntu-24.04 x86-64 build entry.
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

```mermaid
sequenceDiagram
  participant H as sntrup761KeypairWith
  participant R as randomness function
  participant C as sntrup761_keypair
  loop at most 10 attempts, until 0 is returned
    H->>R: one request of 6,279 bytes
    R-->>H: buffer
    H->>C: buffer
    Note over C: draws of key generation in order, g as 761 × 4 bytes until g is invertible, f as 761 × 4 bytes, rho as 191 bytes, each served from the buffer, zero bytes beyond it
    C-->>H: 0 when exactly the whole buffer was drawn, −1 otherwise
  end
```

## Acceptance

- `/Core tests/Encryption tests/sntrup761/` passes in the full build (GHC 8.10.7 and 9.6.3, x86-64 and aarch64).
- The C fixture steps pass on x86-64, i686, armv7 Arm and armv7 Thumb.
- The fixture files generated through the callback of master's code pass unchanged through the buffer interface.
