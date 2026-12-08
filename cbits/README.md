# Streamlined NTRU Prime: sntrup761

## libntruprime

[libntruprime](./libntruprime) holds the files of a libntruprime release that its portable sntrup761 code compiles, its portable SHA-512 code, which only the C check of the fixtures compiles (OpenSSL computes SHA-512 in the library), and its licence files (`doc/license.md`, `cryptoint/LICENSE`: public domain), unmodified, at their paths in the release tarball, with symbolic links replaced by their targets. [libntruprime/SOURCE](./libntruprime/SOURCE) holds the version, the URL and the SHA-256 of the tarball, and the SHA-256 of each file.

Implementations: `crypto_kem/sntrup761/factored`; `crypto_core` `inv3sntrup761/bits64`, `invsntrup761/portable`, `mult3sntrup761/compact`, `multsntrup761/compact`, `scale3sntrup761/ref`, `weightsntrup761/ref`, `wforcesntrup761/simpler`; `crypto_decode` and `crypto_encode` `761x1531` and `761x4591` (`int16`, `portable`), the others `ref`; `crypto_verify/1039/ref`; `crypto_sort/int32/portable4`, `crypto_sort/uint32/useint32`; `cryptoint`.

[simplex_libntruprime](./simplex_libntruprime) is written for simplexmq:

- one `.c` file for each compiled libntruprime `.c` file, which sets the names of its functions (`CRYPTO_NAMESPACE`) and includes it;
- the headers that the build of libntruprime generates from its `api` files, `crypto_<operation>.h` and `crypto_<operation>_<primitive>.h`, with names prefixed by `simplex_libntruprime_`;
- `randombytes.h`: randomness from the buffer of `simplex_sntrup761.c`;
- `crypto_hash_sha512.h`: SHA-512 by OpenSSL ([sha512.c](./sha512.c));
- `crypto_kem.h`: internal linkage of the KEM functions, which `simplex_sntrup761.c` calls after including `kem.c`.

The `*_optblocker.c` files of cryptoint are compiled unmodified, so the library exports their variables under upstream's names: `ntruprime_int8_optblocker`, `ntruprime_int16_optblocker`, `ntruprime_int32_optblocker`, `ntruprime_int64_optblocker`, and `ntruprime_uint8_signed_optblocker` to `ntruprime_uint64_signed_optblocker`.

The cryptoint headers contain inline assembly for x86-64, aarch64 and 32-bit Arm; the 32-bit Arm branch applies when `__ARM_ARCH` is 6 or more and the code is not Thumb code (`crypto_int16.h`, line 56). The armeabi-v7a core library of the Android app is compiled as Arm code.

The `cc-options` of the library include `-fwrapv`, as the build of libntruprime compiles its code (`compilers/default` of the tarball). Cabal passes them to all C code of the library, blst, libbbs and libsecp256k1 included: with `-fwrapv`, signed integer overflow wraps around in two's complement.

## Calls from Haskell

[simplex_sntrup761.c](./simplex_sntrup761.c) defines the functions of [simplex_sntrup761.h](./simplex_sntrup761.h) called from [Bindings.hs](../src/Simplex/Messaging/Crypto/SNTRUP761/Bindings.hs):

- The randomness of one call is a buffer passed by the caller, 6279 bytes for a key pair and 3044 bytes for an encapsulation. Key generation reads g, 761 values of 4 bytes, until g is invertible in R/3, then f, 761 values of 4 bytes, and rho, 191 bytes; encapsulation reads 761 values of 4 bytes. A draw beyond the buffer is filled with zero bytes. From zero bytes every coefficient of g is −1, and g = −(1 + x + … + x^760) is invertible in R/3, so the draws of g end at the latest at the first draw beyond the buffer.
- Key generation and encapsulation return 0 when exactly the whole buffer was drawn, and −1 otherwise: a key pair is accepted only with 0, after at most 10 attempts, and an encapsulation with −1 fails with an error.
- During a call the buffer is referenced by a static variable, so Bindings.hs makes the calls of key generation and encapsulation under one lock.

The fixtures of the previous implementation, [tests/fixtures/sntrup761](../tests/fixtures/sntrup761), and the 100 known-answer tests of the NTRU Prime submission are checked against this code through `sntrup761KeypairWith`, `sntrup761EncWith` and `sntrup761Dec` ([CryptoTests.hs](../tests/CoreTests/CryptoTests.hs)). The fixtures are also checked in C, through the functions of `simplex_sntrup761.c`, on x86-64, i686 and armv7 as Arm and as Thumb code ([scripts/ci/sntrup761-c.sh](../scripts/ci/sntrup761-c.sh), CI guide, section "libntruprime files").

## Checks and updates

[scripts/libntruprime.sh](../scripts/libntruprime.sh) runs from the repository root:

- Without arguments, it checks the files against SOURCE: the SHA-256 of each file, and that the directory holds no other file. Each entry of the CI build runs this check before it builds.
- With a version and the SHA-256 of its tarball, it downloads the tarball, checks its SHA-256, replaces the files listed in SOURCE with the files of the tarball, rewrites SOURCE, and touches the C files that include them. [libntruprime.yml](../.github/workflows/libntruprime.yml) runs it with the version and SHA-256 of SOURCE on pull requests and on pushes to master or stable that change SOURCE or the script, and fails when a file differs.

To move to another release, the script is run with its version and the SHA-256 of its tarball, and the version is updated in [protocol/crypto-registry.md](../protocol/crypto-registry.md):

```sh
scripts/libntruprime.sh <version> <sha256>
```

Cabal compares the modification times of a C source and its object, but not of the files the source includes, so after the files of libntruprime change in a local checkout, a pull included, the files that include them are touched before the build:

```sh
touch cbits/simplex_sntrup761.c cbits/simplex_libntruprime/*.c
```
