# Verified handshake: end-to-end encryption version 4, the messaging library: specification

Part 3 of the plan, for the agents who implement the change and for code reviewers. The protocol is defined in [the RFC](../../rfcs/2026-12-22-e2e-v4-verified-handshake.md): transcripts, derivations, labels, the version check, codes and `ratchetInfo`. This part states how the agent implements it, on the recommended option of every open question of [questions.md](questions.md) and of the RFC's open points. Rules R1-R17 are those of [part 1](1-people.md).

Code references are to simplexmq master 8fb4e2f35. Module aliases: `CR` = Crypto/Ratchet.hs, `C` = Crypto.hs, `A` = Agent.hs, `AC` = Agent/Client.hs, `AP` = Agent/Protocol.hs, `AS` = Agent/Store/AgentStore.hs, `E` = Agent/Env/SQLite.hs.

## 1. Types

### Versions (CR)

```haskell
pqRatchetE2EEncryptVersion :: VersionE2E -- renamed from _pqRatchetE2EEncryptVersion, now exported
pqRatchetE2EEncryptVersion = VersionE2E 3

transcriptE2EEncryptVersion :: VersionE2E -- new
transcriptE2EEncryptVersion = VersionE2E 4

currentE2EEncryptVersion :: VersionE2E
currentE2EEncryptVersion = VersionE2E 4 -- was 3

-- supportedE2EEncryptVRange = 3..4: the versions the agent understands; the default of AgentConfig.e2eEncryptVRange
```

### Switches (AP, AC)

```haskell
data E2EVersionSwitches = E2EVersionSwitches
  { version4On :: Bool,
    refuseVersion3 :: Bool -- R13: implies version 4 on
  }

-- the range offered in new offers, key sets and ratchet key messages, and the maximum of choices (R9, R10, R13)
offeredE2EVRange :: VersionRangeE2E -> E2EVersionSwitches -> VersionRangeE2E
offeredE2EVRange supported E2EVersionSwitches {version4On, refuseVersion3}
  | refuseVersion3 = supported, its minimum raised to 4 -- 4..4
  | version4On = supported -- 3..4
  | otherwise = supported, its maximum capped at 3 -- 3..3, or a configured range of an earlier release
```

`refuseVersion3` is added in commit 6, with the refusal; until then the record has `version4On` only.

`AgentClient` gets `e2eVersionSwitches :: TVar E2EVersionSwitches`, both off at start, so that a change of the option applies at once, without a restart. `AgentConfig.e2eEncryptVRange` stays the supported range: it is used to accept replies, headers and key messages (R10: setups started with version 4 on are completed), and `offeredE2EVRange` everywhere an offer, a key set, a choice or a ratchet key message is made.

### Transcript (CR)

```haskell
data E2ESuite = SuiteX448 | SuiteX448SNTRUP761

newtype TranscriptHash = TranscriptHash ByteString -- SHA3-256 of the transcript, 32 bytes

-- the derivation of a ratchet, by its creation version (R8)
data RatchetDerivation = RDerivationV3 | RDerivationV4 TranscriptHash
```

The transcript encoding of the RFC is built in the agent, as the offer is a connection request (AP), and only its hash is passed to CR. Types in AP:

```haskell
data TranscriptQueue = TranscriptQueue
  { tqMaxVersion :: VersionSMPC,
    tqKeyHash :: C.KeyHash,
    tqSenderId :: SMP.SenderId,
    tqDhKey :: C.PublicKeyX25519,
    tqQueueMode :: Maybe QueueMode
  }

data TranscriptOffer
  = TOInvitation (NonEmpty TranscriptQueue) (Maybe ByteString) (CR.RcvE2ERatchetParams 'C.X448) -- paths 1, 2: version field = offer's maximum
  | TOAddress (NonEmpty TranscriptQueue) (Maybe ByteString) RatchetKeyId (CR.RcvE2ERatchetParams 'C.X448) -- path 3

data SetupTranscript
  = ConnectTranscript TranscriptOffer (CR.SndE2ERatchetParams 'C.X448) -- reply: chosen version, keys, KEM; the suite follows from the reply's KEM state
  | RenegotiationTranscript RatchetKeyMessage RatchetKeyMessage -- the offering party's, then the replying party's

data RatchetKeyMessage = RatchetKeyMessage (CR.RcvE2ERatchetParams 'C.X448) CR.VersionE2E -- keys and the sender's maximum

invitationOffer :: ConnectionRequestUri 'CMInvitation -> TranscriptOffer -- the canonical form: key hash, maxima, scheme and agent range left out
addressOffer :: ConnReqUriData -> AddressRatchetKeys -> TranscriptOffer
transcriptHash :: SetupTranscript -> CR.TranscriptHash
```

