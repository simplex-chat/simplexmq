# Streamlined NTRU Prime: sntrup761

[sntrup761/sntrup761.c](./sntrup761/sntrup761.c) is `sntrup761.c` of OpenSSH, unmodified:

- source: https://github.com/openssh/openssh-portable/blob/1cc936b2fabffeac7fff14ca1070d7d7a317ab7b/sntrup761.c
- commit: `1cc936b2fabffeac7fff14ca1070d7d7a317ab7b` (`$OpenBSD: sntrup761.c,v 1.9 2026/01/20`)
- SHA-256: `61560b7d7f0a6749090ebe807321baab5bfe7d69a861ff28e65b1b459b6549b0`

OpenSSH generates this file with `sntrup761.sh` from the compact sntrup761 code of SUPERCOP-20240808, cryptoint 20240806 and the SUPERCOP sort code. The code is in the public domain.

The file is compiled as part of [simplex_sntrup761.c](./simplex_sntrup761.c), which defines the functions of [simplex_sntrup761.h](./simplex_sntrup761.h) called from Haskell. These files are written for simplexmq:

- `sntrup761/includes.h` and `sntrup761/crypto_api.h`, included by the OpenSSH file: the integer types, the sizes, SHA-512 by OpenSSL ([sha512.c](./sha512.c)), the randomness and zeroing functions of `simplex_sntrup761.c`, and internal linkage of the functions and variables declared by the OpenSSH file.
- `simplex_sntrup761.c`: the randomness of one call is a buffer passed by the caller, 6279 bytes for a key pair and 3044 bytes for an encapsulation. A draw beyond the buffer is filled with zero bytes, with which key generation ends. A key pair is accepted when exactly the whole buffer was drawn. During a call the buffer is referenced by a static variable, so [Bindings.hs](../src/Simplex/Messaging/Crypto/SNTRUP761/Bindings.hs) makes the calls of key generation and encapsulation under one lock.

To compare the file with its source:

```sh
curl -fsSL https://raw.githubusercontent.com/openssh/openssh-portable/1cc936b2fabffeac7fff14ca1070d7d7a317ab7b/sntrup761.c | cmp - cbits/sntrup761/sntrup761.c
```

The previous implementation, the C code of [draft-josefsson-ntruprime-streamlined-00](https://www.ietf.org/archive/id/draft-josefsson-ntruprime-streamlined-00.html) with key generation limited to 10 attempts, is in [tests/cbits](../tests/cbits). It is compiled into the test suite only, where the two implementations are compared.
