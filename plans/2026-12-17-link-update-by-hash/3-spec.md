# Specification

## 1. Types

Transport.hs:

```haskell
linkSwapSMPVersion :: VersionSMP
linkSwapSMPVersion = VersionSMP 24

currentClientSMPRelayVersion :: VersionSMP
currentClientSMPRelayVersion = VersionSMP 24

currentServerSMPRelayVersion :: VersionSMP
currentServerSMPRelayVersion = VersionSMP 24

proxiedSMPRelayVersion :: VersionSMP
proxiedSMPRelayVersion = VersionSMP 23
```

Protocol.hs:

```haskell
newtype LinkDataHash = LinkDataHash ByteString
  deriving (Eq, Show)
  deriving newtype (Encoding)

linkDataHash :: EncUserDataBytes -> LinkDataHash
linkDataHash (EncDataBytes s) = LinkDataHash $ C.sha3_256 s

data Command (p :: Party) where
  LSWP :: LinkDataHash -> EncUserDataBytes -> Command Recipient

data CommandTag (p :: Party) where
  LSWP_ :: CommandTag Recipient
```

QueueStore/Types.hs:

```haskell
class StoreQueueClass q => QueueStoreClass q s where
  swapQueueLinkData :: s -> q -> LinkDataHash -> EncUserDataBytes -> IO (Either ErrorType (Maybe QueueLinkData))
```

- `Right Nothing`: the new user data is stored.
- `Right (Just d)`: the hashes differ; `d` is the stored link data.
- `Left AUTH`: the queue has no link data.

QueueStore/STM.hs:

```haskell
data STMQueueStore q = STMQueueStore
  { queues :: TMap RecipientId q,
    senders :: TMap SenderId RecipientId,
    notifiers :: TMap NotifierId RecipientId,
    services :: TMap ServiceId STMService,
    serviceCerts :: TMap CertFingerprint ServiceId,
    links :: TMap LinkId RecipientId,
    storeLog :: TVar (Maybe (StoreLog 'WriteMode)),
    linkLock :: Lock
  }
```

`linkLock` is held by `addQueueLinkData`, `swapQueueLinkData` and `deleteQueueLinkData`, each from before its step
until after its store log record. None of them calls another while holding it.

Client.hs:

```haskell
swapSMPQueueLink :: SMPClient -> NetworkRequestMode -> RcvPrivateAuthKey -> RecipientId -> LinkDataHash -> EncUserDataBytes -> ExceptT SMPClientError IO (Maybe QueueLinkData)
```

- `Nothing`: the server stored the new user data.
- `Just d`: the server kept `d`. When `d` has the sent user data, the write was applied by an earlier attempt (R8).
- `PCETransportError TEVersion`: the session version is below v24.

## 2. State machines

Link data of one queue under `LSWP h u'`, signed by a recipient key of the queue:

| State | Condition | Response | Next state |
|---|---|---|---|
| contact queue, `(lnkId, (fd, u))` | `sha3_256 u == h` | `OK` | `(lnkId, (fd, u'))` |
| contact queue, `(lnkId, (fd, u))` | `sha3_256 u /= h` | `LNK sId (fd, u)` | `(lnkId, (fd, u))` |
| contact queue without link data | | `ERR AUTH` | without link data |
| messaging queue | | `ERR AUTH` | unchanged |

A contact queue is a queue for which `isContactQueue` holds, as for `LGET`.

Server:

```
LSWP h u' for queue q:
  not (isContactQueue q) -> ERR AUTH
  memory store: take linkLock
  one step:
    linkData q
      none -> ERR AUTH
      (lnkId, (fd, u))
        sha3_256 u == h -> linkData q := (lnkId, (fd, u'))
        otherwise -> LNK (senderId q) (fd, u)
  after a store: store log record CreateLink q lnkId (fd, u'), then OK
  memory store: release linkLock
```

In the memory store, `linkLock` is held from before the step until after the store log record,
as in `LSET` and `LDEL`.
In PostgreSQL, the step is one transaction, with the queue's row locked by `SELECT ... FOR UPDATE`.

## 3. Flows

```mermaid
sequenceDiagram
  participant C as Client
  participant S as Server
  participant M as Memory store
  participant L as Store log
  C->>S: LSWP h u'
  S->>S: check signature and contact queue
  S->>M: swapQueueLinkData
  M->>M: take linkLock
  M->>M: compare hash, store u'
  M->>L: CreateLink
  M->>M: release linkLock
  S-->>C: OK
```

## 4. Protocol and API

```abnf
recipientCmd = create / subscribe / subscribeMultiple / rcvSecure / recipientKeys /
               enableNotifications / disableNotifications / getMessage /
               acknowledge / suspend / delete / getQueueInfo / setShortLink /
               swapShortLink / deleteShortLink
swapShortLink = %s"LSWP " linkDataHash encUserData
linkDataHash = shortString ; SHA3-256 of the stored encUserData, without its length prefix
encUserData = largeString
```

Responses:
- `ok`: the user data is stored;
- `linkResponse`: the hashes differ; the stored data;
- `error AUTH`:
  - a queue without link data;
  - a messaging queue;
  - a signature by a key other than the recipient keys.

Versions:
- v24 is `linkSwapSMPVersion`;
- the client function refuses sessions below v24;
- the server parses `LSWP` in sessions of every version;
- `proxiedSMPRelayVersion` stays 23.

Forwarding: a relay answers a forwarded `LSWP` with `CMD PROHIBITED`, as every recipient command (`forwardParty`).

