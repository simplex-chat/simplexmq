# Streamlined NTRU Prime: sntrup761

`openssh-portable` is a shallow git submodule of [openssh/openssh-portable](https://github.com/openssh/openssh-portable). Its file `sntrup761.c` is compiled unmodified:

- source: https://github.com/openssh/openssh-portable/blob/1cc936b2fabffeac7fff14ca1070d7d7a317ab7b/sntrup761.c
- commit: `1cc936b2fabffeac7fff14ca1070d7d7a317ab7b` (`$OpenBSD: sntrup761.c,v 1.9 2026/01/20`)
- SHA-256: `61560b7d7f0a6749090ebe807321baab5bfe7d69a861ff28e65b1b459b6549b0`

OpenSSH generates this file with `sntrup761.sh` from the compact sntrup761 code of SUPERCOP-20240808, cryptoint 20240806 and the SUPERCOP sort code. The code is in the public domain.

The file is compiled as part of [simplex_sntrup761.c](./simplex_sntrup761.c), which defines the functions of [simplex_sntrup761.h](./simplex_sntrup761.h) called from Haskell:

- Before it includes the OpenSSH file, `simplex_sntrup761.c` defines `INCLUDES_H` and `crypto_api_h`, the include guards of OpenSSH's `includes.h` and `crypto_api.h`, so that both headers are empty where the OpenSSH file includes them. In their place it declares the integer types, the sizes, SHA-512 by OpenSSL ([sha512.c](./sha512.c)), the randomness and zeroing functions, and internal linkage of the functions and variables declared by the OpenSSH file.
- The randomness of one call is a buffer passed by the caller, 6279 bytes for a key pair and 3044 bytes for an encapsulation. A draw beyond the buffer is filled with zero bytes, with which key generation ends. A key pair is accepted when exactly the whole buffer was drawn. During a call the buffer is referenced by a static variable, so [Bindings.hs](../src/Simplex/Messaging/Crypto/SNTRUP761/Bindings.hs) makes the calls of key generation and encapsulation under one lock.

To check the commit and the file:

```sh
git submodule status cbits/openssh-portable
sha256sum cbits/openssh-portable/sntrup761.c
```

To move the pin, the new commit is checked out in the submodule and added, and the commit and the SHA-256 are updated here and in [protocol/crypto-registry.md](../protocol/crypto-registry.md):

```sh
git -C cbits/openssh-portable fetch --depth 1 origin <commit>
git -C cbits/openssh-portable checkout <commit>
git add cbits/openssh-portable
```

The previous implementation, the C code of [draft-josefsson-ntruprime-streamlined-00](https://www.ietf.org/archive/id/draft-josefsson-ntruprime-streamlined-00.html) with key generation limited to 10 attempts, is in [tests/cbits](../tests/cbits). It is compiled into the test suite only, where the two implementations are compared.
