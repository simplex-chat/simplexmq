# sntrup761 code from OpenSSH

## Problem

`cbits/sntrup761.c` is the C code of draft-josefsson-ntruprime-streamlined-00, an Internet-Draft that expired in November 2023, with one local change: key generation limited to 10 attempts (#1918). The copy is maintained only in simplexmq. Its arithmetic is the 2020 reference code of NTRU Prime, in which the sum is reduced after each product of a polynomial multiplication. In the current "compact" code, the products are accumulated and each coefficient is reduced once; on a Cortex-A7, eBACS measures one encapsulation and one decapsulation of the compact code at 14.6 M cycles (gcc -O2). Randomness is requested from Haskell in 1523 calls per key pair: 1522 of 4 bytes and one of 191 bytes.

## Solution

- OpenSSH's `sntrup761.c` is compiled unmodified from `cbits/openssh-portable`, a shallow git submodule of openssh-portable pinned at commit `1cc936b2fabffeac7fff14ca1070d7d7a317ab7b`; the SHA-256 of the file is `61560b7d7f0a6749090ebe807321baab5bfe7d69a861ff28e65b1b459b6549b0`. It is the compact code of SUPERCOP-20240808 by the authors of NTRU Prime, in OpenSSH since 9.9.
- `cbits/simplex_sntrup761.c` defines `INCLUDES_H` and `crypto_api_h`, the include guards of OpenSSH's `includes.h` and `crypto_api.h`, so that the preprocessor skips the content of both headers. In their place it defines `USE_SNTRUP761X25519` and the sizes of public keys and ciphertexts, declares the integer types and `crypto_hash_sha512`, SHA-512 by OpenSSL (`cbits/sha512.c`), defines `randombytes` and `explicit_bzero` as its randomness and zeroing functions, and declares the three KEM functions and the three optblocker variables of the OpenSSH file `static`, so that they have internal linkage.
- `cbits/simplex_sntrup761.c` includes the OpenSSH file and defines the three functions called from Haskell.
- `extra-source-files` of `simplexmq.cabal` lists the OpenSSH file and both headers, as it lists the files of the submodules blst, libbbs and libsecp256k1.
- The randomness of one call is one buffer: 6279 bytes for a key pair (g 3044, f 3044, rho 191) and 3044 bytes for an encapsulation (r). A draw beyond the buffer is filled with zero bytes, with which key generation ends. A key pair is accepted when exactly the whole buffer was drawn, that is when the first g is invertible. Encapsulation returns the same status; an encapsulation that did not draw exactly its whole buffer fails with an error.
- In `Bindings.hs`, each buffer is drawn from the ChaChaDRG as `ScrubbedBytes`, and its size is checked. At most 10 key generation attempts are made, each with a new buffer; then `CryptoKEMKeyGenError` is thrown, as before.
- During a call, the buffer is referenced by a static variable of `simplex_sntrup761.c`. Key generation and encapsulation therefore run under one lock in `Bindings.hs`; decapsulation runs without it. `Bindings/FFI.hs` becomes an internal module of the library.
- The Haskell randomness callback (`Bindings/RNG.hs`) is removed.
- The previous code moves to `tests/cbits/` and is compiled into the test suite only, with its own function names.
- Types and byte formats of keys, ciphertexts and shared keys are unchanged.

```mermaid
flowchart LR
  H["Bindings.hs<br/>buffer from ChaChaDRG<br/>lock, up to 10 key pair attempts"] -->|FFI| W["cbits/simplex_sntrup761.c<br/>INCLUDES_H, crypto_api_h defined<br/>macros and declarations in their place"]
  W -->|"#include"| U["cbits/openssh-portable/sntrup761.c<br/>submodule at 1cc936b2, unmodified"]
  U -->|"#include, content skipped"| S["cbits/openssh-portable/includes.h<br/>cbits/openssh-portable/crypto_api.h"]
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

1. `cbits/openssh-portable` is a submodule of openssh-portable pinned at `1cc936b2`, with `shallow = true`; no file of it is modified, and its `sntrup761.c` is compiled as part of `cbits/simplex_sntrup761.c`. The commit and the SHA-256 of `sntrup761.c` are in cbits/README.md and protocol/crypto-registry.md.
2. The types of `Simplex.Messaging.Crypto.SNTRUP761.Bindings` and of its callers are unchanged. With every random byte equal to 0x20, key generation throws `CryptoKEMKeyGenError` after 10 attempts; with every byte equal to 0, it returns a key pair at the first attempt. Key generation and encapsulation with a buffer of a wrong size fail with an error.
3. For 100 seeds of a deterministic byte stream, read in order by both implementations, the previous and the new code give equal public keys, secret keys, ciphertexts and shared keys, also for encapsulation to arbitrary public keys. Ciphertexts of each are decapsulated by the other with the secret keys of each. Modified, invalid and arbitrary ciphertexts give the same implicit rejection key in both.
4. The 100 known-answer tests of ntruprime-20201007 pass with the new code; each buffer is filled as the NIST DRBG serves the requests of the reference code: 4 bytes per coefficient, 191 bytes for rho.
5. Key pairs generated in concurrent threads equal those generated in one thread from the same bytes.
6. `/Core tests/Encryption tests/sntrup761/`, `/Core tests/Agent core tests/Double ratchet tests/` and `/XRCP/` pass in the reduced build.
7. With this change in simplex-chat, the workflows android-emu (with the 32-bit Arm core library built), ios-sim and desktop-linux pass, the CLI builds on macOS (aarch64 and x86-64) and Windows pass (the desktop core is built only for release tags), and the CLI of the current release and the CLI with this change, each as the inviter, exchange messages through a local SMP server, after which `/i` shows quantum resistant end-to-end encryption on both sides.
