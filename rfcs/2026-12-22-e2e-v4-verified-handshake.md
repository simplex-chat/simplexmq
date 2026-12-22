---
Proposed: 2026-12-22
Protocol: pqdr (e2e encryption version 4), agent protocol v8
---

# End-to-end encryption version 4: verified handshake

## Problem

The [Trail of Bits review of SimpleX Chat and simplexmq](https://github.com/simplex-chat/simplex-chat/blob/master/docs/SimpleX_Chat_Code_Review_2026_Final_Report_with_Fix_Review.pdf) (report of 9 November 2026, with its fix review) lists these findings in the end-to-end handshake, the double ratchet and their key derivations. Our comments on every finding are in the [published response](https://github.com/simplex-chat/simplex-chat/blob/master/blog/20261123-trail-of-bits-security-audit-2026-findings.md). In that response, a protocol version upgrade is named as the fix of TOB-SMPLXCHAT-1, and security codes over the post-quantum handshake parameters as the fix of TOB-SMPLXCHAT-2; this RFC is both.

Severity, the report's recommendations (quoted) and the fix-review status:

### TOB-SMPLXCHAT-1. The hybrid handshake does not bind the KEM public key or ciphertext

Medium. Fix review: unresolved, the team accepts the issue.

The initial keys are derived from the DH outputs and the KEM shared secret, while the KEM public key and ciphertext are not inputs of the key derivation.

- Short term: "insert the KEM encapsulation public key and ciphertext into the root KDF. Ultimately, consider including the full transcript hash as an input to the KDF."
- Long term: "specify the required KEM binding and robustness properties and ensure, via a security proof, that each supported KEM satisfies them."

### TOB-SMPLXCHAT-2. Fingerprint validation does not authenticate full invitation setup parameters

Medium. Fix review: unresolved, the team accepts the issue.

The security code is the SHA-256 hash of two X448 public keys. The e2e version range, the KEM key and ciphertext, and the queues of the invitation are outside it.

- Short term: "derive the confirmation code from a domain-separated transcript hash that includes versions, KEM key, KEM ciphertext, KEM state, role/context strings, and other relevant context information."
- Long term: "formalize the security goals of the protocol and formally establish that they hold."

### TOB-SMPLXCHAT-9. Hybrid KDF distinguishes DH-only vs DH+KEM inputs only by length

Informational. Fix review: unresolved, the team accepts the issue.

- Short term: "add explicit configuration prefix string capturing the ciphersuite in the KDF."
- Long term: "ensure that all key cryptographic operations are appropriately domain separated to prevent cross-context attacks."

### TOB-SMPLXCHAT-69. Curve448 DH outputs are not checked for all-zero/low-order results

Informational. Fix review: unresolved; [simplexmq#1921](https://github.com/simplex-chat/simplexmq/pull/1921) remains open.

- Recommendation: "Include Diffie-Hellman secret keys in the key derivation to bind them to the root key."

### Related findings

| Finding | Severity | Fix review | Recommendations |
|---|---|---|---|
| TOB-SMPLXCHAT-6. Plaintext confirmation header version can be downgraded | Informational | Unresolved; resolved after the fix review in [simplexmq#2053](https://github.com/simplex-chat/simplexmq/pull/2053) | Short term: "authenticate the public header version by including it in the encrypted confirmation body or in associated data and rejecting mismatches before persisting in the queue state." Long term: "treat queue version and sender-auth capability as part of the initial handshake transcript and user-visible security state." |
| TOB-SMPLXCHAT-10. The X3DH-style multi-DH has no clear security justification in the OOB-authenticated model | Informational | Unresolved, accepted | "Formalize the security guarantees of Simplex and analyze them in a reductionist-style security proof to clarify what assumptions are needed to achieve the claimed security goal." |
| TOB-SMPLXCHAT-11. The handshake has no identity keys; peer authentication rests entirely on the out-of-band security code | Informational | Unresolved, accepted | Short term: "document that unverified connections are trust-on-first-use and that the security-code comparison is the authentication step." Long term: "bind more setup material into the security code or add explicit identity keys if stronger in-band authentication is desired." |
| TOB-SMPLXCHAT-12. Protocol role names and prekey framing are inconsistent | Informational | Partially resolved in [simplexmq#1912](https://github.com/simplex-chat/simplexmq/pull/1912) | "Replace Alice/Bob naming with role-specific names." |
| TOB-SMPLXCHAT-4. Expired AgentRatchetKey replay forces stale ratchet resync | Low | Resolved in [simplexmq#1893](https://github.com/simplex-chat/simplexmq/pull/1893) | Short term: "require that each AgentRatchetKey is authenticated by the peer. Additionally, changes due to AgentRatchetKey should not be committed until the peer proves liveness by sending a confirmation encrypted under the newly derived ratchet." Long term: "ensure that all operations leading to state changes are fully authenticated." |
| TOB-SMPLXCHAT-15. KEM state transitions are more permissive than the protocol table | Informational | Unresolved, accepted | Short term: "reject KEM combinations that the transition table marks invalid, including proposed-only replies where an accepted KEM ciphertext is required and proposed-only ratchet headers after an active PQ epoch." Long term: "make the transition table executable through exhaustive tests for the initial handshake and established ratchet." |
| TOB-SMPLXCHAT-66. Large cryptographic primitive surface increases attack surface and maintenance burden | Informational | Partially resolved in [simplexmq#1913](https://github.com/simplex-chat/simplexmq/pull/1913) | "Create a crypto primitive registry that defines, for each primitive:" the approved purpose and protocol version, the implementation source and ownership, the key, nonce, IV, tag and output lengths, the domain-separation strings and KDF inputs, whether the primitive is approved for new code or legacy-only, and the required test vectors and interoperability tests. "Prefer one default primitive per purpose for new code, and require explicit review justification for exceptions." |
| TOB-SMPLXCHAT-67. Double-ratchet AEAD uses non-standard 16-byte GCM IV | Informational | Unresolved after [simplexmq#1914](https://github.com/simplex-chat/simplexmq/pull/1914), accepted | Short term: "add an inline comment to encryptAEAD, decryptAEAD, and initAEAD explicitly stating that the 16-byte IV is intentional, non-standard, and not compatible with NIST SP 800-38D or WebCrypto ..." Long term: "ensure any non-standard use of cryptographic primitives is justified by a rigorous analysis." |

Findings in the same area outside this change: TOB-SMPLXCHAT-3, 5, 7, 13, 14, 16, 17, 18 and 68, and TOB-SMPLXCHAT-60 in the ratchet of remote access. They are listed with the reason in [the mapping](#mapping-to-the-reports-recommendations).

## Solution

In version 4 of end-to-end encryption, the key derivations of the double ratchet and the security code are changed. The messages, the ratchet algorithm, the header and body encryption, X448 and sntrup761 stay as they are in version 3.

1. **Setup transcript.** Each setup has a transcript: the cipher suite, the role labels, the offer as the offering party created it (its queues, client data, offered versions, X448 keys and KEM key), and the reply (the chosen version, X448 keys, KEM key and ciphertext). The initial keys are derived from the DH outputs and the KEM shared secret, with the transcript hash as context.
2. **Each ratchet step bound.** Each derivation of the root key also depends on a label for a derivation with a KEM shared secret, or another for one without it, on the DH public keys of that step and, with a KEM secret, on its KEM key and ciphertext.
3. **Version check.** The offering party refuses a setup agreed below the lower of two maxima: the maximum of its offer, and the maximum in the header of the other party's first message under the new keys. The versions of an offer and of a reply are fixed when their keys are created.
4. **Check of DH results.** An all-zero X448 output is refused, in setups and ratchet steps of versions 3 and 4.
5. **Address key sets with version ranges.** Each key set of an address is published with the version range of its creation, and a request is checked against it and against the newest published key set.
6. **Security code over the transcript.** A version-4 connection has a second security code, computed from the transcript hash. The current code is kept.
7. **Renegotiation.** Each ratchet key message includes the sender's maximum version, and the new ratchet is created at the lower of the two maxima; the transcript of a renegotiation contains both key messages.
8. **Compatibility.** Version 4 is negotiated as other versions are. A setup with an agent of an earlier release is made at version 3, and existing connections are kept at version 3 until the user renegotiates them.

The plan of the implementation, with the user stories, rules R1-R17 and the open questions, is in [plans/2026-12-03-e2e-v4-bound-handshake](../plans/2026-12-03-e2e-v4-bound-handshake/1-people.md). The rules are cited below.

## Design

Notation: `||` is concatenation; `DH(a, b)` is the X448 output of a public key and a private key (56 bytes); `pub(k)` is the raw public key (56 bytes for X448, 1158 for sntrup761); `HKDF(salt, ikm, info, n)` is HKDF-SHA512 as `C.hkdf`; `SHA3-256` is as `C.sha3_256`. ABNF names without a definition here are defined in [agent-protocol.md](../protocol/agent-protocol.md) and [pqdr.md](../protocol/pqdr.md).

### Roles and setup paths

The offering party sends its keys first; the replying party creates its keys from them. The setup paths:

| Path | Offering party | Offer | Replying party | Reply |
|---|---|---|---|---|
| 1. One-time link | creator of the link | `invitationConnReq`, in the link or its short link data | joining party | `sndE2EEncryptionParams` of `agentConfirmation` |
| 2. Address without a key set | requester | the requester's `connReq` in `agentInvitation` | address owner, on accepting the request | `sndE2EEncryptionParams` of `agentConfirmation` |
| 3. Address with a key set | address owner | `contactConnReq` of the address's fixed link data, with the key set of the request from `addressRatchetKeys` (or the full link's `e2e` and `rk`) | requester | `sndE2EEncryptionParams` of `agentContactRequest` |
| 4. Renegotiation | the party whose key hash is not greater | its `agentRatchetKey` | the party whose key hash is greater | its `agentRatchetKey` |

The key hash of a ratchet key message is `SHA-256(pub(k1) || pub(k2))` of its two X448 keys, as today. On paths 1-3, the first message under the new keys is the reply's encrypted `agentConnInfoReply` (or `agentServiceRequest`); the setup is completed with the offering party's `agentConfirmation`. On path 4, it is `EREADY`, sent first by the replying party.

### Versions

```abnf
e2eVersion = version ; 3 or 4, Word16
```

- An offer has a version range; for an address key set, the range of the key set.
- The reply's chosen version is the lower of the offer's maximum and the replying party's maximum, when it is within the offer's range.
- Version 4 is used when the offer and the choice are both made with maximum 4 (R9).
- The version-4 derivations are used in a ratchet created at version 4 for its lifetime. The version-3 derivations are used in a ratchet created at version 3, also when its current version is raised by message headers (R8).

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

Each party encodes the offer from its own data: the offering party from the offer as it created it and kept it with its keys, the replying party from the offer as it parsed it. In this encoding:

- a server is identified by its key hash; its hosts and port are left out;
- a version range is entered by its maximum: minimum versions are raised in parsing, while a maximum is changed only when it is below the minimum supported version;
- the link scheme and the agent version range are left out, as neither a key nor an encryption version is set from them;
- every other value is entered as it is in the connection request.

On path 3, the client data is that of the address's connection request in its fixed link data; the profile and the other user data are outside the transcript. The reply's queues are sent in `agentConnInfoReply`, under the new keys.

The transcript of a renegotiation (path 4):

```abnf
renegotiationTranscript = suiteX448 %s"O" keyMessage %s"R" keyMessage
keyMessage = e2eVersion e2eDhKey e2eDhKey kemParams maxVersion ; rcvE2EEncryptionParams and the maximum from ratchetInfo
```

The suite is `suiteX448`, as the keys of a renegotiation are derived without a KEM shared secret (KEM keys are only proposed in `agentRatchetKey`); the proposed KEM keys are in the transcript.

The transcript hash: `th = SHA3-256(setupTranscript)`, or of `renegotiationTranscript`.

### Initial keys

The DH outputs are those of version 3, with the offer's X448 keys `offerK1`, `offerK2` and the reply's X448 keys `replyK1`, `replyK2`:

```
dh1 = DH(offerK1, replyK2)
dh2 = DH(offerK2, replyK1)
dh3 = DH(offerK2, replyK2)
ikm = dh1 || dh2 || dh3 [|| ss] ; ss: the KEM shared secret, when the reply has a ciphertext for the offer's KEM key

version 3: (hk, nhk, RK) = HKDF(64 zero bytes, ikm, "SimpleXX3DH", 96)
version 4: (hk, nhk, RK) = HKDF(64 zero bytes, ikm, "SimpleXX3DHv4" || th, 96)
```

`hk`, `nhk` and the root key `RK` are used as in version 3. The associated data of the ratchet is `pub(replyK1) || pub(offerK1)` in both versions, so the current security code and everything bound to it are unchanged (R12). The post-quantum code `rcVCPQ = HKDF(64 zero bytes, ikm, "SimpleXVerifyCode", 32)` is unchanged too.

### Ratchet steps

Each derivation of the root key, the first one made when the party that sends first creates its ratchet included:

```
version 3: (RK', CK, NHK) = HKDF(RK, dh [|| ss], "SimpleXRootRatchet", 96)

version 4: stepContext = pub(dhSnd) || pub(dhRcv) [|| pub(kemKey) || kemCiphertext]
           label = "SimpleXRootRatchetv4"     ; without a KEM shared secret
                 / "SimpleXRootRatchetKEMv4"  ; with a KEM shared secret ss
           (RK', CK, NHK) = HKDF(RK, dh [|| ss], label || SHA3-256(stepContext), 96)
```

- `dh` is the DH output of the step.
- `dhSnd` is the DH ratchet key of the party that sends with the derived chain, and `dhRcv` the DH ratchet key of the other party. The sending party computes `DH(dhRcv, dhSnd private)` with its new key; the receiving party computes `DH(dhSnd, dhRcv private)` with the key from the header.
- `kemKey` is the encapsulation key to which `kemCiphertext` was encapsulated, and `ss` its shared secret. A key proposed in an earlier step and kept until it is answered is bound in the same way (R3).
- `RK'`, `CK` and `NHK` are used as in version 3; `KDF_CK`, the header, the AES-256-GCM encryption and the associated data are unchanged.

### Security codes

| Code | Value | Connections |
|---|---|---|
| Current code | `SHA-256(associated data)` | every connection, as today |
| Post-quantum code | `rcVCPQ` | ratchets that have it, as today |
| Transcript code | `SHA3-256("SimpleXTranscriptCode" \|\| th)`, 32 bytes | version-4 connections |

Both parties of one setup compute one transcript code. The apps show the transcript code of a version-4 connection and the current code of other connections; badges and link signatures stay bound to the current code (the apps' plan, simplex-chat#8648). With the codes, the agent returns to the app whether a version-3 connection can be upgraded to version 4: the agent's own maximum is 4, and the maximum in the header of the other party's last message is 4 or higher. The app then offers to renegotiate the connection.

### Version check

The offering party refuses a setup (R4, R5):

- when the reply's chosen version is outside the range of its kept offer, or, on path 3, of the key set with which the request is made;
- when `agreed < min(offerMax, headerMax)`, where `agreed` is the chosen version, `headerMax` is `maxVersion` in the header of the other party's first message under the new keys, and `offerMax` is:
  - on paths 1 and 2, the maximum of the offer kept with its keys;
  - on path 3, the maximum of the newest key set recorded as published, or 3 when none is recorded;
  - on path 4, the party's own maximum, sent in its `ratchetInfo`.
- on path 3, when the newest key set recorded as published has a KEM key, the request is made with a key set created before it without one, and a KEM key is proposed in the reply.

The check is made by agents of every release that supports version 4, on setups agreed at versions 3 and 4. On path 4 both parties make it, as both send an offer. The header of a party's first message in a setup has the maximum fixed with its keys (R5).

The ratchet decryption returns the `maxVersion` of each decrypted header with the message. It is `headerMax` of the check on the first message under new keys, and it is kept per ratchet as the other party's last maximum, from which the upgrade of a version-3 connection is offered (see Security codes). A maximum inferred from the raise of the ratchet's current version would not give it: the current version is raised only up to the agent's own maximum, and it is never lowered.

### Check of DH results

An all-zero X448 output is refused (R7): each of `dh1`, `dh2`, `dh3`, and `dh` of each ratchet step, in versions 3 and 4, as in [simplexmq#1921](https://github.com/simplex-chat/simplexmq/pull/1921). A refused setup is not completed; a message whose ratchet step is refused is not delivered, and it is reported as a message that cannot be decrypted.

### Links and address key sets

- A short link is refused when the key hash of its server differs from that of the server of the first queue in its link data, as a link with another host or sender ID is refused today (R1). A short link whose server is shortened to its host is completed from the preset servers before it is resolved, as today.
- When a KEM key is offered in a version-4 invitation, the key is in the full link and in the short link data (R1).
- `addressRatchetKeys` and the full link's `e2e` and `rk` are encoded as today. A key set is published with the version range of its creation, kept with its keys (R15).
- Key sets are ordered by creation. A key set is recorded as published when the router accepts the link data that contains it. The owner's agent keeps every key set sent for publication until three newer ones are recorded as published, answers a request made with any kept key set, and refuses a request made with a removed one.

### Renegotiation

```abnf
ratchetInfo = [answeredKeyHash [maxVersion]] *OCTET
maxVersion = version ; the sender's maximum e2e version; absent: 3
```

A `ratchetInfo` that cannot be parsed is read as one without `answeredKeyHash`, as today, and with maximum 3.

- The keys in `agentRatchetKey` keep version 3 in `rcvE2EEncryptionParams`, which agents of earlier releases accept; the sender's maximum is in `ratchetInfo`, which they skip (R14).
- Each party creates the new ratchet at the lower of its own maximum and the other party's maximum.
- When the other party's first message under the new ratchet is refused by the version check, the party uses that ratchet neither to decrypt nor to send, and its state becomes Required, in which "Fix connection" is offered; the other party stays Agreed until a new ratchet key message is received (R16).

### Errors

| Case | Error | Synchronization state |
|---|---|---|
| Version check, kept range | `A_VERSION`, as an incompatible version today | unchanged |
| Transcripts differ between the two parties | `A_CRYPTO RATCHET_HEADER`: the header of the first message under the new keys cannot be decrypted, as a setup that fails to decrypt today | the setup is not completed |
| All-zero DH output in a setup | `A_CRYPTO RATCHET_HEADER` | the setup is not completed |
| All-zero DH output in a ratchet step | `A_CRYPTO RATCHET_HEADER`: a message that cannot be decrypted | Required, in which "Fix connection" is offered |
| Refused renegotiation (R16) | `A_CRYPTO RATCHET_SYNC` | Required |

### Compatibility with version 3

- An agent of an earlier release offers and accepts version 3 only. It parses ranges up to 4 and chooses version 3; it skips `maxVersion` in `ratchetInfo`; it raises a ratchet's current version only up to its own maximum.
- A setup with such an agent is made at version 3, with today's derivations and code.
- Existing connections are kept at version 3, with their codes and verifications, until the user renegotiates them.
- An agent that offers only version 4 is refused by agents of earlier releases with `A_VERSION`.

## Mapping to the report's recommendations

| Finding | Recommendation | Version 4 | Follows, deviates or out of scope |
|---|---|---|---|
| 1 | Short term: KEM key and ciphertext into the root KDF; "ultimately" the full transcript hash in the KDF | The setup transcript, with the offer's KEM key and the reply's ciphertext and KEM key, is hashed into the initial KDF; each ratchet step's KEM key and ciphertext are in its KDF context | Follows |
| 1 | Long term: specify the required KEM binding properties, and prove them for each KEM | The KEM key and ciphertext are KDF inputs, so other keys are derived from another KEM key or ciphertext with the same shared secret | Deviates: a proof per KEM is not made (see Alternatives) |
| 2 | Short term: code from a domain-separated transcript hash with versions, KEM key, ciphertext, KEM state, role strings and other context | Transcript code over the suite, role labels, the offer's queues, client data, versions, keys and KEM parameters with their state tag, and the reply | Follows |
| 2 | Long term: formalize the security goals and prove them | The security properties are stated in this RFC | Deviates: a formal proof is future work (see Alternatives) |
| 9 | Short term: a cipher-suite prefix in the KDF | The suite label is the first field of the transcript, with sntrup761 in it when the setup has a KEM secret; the ratchet step labels differ with and without a KEM secret | Follows |
| 9 | Long term: domain separation of all key operations | Six new strings, each unique and registered: `SimpleXE2Ev4X448`, `SimpleXE2Ev4X448SNTRUP761`, `SimpleXX3DHv4`, `SimpleXRootRatchetv4`, `SimpleXRootRatchetKEMv4`, `SimpleXTranscriptCode` | Follows for this change |
| 69 | Bind the DH values in the key derivation | The DH public keys are in the transcript (setup) and in the context of each ratchet step; all-zero outputs are refused in versions 3 and 4 | Follows |
| 6 | Short term: authenticate the header version; long term: queue version and sender-auth capability in the handshake transcript and the user-visible state | The offer's queues are in the transcript and the code, each with its SMP client version and queue mode | Short term: follows, outside this change: the version in the confirmation's plaintext header is checked as in simplexmq#2053. Long term: follows in part: the offer's queues, with their versions and queue modes, are in the transcript and the code; the version in the confirmation's plaintext header is outside it |
| 10 | Formal proof of the multi-DH design | The three DH outputs of version 3 are kept | Deviates: the multi-DH design is kept for future handshakes with optional identity keys, as stated in the published response; a proof is future work |
| 11 | Short term: document trust on first use; long term: bind more setup material into the code, or identity keys | In the threat model below, the code comparison is stated as the authentication step; the transcript code is computed over the whole setup | Follows the long-term option of a code over more setup material; identity keys are not added (see Alternatives) |
| 12 | Role-specific names | The parties are named by their roles in this RFC: the offering party and the replying party | Follows in this document |
| 4 | Short term: authenticate `AgentRatchetKey` by the peer, and commit only after a confirmation under the new ratchet; long term: "ensure that all operations leading to state changes are fully authenticated" | The key messages and both maxima are in the renegotiation transcript. The ratchet is replaced when the key message is processed, as today. A new ratchet whose other party's first message is refused by the version check is used neither to decrypt nor to send (R16) | Deviates: the key message is not authenticated by the current ratchet, as a renegotiation is used when the current ratchet cannot decrypt, and the replacement is not deferred to a confirmation under the new ratchet; the replay is resolved in simplexmq#1893 |
| 15 | Short term: reject KEM combinations that the table marks invalid; long term: "make the transition table executable through exhaustive tests" | Transitions unchanged; the ratchet step labels differ with and without a KEM secret | Out of scope: accepted in the published response; the KEM keys and ciphertexts of each step are bound in its KDF |
| 66 | Registry of primitives, domain-separation strings | The new strings and the use of X448 and AES-256-GCM in version 4 are added to [crypto-registry.md](../protocol/crypto-registry.md), with the justification and review required by the registry | Follows |
| 67 | Short term: comments on the 16-byte IV in `encryptAEAD`, `decryptAEAD` and `initAEAD` | Unchanged | Follows, outside this change: the comments were added in simplexmq#1914 |
| 67 | Long term: justify the non-standard 16-byte GCM IV by analysis | The AEAD of version 3 is kept, with the 16-byte IV (plan decision D7) | Deviates: kept to limit version 4 to key derivation; the IV construction is documented in pqdr.md and the registry |
| 3, 7 | Limits of skipped keys, atomicity of receive updates | Unchanged | Out of scope: resolved in simplexmq#1903 and simplexmq#1892 |
| 60 | Limit of the skipped keys of remote access (desktop and mobile) | Unchanged: remote access is outside the e2e ratchet | Out of scope: resolved in simplex-chat#7622 |
| 5, 17 | Resync state handling and atomic replay guard | Unchanged, beyond the refusal of R16 | Out of scope: resolved in simplexmq#1923 |
| 13 | Delivery-scoped impersonation in the threat model | Unchanged | Out of scope: partially resolved, threat model updated in simplexmq#1902 |
| 14 | Plaintext `ehVersion` and the header parser | Unchanged: one header encoding in both versions | Out of scope: resolved in simplexmq#1841 |
| 16 | KEM ciphertext without a key in links | Unchanged | Out of scope: resolved in simplexmq#1901 |
| 18 | Store ciphertexts of pending sends | Unchanged | Out of scope: kept as intended (published response): most sends are broadcasts with large ciphertexts, and keeping message keys reduces database writes |
| 68 | Bounded sntrup761 key generation | Unchanged | Out of scope: resolved in simplexmq#1918 |

## Security properties and threat model

The main threat that this change addresses is an adversary that records traffic now to decrypt it later with a quantum computer. The properties of version 4 hold against these parties; a compromised device is out of scope.

| Party | What it can do | Property of version 4 |
|---|---|---|
| An attacker on the channel where a link is shared, or that reads its short link data | Substitute or modify the link, or offer another form of it | With codes compared, a version-4 setup is verified as a whole: keys, versions, post-quantum keys and the queues of the offer. A lowered version is refused also when codes are not compared. When an offer is answered in a form other than the one created, or with other queues, different keys are derived by the two parties. |
| An attacker with the per-queue keys of a connection's queues | Read and modify the messages of those queues | With codes compared, a version-4 renegotiation is verified as a whole. A renegotiation below the lower of the two maxima is refused. |
| The other party of the connection | Send any keys and messages | A degenerate DH output is refused; the other party can disrupt only its own connection. |
| An adversary that records traffic now, to decrypt it later with a quantum computer | Attack the recorded DH exchanges | The keys of a setup, and of each step with a KEM secret, depend on that secret, its key and its ciphertext. |
| Routers | Drop, delay or reorder messages; store and serve link data | As today, setups and ratchet key messages are end-to-end encrypted per queue. A request made through an earlier key set of an address is refused when the version agreed through it is lower than the highest version common to the newest key set recorded as published and to the requester, or when the KEM key of that key set is absent from it while the requester proposes one. |

An unverified connection is trusted on first use: the comparison of security codes is the authentication step (TOB-SMPLXCHAT-11).

## Alternatives considered

- **Identity keys** (TOB-SMPLXCHAT-11, long term). Not taken: SimpleX has no user identifiers by design; the out-of-band link and the code comparison authenticate the parties.
- **Formal proofs** (TOB-SMPLXCHAT-1, 2, 10, long term). Not part of this change: the derivations are stated here exactly, so that a proof can follow.
- **A KEM with proven binding properties, such as ML-KEM** (TOB-SMPLXCHAT-1). Not taken: with the KEM key and ciphertext as KDF inputs, other keys are derived from another KEM key or ciphertext with the same shared secret, and sntrup761 is kept for the reasons in pqdr.md.
- **One DH output in place of three** (TOB-SMPLXCHAT-10). Not taken: the three outputs are kept for handshakes with optional identity keys.
- **Authenticating ratchet key messages with the current ratchet, and replacing the ratchet only after a confirmation under the new one** (TOB-SMPLXCHAT-4). Not taken: renegotiation is used when the current ratchet cannot decrypt, and the ratchet is replaced when the key message is processed, as today.
- **XSalsa20-Poly1305, the registry's default AEAD, in version 4** (TOB-SMPLXCHAT-67). Not taken (plan decision D7): it would change the encryption of every message.
- **Automatic renegotiation of existing connections to version 4.** Not taken (plan decision D5): existing connections and their verifications are kept until the user renegotiates.

## Open points

These points of the implementation are open, each with the recommended option.

1. **The offer on path 3.** a) The connection request of the fixed link data with the key set of the request and its key ID. b) The request of the full link. Recommended: a, as both forms then give one offer (R5).
2. **Service requests on path 3.** a) Made at version 4 as other requests on path 3. b) Kept at version 3. Recommended: a, as they use the same keys and setup.
3. **The switch of version 4 in a running agent.** a) A setting of the running agent with a setter. b) A new agent configuration at a restart. Recommended: a, so that a change of the option is applied at once.
4. **The client data of an invitation.** It is not stored by the agent today, while it is in the transcript. Recommended: the offer as created, its client data included, is kept with its keys (R5).
5. **The queue versions in the transcript.** Only the maximum of its range is kept with the receiving queue, and it is overwritten after the confirmation. Recommended: the transcript is computed from the offer kept with the keys, before that write.
6. **Key sets of a retried queue creation.** When the creation of an address queue is retried, a key set is created in each attempt. Recommended: the retries reuse the key set of the first attempt: a retry keeps its connection, whose newest key set has the offered range, and the stored command is unchanged.

Questions for the project lead that bear on the protocol are in the plan's [questions.md](../plans/2026-12-03-e2e-v4-bound-handshake/questions.md): what users see on a refusal (Q4), and through which full links with a key set requests are answered (Q7).

## Implementation notes

Rollout:

- Agents of the first release support version 4 and use version 3: they understand version 4 in offers, replies, headers and key messages, and offer and choose version 3. They also make the version check and the check of DH results.
- Testers turn version 4 on with an option in Developer tools: the agent then offers and chooses version 4.
- Version 4 is turned on in every app in a later release, and the refusal of version 3 for new connections in a release after it; the refusal is built in the first release and turned off. With the refusal on, an agent offers only version 4 and refuses to reply to an offer whose maximum is below 4; renegotiation with older apps is as decided in the plan's Q3.
- The reason: a user can go back one release and keep every connection, as version-4 ratchets are understood by agents of the release before the one in which version 4 is turned on.
- The rollout questions are in the plan's [questions.md](../plans/2026-12-03-e2e-v4-bound-handshake/questions.md): when version 4 is turned on (Q1), when the refusal of version 3 for new connections is turned on (Q2), and renegotiation with older apps once it is on (Q3).

Storage, added in the first release so that it is kept when version 4 is turned off:

- the creation version of version-4 ratchets, in a field that earlier releases skip; a ratchet without it was created at version 3;
- the maximum in the header of the other party's last message, per ratchet, in such a field; read as 3 when absent;
- the refusal mark of a ratchet (R16); absent: not refused;
- the offer as created, with its range, and the versions of a prepared reply, kept with their keys;
- the version range and the record of publication of each address key set;
- the transcript code of version-4 connections, beside the codes of today.

Each switch (version 4, the refusal) is a setting of the agent, set by the app.
