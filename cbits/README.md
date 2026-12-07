# Streamlined NTRU Prime: sntrup761

`openssh-portable` is a shallow git submodule of [openssh/openssh-portable](https://github.com/openssh/openssh-portable). Its file `sntrup761.c` is compiled unmodified:

- source: https://github.com/openssh/openssh-portable/blob/1cc936b2fabffeac7fff14ca1070d7d7a317ab7b/sntrup761.c
- commit: `1cc936b2fabffeac7fff14ca1070d7d7a317ab7b` (`$OpenBSD: sntrup761.c,v 1.9 2026/01/20`)
- SHA-256: `61560b7d7f0a6749090ebe807321baab5bfe7d69a861ff28e65b1b459b6549b0`

OpenSSH generates this file with `sntrup761.sh` from the compact sntrup761 code of SUPERCOP-20240808, cryptoint 20240806 and the SUPERCOP sort code. The code is in the public domain.

The file is compiled as part of [simplex_sntrup761.c](./simplex_sntrup761.c), which defines the functions of [simplex_sntrup761.h](./simplex_sntrup761.h) called from Haskell:

- Before it includes the OpenSSH file, `simplex_sntrup761.c` defines `INCLUDES_H` and `crypto_api_h`, the include guards of OpenSSH's `includes.h` and `crypto_api.h`, so that the preprocessor skips the content of both headers. In their place it defines `USE_SNTRUP761X25519` and the sizes of public keys and ciphertexts, declares the integer types and `crypto_hash_sha512`, SHA-512 by OpenSSL ([sha512.c](./sha512.c)), defines `randombytes` and `explicit_bzero` as its randomness and zeroing functions, and declares the three KEM functions and the three optblocker variables of the OpenSSH file `static`, so that they have internal linkage.
- The randomness of one call is a buffer passed by the caller, 6279 bytes for a key pair and 3044 bytes for an encapsulation. A draw beyond the buffer is filled with zero bytes. From zero bytes every coefficient of g is −1, and g = −(1 + x + … + x^760) is invertible in R/3, so the draws of g end at the latest at the first draw beyond the buffer. Key generation and encapsulation return 0 when exactly the whole buffer was drawn, and −1 otherwise: a key pair is accepted only with 0, and an encapsulation with −1 fails with an error. During a call the buffer is referenced by a static variable, so [Bindings.hs](../src/Simplex/Messaging/Crypto/SNTRUP761/Bindings.hs) makes the calls of key generation and encapsulation under one lock.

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

Cabal compares the modification times of a C source and its object, but not of the files the source includes, so after every change of the submodule's commit in a local checkout, a pull included, `simplex_sntrup761.c` is touched before the build:

```sh
touch cbits/simplex_sntrup761.c
```

The previous implementation, the C code of [draft-josefsson-ntruprime-streamlined-00](https://www.ietf.org/archive/id/draft-josefsson-ntruprime-streamlined-00.html) with key generation limited to 10 attempts, is in [tests/cbits](../tests/cbits). It is compiled into the test suite only, where the two implementations are compared.
