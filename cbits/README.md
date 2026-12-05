# Streamlined NTRU Prime: sntrup761

`openssh-portable` is a shallow git submodule of [openssh/openssh-portable](https://github.com/openssh/openssh-portable). Its file `sntrup761.c` is compiled unmodified:

- source: https://github.com/openssh/openssh-portable/blob/1cc936b2fabffeac7fff14ca1070d7d7a317ab7b/sntrup761.c
- commit: `1cc936b2fabffeac7fff14ca1070d7d7a317ab7b` (`$OpenBSD: sntrup761.c,v 1.9 2026/01/20`)
- SHA-256: `61560b7d7f0a6749090ebe807321baab5bfe7d69a861ff28e65b1b459b6549b0`

OpenSSH generates this file with `sntrup761.sh` from the compact sntrup761 code of SUPERCOP-20240808, cryptoint 20240806 and the SUPERCOP sort code. The code is in the public domain.

The file is compiled as part of [simplex_sntrup761.c](./simplex_sntrup761.c), which defines the functions of [simplex_sntrup761.h](./simplex_sntrup761.h) called from Haskell:

- Before it includes the OpenSSH file, `simplex_sntrup761.c` defines `INCLUDES_H` and `crypto_api_h`, the include guards of OpenSSH's `includes.h` and `crypto_api.h`, so that the preprocessor skips the content of both headers. In their place it defines `USE_SNTRUP761X25519` and the sizes of public keys and ciphertexts, declares the integer types and `crypto_hash_sha512`, SHA-512 by OpenSSL ([sha512.c](./sha512.c)), defines `randombytes` and `explicit_bzero` as its randomness and zeroing functions, and declares the three KEM functions and the three optblocker variables of the OpenSSH file `static`, so that they have internal linkage.
- The randomness of one call is a buffer passed by the caller, 6279 bytes for a key pair and 3044 bytes for an encapsulation. A draw beyond the buffer is filled with zero bytes, with which key generation ends. A key pair is accepted when exactly the whole buffer was drawn. During a call the buffer is referenced by a static variable, so [Bindings.hs](../src/Simplex/Messaging/Crypto/SNTRUP761/Bindings.hs) makes the calls of key generation and encapsulation under one lock.

To check the commit and the file:

```sh
git submodule status cbits/openssh-portable
sha256sum cbits/openssh-portable/sntrup761.c
```

To move the pin, the new commit is checked out in the submodule and added, and the commit and the SHA-256 are updated here and in [protocol/crypto-registry.md](../protocol/crypto-registry.md). Cabal compares the modification times of a C source and its object, but not of the files the source includes, so `simplex_sntrup761.c` is touched for a local build:

```sh
git -C cbits/openssh-portable fetch --depth 1 origin <commit>
git -C cbits/openssh-portable checkout <commit>
git add cbits/openssh-portable
touch cbits/simplex_sntrup761.c
```

The previous implementation, the C code of [draft-josefsson-ntruprime-streamlined-00](https://www.ietf.org/archive/id/draft-josefsson-ntruprime-streamlined-00.html) with key generation limited to 10 attempts, is in [tests/cbits](../tests/cbits).

## Implementations compiled for device timings

The app uses the code of OpenSSH. The previous implementation and the code of libntruprime are compiled into the library only to be timed beside it on devices and compared with it in tests (`sntrup761Times`, `bufferKeypair`, `bufferEnc` and `bufferDec` in [Bindings.hs](../src/Simplex/Messaging/Crypto/SNTRUP761/Bindings.hs)). The previous implementation is called as in released apps, with randomness drawn from ChaChaDRG in each call of its randomness callback. libntruprime is called with one buffer of randomness per operation, as OpenSSH's code is, by [simplex_libntruprime.c](./simplex_libntruprime.c).

### libntruprime

[libntruprime](./libntruprime) holds the files of libntruprime-20260717 that its portable sntrup761 code compiles, unmodified, at their paths in the tarball, with symbolic links replaced by their targets:

- source: https://libntruprime.cr.yp.to/libntruprime-20260717.tar.gz
- SHA-256 of the tarball: `768350cd57a9395d80545d2091ed27cd7ccf93c09b41671e4e50e053bcb0bff1`
- licence: public domain (`doc/license.md` of the tarball)

Implementations: `crypto_kem/sntrup761/factored`; `crypto_core` `inv3sntrup761/bits64`, `invsntrup761/portable`, `mult3sntrup761/compact`, `multsntrup761/compact`, `scale3sntrup761/ref`, `weightsntrup761/ref`, `wforcesntrup761/simpler`; `crypto_decode` and `crypto_encode` `761x1531` and `761x4591` (`int16`, `portable`), the others `ref`; `crypto_verify/1039/ref`; `crypto_sort/int32/portable4`, `crypto_sort/uint32/useint32`; `cryptoint` 20250414.

[simplex_libntruprime](./simplex_libntruprime) is written for simplexmq:

- one `.c` file for each compiled libntruprime `.c` file, which sets the names of its functions (`CRYPTO_NAMESPACE`) and includes it;
- the headers that the build of libntruprime generates from its `api` file, `crypto_<operation>.h` and `crypto_<operation>_<primitive>.h`, with names prefixed by `simplex_libntruprime_`;
- `randombytes.h`: randomness from the buffer of `simplex_libntruprime.c`;
- `crypto_hash_sha512.h`: SHA-512 by OpenSSL ([sha512.c](./sha512.c));
- `crypto_kem.h`: internal linkage of the KEM functions, which `simplex_libntruprime.c` calls after including `kem.c`.

The C code of the library is compiled with `-fwrapv`, as the build of libntruprime compiles it (`compilers/default` of the tarball).

```sh
curl -fsSLO https://libntruprime.cr.yp.to/libntruprime-20260717.tar.gz
echo "768350cd57a9395d80545d2091ed27cd7ccf93c09b41671e4e50e053bcb0bff1  libntruprime-20260717.tar.gz" | sha256sum -c
tar -xzf libntruprime-20260717.tar.gz
(cd cbits/libntruprime && find . -type f) | while read -r f; do cmp "libntruprime-20260717/$f" "cbits/libntruprime/$f"; done
```