`Encoding` instances follow the RFC's ABNF:
- the suite as the raw bytes of its label, without a length prefix (`smpEncode` of a `ByteString` adds one, Encoding.hs:105-106); the byte after `SimpleXE2Ev4X448` is the role tag `O` in a transcript of `SuiteX448` and `S` in one of `SuiteX448SNTRUP761`, so the transcripts of the two suites differ;
- `ConnectTranscript`: suite (`SuiteX448SNTRUP761` when the reply has a ciphertext), then `smpEncode ('O', offer, 'R', reply)`;
- `RenegotiationTranscript`: the suite of `SuiteX448`, then `smpEncode ('O', offerMsg, 'R', replyMsg)`, each `RatchetKeyMessage` as `smpEncode (e2eParams, maxVersion)`;
- `TOInvitation` as `('I', queues, clientData, e2e)`, `TOAddress` as `('C', queues, clientData, ratchetKeyId, e2e)`, the client data as `Maybe (Large ByteString)`, as in `ConnReqUriData` (Protocol.hs:1265-1267);
- a queue as `(maxVersion, keyHash, senderId, dhKey, queueMode)`.

The transcript is hashed; its parsers are used by a round-trip test of the encoding.

### Kept offers and replies (AP, stored in AS) (R5)

```haskell
data KeptOffer
  = KORange CR.VersionRangeE2E -- path 2, a prepared connection: the offered range fixed at preparation, before its invitation is built
  | KOInvitation (ConnectionRequestUri 'CMInvitation) -- paths 1, 2: as created, its e2e range and KEM key included
  | KOKeyMessage RatchetKeyMessage -- path 4: own ratchet key message and own maximum
```

`KeptOffer` is stored with tags `'V'`, `'I'` and `'R'`; an invitation in the binary form of link data (`BCRInvitationUri`: agent range, queues, client data, e2e parameters with their range).

On path 2, a connection prepared to join an address without a key set keeps `KORange` with its X3DH keys (`newConnToJoin`, A:1418-1423). At join, the invitation is built with that range and stored as `KOInvitation` in the same transaction; a retried join whose keys exist sends the stored `KOInvitation` (`mkJoinInvitation`, A:1597-1612), so the offer is the one fixed at preparation (R5).

A key set of an address is kept with its offer in `address_ratchet_keys` (section 5): its range, the address request as published with it, and its record of publication. A prepared reply keeps its chosen version and its maximum in the ratchet's `rcVersion` (`current`, `maxSupported`), set at preparation from the offered range of that time.

### Ratchet (CR)

```haskell
data RatchetInitParams = RatchetInitParams
  { ..., -- as today
    rcVerifyCodeTranscript :: Maybe Str -- new: SHA3-256("SimpleXTranscriptCode" || th), version 4 only
  }

data Ratchet a = Ratchet
  { ..., -- as today
    rcCreatedVersion :: Maybe VersionE2E, -- new: Just 4 for a version-4 ratchet; absent: 3 (R8, R17)
    rcTranscriptCode :: Maybe Str, -- new: version-4 ratchets (R12)
    rcPeerMaxVersion :: Maybe VersionE2E -- new: maxVersion of the last header decrypted with this ratchet; absent: 3 (R12, R17)
  }

data RatchetKEMStep = RatchetKEMStep {stepKemKey :: KEMPublicKey, stepKemCt :: KEMCiphertext, stepKemSS :: KEMSharedKey}

data RootStep = SendingChain | ReceivingChain
```

The new fields are `Maybe` and skipped by earlier releases (`defaultJSON`, `omitNothingFields`).

### Codes (AP)

```haskell
data ConnVerifyCodes = ConnVerifyCodes
  { codeAD :: ByteString,
    codePQ :: Maybe ByteString,
    codeTranscript :: Maybe ByteString -- new
  }

data ConnVerifyCodesInfo = ConnVerifyCodesInfo -- new: the result of getConnectionVerifyCodes and getConnectionsVerifyCodes
  { verifyCodes :: ConnVerifyCodes,
    upgradeVersion4 :: Bool -- created at version 3, version 4 offered, and the other agent's last header maximum at least 4
  }
```

