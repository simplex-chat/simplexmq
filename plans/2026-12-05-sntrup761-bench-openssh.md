# sntrup761 timings of three implementations, with OpenSSH's code used for messages

## Problem

Branch ep/sntrup761-openssh uses OpenSSH's `sntrup761.c` for keys, messages and ratchets. Messages between an app with this code and the released apps, which use the previous code, are not tested on phones. The debug build that times the three implementations on phones (ep/sntrup761-bench) uses the previous code for messages.

## Solution

This branch is built for debug apps and is not merged. It adds to ep/sntrup761-openssh, for timing only:

- the previous implementation, `tests/cbits/sntrup761.c`, compiled into the library with its own function names, and its randomness callback `Bindings/RNG.hs`, as in released apps;
- libntruprime-20260717: `cbits/libntruprime/`, `cbits/simplex_libntruprime/` and `cbits/simplex_libntruprime.c` of ep/sntrup761-bench, unchanged; the C code of the library is compiled with `-fwrapv`;
- in `Bindings.hs`, `bufferKeypair`, `bufferEnc` and `bufferDec`, which call the wrapper of OpenSSH's or of libntruprime's code; `sntrup761KeypairWith`, `sntrup761EncWith` and `sntrup761Dec` call them with OpenSSH's wrapper;
- `sntrup761Times`, which times key generation, encapsulation and decapsulation of the previous code, of OpenSSH's code through the functions that messages use, and of libntruprime's code: one call, then N timed calls, with the average in milliseconds and the sum of the three.

simplex-chat branch ep/pq-device-timings prints these times with `/debug pq N`, OpenSSH's row labelled "used for messages".

```mermaid
flowchart LR
  CMD["/debug pq N<br/>simplex-chat"] --> T["sntrup761Times"]
  MSG["Ratchet.hs, RemoteControl<br/>keys and messages"] --> APP["sntrup761Keypair, Enc, Dec"]
  T --> APP
  T --> PREV["previousKeypair, previousEnc<br/>randomness callback, RNG.hs"]
  T --> LNPB["bufferKeypair, bufferEnc, bufferDec<br/>libntruprimeKEM"]
  APP --> OSB["bufferKeypair, bufferEnc, bufferDec<br/>openSSHKEM"]
  OSB --> OS["cbits/simplex_sntrup761.c<br/>cbits/openssh-portable/sntrup761.c"]
  LNPB --> LNP["cbits/simplex_libntruprime.c<br/>cbits/libntruprime"]
  PREV --> OLD["tests/cbits/sntrup761.c"]
```

## Acceptance

1. The files of `cbits/libntruprime/` equal the members of libntruprime-20260717.tar.gz (SHA-256 `768350cd57a9395d80545d2091ed27cd7ccf93c09b41671e4e50e053bcb0bff1`).
2. For 100 seeds of a byte stream read in order, the three implementations give equal public keys, secret keys, ciphertexts and shared keys, also for encapsulation to an arbitrary public key. Modified, arbitrary, all-zero and all-0xFF ciphertexts, and ciphertexts to another key, give equal implicit rejection keys in all three.
3. `sntrup761Times` returns the times of the previous code, of OpenSSH's code, labelled as used for messages, and of libntruprime's code.
4. `/Core tests/Encryption tests/sntrup761/`, `/Core tests/Agent core tests/Double ratchet tests/` and `/XRCP/` pass in the reduced build.
5. The debug apps for armeabi-v7a and arm64-v8a, built by android-emu from ep/pq-device-timings with this branch, print the times in Chat console, and on one phone the debug app and the released app exchange messages in both directions.
