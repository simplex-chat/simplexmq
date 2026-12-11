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
- `sntrup761_keypair` returns 0 when exactly the whole buffer was drawn, and −1 otherwise.
  In Bindings.hs, a key pair is accepted only with 0, after at most 10 attempts.