`ConnVerifyCodes` is also the binding `CRBRatchet` of `prepareConnectionToJoin`, `prepareConnectionToAccept` and `REQ`, in which the flag has no meaning, so the flag is beside the codes.

### Renegotiation info (AP) (R14)

```haskell
data RatchetInfo = RatchetInfo
  { answeredKeyHash :: Maybe ByteString,
    infoMaxVersion :: Maybe CR.VersionE2E -- new: absent or unparsed: 3
  }
```

`smpEncode` writes `answeredKeyHash`, then the maximum when present, without a prefix; the agent always sends it. `smpP` reads `answeredKeyHash <- smpP <|> pure Nothing`, then `infoMaxVersion <- optional smpP`, then `A.takeByteString`.

## 2. State machines

### Ratchet synchronization (R14, R16)

| State | Event | Action | Next state |
|---|---|---|---|
| Ok, Allowed, Required | ratchet key message, no answered hash | reply key at the lower maximum, ratchet replaced | Agreed |
| Started | ratchet key message answering own keys | ratchet replaced at the lower maximum | Agreed |
| Agreed | first message under the new ratchet, `agreed >= min(ownMax, headerMax)` | message processed | Ok |
| Agreed | first message under the new ratchet, `agreed < min(ownMax, headerMax)` (new) | ratchet marked refused, `RSYNC RSRequired`, error `A_CRYPTO RATCHET_SYNC` | Required |
| Required, ratchet refused (new) | any message under the refused ratchet | not decrypted, error `A_CRYPTO RATCHET_SYNC` | Required |
| Required | "Fix connection" (`synchronizeRatchet`) | own ratchet key message | Started |

Other transitions are unchanged (`cryptoErrToSyncState`, `resetRatchetSync`). The "first message under the new ratchet" is the first message decrypted with a ratchet whose `rcPeerMaxVersion` is `Nothing` and whose `rcRcv` was `Nothing` before decryption.

A ratchet with `rc_refused` set is refused by `getRatchetForUpdate` (AS), for decryption and for encryption, with `A_CRYPTO RATCHET_SYNC`. `agentRatchetDecrypt'` (A) returns with the message the maximum of the decrypted header, `rcPeerMaxVersion` of the new state. Its caller, `agentClientMsg` (A, before `resetRatchetSync`), makes the check while the state is Agreed, in its transaction (`withStore`, AC:2480-2481), with the ratchet before decryption. Its `Left` result reaches `notifySync` (A), which sends `RSYNC RSRequired (Just RATCHET_SYNC)`, and the message is acknowledged as today:

```
firstMessageRefused rc headerMax_ =                     -- rc before decryption
  rcRcv rc == Nothing && rcPeerMaxVersion rc == Nothing && headerMax_ == Just headerMax
    && current (rcVersion rc) < min (maxSupported (rcVersion rc)) headerMax

onDecrypted = when (syncState == Agreed && firstMessageRefused rc headerMax_) $
  setRatchetRefused; setConnRatchetSync Required; return Left (AGENT (A_CRYPTO RATCHET_SYNC)) -- RSYNC sent by notifySync
```

`current` is the agreed version, and `maxSupported` the maximum sent in own `ratchetInfo`, both set at the creation of the ratchet; the header of the first message has the maximum kept at creation (`rcEncryptHeader`, `rcNs == 0 && rcPN == 0`).

### Key set of an address (R15)

| State | Event | Next state |
|---|---|---|
| created | sent for publication (`LSET`, `LNEW` with link data) | sent |
| sent | the router accepts the link data | published (`published_at` set) |
| sent, published | three newer key sets published | removed |

Pseudocode of a publication:

```
publishLinkData(conn, userData, rotate, pqInitKeys_) =  -- setConnShortLink'
  newest_ = getNewestKeySet conn
  keySet_ = case (pqInitKeys_, newest_) of
    (Just pqKeys, _) | rotate -> Just $ createKeySet conn (kem = pqKeys == IKUsePQ) offeredRange request
    (Just pqKeys, Nothing) -> Just $ createKeySet conn (kem = pqKeys == IKUsePQ) offeredRange request
    (_, Just newest)
      | range newest /= offeredRange -> Just $ createKeySet conn (kem = hasKem newest || pqInitKeys_ == Just IKUsePQ) offeredRange request
      | otherwise -> Just newest
    (Nothing, Nothing) -> Nothing  -- an address without key sets is kept without them, as today
  setLinkData conn (userData with keySet_)
  forM_ keySet_ markPublished
  deleteKeySetsWithThreeNewerPublished conn
```

