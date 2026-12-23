---
Proposed: 2026-12-22
Protocol: pqdr (e2e encryption version 4), agent protocol v8
---

# End-to-end encryption version 4: verified handshake

## Problem

The security code that users compare is the SHA-256 hash of the ratchet's associated data, which is one X448 public key of each party. The initial keys are derived from the three X448 DH outputs and the KEM shared secret. The KEM key and ciphertext, the version range of the offer and the queues of the invitation are inputs of neither. So a party that can alter an invitation on its way to the joining party can remove its KEM key, or, when the offer includes a later version, lower its version range. The connection still works: finding no KEM key, a joining party with post-quantum encryption on only proposes one, so the messages it sends before it receives one from the other party, its profile included, are encrypted without a post-quantum secret, while both codes still match. Users who compare the codes do not see that the setup was changed, and those messages lose their protection against traffic recorded now and decrypted later.

The key derivations have three further properties:

- The KEM key and ciphertext are inputs of no key derivation, of the setup or of a ratchet step, so the keys depend on a binding property of the KEM: they are equal for another KEM key or ciphertext with the same shared secret.
- The derivations with and without a KEM secret differ only by the length of their input.
- X448 outputs are not checked, so a party can send a key whose DH output is all zero, and that DH output is then not a secret input of the keys.

The Trail of Bits review reported these issues (TOB-SMPLXCHAT-1, 2, 9 and 69).

## Solution

In version 4, the key derivations and the security code of a connection depend on its whole setup:

- The initial keys are derived with the hash of a setup transcript as context: the offer as created, with its queues, versions, X448 keys and KEM key, and the reply, with the chosen version, X448 keys and KEM parameters. When the offer is changed in transit, the two parties derive different keys, so the setup fails.
- A second security code is computed from the same hash, so users who compare equal codes confirm the whole setup, post-quantum keys included.
- Each derivation of the root key also depends on the DH public keys of its step and, with a KEM secret, on the KEM key and ciphertext, so the keys differ for another KEM key or ciphertext, whatever the binding properties of the KEM.
- The first field of the transcript is a label of the cipher suite, and the label of each step differs with and without a KEM secret, so the two kinds of derivation are separated by their labels.
- An all-zero X448 output is refused, in versions 3 and 4, so each accepted DH output is a secret input of the keys.
- The offering party refuses a setup agreed below the lower of the two parties' maximum versions, so a version lowered in transit by the link channel or a router is refused, also when codes are not compared (S3).

The messages, the ratchet algorithm, the header and body encryption, X448 and sntrup761 are unchanged. Version 4 is negotiated as other versions are; setups with earlier releases are made at version 3, and existing connections are kept at version 3 until the user renegotiates them.

## Design

Notation: `||` is concatenation; `DH(a, b)` is the X448 output of a public and a private key (56 bytes); `pub(k)` is a raw public key (56 bytes for X448, 1158 for sntrup761); `HKDF(salt, ikm, info, n)` is HKDF-SHA512; `SHA3-256` is SHA3 with a 256-bit output. ABNF names without a definition here are defined in [agent-protocol.md](../protocol/agent-protocol.md) and [pqdr.md](../protocol/pqdr.md).

### Roles and setup paths

The offering party sends its keys first; the replying party creates its keys from them.

| Path | Offering party | Offer | Replying party | Reply |
|---|---|---|---|---|
| 1. One-time link | creator of the link | `invitationConnReq`, in the link or its short link data | joining party | `sndE2EEncryptionParams` of `agentConfirmation` |
| 2. Address without a key set | requester | the requester's `connReq` in `agentInvitation` | address owner, on accepting the request | `sndE2EEncryptionParams` of `agentConfirmation` |
| 3. Address with a key set | address owner | `contactConnReq` of the address's fixed link data, with the key set of the request from `addressRatchetKeys` (or the full link's `e2e` and `rk`) | requester | `sndE2EEncryptionParams` of `agentContactRequest` |
| 4. Renegotiation | the party whose key hash is not greater | its `agentRatchetKey` | the party whose key hash is greater | its `agentRatchetKey` |

