# sntrup761 known-answer and implicit rejection tests

## Problem

The sntrup761 tests check round trips, encodings and key generation with a degenerate RNG; none compares the implementation with the published reference vectors.

## Solution

- Regenerate the 100 known-answer tests of the NTRU Prime round 3 submission (ntruprime-20201007, `KAT/kem/sntrup761/kat_kem.rsp`) through the C functions, with the NIST AES-256 CTR DRBG as the randomness callback, and compare the SHA-256 of the regenerated file with that of the published file.
- Check that decapsulation of a modified ciphertext, of all-zero and all-0xFF ciphertexts, and of a ciphertext for another key returns the implicit rejection key of the specification.
- Check that decapsulation of arbitrary ciphertexts under arbitrary secret keys returns the implicit rejection key.
- State this coverage in the crypto registry.

## Acceptance

- `/Core tests/Encryption tests/sntrup761/` passes in the full build (x86-64 entries, GHC 8.10.7 and 9.6.3).