A key set is created with rotation, with a change of range, or with initial keys given to an address without key sets, as today's `setConnShortLink'` does with initial keys (A:1200-1205).

## 3. Flows

### Path 1, both agents with version 4 on

```mermaid
sequenceDiagram
  participant O as Offering agent
  participant R as Replying agent
  Note over O: keys, KeptOffer (KOInvitation) stored with them
  O->>R: link or short link data: invitation, range 3..4, KEM key in both forms
  Note over R: reply keys; version = min(4, 4); th = SHA3-256(transcript of parsed offer + reply)<br/>ratchet RDerivationV4 th; rcVersion {current 4, maxSupported 4}
  R->>O: agentConfirmation: reply params, encConnInfo with header maxVersion 4
  Note over O: th from KeptOffer + reply; ratchet RDerivationV4 th<br/>decrypt encConnInfo; check agreed >= min(4, 4)<br/>store ratchet, codes, confirmation
  O->>R: agentConfirmation without params: agentConnInfo
```

On path 2 the requester is the offering agent with `KOInvitation` of its own invitation; on path 3 the owner is the offering agent with the key set row, and the check is made in `smpContactRequest`.

### Renegotiation (path 4)

```mermaid
sequenceDiagram
  participant L as Agent with the lower key hash (offering)
  participant H as Agent with the greater key hash (replying)
  L->>H: agentRatchetKey: keys at version 3, ratchetInfo maxVersion = own max
  H->>L: agentRatchetKey: keys at version 3, ratchetInfo answered hash, maxVersion = own max
  Note over L,H: each: version = min(ownMax, peerMax); th from both key messages; ratchet replaced
  H->>L: EREADY, header maxVersion = own max
  Note over L: version check of the first message under the new ratchet (R16)
  L->>H: EREADY
  Note over H: version check of the first message under the new ratchet (R16)
```

## 4. Protocol and API

Protocol: as the RFC states. Agent API:

| Function | Change |
|---|---|
| `setE2EVersionSwitches :: AgentClient -> E2EVersionSwitches -> IO ()` | new: sets the TVar; applies to offers, choices, key sets and ratchet key messages made after it (R10) |
| `getConnectionVerifyCodes :: AgentClient -> ConnId -> AE ConnVerifyCodesInfo`, `getConnectionsVerifyCodes :: AgentClient -> [ConnId] -> AE (Map ConnId ConnVerifyCodesInfo)` | return the codes, with `codeTranscript`, and `upgradeVersion4` beside them |
| `addressKeySetOutdated :: AgentClient -> ConnId -> AE Bool` | new: False for an address without key sets; otherwise True when the newest key set's range differs from the offered range, or it has no record of publication (R15; the apps plan's R13 calls it at each start and at a change of the option) |
| `setConnShortLink`, `setConnShortLinkAsync`, `createConnectionForLink`, `createConnection` with `UseRatchetKeys` | key sets created with the offered range, chosen and recorded as in section 2 |
| `prepareConnectionToJoin`, `prepareConnectionToAccept` | the reply's version and maximum fixed at preparation (R5) |
| `getConnShortLink` | refuses a link whose server key hash differs from that of the first queue in its link data (R1) |
| errors | as the RFC's Errors table |

## 5. Database

One migration, `M20261222_e2e_v4`, SQLite and PostgreSQL (in PostgreSQL: `BYTEA` for `BLOB`, `TIMESTAMPTZ` for `TEXT` timestamps, `SMALLINT` for the flag, as in M20260712_address_dr_rpc), with a down migration, registered in both `App.hs` and in simplexmq.cabal:

```sql
ALTER TABLE ratchets ADD COLUMN e2e_offer BLOB;                    -- KeptOffer, while the setup is not completed
ALTER TABLE ratchets ADD COLUMN rc_verify_code_transcript BLOB;     -- cached codeTranscript
ALTER TABLE ratchets ADD COLUMN rc_peer_max_version INTEGER;        -- cached rcPeerMaxVersion
ALTER TABLE ratchets ADD COLUMN rc_refused INTEGER NOT NULL DEFAULT 0; -- R16