The key hash of a ratchet key message is `SHA-256(pub(k1) || pub(k2))` of its two X448 keys. On paths 1-3, the first message under the new keys is the reply's encrypted `agentConnInfoReply` (or `agentServiceRequest`), and the setup is completed with the offering party's `agentConfirmation`. On path 4, it is `EREADY`, sent first by the replying party.

### Versions

```abnf
e2eVersion = version ; 3 or 4, Word16
```

- An offer has a version range; on path 3, the range of the key set.
- The reply's chosen version is the lower of the offer's maximum and the replying party's maximum, when it is within the offer's range.
- Version 4 is used when the offer and the choice are both made with maximum 4.
- A ratchet created at version 4 uses the version-4 derivations for its lifetime. A ratchet created at version 3 uses the version-3 derivations, also after message headers raise its current version.

### Setup transcript

The transcript of a setup on paths 1-3:

```abnf
setupTranscript = suite %s"O" offer %s"R" reply

suite = suiteX448 / suiteX448Sntrup761
suiteX448 = %s"SimpleXE2Ev4X448" ; a setup without a KEM shared secret
suiteX448Sntrup761 = %s"SimpleXE2Ev4X448SNTRUP761" ; a setup with a KEM shared secret

offer = invitationOffer / addressOffer
invitationOffer = %s"I" offerQueues offerClientData offerE2E ; paths 1 and 2
addressOffer = %s"C" offerQueues offerClientData ratchetKeyId offerE2E ; path 3
ratchetKeyId = shortString ; the ID of the address key set, as in link data
offerQueues = length 1*offerQueue
offerQueue = smpClientMaxVersion serverKeyHash senderId smpDhPublicKey optQueueMode
smpClientMaxVersion = version
optQueueMode = %s"0" / (%s"1" queueMode)
offerClientData = %s"0" / (%s"1" largeString)
offerE2E = e2eMaxVersion e2eDhKey e2eDhKey kemParams
e2eMaxVersion = version

reply = e2eChosenVersion e2eDhKey e2eDhKey kemParams
e2eChosenVersion = version
```

The suite labels are raw bytes without a length prefix. Each party encodes the offer from its own data: the offering party from the offer as it created it and kept it with its keys, the replying party from the offer as it parsed it. In this encoding:

- a server is entered by its key hash, without its hosts and port;
- a version range is entered by its maximum: minimum versions are raised in parsing, while a maximum is changed only when it is below the minimum supported version;
- the link scheme and the agent version range are left out;
- a queue without a mode is entered with the contact mode, as link data parsing sets it;
- every other value is entered as it is in the connection request.

On path 3, the client data is that of the address's connection request in its fixed link data; the profile and the other user data are outside the transcript. The reply's queues are sent in `agentConnInfoReply`, under the new keys.

The transcript of a renegotiation (path 4), with the offering party's key message first:

```abnf
renegotiationTranscript = suiteX448 %s"O" keyMessage %s"R" keyMessage
keyMessage = e2eVersion e2eDhKey e2eDhKey kemParams maxVersion ; rcvE2EEncryptionParams and maxVersion of ratchetInfo
```

The keys of a renegotiation are derived without a KEM shared secret, as KEM keys are only proposed in `agentRatchetKey`; the proposed KEM keys are in the transcript.

The transcript hash: `th = SHA3-256(setupTranscript)` or `th = SHA3-256(renegotiationTranscript)`.

### Initial keys

With the offer's X448 keys `offerK1`, `offerK2` and the reply's X448 keys `replyK1`, `replyK2`:

