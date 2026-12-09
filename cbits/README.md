# Streamlined NTRU Prime: sntrup761

The implementation of sntrup761 is the portable code of a [libntruprime](https://libntruprime.cr.yp.to) release,
unmodified (section "libntruprime"), with the randomness of a call passed as a buffer (section "Calls from Haskell").

## Calls from Haskell

The functions of [sntrup761.h](./sntrup761.h), called from [Bindings.hs](../src/Simplex/Messaging/Crypto/SNTRUP761/Bindings.hs), are defined in [sntrup761.c](./sntrup761.c):

- The randomness of one call is a buffer passed by the caller: 6279 bytes for a key pair, 3044 bytes for an encapsulation.
- In key generation, g is drawn as 761 values of 4 bytes until g is invertible in R/3; then f, 761 values of 4 bytes, and rho, 191 bytes, are drawn.
  In encapsulation, 761 values of 4 bytes are drawn.
- The draws are served from the buffer in order. A draw beyond the buffer is filled with zero bytes.
  From zero bytes, every coefficient of g is −1, and g = −(1 + x + … + x^760) is invertible in R/3,
  so the draws of g end at the latest at the first draw beyond the buffer.
- `sntrup761_keypair` and `sntrup761_enc` return 0 when exactly the whole buffer was drawn, and −1 otherwise.
  In Bindings.hs, a key pair is accepted only with 0, after at most 10 attempts, and an encapsulation with −1 fails with an error.
- In Bindings.hs, key generation and encapsulation are called under one lock, so that the C code may keep the position in the buffer in static variables.
  The position and the remaining count are static variables of sntrup761.c,
  as libntruprime's `randombytes` takes no context.

The fixtures in [tests/fixtures/sntrup761](../tests/fixtures/sntrup761) and the 100 known-answer tests of the NTRU Prime submission are checked through `sntrup761KeypairWith`, `sntrup761EncWith` and `sntrup761Dec` ([CryptoTests.hs](../tests/CoreTests/CryptoTests.hs)).
The fixtures are also checked in C, through the functions of sntrup761.h, on x86-64, i686 and armv7 as Arm and as Thumb code ([scripts/ci/sntrup761-c.sh](../scripts/ci/sntrup761-c.sh), CI guide, section "sntrup761 fixtures in C").

## libntruprime

- [libntruprime-20260717](./libntruprime-20260717): the release tarball, extracted unmodified, with its symbolic links.
- [libntruprime-SOURCE](./libntruprime-SOURCE): the URL and the SHA-256 of the tarball.
- [scripts/libntruprime.sh](../scripts/libntruprime.sh): the tarball is downloaded, and its SHA-256 is checked.
  Then it is extracted to a temporary folder and compared with the release folder by `diff -r`.
- [simplex_libntruprime](./simplex_libntruprime): the output of the generator, never edited by hand.
- [scripts/libntruprime-generate.py](../scripts/libntruprime-generate.py): the generator, from the release folder.

In the build of libntruprime, the files of each implementation are linked into a build directory,
and headers are generated from the `api` file of the release.
The same parts are written as files by the generator:

- `<operation>_<primitive>_<implementation>/`: the `.c` and `.h` files of the implementation,
  with symbolic links resolved, so that each `.c` file includes its own `params.h`;
- `<operation>_<primitive>.c`: the symbol prefix of the primitive (`CRYPTO_NAMESPACE`),
  the generic sizes that its code uses, and the `.c` file of its implementation;
- `crypto_<operation>.h`, `crypto_<operation>_<primitive>.h`: the names, sizes and prototypes of the `api` file,
  as the build of libntruprime writes them, with the prefix `simplex_libntruprime`;
- `crypto_kem.h`: the KEM functions with internal linkage, called from the functions of sntrup761.h;
- `crypto_hash_sha512.h`: SHA-512 by OpenSSL ([sha512.c](./sha512.c));
- `randombytes.h`: randomness from the buffer of the call (`draw_random` of sntrup761.c).

A symbolic link of the release is never read by the build: on Windows, git checks links out as text files.
Included through its link target, an implementation file would include a `params.h` template
of the release's `src` folder.

Implementations:

- `crypto_kem/sntrup761/factored`;
- `crypto_core`: `inv3sntrup761/bits64`, `invsntrup761/portable`, `mult3sntrup761/compact`, `multsntrup761/compact`,
  `scale3sntrup761/ref`, `weightsntrup761/ref`, `wforcesntrup761/simpler`;
- `crypto_decode`: `761x1531/int16`, `761x4591/int16`, the others `ref`;
- `crypto_encode`: `761x1531/portable`, `761x4591/portable`, the others `ref`;
- `crypto_verify/1039/ref`;
- `crypto_sort/int32/portable4`, `crypto_sort/uint32/useint32`;
- `cryptoint`.

Each implementation file is a separate translation unit, as in the build of libntruprime.
`crypto_kem/sntrup761/factored` is included in sntrup761.c.
The `*_optblocker.c` files of cryptoint are compiled from the release folder,
so their variables are exported under upstream's names:

- `ntruprime_int8_optblocker` to `ntruprime_int64_optblocker`;
- `ntruprime_uint8_signed_optblocker` to `ntruprime_uint64_signed_optblocker`.

The cryptoint headers contain inline assembly for x86-64, aarch64 and 32-bit Arm.
The 32-bit Arm branch is used when `__ARM_ARCH` is 6 or more and the code is not Thumb code (`crypto_int16.h`, line 56).
The armeabi-v7a core library of the Android app is compiled as Arm code.

The `cc-options` of the library include `-fwrapv`, the option of the libntruprime code in its own build
(`compilers/default` of the release).
They are passed to all C code of the library, blst, libbbs and libsecp256k1 included:
with `-fwrapv`, signed integer overflow wraps around in two's complement.

## Checks and updates

In steps of the ubuntu-24.04 x86-64 entry of [build.yml](../.github/workflows/build.yml)
(CI guide, section "libntruprime files"):

- the generator is run in every run, and the step fails when its output differs from the committed files;
- scripts/libntruprime.sh is run when the release folder, SOURCE or the scripts changed.

To move to another release, from the repository root:

1. the new release is extracted into `cbits/libntruprime-<version>`, and the previous folder is removed;
2. `cbits/libntruprime-SOURCE` is set to the URL and the SHA-256 of the new tarball,
   and `SRC` of the generator to the new folder;
3. `scripts/libntruprime-generate.py` is run;
4. the version is updated in simplexmq.cabal, in this file
   and in [protocol/crypto-registry.md](../protocol/crypto-registry.md).

Cabal compares the modification times of a C source and its object, but not of the files the source includes.
So after the files of libntruprime change in a local checkout, a pull included,
the C files that include them are touched before the build:

```sh
touch cbits/sntrup761.c cbits/simplex_libntruprime/*.c
```