ALTER TABLE address_ratchet_keys ADD COLUMN conn_req BLOB;          -- the address request as published with the key set
ALTER TABLE address_ratchet_keys ADD COLUMN e2e_min_version INTEGER;
ALTER TABLE address_ratchet_keys ADD COLUMN e2e_max_version INTEGER;
ALTER TABLE address_ratchet_keys ADD COLUMN published_at TEXT;
```

Down: the columns dropped in reverse order. Absent values are read as R17 states: no range 3..3, no `published_at` unpublished, no `conn_req` or `e2e_offer` completed at version 3 without a transcript, `rc_peer_max_version` NULL as 3. `createSndRatchet` and `createRatchet` (AS) set `e2e_offer` and `rc_refused` to their defaults in their `ON CONFLICT` updates, as they clear the X3DH keys today; `updateRatchet` writes `rc_peer_max_version` with `ratchet_state`. Schema dumps and the down-migration test are updated by the tests.

## 6. Changes by module

### Crypto/Ratchet.hs

- Versions as section 1; `supportedE2EEncryptVRange` 3..4.
- `pqX3dhSnd`, `pqX3dhRcv`: an argument `RatchetDerivation`; results in `Either CryptoError` / `ExceptT`; `pqX3dh` checks `dh1`, `dh2`, `dh3` for all-zero output (R7, the check of simplexmq#1921), and with `RDerivationV4 th` derives with info `"SimpleXX3DHv4" <> th` and sets `rcVerifyCodeTranscript`.
- `rootKdf :: (AlgorithmI a, DhAlgorithm a) => Maybe VersionE2E -> RootStep -> RatchetKey -> PublicKey a -> PrivateKey a -> Maybe RatchetKEMStep -> Either CryptoError (RatchetKey, RatchetKey, Key)`, its first argument the ratchet's `rcCreatedVersion`: all-zero check; version 3 as today; version 4 with the label and `SHA3-256(stepContext)` of the RFC, `dhSnd`/`dhRcv` ordered by `RootStep`. Its three call sites: `initSndRatchet` (sending), `ratchetStep` receiving and sending.
- `pqRatchetStep` returns `RatchetKEMStep` values: receiving: own `rcPQRs` public key, the header's ciphertext, the decapsulated secret; sending: `rcPQRr`, `rcPQRct`, `rcPQRss`.
- `initSndRatchet` returns `Either CryptoError`; `initRcvRatchet` stays total. Both set `rcTranscriptCode` from `rcVerifyCodeTranscript`, and `rcCreatedVersion` to 4 when it is present.
- `rcEncryptHeader`: the third argument is the offered maximum, passed by the agent; the header maximum is computed from it and the ratchet, as section "Agent.hs" states, and `maxSupported` is set to it.
- `rcDecrypt`: sets `rcPeerMaxVersion = Just msgMaxVersion` when a header is decrypted with the current or the next header key; skipped-key messages leave it unchanged.
- An all-zero output is reported as `CERatchetHeader`, which the agent reports as `A_CRYPTO RATCHET_HEADER` (RFC Errors).

### Crypto/SNTRUP761/Bindings.hs

- `KEMCiphertext` is read through a pattern, as `KEMPublicKey` is, for the step context; its constructor stays private.

### Agent/Protocol.hs

- `E2EVersionSwitches`, `offeredE2EVRange`, the transcript types and `Encoding` instances, `KeptOffer` with its `Encoding` (binary connection request, key message), `RatchetInfo` with `infoMaxVersion`, `ConnVerifyCodes` with `codeTranscript`, `ConnVerifyCodesInfo`.
- `invitationOffer` and `addressOffer`: from a parsed invitation, or the request of an address with its key set: each queue by its server's key hash, SMP client maximum, sender ID, DH key and mode; the client data; the e2e parameters with the range's maximum as version.

### Agent/Client.hs

- `e2eVersionSwitches` TVar, initialized off.

### Agent.hs

Offers and choices (R5, R9, R10, R13):
- `createConnReq`, `prepareLinkData`, `prepareInvitationLink'`, `mkJoinInvitation`, `newConnToJoin`: the offered range from the switches; the invitation as created stored as `KOInvitation` in `ratchets.e2e_offer` in the transaction that stores its keys.
- `connReqWithShortLink`: with `IKPQOn`, the KEM key is removed from the full link only when the offered range's maximum is 3 (R1).
- `compatibleInvitationUri`, `compatibleContactUri`: compatible version against the offered range; with the refusal on, an offer whose maximum is below 4 is refused with `A_VERSION`. At join (`joinConnAsync`, `startJoinInvitation`, `joinConnSrv'`), the offer of a connection with a prepared reply is checked against the range from the reply's version to its kept maximum (`getJoinE2EVRange`), so that a reply prepared before the refusal is turned on is sent (R5, R13).
- `createRatchet_` and `initRcvRatchet_` take the offer as `Maybe TranscriptOffer`, `Nothing` on path 3 until commit 5; `setupDerivation` gives `RDerivationV4 th` when version 4 is chosen and the offer is given, else `RDerivationV3`.
- `createRatchet_`: `maxSupported` = offered maximum; with version 4 chosen, `th` from `invitationOffer` of the parsed offer and the reply parameters.
- `maxSupported` of every new ratchet is the maximum that its agent offered or sent, as it is the `ownMax` of the version check and the header maximum of the first message: in `createRatchet_` (A:1491) and for the path-3 requester (A:1575-1576), the offered maximum; in `initRcvRatchet_` (A:3802), the maximum of the kept offer or key set; in `newRatchetKey` (A:4055), the own maximum sent in `ratchetInfo`.
- `getSndRatchet` callers (A:1466, A:1481, A:1588): the version of a prepared reply is read from the stored ratchet, not recomputed at join (R5).

