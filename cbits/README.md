# Streamlined NTRU Prime: sntrup761

The implementation of sntrup761 is the portable code of a [libntruprime](https://libntruprime.cr.yp.to) release, unmodified (section "libntruprime").

## Calls from Haskell

The functions of [sntrup761.h](./sntrup761.h), called from [Bindings.hs](../src/Simplex/Messaging/Crypto/SNTRUP761/Bindings.hs), are defined in [sntrup761.c](./sntrup761.c):

- The randomness of one call is a buffer passed by the caller: 6279 bytes for a key pair, 3044 bytes for an encapsulation.
- In key generation, g is drawn as 761 values of 4 bytes until g is invertible in R/3; then f, 761 values of 4 bytes, and rho, 191 bytes, are drawn.
  In encapsulation, 761 values of 4 bytes are drawn.
- The draws are served from the buffer in order. A draw beyond the buffer is filled with zero bytes.
  From zero bytes, every coefficient of g is −1, and g = −(1 + x + … + x^760) is invertible in R/3, so the draws of g end at the latest at the first draw beyond the buffer.
- `sntrup761_keypair` and `sntrup761_enc` return 0 when exactly the whole buffer was drawn, and −1 otherwise.
  In Bindings.hs, a key pair is accepted only with 0, after at most 10 attempts, and an encapsulation with −1 fails with an error.
- During a call, the position in the buffer is kept in static variables, so in Bindings.hs key generation and encapsulation are called under one lock.

The fixtures in [tests/fixtures/sntrup761](../tests/fixtures/sntrup761) and the 100 known-answer tests of the NTRU Prime submission are checked through `sntrup761KeypairWith`, `sntrup761EncWith` and `sntrup761Dec` ([CryptoTests.hs](../tests/CoreTests/CryptoTests.hs)).
The fixtures are also checked in C, through the functions of sntrup761.h, on x86-64, i686 and armv7 as Arm and as Thumb code ([scripts/ci/sntrup761-c.sh](../scripts/ci/sntrup761-c.sh), CI guide, section "sntrup761 fixtures in C").

## libntruprime

[libntruprime](./libntruprime) holds the files of a libntruprime release that its portable sntrup761 code compiles, and its licence files (`doc/license.md`, `cryptoint/LICENSE`: public domain), unmodified, at their paths in the release tarball, with symbolic links replaced by their targets.
[libntruprime/SOURCE](./libntruprime/SOURCE) holds the version, the URL and the SHA-256 of the tarball, and the SHA-256 of each file.

Implementations: `crypto_kem/sntrup761/factored`; `crypto_core` `inv3sntrup761/bits64`, `invsntrup761/portable`, `mult3sntrup761/compact`, `multsntrup761/compact`, `scale3sntrup761/ref`, `weightsntrup761/ref`, `wforcesntrup761/simpler`; `crypto_decode` and `crypto_encode` `761x1531` and `761x4591` (`int16`, `portable`), the others `ref`; `crypto_verify/1039/ref`; `crypto_sort/int32/portable4`, `crypto_sort/uint32/useint32`; `cryptoint`.

[sntrup761.c](./sntrup761.c) is the one translation unit of this code, and includes each compiled libntruprime `.c` file:

- Before each file, the generic name of its operation, such as `crypto_decode`, is defined as the name of its primitive, such as `crypto_decode_761x1531`.
  `crypto_decode_STRBYTES` and `crypto_verify_BYTES` are defined as the size of the primitive.
- `params_H` is undefined before each file whose `params.h` has this include guard, as the `params.h` of each implementation directory has the same guard.
- The static functions `mullo` and `mulhi` of `crypto_decode/761x4591`, `F3_freeze` of `crypto_core/mult3sntrup761` and `Fq_freeze` of `crypto_core/multsntrup761` are renamed, as functions with the same names are defined in earlier files.
- `crypto_sort/int32` and `crypto_core/inv3sntrup761` are included before the files in which `p`, `q` and `w` are defined as macros, as these names are variable names in them.

All functions of the libntruprime code have internal linkage.
In the `*_optblocker.c` files of cryptoint, variables with external linkage are defined under upstream's names: `ntruprime_int8_optblocker`, `ntruprime_int16_optblocker`, `ntruprime_int32_optblocker`, `ntruprime_int64_optblocker`, and `ntruprime_uint8_signed_optblocker` to `ntruprime_uint64_signed_optblocker`.

The libntruprime files include by name headers that are generated in the build of libntruprime, or provided by librandombytes.
In their place, the headers in [simplex_libntruprime](./simplex_libntruprime) are included:

| Files | Content |
|---|---|
| `crypto_core.h`, `crypto_decode.h`, `crypto_encode.h`, `crypto_sort.h`, `crypto_verify.h` | the function of an operation, with internal linkage, under the name that sntrup761.c defines before each file |
| `crypto_core_inv3sntrup761.h`, `crypto_core_invsntrup761.h`, `crypto_core_mult3sntrup761.h`, `crypto_core_multsntrup761.h`, `crypto_core_scale3sntrup761.h`, `crypto_core_weightsntrup761.h`, `crypto_core_wforcesntrup761.h`, `crypto_decode_761x1531.h`, `crypto_decode_761x3.h`, `crypto_decode_761x4591.h`, `crypto_decode_761xint16.h`, `crypto_decode_761xint32.h`, `crypto_decode_int16.h`, `crypto_encode_761x1531.h`, `crypto_encode_761x1531round.h`, `crypto_encode_761x3.h`, `crypto_encode_761x4591.h`, `crypto_encode_761xfreeze3.h`, `crypto_encode_761xint16.h`, `crypto_encode_int16.h`, `crypto_sort_int32.h`, `crypto_sort_uint32.h`, `crypto_verify_1039.h` | the function of a primitive, with internal linkage, and the size of the primitive where the code uses it |
| `crypto_kem.h` | the KEM functions, with internal linkage, called from the functions of sntrup761.h |
| `crypto_hash_sha512.h` | SHA-512 by OpenSSL ([sha512.c](./sha512.c)) |
| `randombytes.h` | randomness from the buffer of the call (`draw_random` of sntrup761.c) |

The cryptoint headers contain inline assembly for x86-64, aarch64 and 32-bit Arm; the 32-bit Arm branch is used when `__ARM_ARCH` is 6 or more and the code is not Thumb code (`crypto_int16.h`, line 56). The armeabi-v7a core library of the Android app is compiled as Arm code.

The `cc-options` of the library include `-fwrapv`, the option of the libntruprime code in its own build (`compilers/default` of the tarball). They are passed to all C code of the library, blst, libbbs and libsecp256k1 included: with `-fwrapv`, signed integer overflow wraps around in two's complement.

## Checks and updates

[scripts/libntruprime.sh](../scripts/libntruprime.sh) is run from the repository root:

- Without arguments, the files are checked against SOURCE: the SHA-256 of each file, and that the directory holds only the listed files and SOURCE.
- With a version and the SHA-256 of its tarball, the tarball is downloaded and its SHA-256 is checked, the files listed in SOURCE are replaced with the files of the tarball, SOURCE is rewritten, and sntrup761.c is touched.

In job libntruprime of [build.yml](../.github/workflows/build.yml), required by all-ok, the check is run, and the update is run with the version and SHA-256 of SOURCE when SOURCE or the script changed; the job fails when a file differs (CI guide, section "libntruprime files").

To move to another release, the script is run with its version and the SHA-256 of its tarball, and the version is updated in [protocol/crypto-registry.md](../protocol/crypto-registry.md):

```sh
scripts/libntruprime.sh <version> <sha256>
```

Cabal compares the modification times of a C source and its object, but not of the files the source includes, so after the files of libntruprime change in a local checkout, a pull included, sntrup761.c is touched before the build:

```sh
touch cbits/sntrup761.c
```