```
dh1 = DH(offerK1, replyK2)
dh2 = DH(offerK2, replyK1)
dh3 = DH(offerK2, replyK2)
ikm = dh1 || dh2 || dh3 [|| ss] ; ss: the KEM shared secret, when the reply has a ciphertext for the offer's KEM key

version 3: (hk, nhk, RK) = HKDF(64 zero bytes, ikm, "SimpleXX3DH", 96)
version 4: (hk, nhk, RK) = HKDF(64 zero bytes, ikm, "SimpleXX3DHv4" || th, 96)
```

`hk`, `nhk` and the root key `RK` are used as in version 3. The associated data is `pub(replyK1) || pub(offerK1)` in both versions, and `rcVCPQ = HKDF(64 zero bytes, ikm, "SimpleXVerifyCode", 32)` is unchanged.

### Ratchet steps

Each derivation of the root key, including the one made when the party that sends first creates its ratchet:

```
version 3: (RK', CK, NHK) = HKDF(RK, dh [|| ss], "SimpleXRootRatchet", 96)

version 4: stepContext = pub(dhSnd) || pub(dhRcv) [|| pub(kemKey) || kemCiphertext]
           label = "SimpleXRootRatchetv4"     ; without a KEM shared secret
                 / "SimpleXRootRatchetKEMv4"  ; with a KEM shared secret ss
           (RK', CK, NHK) = HKDF(RK, dh [|| ss], label || SHA3-256(stepContext), 96)
```

- `dh` is the DH output of the step.
- `dhSnd` is the DH ratchet key of the party that sends with the derived chain, `dhRcv` that of the other party. The sending party computes `DH(dhRcv, dhSnd private)` with its new key; the receiving party computes `DH(dhSnd, dhRcv private)` with the key from the header.
- `kemKey` is the encapsulation key to which `kemCiphertext` was encapsulated, and `ss` its shared secret; a key proposed in an earlier step and kept until it is answered is included in the same way.
- `RK'`, `CK` and `NHK` are used as in version 3; `KDF_CK`, the header, the AES-256-GCM encryption and the associated data are unchanged.

### Security codes

| Code | Value | Connections |
|---|---|---|
| Current code | `SHA-256(associated data)` | every connection |
| Post-quantum code | `rcVCPQ` | ratchets that have it |
| Transcript code | `SHA3-256("SimpleXTranscriptCode" \|\| th)`, 32 bytes | version-4 connections |

The two parties of one setup compute one transcript code. The apps show the transcript code of a version-4 connection and the current code of other connections; badges and link signatures stay bound to the current code. With the codes, the agent returns whether a version-3 connection can be upgraded: the agent's own maximum is 4, and the maximum in the header of the other party's last message is 4 or higher. The app then offers to renegotiate the connection.

### Version check

The offering party refuses a setup:

- when the reply's chosen version is outside the range of its kept offer or, on path 3, of the key set of the request;
- when `agreed < min(offerMax, headerMax)`, where `agreed` is the chosen version, `headerMax` is `maxVersion` in the header of the other party's first message under the new keys, and `offerMax` is:
  - on paths 1 and 2, the maximum of the offer kept with its keys;
  - on path 3, the maximum of the newest key set recorded as published, or 3 when none is recorded;
  - on path 4, the party's own maximum, sent in its `ratchetInfo`;
- on path 3, when the newest key set recorded as published has a KEM key, the request is made with an earlier key set without one, and the reply proposes a KEM key.

The check is made on setups agreed at versions 3 and 4; on path 4 by both parties. The header of a party's first message in a setup has the maximum fixed with its keys. The ratchet decryption returns `maxVersion` of each decrypted header, which is `headerMax` for the first message under new keys and is kept per ratchet as the other party's last maximum.

### Check of DH results

An all-zero X448 output is refused: each of `dh1`, `dh2`, `dh3`, and `dh` of each ratchet step, in versions 3 and 4. A refused setup is not completed; a message whose ratchet step is refused is not delivered.

### Links and address key sets