Store log: the record is `CreateLink` (`LINK`), with the stored link ID and fixed data and the new user data. Replay is unchanged (`addQueueLinkData`).

Sizes: `LSWP` with 13,824 bytes of user data is 2,042 bytes shorter than `LSET` with the same link data: `LSET` has the link ID (25 bytes) and the fixed data (2,050 bytes), `LSWP` has the hash (33 bytes).

Crypto registry:
- SHA3-256 row: short-link data hash `sha3_256(encUserData)`, SMP v24+;
- other derivations: `Short-link data hash | sha3_256(encUserData) | linkDataHash in Protocol.hs, compared by the router in LSWP | SMP v24+`.

## 5. Database

Schema and migrations are unchanged.

One transaction of `swapQueueLinkData`:

```sql
SELECT link_id, fixed_data, user_data
FROM msg_queues
WHERE recipient_id = ? AND deleted_at IS NULL
FOR UPDATE;

UPDATE msg_queues
SET user_data = ?
WHERE recipient_id = ?;
```

The update is executed only when the stored link data is present and its hash equals the hash in the command.

## 6. Changes by module

- `src/Simplex/Messaging/Transport.hs`:
  - `linkSwapSMPVersion`, exported;
  - current client and server versions 24;
  - the version history line and the comment of `proxiedSMPRelayVersion` wait for the user's approval of comments.
- `src/Simplex/Messaging/Protocol.hs`:
  - `LinkDataHash` and `linkDataHash`, exported;
  - `LSWP` and `LSWP_`;
  - tag encoding and decoding;
  - `encodeProtocol`: `LSWP h u -> e (LSWP_, ' ', h, u)`;
  - `protocolP`: `LSWP_ -> LSWP <$> _smpP <*> smpP`.
- `src/Simplex/Messaging/Server.hs`: `LSWP h u -> withQueue $ \q qr -> checkContact qr $ maybe OK (LNK (senderId qr)) <$$> liftIO (swapQueueLinkData (queueStore ms) q h u)`.
- `src/Simplex/Messaging/Server/QueueStore/Types.hs`: `swapQueueLinkData`.
- `src/Simplex/Messaging/Server/QueueStore/STM.hs`:
  - `linkLock`, created in `newQueueStore`;
  - `swapQueueLinkData`: the step in `atomically`, the store log record after it, both in `withLock' linkLock`;
  - `addQueueLinkData`, `deleteQueueLinkData`: the same.
- `src/Simplex/Messaging/Server/QueueStore/Postgres.hs`: `swapQueueLinkData`: the transaction of section 5, then the queue record and the store log record, as `addQueueLinkData`.
- `src/Simplex/Messaging/Client.hs`: `swapSMPQueueLink`, exported; below v24 it returns `TEVersion`, as `directResolveName`.
- `protocol/simplex-messaging.md`:
  - version 24 in the header, the introduction and the version history;
  - "Swap short link data" after "Set short link", and its line in the table of contents;
  - `swapShortLink` in `recipientCmd`;
  - "Link response": sent also in response to `LSWP`.
- `protocol/crypto-registry.md`: section 4.
- `contributing/PROJECT.md`, `rfcs/README.md`: SMP v24.
- `tests/ServerTests.hs`: section 7.
- `tests/SMPProxyTests.hs`: in `testChangedFwdVersion`, the checks of forwarding below v23 are made at `prevVersion fwdNoncesSMPVersion`.

Reused from simplex-chat/simplexmq#2005:
- the names `LSWP`, `LinkDataHash`, `linkDataHash`, `linkSwapSMPVersion`, `swapSMPQueueLink`, `swapQueueLinkData`;
- the PostgreSQL transaction;
- the tests of swaps, concurrent swaps, client versions and restart;
- the change of `testChangedFwdVersion`.

## 7. Tests

| Rule | Test |
|---|---|
| R1, R3 | "swaps short link user data when the stored data hash matches": `OK`; `LGET` returns the new user data with the same link ID and fixed data |
| R2 | same test: `LSWP` with another hash returns `LNK` with the stored data; `LGET` returns it unchanged |
| R1, R2 | "stores one of concurrent swaps from the same data": two connections send `LSWP` with one hash; one receives `OK`, the other `LNK` with the stored data; a swap from that data returns `OK` |
| R4 | "refuses swaps of queues without link data and of messaging queues": `ERR AUTH` for each, and for a signature by another key |
| R8 | in the first test: the applied `LSWP` sent again returns `LNK` with the sent user data |
| R4 | SMP syntax, `LSWP`: without signature and without queue ID, `CMD NO_AUTH` |
| R4 | "swaps short link user data of a contact queue without queue mode": a queue created without queue data, `LSET`, then `LSWP` returns `OK` |
| R7 | the order of concurrent link writes in the store log is checked by review: a test would need a hook between the step and the log write |
| R5 | "sends swaps only in v24 sessions": a client with versions up to v23 receives `TEVersion`; a v24 client stores the data |
| R6 | tests of "Short links" and "SMP syntax", unchanged<br>agent tests at the previous version (`smpCfgVPrev`), now v23<br>`testChangedFwdVersion`, with forwarding below v23 |
| R7 | "restores swapped link data after restart": memory store with store log, and PostgreSQL; three swaps, restart, `LGET` returns the last data, and a swap from it returns `OK`; then `LDEL`, restart, `LGET` returns `ERR AUTH` |

Reduced build selection: `/`.

## 8. Order of work

One pull request in simplex-chat/simplexmq:
1. this plan;
2. the protocol, server, store and client changes with their tests and documents.
