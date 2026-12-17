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

- [libntruprime-20260717](./libntruprime-20260717): the release tarball, extracted unmodified, with its symbolic links.
- [libntruprime-SOURCE](./libntruprime-SOURCE): the URL and the SHA-256 of the tarball.
- [scripts/libntruprime.sh](../scripts/libntruprime.sh): the tarball is downloaded, and its SHA-256 is checked.
  Then it is extracted to a temporary folder and compared with the release folder by `diff -r --no-dereference`.
- [simplex_libntruprime](./simplex_libntruprime): the output of the generator, never edited by hand.
- [scripts/libntruprime-generate.py](../scripts/libntruprime-generate.py): the generator, from the release folder.

In the build of libntruprime, the files of each implementation are linked into a build directory,
and headers are generated from the `api` file of the release.
The same parts are written as files by the generator:

- `<operation>_<primitive>_<implementation>/`: the `.c` and `.h` files of the implementation,
  with symbolic links resolved, so that each `.c` file includes its own `params.h`;
- `<operation>_<primitive>_<implementation>/crypto_<operation>.h`, `crypto_<operation>_<primitive>.h`:
  the names, sizes and prototypes of the `api` file, as the build of libntruprime writes them,
  with the prefix `simplex_libntruprime`;
- `<operation>_<primitive>.c`: the symbol prefix of the primitive (`CRYPTO_NAMESPACE`)
  and the `.c` file of its implementation;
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

- The tarball is identified by its URL and SHA-256 in [libntruprime-SOURCE](./libntruprime-SOURCE).
- libntruprime's releases are published without signatures.
- The release folder equals Debian's copy of the release,
  [`libntruprime_0~20260717.orig.tar.xz`](https://snapshot.debian.org/file/8e15991cbf1eb7a3738f16d859f9f2bfafeb06a3)
  of Debian unstable since 21 July 2026, with SHA-256 fc373ae1d5cbc672012a1d20beb056104dc2aac079d51aff300dd3f9c55bca68.
  Its extraction has the git tree ef9515884cd82ede682bbcb073bd1ca050454a46, the tree of the release folder.
- Debian's files of a version are listed at
  `https://snapshot.debian.org/mr/package/libntruprime/0~<version>-1/srcfiles?fileinfo=1`.

The comparison with Debian's copy is repeated from the repository root.
The last two commands print the same tree:

```sh
curl -fsSL -o /tmp/libntruprime-debian.tar.xz https://snapshot.debian.org/file/8e15991cbf1eb7a3738f16d859f9f2bfafeb06a3
echo "fc373ae1d5cbc672012a1d20beb056104dc2aac079d51aff300dd3f9c55bca68  /tmp/libntruprime-debian.tar.xz" \
  | shasum -a 256 -c
mkdir -p /tmp/libntruprime-debian
tar -xJf /tmp/libntruprime-debian.tar.xz -C /tmp/libntruprime-debian
git -C /tmp/libntruprime-debian init -q
git -C /tmp/libntruprime-debian add -A -f
git -C /tmp/libntruprime-debian write-tree --prefix='libntruprime-0~20260717/'
git rev-parse HEAD:cbits/libntruprime-20260717
```

- The generated folder has the git tree a31fed611bbe7502357e83adea41dcb35ebfccaf.
- In CI, the generated folder is regenerated and compared with the committed files,
  in step "Regenerate the files of cbits/simplex_libntruprime".
- In CI, the release folder is compared with the tarball, in step
  "Compare the libntruprime release folder with the tarball when it, SOURCE or the scripts changed".
- libntruprime's own tests, with the checksums of the release, are run in CI (CI guide, section "libntruprime's tests").

## Checks and updates

In steps of the ubuntu-24.04 x86-64 entry of [build.yml](../.github/workflows/build.yml)
(CI guide, section "libntruprime files"):

- the generator is run in every run, and the step fails when its output differs from the committed files;
- scripts/libntruprime.sh is run when the release folder, SOURCE or the scripts changed;
- libntruprime's own tests are run on x86-64, i686, armv7 and aarch64, with the library compiled as in simplexmq.cabal,
  by gcc and, on x86-64, armv7 as Arm code and aarch64, also by clang,
  when the library, its build or the test script changed (CI guide, section "libntruprime's tests").

To move to another release, from the repository root:

1. the new release is extracted into `cbits/libntruprime-<version>`, and the previous folder is removed;
   when Debian has the new release, the folder is compared with Debian's copy,
   and section "Verification of the release" is updated;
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