Offering side (R1, R4, R5):
- `initRcvRatchet_`: the reply version checked against the kept offer's range (paths 1, 2) or the key set's range (path 3), else `A_VERSION`; with version 4, `th` from the `KeptOffer` (or the key set row) and the reply, `RDerivationV4 th`.
- `processConnInfo` (paths 1, 2) and `smpContactRequest` (path 3): after `decryptConnInfo`, the version check with `rcPeerMaxVersion` of the decrypted ratchet, before the ratchet is stored; path 3 uses the newest key set recorded as published and its KEM rule. A refusal: `A_VERSION`, nothing stored.

Header maximum (R5, R10): the agent passes `maxVersion (offeredE2EVRange supported switches)` to `rcEncryptHeader`, which computes the header maximum from it and the ratchet:

```haskell
maxSupported'
  | rcNs == 0 && rcPN == 0 = maxSupported rcVersion -- no message sent yet with this ratchet: the kept maximum
  | rcCreatedVersion >= Just transcriptE2EEncryptVersion = transcriptE2EEncryptVersion
  | otherwise = offeredMaxVersion
```

Renegotiation (R14, R16):
- `synchronizeRatchet'`, `sendReplyKey`: keys at version 3; `ratchetInfo` with own maximum (`storeRatchetKey` takes it). `synchronizeRatchet'` stores its key message as `KOKeyMessage` with its keys (`setRatchetX3dhKeys` takes the kept offer); the key message of `sendReplyKey` is used at once, with the ratchet created from it.
- `newRatchetKey`: the other maximum from `infoMaxVersion` (3 when absent, unparsed or below 3); own maximum from `KOKeyMessage` (3 without it) or, for a reply, the offered maximum; `RatchetVersions {current = min ownMax peerMax, maxSupported = ownMax}`; with version 4, `th` of `RenegotiationTranscript` ordered by key hash; `RDerivationV4 th`.
- `getRatchetForUpdate` refuses a ratchet with `rc_refused` set (`A_CRYPTO RATCHET_SYNC`); `agentRatchetDecrypt'` returns the decrypted header's maximum with the message; the check of section 2, the refusal mark and the state Required are in its caller, `agentClientMsg`, and `RSYNC` is sent by `notifySync`.

Codes (R12): `createSndRatchet` and `createRatchet` (AS:1474-1532) write `rc_verify_code_transcript` and `rc_peer_max_version` in their `INSERT` and `ON CONFLICT` updates; `ratchetVerifyCodes` and `verifyCodesRow` include the transcript code; `getRatchetVerifyCodes :: DB.Connection -> CR.VersionE2E -> [ConnId] -> IO (Map ConnId ConnVerifyCodesInfo)` (AS:1534-1567) reads both columns with the cached codes and takes the offered maximum, passed by the agent (A:2902-2907) as `maxVersion (offeredE2EVRange supported switches)`; it sets `upgradeVersion4 = isNothing codeTranscript && peerMax >= 4 && offeredMax >= 4`, as the refusal alone also offers version 4.

