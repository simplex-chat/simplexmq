# sntrup761 from libntruprime

## Problem

On phones, a key pair, an encapsulation and a decapsulation of sntrup761 together take 29 to 96 ms with the current code and 2 to 15 ms with libntruprime (Pixel 9, Pixel 2 XL, Galaxy A13 and Galaxy S9+ on AWS Device Farm). The current code is a copy of an Internet draft, kept only in this repository.

## Solution

- `cbits/libntruprime/`: the files of libntruprime-20260717 that its portable sntrup761 code compiles, and its licence files, copied unmodified from the release tarball at their paths in it, with symbolic links replaced by their targets.
- `cbits/libntruprime/SOURCE`: the version, the URL, the SHA-256 of the tarball and the SHA-256 of each file.
- `scripts/libntruprime.sh <version> <sha256>` downloads the tarball, checks its SHA-256, replaces the files listed in SOURCE with the tarball's files, rewrites SOURCE, and touches the C files that include them. Without arguments, it checks the files against SOURCE.
- CI: each build entry runs the check without arguments before it builds; `libntruprime.yml`, on pull requests and on pushes to master or stable that change SOURCE or the script, runs the script with the version and SHA-256 of SOURCE and fails when a file differs.
- `cbits/simplex_libntruprime/`: the names and headers that the build of libntruprime generates, its randomness function, SHA-512 by OpenSSL and internal linkage of the KEM functions. The cryptoint variables keep upstream's names (`ntruprime_*_optblocker`).
- The `cc-options` of the library include `-fwrapv`, as libntruprime's build compiles its code; cabal passes them to blst, libbbs and libsecp256k1 too.
- `cbits/simplex_sntrup761.c` keeps `simplex_sntrup761_keypair`, `simplex_sntrup761_enc` and `simplex_sntrup761_dec`: each call of key generation or encapsulation reads one buffer of randomness, 6,279 or 3,044 bytes, and returns 0 when it read exactly the whole buffer.
- `Bindings.hs`: one buffer per encapsulation and per key generation attempt, at most 10 attempts, under one lock. The Haskell functions, the encodings of keys and ciphertexts and the stored keys are unchanged.
- Removed: the previous C code (`cbits/sntrup761.c`, `cbits/sntrup761.h`) and its randomness callback (`Bindings/RNG.hs`).
- Tests: the fixtures of the previous code and the 100 known-answer tests run through the buffers; the aarch64 entries of the full build run the sntrup761 tests, because the cryptoint headers contain aarch64 assembly. The armeabi-v7a core library is compiled as Arm code, so the 32-bit Arm assembly of cryptoint applies there.
- Docs: cbits/README.md, the crypto registry and the CI guide.

```mermaid
flowchart LR
  H["Bindings.hs<br/>sntrup761Keypair, Enc, Dec"] -->|"buffer of 6,279 or 3,044 bytes, under one lock"| W["cbits/simplex_sntrup761.c"]
  W -->|includes| K["libntruprime/crypto_kem/sntrup761/factored/kem.c"]
  K --> G["simplex_libntruprime/*.c and *.h"]
  G -->|includes| L["libntruprime/ cores, encoders, decoders, sort, verify, cryptoint"]
  S["libntruprime/SOURCE"] --> C1["each build: SHA-256 of each file"]
  S --> C2["libntruprime.yml, when SOURCE changes: download and compare"]
  T["tests/fixtures/sntrup761<br/>known-answer tests"] --> H
```

## Acceptance

1. The files of `cbits/libntruprime/` equal the members of libntruprime-20260717.tar.gz (SHA-256 `768350cd57a9395d80545d2091ed27cd7ccf93c09b41671e4e50e053bcb0bff1`): libntruprime.yml passes.
2. `/Core tests/Encryption tests/sntrup761/` passes with the fixture files of the previous code unchanged, in the reduced build and in the full build, aarch64 entries included.
3. `/Core tests/Agent core tests/Double ratchet tests/` and `/XRCP/` pass in the reduced build.
4. With this change in simplex-chat, the workflows android-emu (with the 32-bit Arm core library built), ios-sim and desktop-linux pass, and the CLI builds on macOS and Windows pass.
5. The CLI of the current release and the CLI with this change exchange messages through a local SMP server, after which `/i` shows quantum resistant end-to-end encryption on both sides.
6. The armeabi-v7a app with this change, in an Android emulator with ARM translation, connects two of its users through a local SMP server and exchanges messages in both directions, after which both contacts send and receive with post-quantum encryption.
