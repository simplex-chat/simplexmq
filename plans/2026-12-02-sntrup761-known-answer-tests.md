# sntrup761 known-answer tests, fixtures and implicit rejection tests

## Problem

The sntrup761 tests check round trips, encodings and key generation with a degenerate RNG.
None compares the implementation with the published reference vectors.
A replacement of the C code cannot be compared with the current code,
which made the secret keys that existing connections store.
The current code draws its randomness through a callback into Haskell, in calls of 4 bytes and one of 191 bytes.
So a replacement with another randomness interface changes the bindings and the tests with it.

## Solution

- Pass the randomness of each operation as one buffer,
  so that the bindings and the tests stay as they are when the C code is replaced:
  - `sntrup761_keypair` and `sntrup761_enc` of `cbits/sntrup761.h` take a buffer of 6,279 or 3,044 bytes.
    The draws of the current code are served from the buffer in order.
    A draw beyond the buffer is filled with zero bytes.
    `sntrup761_keypair` returns 0 only when exactly the whole buffer was drawn.
  - `sntrup761Keypair` and `sntrup761Enc` draw one buffer per operation from ChaChaDRG.
    A key pair is accepted only with 0, after at most 10 attempts.
  - `sntrup761_keypair` and `sntrup761_enc` are also called directly by tests,
    concurrently with calls through the bindings.
    So the buffer state of a replacement is serialized in `Bindings/FFI.hs`, whose functions the tests call.
- Commit the 100 known-answer tests of the NTRU Prime round 3 submission:
  - `tests/fixtures/sntrup761/kat_kem.rsp`: `KAT/kem/sntrup761/kat_kem.rsp` of the package ntruprime-20201007,
    byte for byte.
  - `tests/fixtures/sntrup761/SOURCE`: the URL of the package and its SHA-256,
    the path of the file in it and the SHA-256 of the file.
- In `scripts/sntrup761-kat.sh`, download the package, check its SHA-256,
  and compare its file with `kat_kem.rsp` byte for byte.
  Run the script in a step of the ubuntu-24.04 x86-64 build entry when `SOURCE`, `kat_kem.rsp` or the script changed.
- Check the SHA-256 of `kat_kem.rsp` against `SOURCE`.
  Regenerate the file through `sntrup761_keypair` and `sntrup761_enc`, and compare it with `kat_kem.rsp` byte for byte.
  The draws of the reference implementation are served from the NIST AES-256 CTR DRBG:
  1,522 draws of 4 bytes and one of 191 bytes for key generation, 761 draws of 4 bytes for encapsulation.
  The draws of one operation are one buffer.
- Record the outputs of the current code in `tests/fixtures/sntrup761/`, in the known-answer format:
  - In case n, from 0 to 99, `sntrup761Keypair` and `sntrup761Enc` are called
    with a ChaChaDRG seeded with n (`drgNewSeed (seedFromInteger n)`).
    Key generation is followed by three encapsulations:
    to `pk`, to the arbitrary public key, and to the public key of 1,158 0xFF bytes.
  - The random inputs are drawn from a second ChaChaDRG with the same seed, in this order:
    - `random_keypair`, 6,279 bytes, and `random_enc`, `random_enc_pk_arbitrary`, `random_enc_pk_ones`,
      3,044 bytes each: the buffers of the four operations;
    - `pk_arbitrary`, an arbitrary public key, 1,158 bytes;
    - `ct_arbitrary`, an arbitrary ciphertext, 1,039 bytes.
  - Each case has:
    - its random inputs;
    - its public key `pk` and secret key `sk`;
    - the ciphertexts and shared keys of the three encapsulations:
      `ct` and `ss`, `ct_pk_arbitrary` and `ss_pk_arbitrary`, `ct_pk_ones` and `ss_pk_ones`;
    - the keys that decapsulation with `sk` returns for:
      - 1,039 zero bytes (`dec_zero`);
      - 1,039 0xFF bytes (`dec_ones`);
      - the arbitrary ciphertext (`dec_arbitrary`);
      - `ct` with byte ⌊1039·n/100⌋ xor 1 (`dec_modified`);
      - `ct_pk_arbitrary`, a ciphertext made for another key (`dec_other`).
  - `hashes.rsp` holds the SHA-256 of each value of cases 0 to 99, `full.rsp` the values of cases 0 to 9.