- A short link is refused when the key hash of its server differs from that of the server of the first queue in its link data, as a link with another host or sender ID is refused. A short link whose server is shortened to its host is completed from the preset servers before it is resolved.
- When a version-4 invitation offers a KEM key, the key is in the full link and in the short link data.
- `addressRatchetKeys` and the full link's `e2e` and `rk` are encoded as in version 3. A key set is published with the version range of its creation.
- Key sets are ordered by creation, and a key set is recorded as published when the router accepts the link data that contains it. The owner keeps every key set sent for publication until three newer ones are recorded as published, answers a request made with a kept key set, and refuses a request made with a removed one.

### Renegotiation

```abnf
ratchetInfo = [answeredKeyHash [maxVersion]] *OCTET
maxVersion = version ; the sender's maximum e2e version; absent: 3
```

A `ratchetInfo` that cannot be parsed is read as one without `answeredKeyHash` and with maximum 3.

- The keys in `agentRatchetKey` keep version 3 in `rcvE2EEncryptionParams`; the sender's maximum is in `ratchetInfo`.
- Each party creates the new ratchet at the lower of its own maximum and the other party's maximum.
- When the other party's first message under the new ratchet is refused by the version check, the party uses that ratchet neither to decrypt nor to send, and its state becomes Required, in which "Fix connection" is offered; the other party stays Agreed until it receives a new ratchet key message.

### Errors

| Case | Error | Synchronization state |
|---|---|---|
| Version check, paths 1-3 | `A_VERSION` | unchanged |
| Transcripts differ between the two parties | `A_CRYPTO RATCHET_HEADER`: the header of the first message under the new keys cannot be decrypted | the setup is not completed |
| All-zero DH output in a setup | `A_CRYPTO RATCHET_HEADER` | the setup is not completed |
| All-zero DH output in a ratchet step | `A_CRYPTO RATCHET_HEADER`: a message that cannot be decrypted | Required |
| Refused renegotiation | `A_CRYPTO RATCHET_SYNC` | Required |

### Compatibility with version 3

- An agent of an earlier release offers and accepts version 3 only. It parses ranges up to 4 and chooses version 3, skips `maxVersion` in `ratchetInfo`, and raises a ratchet's current version only up to its own maximum.
- A setup with such an agent is made at version 3, with the version-3 derivations and code.
- Existing connections are kept at version 3, with their codes and verifications, until the user renegotiates them.
- An offer of version 4 only is refused by agents of earlier releases with `A_VERSION`.

## Threat model

The main threat is an adversary that records traffic now to decrypt it later with a quantum computer. A compromised device is out of scope. An unverified connection is trusted on first use: comparing security codes is the authentication step.

Version 3, today:

| Party | Can | Cannot |
|---|---|---|
| Link channel: an attacker on the channel where a link is shared, or that reads its link data | Substitute the whole link. Remove the KEM key of an invitation: the messages that the joining party sends before it receives one from the other party have no post-quantum secret, and the codes still match (TOB-SMPLXCHAT-1, 2) | Change the X448 keys of a link and keep the setup working with equal codes |
| Queue keys: an attacker with the queue keys of a connection | Read and modify the messages of those queues at the queue layer | Decrypt the messages of a connection whose current security codes the users compared |
| Other party: the other party of the connection | Send any keys, including keys with an all-zero DH output (TOB-SMPLXCHAT-69) | Affect connections other than its own |
| Recorder: an adversary that records traffic, with a future quantum computer | Decrypt recorded messages whose keys have no KEM secret: setups made without one, and the messages sent before a KEM secret is agreed | Decrypt messages whose keys depend on a KEM secret, without breaking sntrup761 |
| Routers | Drop, delay or reorder messages; store and serve link data | Read setups and messages, which are encrypted end to end |

