# sntrup761 code from OpenSSH

## Problem

`cbits/sntrup761.c` is the C code of draft-josefsson-ntruprime-streamlined-00, an Internet-Draft that expired in November 2023, with one local change: key generation limited to 10 attempts (#1918). No upstream maintains this copy. Its arithmetic is the 2020 reference code of NTRU Prime. On a Cortex-A7, eBACS measures one encapsulation and one decapsulation at 327.6 M cycles for the reference code and at 14.6 M cycles for the current "compact" code (gcc -O2). The C code requests randomness from Haskell 4 bytes at a time, 1523 calls per key pair.

## Solution

- `cbits/sntrup761/sntrup761.c` is OpenSSH's `sntrup761.c`, unmodified: openssh-portable commit `1cc936b2fabffeac7fff14ca1070d7d7a317ab7b`, SHA-256 `61560b7d7f0a6749090ebe807321baab5bfe7d69a861ff28e65b1b459b6549b0`. It is the compact code of SUPERCOP-20240808 by the authors of NTRU Prime, in OpenSSH since 9.9.
- `includes.h` and `crypto_api.h` beside it are written for simplexmq. They supply the integer types, the sizes, SHA-512 by OpenSSL (`cbits/sha512.c`), the randomness from a buffer and zeroing, and give the functions of the OpenSSH file internal linkage.
- `cbits/simplex_sntrup761.c` includes the OpenSSH file and defines the three functions called from Haskell.
- The randomness of one operation is one buffer: 6279 bytes for a key pair (g 3044, f 3044, rho 191) and 3044 bytes for an encapsulation (r). A draw beyond the buffer receives zero bytes, with which key generation ends. A key pair is accepted when exactly the whole buffer was drawn, that is when the first g is invertible.
- `Bindings.hs` draws each buffer from the ChaChaDRG as `ScrubbedBytes`. A rejected key pair is generated again from a new buffer, at most 10 times; then `CryptoKEMKeyGenError` is thrown, as before.
- During a call, the buffer is referenced by a static variable of `simplex_sntrup761.c`. Key generation and encapsulation therefore run under one lock in `Bindings.hs`; decapsulation runs without it.
- The Haskell randomness callback (`Bindings/RNG.hs`) is removed.
- The previous code moves to `tests/cbits/` and is compiled into the test suite only, with its own function names.
- Types and byte formats of keys, ciphertexts and shared keys are unchanged.

```mermaid
flowchart LR
  H["Bindings.hs<br/>buffer from ChaChaDRG<br/>lock, up to 10 key pair attempts"] -->|FFI| W["cbits/simplex_sntrup761.c"]
  W -->|"#include"| U["cbits/sntrup761/sntrup761.c<br/>OpenSSH, unmodified"]
  U -->|"#include"| S["cbits/sntrup761/includes.h<br/>cbits/sntrup761/crypto_api.h"]
  U -->|randombytes| W
  U -->|crypto_hash_sha512| O["cbits/sha512.c<br/>OpenSSL SHA512"]
  T["tests/cbits/sntrup761.c<br/>previous code"] -.->|"compared in tests"| W
```

```mermaid
sequenceDiagram
  participant H as Bindings.hs
  participant W as simplex_sntrup761.c
  participant U as OpenSSH code
  loop at most 10 attempts
    H->>H: 6279 bytes from ChaChaDRG
    H->>W: simplex_sntrup761_keypair(pk, sk, bytes), under the lock
    W->>U: crypto_kem_sntrup761_keypair(pk, sk)
    U->>W: randombytes: g 3044, while g is not invertible; f 3044; rho 191
    W-->>H: 0 when exactly 6279 bytes were drawn, otherwise -1
  end
  H->>H: CryptoKEMKeyGenError after 10 results of -1
```

## Acceptance

1. `cbits/sntrup761/sntrup761.c` equals `sntrup761.c` of openssh-portable at `1cc936b2`; the commit and the SHA-256 are in cbits/README.md and protocol/crypto-registry.md.
2. The types of `Simplex.Messaging.Crypto.SNTRUP761.Bindings` and of its callers are unchanged. With every random byte equal to 0x20, key generation throws `CryptoKEMKeyGenError` after 10 attempts; with every byte equal to 0, it returns a key pair at the first attempt.
3. For 100 seeds of a deterministic byte stream, read in order by both implementations, the previous and the new code give equal public keys, secret keys, ciphertexts and shared keys, also for encapsulation to arbitrary public keys. Ciphertexts of each are decapsulated by the other with the secret keys of each. Modified, invalid and arbitrary ciphertexts give the same implicit rejection key in both.
4. The 100 known-answer tests of ntruprime-20201007 pass with the new code; each buffer is filled as the NIST DRBG serves the requests of the reference code: 4 bytes per coefficient, 191 bytes for rho.
5. Key pairs generated in concurrent threads equal those generated in one thread from the same bytes.
6. `/Core tests/Encryption tests/sntrup761/`, `/Core tests/Agent core tests/Double ratchet tests/` and `/XRCP/` pass in the reduced build.
