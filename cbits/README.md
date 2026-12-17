# Streamlined NTRU Prime: sntrup761

The implementation of sntrup761 is the portable code of a [libntruprime](https://libntruprime.cr.yp.to) release,
unmodified (section "libntruprime").
The randomness of a call is passed as a buffer (section "Calls from Haskell").

## Fixtures

The files of [tests/fixtures/sntrup761](../tests/fixtures/sntrup761) (CI guide, section "sntrup761 fixture files"):

- kat_kem.rsp: the known-answer tests of the package named in [SOURCE](../tests/fixtures/sntrup761/SOURCE),
  byte for byte.
  In [scripts/sntrup761-kat.sh](../scripts/sntrup761-kat.sh), run from the repository root,
  the package is downloaded, its SHA-256 is checked, and its file is compared with kat_kem.rsp.
- hashes.rsp and full.rsp: the random inputs and the outputs of key generation, encapsulation and decapsulation,
  with a ChaChaDRG seeded with the number of the case.
  hashes.rsp contains the SHA-256 of each value of cases 0 to 99, full.rsp the values of cases 0 to 9.
  In the fixtures test with `SNTRUP761_WRITE_FIXTURES=1`, both files are written instead of compared:

```sh
cabal build --enable-tests --ghc-options=-O0 simplexmq-test
SNTRUP761_WRITE_FIXTURES=1 "$(cabal list-bin simplexmq-test --ghc-options=-O0)" \
  -m 'sntrup761/should match the fixtures' --fail-on=empty
```

## Calls from Haskell

The functions of [sntrup761.h](./sntrup761.h) are defined in [sntrup761.c](./sntrup761.c).
They are called from [Bindings.hs](../src/Simplex/Messaging/Crypto/SNTRUP761/Bindings.hs):

- The randomness of one call is a buffer passed by the caller.
  It has 6279 bytes for a key pair and 3044 bytes for an encapsulation.
- In key generation, g is drawn as 761 values of 4 bytes until g is invertible in R/3.
  Then f, 761 values of 4 bytes, and rho, 191 bytes, are drawn.
  In encapsulation, 761 values of 4 bytes are drawn.
- The draws are served from the buffer in order. A draw beyond the buffer is filled with zero bytes.
  From zero bytes, every coefficient of g is −1, and g = −(1 + x + … + x^760) is invertible in R/3.
  So the draws of g end at the latest at the first draw beyond the buffer.
- `sntrup761_keypair` returns 0 when exactly the whole buffer was drawn, and −1 otherwise.
  In Bindings.hs, a key pair is accepted only with 0, after at most 10 attempts.
- The position in the buffer and the remaining count are static variables of sntrup761.c,
  as libntruprime's `randombytes` takes no context.
  In [FFI.hs](../src/Simplex/Messaging/Crypto/SNTRUP761/Bindings/FFI.hs), key generation and encapsulation
  are called under one lock, also from the tests.

## libntruprime

- [libntruprime](./libntruprime): the submodule
  [simplex-chat/libntruprime](https://github.com/simplex-chat/libntruprime).
  Its folder `libntruprime-20260717`, the release folder, is the release tarball, extracted unmodified,
  with its symbolic links.
  Its folder `simplex_libntruprime` contains the files generated from the release for this repository.
  Its README.md states how these files are generated and how the release was verified, Debian's copy included.
- [libntruprime-SOURCE](./libntruprime-SOURCE): the URL and the SHA-256 of the tarball.
- [scripts/libntruprime.sh](../scripts/libntruprime.sh): the tarball is downloaded, and its SHA-256 is checked.
  Then it is extracted to a temporary folder and compared with the release folder by `diff -r --no-dereference`.

The KEM of libntruprime includes three headers of this folder:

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

### Verification of the release

The verification of the release folder and of the generated files is stated in the README.md of the submodule:
the comparison with the tarball and with Debian's copy of the release,
libntruprime's own build and tests, and the comparison of the generated files with the files of that build.

In this repository, CI checks the commit of the submodule (section "Checks and updates"):
the release folder is compared with the tarball of libntruprime-SOURCE,
the generator of the submodule is run again, and libntruprime's own tests are run on the code as compiled here.

## Checks and updates

In steps of the ubuntu-24.04 x86-64 entry of [build.yml](../.github/workflows/build.yml)
(CI guide, section "libntruprime files"):

- the generator of the submodule is run in every run, and the step fails when its output differs from its files;
- scripts/libntruprime.sh is run when the commit of the submodule, SOURCE or the script changed;
- libntruprime's own tests are run on x86-64, i686, armv7 and aarch64, with the library compiled as in simplexmq.cabal,
  by gcc and, on x86-64, armv7 as Arm code and aarch64, also by clang,
  when the library, its build or the test script changed (CI guide, section "libntruprime's tests").

To move to another release:

1. in simplex-chat/libntruprime, the new release is committed, and then the files generated from it,
   as its README.md states;
2. the submodule `cbits/libntruprime` is set to the commit of the generated files,
   and `cbits/libntruprime-SOURCE` to the URL and the SHA-256 of the new tarball;
3. the version is updated in simplexmq.cabal, in this file
   and in [protocol/crypto-registry.md](../protocol/crypto-registry.md).

Cabal compares the modification times of a C source and its object, but not of the files the source includes.
So after the files of libntruprime change in a local checkout, a pull or a submodule update included,
the C files that include them are touched before the build:

```sh
touch cbits/sntrup761.c cbits/libntruprime/simplex_libntruprime/*.c
```