Version 4: the same parties, with the properties that hold. Each property is checked by the ProVerif models in [2026-12-22-e2e-v4-verified-handshake](2026-12-22-e2e-v4-verified-handshake/README.md); their README states what is modelled and the simplifications.

| ID | Party | Property | Verified by |
|---|---|---|---|
| S1 | Link channel | When the offer of a version-4 setup is changed in transit, the two parties derive different keys, and the offering party does not complete the setup | ProVerif: v4-keys T1; v4-witness W1, W2 and v4-address-witness W1, W2 for a removed KEM key and a lowered maximum |
| S2 | Link channel | Equal transcript codes imply equal transcripts: the same offer, as created, and the same reply | ProVerif: v4-agreement A1; v4-address A1 |
| S3 | Link channel, routers | When both parties offer and choose with maximum 4, a setup is completed only at version 4 | ProVerif: v4-version V1; v4-address-version V1; v4-renegotiation-version V1 |
| S4 | Recorder | The keys of a version-4 setup with a KEM secret, and of each step with a KEM secret, are secret without breaking sntrup761, and they differ for another KEM key or ciphertext with the same secret | ProVerif: v4-secrecy P1, P2; v4-address-secrecy P1, P2; v4-keys K1; step-v4 P, R3a |
| S5 | Queue keys | With codes compared, a version-4 renegotiation is verified as a whole: both key messages with their maxima, so a lower agreed version is detected | ProVerif: v4-renegotiation A1; v4-renegotiation-version V1 |
| S6 | Other party | An all-zero DH output is refused in setups and steps, versions 3 and 4 | Tests: DoubleRatchetTests; ProVerif, with one low-order point, initial keys and first root steps: dh-check-v4 Z1-Z3 |
| S7 | Routers | A request through an earlier key set of an address is refused when the version agreed through it is lower than the highest version common to the newest key set recorded as published and the requester, or when that key set has a KEM key and the request's key set has none while the requester proposes one | ProVerif: v4-address-version V1; v4-address-kem KR1 |

## Open points

1. **The offer on path 3.** a) The connection request of the fixed link data with the key set of the request and its key ID. b) The request of the full link. Recommended: a, as both forms then give one offer.
2. **Service requests on path 3.** a) Made at version 4, as other requests on path 3. b) Kept at version 3. Recommended: a, as they use the same keys and setup.

## Implementation notes

In the first release, version 4 is supported and version 3 is used, with the version check and the check of DH results; testers turn version 4 on with an option in Developer tools. Version 4 is turned on in a later release, and the refusal of version 3 for new connections in a release after it. A user can go back one release and keep every connection, as version-4 ratchets are understood by the release before the one in which version 4 is turned on. The plan, with rules R1-R17 and the open questions, is in [plans/2026-12-03-e2e-v4-bound-handshake](../plans/2026-12-03-e2e-v4-bound-handshake/1-people.md).

## Relation to the security review

| Finding | What version 4 changes |
|---|---|
| TOB-SMPLXCHAT-1 | The KEM key and ciphertext of the setup and of each ratchet step are inputs of the key derivation |
| TOB-SMPLXCHAT-2 | The whole setup is in the transcript code: versions, keys, KEM parameters, queues and role labels |
| TOB-SMPLXCHAT-4 | Both ratchet key messages, with their maxima, are in the renegotiation's transcript and code |
| TOB-SMPLXCHAT-6 | The SMP client version and the queue mode of each queue of the offer are in the transcript |
| TOB-SMPLXCHAT-9 | Derivations with and without a KEM secret are separated by the suite label and the step labels |
| TOB-SMPLXCHAT-11 | The whole setup is in the transcript code, so users who compare it authenticate the setup |
| TOB-SMPLXCHAT-69 | All-zero X448 outputs are refused in setups and steps of versions 3 and 4 |

ProVerif models of versions 3 and 4: [2026-12-22-e2e-v4-verified-handshake](2026-12-22-e2e-v4-verified-handshake/README.md).
