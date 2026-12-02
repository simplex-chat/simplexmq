# sntrup761 known-answer and implicit rejection tests

## Problem

The sntrup761 tests check round trips and encodings only; none compares the implementation with the published reference vectors.

## Solution

- Regenerate the 100 known-answer tests of the NTRU Prime round 3 submission (ntruprime-20201007, `KAT/kem/sntrup761/kat_kem.rsp`) through the C functions, with the NIST AES-256 CTR DRBG as the randomness callback, and compare the SHA-256 of the regenerated file with that of the published file.
- Check that decapsulation of a modified ciphertext, of all-zero and all-0xFF ciphertexts, and of a ciphertext for another key returns the implicit rejection key of the specification.
- State this coverage in the crypto registry.

## Acceptance

- `/Core tests/Encryption tests/sntrup761/` passes on all targets of the full matrix.
