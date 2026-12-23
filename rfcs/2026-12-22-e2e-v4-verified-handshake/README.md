# ProVerif models of the end-to-end handshake, versions 3 and 4

These are symbolic models of the setup of SimpleX end-to-end encryption, companion to [the RFC](../2026-12-22-e2e-v4-verified-handshake.md):

- version 3 as implemented when the RFC was written;
- version 4 as the RFC specifies it.

They state the security properties of the handshake (the RFC's threat model, S1-S7) as ProVerif queries and check them. They are not run in CI.

## Files

| File | Content |
|---|---|
| primitives.pvl | types, primitives, encodings, the release of X448 keys in phase 1 |
| v3.pvl | version 3, paths 1 and 2 |
| v4.pvl | version 4, paths 1 and 2 |
| v4-address.pvl | version 4, path 3 (address with key sets) |
| v4-renegotiation.pvl | version 4, path 4 (renegotiation) |
| dh-check.pvl | the check of DH results (R7), with and without it |
| step.pvl | one generic ratchet step, versions 3 and 4 |
| *.pv | one group of queries with its scenario; the first comment gives its run.sh command |
| run.sh | runs one model; writes out/<model>.log |

## Running

ProVerif 2.05. `run.sh` takes a model and its libraries, and uses the `proverif` in `PATH` or the one named in the `PROVERIF` variable:

```sh
./run.sh v4-agreement.pv primitives v4
PROVERIF=/path/to/proverif ./run.sh v4-agreement.pv primitives v4
```

The results below were produced with the nixpkgs build of ProVerif 2.05. Run times are wall-clock on a shared 4-core machine: v3-honest and the `*-secrecy` models take one to two hours, the others seconds to a few minutes.

## What is modelled

Each party of the RFC's threat model is an attacker capability. A setup on paths 1-3 is modelled up to the offering party's completion:

```mermaid
sequenceDiagram
  participant O as Offering party
  participant A as Attacker: link channel, routers, network
  participant R as Replying party
  O->>A: offer: queues, client data, range maximum, K1, K2, KEM key
  A->>R: offer, possibly changed
  Note over R: keys; initial keys; first sending root step; event ReplySent
  R->>A: reply: chosen version, K1, K2, KEM parameters; first message (header, body)
  A->>O: reply and first message, possibly changed
  Note over O: initial keys from the kept offer; header; first receiving root step; body; version check; event OfferDone
```

The first message is `agentConnInfoReply` (paths 1-2) or the `encConnInfo` of `agentContactRequest` (path 3): its header, under the header key, carries the replying party's maximum, its DH ratchet key and its KEM parameters, and its body is under the message key of the first root step. On path 4 the first message is `EREADY`. Path 2 is path 1 with the roles of the address, covered by the path-1 model as the attacker controls both channels.

| Library | Offering party | Replying party |
|---|---|---|
| v3.pvl | creator of a link (path 1) or requester (path 2): offer with a KEM key | joining party, KEM on: encapsulates to the offer's KEM key, or proposes its own when the offer has none |
| v4.pvl | as above, maximum 4 | as above, maximum 4 |
| v4-address.pvl | address owner with two key sets, an earlier one and the newest recorded as published, with the maxima and KEM keys each query file sets; it answers requests with either | requester, maximum 4 |
| v4-renegotiation.pvl | party whose key hash is not greater: receiving ratchet, checks the first `EREADY` | other party: sending ratchet, sends `EREADY`; maxima 3 or 4, or 4 in `-version`; honest parties always propose a KEM key in path 4 |

## Attacker models

| Scenario | Files | Attacker |
|---|---|---|
| agreement, keys, version check | *-agreement, *-keys, *-version, *-witness, v3-honest, v4-address, v4-address-kem, v4-renegotiation | active on the link channel, the routers and the network; reads and replaces every message, the per-queue encrypted ones included; X448 and sntrup761 hold |
| record now, decrypt later | *-secrecy | as above in phase 0; in phase 1, after every setup, it receives every X448 private key of every session; sntrup761 holds |
| sntrup761 broken | *-kem-broken | as above, with every KEM private key from the start; X448 holds |

A query premise with the same transcript code in the offering and the replying event states that the users compared equal codes.

## Primitives, as ideal

- X448: Diffie-Hellman in a prime-order group, `exp(exp(g, x), y) = exp(exp(g, y), x)`. Low-order points are modelled only in dh-check.pvl: one point whose DH output is the all-zero value.
- sntrup761: a KEM with the weakest binding. The shared secret is chosen by the encapsulating party and is independent of the encapsulation key and of the ciphertext, so whoever knows a secret encapsulates it to any key. The version-4 proofs therefore do not depend on a binding property of sntrup761. Decapsulation of a ciphertext made for another key fails, as in the protocol the two parties' keys then differ and the next AEAD decryption fails.
- HKDF-SHA512, SHA3-256 and SHA-256: random oracles. The three 32-byte parts of a 96-byte HKDF output are three independent functions.
- AES-256-GCM: an ideal AEAD. IVs, padding and the counters PN and Ns (0 in the first message) are omitted.
- Encodings: injective and typed (`set ignoreTypes = false`); the RFC's encodings are length-prefixed or tagged.

## Correspondence with the RFC

| RFC (ABNF, derivation) | Model |
|---|---|
| `setupTranscript = suite "O" offer "R" reply` | `transcript(suite, offer, reply)` |
| `suiteX448`, `suiteX448Sntrup761` | constants; sntrup761 when the setup has a KEM secret |
| `invitationOffer = "I" offerQueues offerClientData offerE2E` | `offerI(q, cd, max, K1, K2, kem)`; q and cd are opaque values per offer |
| `addressOffer = "C" offerQueues offerClientData ratchetKeyId offerE2E` | `offerC(q, cd, id, max, K1, K2, kem)` |
| `offerE2E = e2eMaxVersion e2eDhKey e2eDhKey kemParams` | `max, K1, K2, kemKey(pk)` or `noKem` |
| `reply = e2eChosenVersion e2eDhKey e2eDhKey kemParams` | `reply(v, K1, K2, kemAcc(ct, pk))`, `reply(v, K1, K2, kemProp(pk))` or `reply(v, K1, K2, noKem)` |
| `renegotiationTranscript = suiteX448 "O" keyMessage "R" keyMessage` | `renTranscript(suiteX448, ...)`, ordered by role |
| `keyMessage = e2eVersion e2eDhKey e2eDhKey kemParams maxVersion` | `keyMsg(v3, K1, K2, kemProp(pk) or noKem, max)` |
| `th = SHA3-256(transcript)` | `sha3(transcript(...))` |
| `ikm = dh1 \|\| dh2 \|\| dh3 [\|\| ss]` | `ikm(dh1, dh2, dh3, none or some(ss))` |
| `"SimpleXX3DH"`, `"SimpleXX3DHv4" \|\| th` | `infoX3dhV3`, `infoX3dhV4(th)` |
| `stepContext`, `label \|\| SHA3-256(stepContext)` | `stepCtx(dhSnd, dhRcv, none or kemCtx(pk, ct))`, `infoRootV4(sha3(ctx))`, `infoRootKemV4(sha3(ctx))` |
| `"SimpleXRootRatchet"` (version 3) | `infoRootV3` |
| associated data `pub(replyK1) \|\| pub(offerK1)` | `ad(R1, O1)` |
| current code `SHA-256(associated data)` | `sha256(ad(R1, O1))` |
| transcript code `SHA3-256("SimpleXTranscriptCode" \|\| th)` | `sha3(tcode(th))` |
| header `maxVersion dhPublicKey kemParams prevMsgCount msgCount` | `hdr(max, DH ratchet key, kem)` |

The offer of the model is the canonical offer of the RFC (servers by key hash, ranges by maxima). Two forms of one link give the same term; the attacker changes canonical fields. The short-link checks (R1) are outside the model.

## Outside the model

- The offering party's confirmation and the ratchet steps after each side's first root step; step.pvl checks one general step (R3) from a given state.
- The synchronization states of renegotiation, the refusal of version 3, the option of version 4 and returns between releases, storage, and service requests.
- Path 3: the record of publication, the three kept key sets and their removal; the model's owner holds two key sets, the newest recorded as published.
- Path 4: the replying party's check of the offering party's `EREADY`; the order of the key hashes, chosen by the attacker for each party (more behaviours than the protocol).
- A compromised device, and side channels.

## Results

"Proved": ProVerif proves the query for unbounded sessions. "Attack": ProVerif finds a derivation and reconstructs a trace (out/<model>.log). "Reachable": the sanity query's events occur together in one trace, so the property queries are not vacuous.

The attack and witness queries fix the fields that the change in their statement leaves alone, so that each trace shows that change only. An attack on such a query is an attack on the general property.

### By party of the threat model

Query names refer to the tables below.

| Party | Property | Version 3 | Version 4 |
|---|---|---|---|
| Attacker on the link channel, or reading link data | With codes compared, the setup is verified as a whole: keys, versions, KEM keys, queues | fails: KEM key removed or range maximum changed, codes equal (v3-agreement W1, W2) | holds (v4-agreement A1; v4-address A1) |
| | Without codes, a changed offer gives different keys on the two sides | fails: equal initial keys with the KEM key removed (v3-keys T1) | holds (v4-keys T1); a removed KEM key or a lowered maximum stops the setup (v4-witness W1, W2; v4-address-witness W1, W2) |
| | A lowered version is refused, also without codes | — | holds (v4-version V1; v4-address-version V1) |
| Attacker holding a connection's queue keys | With codes compared, a renegotiation is verified as a whole | — | holds (v4-renegotiation A1) |
| | A renegotiation below the lower of the two maxima is refused | — | holds (v4-renegotiation-version V1) |
| The other party of the connection | An all-zero DH output is refused (one low-order point; the initial keys and the first root step) | fails (dh-check-v3 Z1-Z3) | holds (dh-check-v4 Z1-Z3) |
| Recorder who breaks X448 later | With codes compared, the first message stays secret | fails (v3-secrecy P1) | holds (v4-secrecy P1, P2; v4-address-secrecy P1, P2) |
| | With a passive attacker on the link channel, the first message stays secret | holds (v3-secrecy P3) | holds (v4-secrecy P3) |
| | The initial keys depend on the KEM secret, its key and its ciphertext | fails: re-encapsulation (v3-keys K1); such a setup is not completed (v3-honest K2) | holds (v4-keys K1) |
| | The keys of each ratchet step with a KEM secret depend on that secret, its key and its ciphertext; each step's keys depend on its DH keys | the secret holds (step-v3 P); the KEM key and ciphertext fail, re-encapsulation (step-v3 R3a); the DH keys hold (step-v3 R3b) | holds (step-v4 P, R3a, R3b, R3c) |
| Recorder who breaks the KEM, or sntrup761 broken | With codes compared, the first message stays secret | holds (v3-kem-broken B1) | holds (v4-kem-broken B1; agreement and key binding too, B2, B3) |
| Routers | A request through an earlier key set without the newest key set's KEM key, while the requester proposes one, is refused | — | holds (v4-address-kem KR1) |
| | A request through an earlier key set at a version below the newest key set's maximum and the requester's is refused | — | holds (v4-address-version V1) |
| | Setups and key messages are end-to-end encrypted per queue | the routers are part of the attacker of every row above | the same |

### By query

| Query file | Statement | Version 3 | Version 4 |
|---|---|---|---|
| v3-agreement S0 | a setup with a KEM secret completes | reachable | — |
| v3-agreement W1 | the offering party completes a setup, with equal codes, after the KEM key was removed from its offer (TOB-SMPLXCHAT-2) | attack | — |
| v3-agreement W2 | the same after the offer's range maximum was changed (TOB-SMPLXCHAT-2) | attack | — |
| v3-agreement A5 | equal codes imply equal X448 keys of the offer and reply | proved | — |
| v3-keys K1 | equal initial keys with a KEM secret, for offers that differ at most in the KEM key, imply the same KEM key and ciphertext (TOB-SMPLXCHAT-1) | attack | — |
| v3-keys T1 | equal initial keys, for offers that differ at most in the KEM parameters, imply equal offers and replies (TOB-SMPLXCHAT-1, 2) | attack | — |
| v3-honest K2 | without codes, an offering party that completes a setup with a KEM secret with an honest replying party has the KEM key and ciphertext that party used | proved | — |
| v3-secrecy P1 | X448 broken later, equal codes, a KEM key offered, the replying party proposing a KEM key for the offer without it, the offer otherwise unchanged: its first message stays secret | attack | — |
| v3-secrecy P3 | X448 broken later, a passive attacker on the link channel: the first message stays secret | proved | — |
| v3-kem-broken B1 | sntrup761 broken, equal codes: the first message stays secret | proved | — |
| v4-agreement S0 | a version-4 setup with a KEM secret completes | — | reachable |
| v4-agreement A1 | equal transcript codes imply equal offers and replies: versions, X448 keys, KEM key and ciphertext, queues, client data (S2) | — | proved |
| v4-keys K1 | equal initial keys with a KEM secret imply the same KEM key and ciphertext | — | proved |
| v4-keys T1 | equal initial keys imply equal offers and replies (S1, replaced queues) | — | proved |
| v4-version V1 | an offering party that completes a setup with an honest replying party of maximum 4 agrees on version 4 (S3, paths 1-2) | — | proved |
| v4-version V0 | the same before the version check, for an offer that reached the replying party with its range maximum or KEM key changed, the offer otherwise unchanged | — | attack |
| v4-witness W1 | without codes, no setup completes whose honest replying party answered an offer with the KEM key removed (S1) | — | proved |
| v4-witness W2 | the same for the offer's range maximum lowered (S1) | — | proved |
| v4-secrecy P1, P2 | X448 broken later, equal codes of a version-4 setup with a KEM key offered: the first message stays secret (S4) | — | proved |
| v4-secrecy P3 | X448 broken later, a passive attacker on the link channel | — | proved |
| v4-kem-broken B1-B3 | sntrup761 broken: the first message stays secret; equal codes and equal initial keys imply equal offers and replies | — | proved |
| v4-address S0 | a version-4 request with a KEM secret completes | — | reachable |
| v4-address A1 | equal transcript codes imply equal offers and replies, the key set ID included | — | proved |
| v4-address-version V1 | an owner that completes a request of an honest requester of maximum 4 agrees on version 4, whichever key set is served (S3, S7) | — | proved |
| v4-address-kem KR1 | the owner completes no request through an earlier key set without a KEM key in which an honest requester proposes one (S7) | — | proved |
| v4-address-witness W1, W2 | without codes, no request completes whose honest requester answered a key set with the KEM key removed or the range maximum lowered | — | proved |
| v4-address-secrecy P1, P2 | X448 broken later, equal codes of a version-4 request with a KEM key in the key set: the first message stays secret (S4) | — | proved |
| v4-renegotiation S0 | a version-4 renegotiation completes | — | reachable |
| v4-renegotiation A1 | equal transcript codes imply equal key messages, maxima and proposed KEM keys included (S5) | — | proved |
| v4-renegotiation-version V1 | an offering party that completes a renegotiation with an honest replying party of maximum 4 agrees on version 4 (S3, S5, path 4) | — | proved |
| dh-check Z1 | an offering party completes a setup with all-zero dh1 and dh3, from a low-order K2 in the reply (TOB-SMPLXCHAT-69) | attack | proved |
| dh-check Z2 | an offering party completes a setup with an all-zero output in its first receiving root step, from a low-order DH ratchet key (TOB-SMPLXCHAT-69) | attack | proved |
| dh-check Z3 | a replying party sends its first message under keys from all-zero outputs, from a low-order K2 in the offer (TOB-SMPLXCHAT-69) | attack | proved |

dh-check's "version 3" is the implementation without the all-zero check; the RFC adds the check to version 3 as well. The version-3 attacks have reconstructed traces in out/<model>.log; reproduce them with `run.sh`.

### One generic ratchet step (R3)

step.pvl models one root-key derivation, the sending step of one party and the receiving step of the other, from a state the attacker chooses: it sets the root key and the peer keys that the sending party holds, delivers the header fields, and receives the step's X448 private keys at once; sntrup761 holds.

| Query file | Statement | Version 3 | Version 4 |
|---|---|---|---|
| step S0 | a sending and a receiving step derive the same keys from the same context | reachable | reachable |
| step R3a | equal keys of two steps with a KEM secret imply the same DH keys, KEM key and ciphertext | attack: the step's secret encapsulated again to another KEM key (TOB-SMPLXCHAT-1) | proved |
| step R3b | equal keys of two steps without a KEM secret imply the same DH keys | proved | proved |
| step R3c | a step with a KEM secret and a step without one never derive equal keys | proved | proved |
| step P | the keys of a step with a KEM secret for an honest KEM key stay secret, with the root key and the X448 private keys known | proved | proved |

In the protocol, the KEM key a sending party holds comes from an encrypted header; the model gives the attacker that state, so R3a is the binding of the derivation alone.

## Run times

Wall-clock seconds, up to four models at a time, on a shared 4-core machine.

| Model | s | Model | s |
|---|---|---|---|
| v3-agreement | 20 | v4-agreement | 49 |
| v3-keys | 19 | v4-keys | 43 |
| v3-honest | 4396 | v4-version | 74 |
| v3-secrecy | 4300 | v4-witness | 59 |
| v3-kem-broken | 23 | v4-secrecy | 3609 |
| dh-check-v3 | 369 | v4-kem-broken | 58 |
| dh-check-v4 | 80 | v4-address | 129 |
| step-v3 | under 1 | step-v4 | under 1 |
| | | v4-address-version | 124 |
| | | v4-address-kem | 122 |
| | | v4-address-witness | 129 |
| | | v4-address-secrecy | 6466 |
| | | v4-renegotiation | 37 |
| | | v4-renegotiation-version | 7 |
