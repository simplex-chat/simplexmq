# Positions in encrypted files

## Problem

The picture sandbox of simplex-chat shows a received encrypted picture without a decrypted copy: its decoders read the file at the offsets they need, backwards as well as forwards. To read at an earlier offset, it returns to a decryption state saved at or before that offset. `Simplex.Messaging.Crypto.File` has no such state, so simplex-chat builds `CFHandle` from `LC.sbInit` itself, keeps `LC.SbState` values and seeks the handle.

## Decisions

- `openFile` opens a `CryptoFile` as `withFile` does, and `closeFile` closes it; `withFile` is a bracket of the two.
- `hGetPosn` returns a `CryptoFilePosn`: the handle, its offset and the state of its stream at that offset. Its constructor is not exported.
- `hSetPosn` seeks the handle to that offset and sets that state, in one call.
- A position contains the handle it was taken from, so it returns only that handle, with its file, key and nonce.
- For a file without encryption, a position is its offset.
- `hGetTag` verifies a file whose bytes from its start to its end were read in one chain of states; returning to a position resumes the chain at its offset.
- `withFile`, `hGet`, `hPut`, `hPutTag` and `hGetTag` keep their signatures and behaviour.

```mermaid
sequenceDiagram
  participant R as reader
  participant F as CryptoFileHandle
  R->>F: openFile
  R->>F: hGet to 64 KiB
  R->>F: hGetPosn
  F-->>R: position at 64 KiB
  R->>F: hGet to 192 KiB
  R->>F: hSetPosn, position at 64 KiB
  R->>F: hGet from 64 KiB: the same plaintext
  R->>F: hGet to the end, hGetTag
  R->>F: closeFile
```

## Threat model

- A position contains the XSalsa20 and Poly1305 states, key-derived material in `ScrubbedBytes`, as the handle's own state does.
- A position is only taken from a handle, never built, so a reader cannot set a stream state of its own.
- A byte altered in the file fails `hGetTag` after reading to the end from any position before it.

## Test

- `CoreTests.CryptoFileTests`: positions taken at several offsets of an encrypted file; the reads after returning to each position equal the plaintext; the tag verifies after reading to the end from an earlier position; a flipped byte fails the tag from every position before it; a position of a closed file fails; a file without encryption returns to its offsets.
