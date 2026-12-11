# Streamlined NTRU Prime: sntrup761

The implementation of sntrup761 is the copy from this
[Internet draft](https://www.ietf.org/archive/id/draft-josefsson-ntruprime-streamlined-00.html), with two changes:

- g is drawn at most 10 times in key generation (`KeyGen_attempts`);
- the randomness of a call is passed as a buffer (section "Calls from Haskell").

## Calls from Haskell

The functions of [sntrup761.h](./sntrup761.h) are defined in [sntrup761.c](./sntrup761.c).
They are called from [Bindings.hs](../src/Simplex/Messaging/Crypto/SNTRUP761/Bindings.hs):

- The randomness of one call is a buffer passed by the caller.
  It has 6279 bytes for a key pair and 3044 bytes for an encapsulation.
- In key generation, g is drawn as 761 values of 4 bytes until g is invertible in R/3.
  Then f, 761 values of 4 bytes, and rho, 191 bytes, are drawn.
  In encapsulation, 761 values of 4 bytes are drawn.
- The draws are served from the buffer in order. A draw beyond the buffer is filled with zero bytes.
- `sntrup761_keypair` and `sntrup761_enc` return 0 when exactly the whole buffer was drawn, and −1 otherwise.
  In Bindings.hs, a key pair is accepted only with 0, after at most 10 attempts.
  An encapsulation with −1 fails with an error.

In the tests of [CryptoTests.hs](../tests/CoreTests/CryptoTests.hs), the files of
[tests/fixtures/sntrup761](../tests/fixtures/sntrup761) are regenerated and compared with the committed files:

- hashes.rsp and full.rsp: the outputs of `sntrup761Keypair`, `sntrup761Enc` and `sntrup761Dec`,
  with a ChaChaDRG seeded with the number of the case;
- kat_kem.rsp: the 100 known-answer tests of the NTRU Prime submission.
  The file is regenerated through the functions of sntrup761.h. Its URL and SHA-256 are in SOURCE.

In C, the values of full.rsp are computed from its random inputs, and kat_kem.rsp is regenerated.
This is done on x86-64, i686 and armv7 as Arm and as Thumb code, by
[scripts/ci/sntrup761-c.sh](../scripts/ci/sntrup761-c.sh) (CI guide, section "sntrup761 fixtures in C").