- Regenerate both files and compare them with the committed files.
  Generate the values of 16 cases in concurrent threads and compare them with the values generated in one thread.
- A difference between a regenerated file and the committed file fails the test.
  The failure names the first differing entry and value.
- With `SNTRUP761_WRITE_FIXTURES=1`, write both files instead of comparing them.
- In C, through the functions of `cbits/sntrup761.h`, on x86-64, i686 and armv7 as Arm and as Thumb code,
  in steps of the ubuntu-24.04 x86-64 build entry:
  - compute the values of the cases of `full.rsp` from its random inputs, and compare the text with `full.rsp`;
  - regenerate `kat_kem.rsp` with the NIST DRBG over OpenSSL's AES-256, and compare it with `kat_kem.rsp`.
- Call `sntrup761_keypair` with constant randomness: byte 0 returns 0, byte 0x20 returns −1.
- Decapsulate `ct` and the ciphertexts of `dec_*` with the secret keys of `full.rsp`,
  in the format that `ratchets.ratchet_state` and `ratchets.pq_priv_kem` store.
- Check that decapsulation returns the implicit rejection key of the specification for:
  - a modified ciphertext;
  - all-zero and all-0xFF ciphertexts;
  - a ciphertext for another key.
- Check that decapsulation of arbitrary ciphertexts under arbitrary secret keys returns the implicit rejection key.
- State this coverage in the crypto registry.

```mermaid
flowchart LR
  G1["ChaChaDRG seeded with n"] -->|"6,279 bytes"| KG["sntrup761Keypair"]
  G1 -->|"3 × 3,044 bytes"| ENC["sntrup761Enc"]
  G2["second ChaChaDRG seeded with n"]
  IN["random inputs"]
  G2 -->|"random_keypair, random_enc,<br/>random_enc_pk_arbitrary, random_enc_pk_ones"| IN
  G2 -->|"pk_arbitrary, ct_arbitrary"| IN
  IN -->|pk_arbitrary| ENC
  KG -->|pk| ENC
  ONES["public key of 0xFF bytes"] --> ENC
  KG -->|sk| DEC["sntrup761Dec"]
  ENC -->|"ct, ct_pk_arbitrary"| DEC
  ENC -->|ct| MOD["ct, byte ⌊1039·n/100⌋ xor 1"]
  C["1,039 zero bytes<br/>1,039 0xFF bytes"] --> DEC
  IN -->|ct_arbitrary| DEC
  MOD --> DEC
  E["case n: random inputs, pk, sk,<br/>ct, ss, ct_pk_arbitrary, ss_pk_arbitrary,<br/>ct_pk_ones, ss_pk_ones, dec_*"]
  IN & KG & ENC & DEC --> E
  E -->|"SHA-256 of each value, cases 0 to 99"| H["hashes.rsp"]
  E -->|"values, cases 0 to 9"| F["full.rsp"]
  F -->|"sk and ciphertexts"| S["decapsulation with the stored secret keys"]
  F -->|"random inputs"| CC["C program: values recomputed and compared"]
  P["package, SHA-256 in SOURCE"] -->|"scripts/sntrup761-kat.sh:<br/>file compared byte for byte"| K
  K["kat_kem.rsp, SHA-256 in SOURCE"] --> CK["regenerated with the NIST DRBG<br/>in Haskell and in C"]
```

```mermaid
sequenceDiagram
  participant H as sntrup761Keypair
  participant R as ChaChaDRG
  participant C as sntrup761_keypair
  loop at most 10 attempts, until 0 is returned
    H->>R: one request of 6,279 bytes
    R-->>H: buffer
    H->>C: buffer
    Note over C: g as 761 × 4 bytes until g is invertible,<br/>f as 761 × 4 bytes, rho as 191 bytes
    Note over C: draws served from the buffer in order,<br/>zero bytes beyond it
    C-->>H: 0 when exactly the whole buffer was drawn, −1 otherwise
  end
```

## Acceptance

- `/Core tests/Encryption tests/sntrup761/` passes in the full build (GHC 8.10.7 and 9.6.3, x86-64 and aarch64).
- The C fixture steps pass on x86-64, i686, armv7 Arm and armv7 Thumb.
- The SHA-256 of `kat_kem.rsp` is that of the file in the package:
  e720b256c12c50fa4281708342aae2c6a47b01ae83b152f3fd03d7680e376172.
- `scripts/sntrup761-kat.sh` passes.