Key sets (R15): `generateAddressRatchetKeys` takes the KEM rule as `PQSupport` and the offered range; each key set is stored with its range and the address request of the fixed link data (`ConnReqUriData`): from the created link in `createConnectionForLink'` and `newRcvConnSrv`, and in `setConnShortLink'` from the fixed link data, decrypted with the link key (`SL.decryptFixedData`); `setConnShortLink'` (LSET included) follows the pseudocode of section 2; `published_at` is set, and `deleteOldAddressRatchetKeys` removes the key sets with three newer published ones, after the router accepts the queue with link data (`createConnectionForLink'`, `newRcvConnSrv`) or the link data (`addQueueLink`); a key set of a full link created without link data (NEW without link data) is recorded as published with its queue, as the full link carries it. A retried creation makes a new key set; a key set stored before a failed queue creation stays unpublished and is removed with its connection. A request with a removed key set is refused as today. `addressKeySetOutdated'` reads the newest key set: False without one; otherwise True when its range differs from the offered range or it has no record of publication.

Path 3 (R1, R4): the requester's offer is `addressOffer` of the request's `ConnReqUriData` and key set, from link data or the full link (`newConnToJoin`, `joinConnSrv'`), with the offered maximum; the owner (`smpContactRequest`) builds the offer from the key set's stored request, checks the reply version against the key set's range, refuses with `A_VERSION` a reply that proposes a KEM key through a key set without one when the newest published key set has one, and makes the version check with the newest published key set's maximum (3 without one). A key set without a stored request (created by an earlier release) gives no transcript, so version 3 is derived.

Short links (R1): `getConnShortLink'` adds `keyHash srv == keyHash srv'` to its check. Its test restarts the router with the same store and another identity (tests/fixtures/ca2.crt, server2.crt) and resolves the link with that identity's key hash.

### Agent/Store/AgentStore.hs

Functions for the new columns: `createRatchetX3dhKeys` stores the kept offer with the keys, `getRatchetX3dhKeys` returns it with them, `setKeptOffer`, `getNewestPublishedAddressKeys`, `markAddressKeysPublished`, `setRatchetRefused`; `getCurrentAddressRatchetKeys` and `getAddressRatchetKeys` return `AddressKeySet` (Store.hs: keys, range, request, publication); changes of `createSndRatchet`, `createRatchet`, `updateRatchet`, `getRatchetVerifyCodes`, `deleteOldAddressRatchetKeys`, `createAddressRatchetKeys`, `setRatchetX3dhKeys` (the kept offer) and `getRatchetForUpdate` (the refusal mark).

### Protocol documents

- protocol/pqdr.md: version 4: the transcript, the X3DH and root step derivations of both versions, the labels.
- protocol/agent-protocol.md: `ratchetInfo` with `maxVersion`; the version check; key sets with ranges and publication; the short link key hash.
- protocol/crypto-registry.md: the six strings; X448 and AES-256-GCM listed for version 4 with the justification and review of D7; AES-256-GCM with 16-byte IVs is Restricted to the double ratchet, as version 4 is a new protocol version, and Legacy-only allows existing wire formats only.

## 7. Tests

| Rule | Test | Module |
|---|---|---|
| R1, R2 | equal initial keys and transcript codes for one setup, at version 4; different keys when one field of the offer differs (each queue field, client data, range maximum, KEM key) or the reply differs; suite label with and without a KEM secret | DoubleRatchetTests, a transcript module test |
| R1 | the full link of a version-4 invitation with `IKPQOn` has the KEM key | FunctionalAPITests, short links |
| R1 | a short link whose key hash differs from its link data is refused with `A_LINK` | FunctionalAPITests, short links |
| R3 | each root derivation at version 4 depends on the step's DH keys, KEM key and ciphertext (a changed input gives other keys); version-3 ratchets derive as today (vectors from master) | DoubleRatchetTests |
| R4 | path 1, 2, 3: a lowered offer range (link edited to 3..3) between version-4 agents is refused with `A_VERSION`; path 3: a request through an older key set without a KEM key while the newest has one, with a KEM key proposed, is refused | FunctionalAPITests |
| R5 | a connection prepared with version 4 on and joined after the switch is turned off is set up at version 4; prepared with version 4 off, joined with it on: version 3; on path 2, a prepared connection and a retried join across a change of the switch keep the offer fixed at preparation | FunctionalAPITests |
| R6 | the R1, R4 and R5 tests on each of paths 1-4 | FunctionalAPITests |
| R7 | low-order keys refused in X3DH and in ratchet steps, versions 3 and 4 (the tests of simplexmq#1921) | DoubleRatchetTests |
| R8 | a version-3 ratchet whose current version is raised to 4 keeps the version-3 derivation (messages decrypt both ways) | DoubleRatchetTests |
| R9, R10 | the version matrix: off/off, off/on, on/off, on/on on paths 1-4 gives 3, 3, 3, 4; switching off keeps version-4 connections working; headers of version-3 ratchets carry maximum 3 with version 4 off | FunctionalAPITests |
| R11 | existing version-3 connections stay at version 3 after the switch is turned on, until renegotiation | FunctionalAPITests |
| R12 | `codeTranscript` equal on both sides of a version-4 connection, absent at version 3; `upgradeVersion4` true only for a version-3 connection with both agents on | FunctionalAPITests |
| R13 | with the refusal on: offers 4..4; an offer with maximum 3 is refused with `A_VERSION`; setups with an agent with version 4 on are made at version 4 on paths 1-3; a setup prepared before the refusal is turned on is completed at version 3 on paths 1-3; renegotiation with a version-3 agent is made at version 3 (Q3 a) | FunctionalAPITests |
| R14 | `ratchetInfo` encodings with and without `maxVersion`, and its parse by today's parser (trailing bytes skipped); renegotiation at the lower maximum in the matrix | ConnectionRequestTests, FunctionalAPITests |
| R15 | key sets created with the offered range; republication when the range changes; `published_at` set after acceptance; three newer published key sets remove an older one; `addressKeySetOutdated` | FunctionalAPITests |
| R16 | a renegotiation whose first message is refused leaves the state Required, and messages under that ratchet are not decrypted | FunctionalAPITests |
| R17 | the migration's up and down (schema dump, down-migration test); a ratchet JSON without the new fields decodes with them absent; an agent with the earlier configuration keeps version-3 connections | SchemaDump, DoubleRatchetTests, FunctionalAPITests |

The agents of earlier releases are tested with `appVersionsCfg` and an e2e range of 3..3, as in "Connections with apps of earlier versions".

## 8. Order of work

The commits of simplexmq#2169, each built and tested in the fork's reduced build:

1. Ratchet: derivations of version 4, the all-zero check in both versions, `rcPeerMaxVersion`, tests R3, R7, R8 (crypto only, with version-4 derivations passed in the tests); `currentE2EEncryptVersion` stays 3, so agents offer and choose 3..3 as today.
2. Storage: the migration, `KeptOffer` with its `Encoding`, the codes and the other agent's maximum in `ratchets` (`createSndRatchet`, `createRatchet`, `updateRatchet`, `getRatchetVerifyCodes` and the fields of `ConnVerifyCodes`), schema dumps, R17 tests. The store functions of kept offers, of key sets and of the refusal mark are added with their callers, in commits 3, 5 and 4.
3. Paths 1 and 2: `currentE2EEncryptVersion` raised to 4 together with the switches and `offeredE2EVRange`; kept offers, transcripts, the version check, the header maximum and codes on these paths, and the KEM key in the full link of a version-4 invitation (`connReqWithShortLink`); tests R1 (with "the full link of a version-4 invitation with `IKPQOn` has the KEM key"), R2, R4, R5, R11, R12, and the parts of R6, R9 and R10 for paths 1 and 2. The sites of paths 3 and 4 (A:1065-1069, A:1089-1090, A:1525-1538 (`compatibleContactUri`, the key-set choice) for key sets; A:2724-2726, A:4053-4055 for renegotiation) keep the range 3..3 until their commits, so that key sets and key messages are unchanged.
4. Path 4, renegotiation: `ratchetInfo` maximum, transcript, refusal; tests R14, R16, and the parts of R6, R9 and R10 for path 4.
5. Path 3, key sets and links: key-set ranges, publication, `TOAddress`, the path-3 version check and KEM rule, the API for the start step, the short link key hash; tests R15, and the parts of R1, R4, R6, R9 and R10 for path 3.
6. The refusal of version 3 (switch off by default); tests R13.
7. Protocol documents and the registry.
