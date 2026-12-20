# Each message written into one buffer by sized builders

## Question

Q1. TLS records.
- Premises:
  - TLS takes 8 large pinned objects per 16 KB block sent (T01, 82,128 B) and 4 per block received (T02).
  - That is 8 of 37 large objects per sent message and 24 of 46 per NSE message; this plan removes 12 and 7.
  - The allocations are in the record layer of `tls` 2.6.4, which encrypts all transport: each lazy chunk becomes a record (Network/TLS/Core.hs:404), the AEAD ciphertext and tag are concatenated (Record/Encrypt.hs:125-126), and the header and record are concatenated (Record/Send.hs:25).
  - Estimate of 18 Dec, for blocks sent only: 8 → about 2 large objects per block, 3 days of work.
  - Options A and B remove 6 per sent message (8 → 2) and 12 per NSE message (16 → 4 of its 24; the 8 of receives stay), and take at most 0.043 MiB off the NSE's peak.
- A, recommended: an upstream pull request to `tls` only, used once released.
  Our code holds no patch to TLS; the saving arrives with an upstream release, at a time we do not control.
- B: our patched `tls` in cabal.project until upstream releases the change.
  The saving arrives with our release; we review and rebase a patch of a security-critical library at each `tls` release.
- C: out of scope.
  TLS stays at 8 objects per sent block and 4 per received block.

## Problem

The agent, the SMP client and the transport build each message by concatenating ByteStrings.
Each intermediate ByteString is a pinned allocation, large or small, and pinned blocks fragment the heap, as with the long-lived values moved to ShortByteString in #2151.
The benefit of this plan is fewer pinned allocations per message.
Encoders and TLS together can take at most about 0.25 MiB off the NSE's peak, as a minor collection starts after every 256 KiB of large objects (`-A256k`, measured 18 Dec).

Census of one message, simplexmq b1b0efd7, GHC 9.14.2, bytestring 0.12.2.0, crypton 2.3.0, tls 2.6.4 (fork runs [50211037863](https://github.com/evgeny-simplex/simplexmq/actions/runs/50211037863) and [50212543807](https://github.com/evgeny-simplex/simplexmq/actions/runs/50212543807), harness: fork branch `ep/encoders-census`, tests/EncodersCensus.hs), baseline from run 50212543807:

| Window, per message | Large pinned objects | Large pinned bytes | Small pinned bytes | Allocated bytes |
|---|---|---|---|---|
| send, 150 B, PQ off | 37 | 501,856 | 59,896 | 936,058 |
| send, 12,000 B, PQ off | 44 | 574,400 | 58,502 | 1,015,949 |
| send, 150 B, PQ on | 41 | 545,560 | 121,396 | 1,075,717 |
| receive (subscription), 150 B, PQ off | 27.05 | 306,710 | 66,613 | 899,507 |
| receive with receipt, 150 B, PQ off | 64 | 808,670 | 119,924 | 1,744,351 |
| receive by GET (NSE), 150 B, PQ off | 46 | 543,664 | 83,946 | 1,301,254 |
| receive by GET (NSE), 12,000 B, PQ on | 51 | 606,120 | 116,291 | 1,431,920 |

An object of 3,277 B or more is a large object (80% of a 4 KiB block).
Small pinned bytes are the filled bytes of small pinned blocks; every `smpEncode` of a field and every `encodeWord16` allocates one (bytestring Data/ByteString/Internal/Type.hs:781-782).
The tables below count large objects; small pinned bytes are measured after each pull request.

## Encoders of a sent message

Large pinned objects per call, census micro entries (150 B, PQ off; 12,000 B where it differs).
"After" counts the objects left after pull requests 1–4.

| Step | Code (master 72406cfd) | Now | After | Objects left |
|---|---|---|---|---|
| S01 AgentMessage encoded at enqueue, hashed | Agent.hs:2570-2571, 2582-2586 | 0 (2 at 12,000 B) | 0 (1) | the encoding, input of `sha256Hash` |
| S01 AgentMessage encoded at delivery | Agent.hs:2653 | 0 (2) | 0 (0) | |
| S07+S08 `rcEncryptMsg`: pad, AES-GCM, `EncRatchetMessage` | Ratchet.hs:961-965, 773-775; Crypto.hs:1069-1073, 1113-1119 | 5 | 3 | padded plaintext; ciphertext; `EncRatchetMessage` |
| S09 `AgentMsgEnvelope` | Agent.hs:2656-2658; Agent/Protocol.hs:897-903 | 1 | 1 | `sendAgentMessage` argument |
| S10 `ClientMessage` | Agent/Client.hs:2138-2139; Protocol.hs:1183-1184 | 1 | 0 | |
| S11+S12 `agentCbEncrypt`: pad, crypto_box | Agent/Client.hs:2263-2271; Crypto.hs:1322-1353 | 4 | 2 | padded plaintext; XSalsa20 output with the tag |
| S13 `ClientMsgEnvelope` | Agent/Client.hs:2271; Protocol.hs:1159-1161 | 1 | 1 | `SEND` body |
| S14 `encodeTransmissionForAuth` of `SEND` | Client.hs:1428-1433; Protocol.hs:1907, 2420-2438 | 3 | 1 | `tForAuth`, input of the authenticator or signature |
| S15 `cbAuthenticate` | Client.hs:1450-1467; Crypto.hs:1399-1400 | 0 | 0 | |
| S16 `tEncodeBatch1` | Client.hs:1382; Protocol.hs:557-566, 2405-2415 | 3 | 0 | |
| S17+S18 `tPutBlock`: pad, secret_box | Client.hs:675-680; Protocol.hs:2365-2371; Transport.hs:724-731 | 4 | 2 | padded block; XSalsa20 output with the tag |
| T01 TLS send of a block | Transport.hs:453-455; `tls` | 8 | 8 | Q1 |
| sum of encoders (S01–S18) | | 22 (26) | 10 (11) | |

Per sent message: 37 → 25 large objects at 150 B, 44 → 29 at 12,000 B (estimate from the micro entries; measured after each pull request).
With a service certificate, `authTransmission` copies `tForAuth` once more (`fp <> t`, Client.hs:1465), as now.

### Proxied send

The census measured direct sends only. Counts by code reading, per message, after `agentCbEncrypt`:

| Step | Code | Now | After |
|---|---|---|---|
| inner `SEND` transmission, `tForAuth` | Client.hs:1247 | 3 | 1 |
| inner batch | Client.hs:1250-1254 | 3 | 0 |
| `cbEncrypt` of the batch to the relay: pad, crypto_box | Client.hs:1255 | 4 | 2 |
| `PFWD` transmission (no key, `tForAuth` not built) | Client.hs:1258; Client.hs:1428-1433 | 2 | 0 |
| `tEncodeBatch1` | Client.hs:1382 | 3 | 0 |
| `tPutBlock` | Transport.hs:724-731 | 4 | 2 |
| sum | | 19 | 5 |

## Encoders of a message received by GET (NSE)

| Step | Code | Now | After |
|---|---|---|---|
| `GET` command block: transmission, pad, secret_box | Client.hs:909-913, 1371-1382; Transport.hs:724-731 | 5 | 2 |
| `ACK` command block (R13, S19) | Client.hs:1112-1116 | 5 | 2 |
| TLS send of the two blocks (T01) | | 16 | 16 (Q1) |
| copy of each received transmission with the session ID (R02) | Protocol.hs:1836 | 1 | 0 |

The `GET` block has no micro entry; its count is taken from the `ACK` block entry S19 (harness line 367).
Per NSE message: 46 → 39 large objects.
Of the other 19 objects, 8 are TLS receive of two blocks (T02), 2 block decryption (R01), 2 decryption of the server layer, in `getQueueMessage` and in `processSMP` (R03, section "Out of this plan"), 1 decryption of the end-to-end layer (R05), 1 ratchet decryption (R09) and 1 the ratchet state's JSON (R10); 4 are not attributed by the micro entries.

## Server

The SMP server delivers `MSG` and responses by `tPut` of `encodeTransmission` (Server.hs:1242; Protocol.hs:2356-2371, 2428-2433), with `encodeProtocol` of `BrokerMsg` (Protocol.hs:2033), and encrypts each delivered message body with `cbEncryptMaxLenBS`, which pads with `padMaxLenBS` (Server.hs:2249; Crypto.hs:1153-1157, 1345-1346).
The relay's forwarded responses use `batchTransmissions` of `encodeTransmission` (Server.hs:2181); the notification server uses `tPut` of `encodeTransmission` (Notifications/Server.hs:796).
Pull requests 1–3 apply to these paths: per delivered message, the message body is padded in place with its tag in place, and the transmission and batch are written into the padded block.
The census does not measure the server.
ServerTests, SMPProxyTests and BatchingTests check the server's blocks against the client's parser.

## Design

### Sized builder

A builder knows its length before any byte is written.
Running it allocates one pinned buffer of exactly that length and writes every part in place.

```haskell
-- Simplex.Messaging.Encoding
data SizedBuilder = SizedBuilder
  { builderLength :: Int,
    writeBuilder :: Ptr Word8 -> IO ()
  }

instance Semigroup SizedBuilder where
  SizedBuilder l1 w1 <> SizedBuilder l2 w2 = SizedBuilder (l1 + l2) $ \p -> w1 p >> w2 (p `plusPtr` l1)

instance Monoid SizedBuilder where
  mempty = SizedBuilder 0 $ \_ -> pure ()

bytes :: ByteString -> SizedBuilder
shortBytes :: ShortByteString -> SizedBuilder
word8 :: Word8 -> SizedBuilder
word16 :: Word16 -> SizedBuilder
word32 :: Word32 -> SizedBuilder

buildBytes :: SizedBuilder -> ByteString
buildBytes (SizedBuilder n w) = BI.unsafeCreate n w
```

- `buildBytes` allocates one `mallocPlainForeignPtrBytes` of `n` bytes (bytestring Data/ByteString/Internal/Type.hs:641-663, 725-726, 781-782).
- `shortBytes` uses `copyToPtr` of Data.ByteString.Short.Internal (Internal.hs:128, 1528-1534).
- `word16` and `word32` write big-endian, as `encodeWord16` and `encodeWord32` (`htons`, `htonl`; network-transport 0.5.9 Network/Transport/Internal.hs:73-76, 88-91), which the instances use now (Encoding.hs:75-85).

### Encoding class

```haskell
class Encoding a where
  {-# MINIMAL (smpEncode | smpBuild), (smpDecode | smpP) #-}
  smpEncode :: a -> ByteString
  smpEncode = buildBytes . smpBuild
  smpBuild :: a -> SizedBuilder
  smpBuild = bytes . smpEncode
  smpDecode :: ByteString -> Either String a
  smpP :: Parser a
```

- An instance of a type encoded into a message, a transmission or a block defines `smpBuild` and drops `smpEncode`; its `smpEncode` then allocates once.
- Other instances are unchanged; `smpBuild` copies their `smpEncode`.
- The callers of `smpEncode` are unchanged.
- The tuple instances define `smpBuild` as the `<>` of the fields' builders, in place of `B.concat` of the fields' `smpEncode`.
- `Large s`: `word16 (length) <> bytes s`; `Tail s`: `bytes s`.
- `StrEncoding` is unchanged.
- Pull request 1 adds the first rule to contributing/CODE.md, section "Encodings": an instance of a type encoded into a message, a transmission or a block defines `smpBuild`.
- Record fields that hold an encoded message stay ByteStrings: `encAgentMessage` of `AgentMsgEnvelope`, the body of `ClientMessage`, the body of `SEND`.
  Their 3 objects per sent message are reconsidered with the measurement after pull request 4.

### Protocol encoding

- `encodeProtocol :: Version v -> msg -> SizedBuilder` in class `ProtocolEncoding` (Protocol.hs:1878); the local `e = smpEncode` of each instance becomes `e = smpBuild`.
- Instances: SMP commands and broker messages (Protocol.hs:1885, 2033), NTF (Notifications/Protocol.hs:228, 334), XFTP (FileTransfer/Protocol.hs:217, 327).
- `TransmissionForAuth {tForAuth :: ~ByteString, tToSend :: SizedBuilder}`: `tForAuth` is built once, only when a key authorizes the command.
- `encodeTransmission` returns a `SizedBuilder`, and `SentRawTransmission = (Maybe TAuthorizations, SizedBuilder)` (Protocol.hs:575, 2428-2433): the server's transmissions are written into the padded block, as the client's.
- `tEncode`, `tEncodeForBatch`, `tEncodeBatch1`, `batchTransmissions_` return builders; the length check of a batch reads `builderLength`.
- `sndQ` of `PClient` holds `(Maybe (Request err msg), SizedBuilder)`; `tPutBlock` takes a `SizedBuilder`.
- A proxied command's batch is written into the padded buffer of `cbEncrypt` (Client.hs:1247-1255).
- Callers of `encodeProtocol` outside the instances: Protocol.hs:2437 and tests/SMPNamesTests.hs:140-149, which apply `buildBytes`.
- Callers of the transmission encoders: Client.hs, Server.hs, Notifications/Server.hs, FileTransfer/Protocol.hs, Transport.hs, and tests BatchingTests, ServerTests, NtfServerTests, RSLVTests, SMPProxyTests, XFTPWebTests.

### Padding in place

```haskell
pad :: SizedBuilder -> Int -> Either CryptoError ByteString
pad msg paddedLen
  | len <= maxMsgLen && padLen >= 0 = Right $ BI.unsafeCreate paddedLen $ \p -> do
      writeBuilder (word16 (fromIntegral len) <> msg) p
      fillBytes (p `plusPtr` (len + 2)) 35 padLen
  | otherwise = Left CryptoLargeMsgError
  where
    len = builderLength msg
    padLen = paddedLen - len - 2
```

The message argument of `pad`, `encryptAEAD`, `sbEncrypt_`, `cbEncrypt`, `sbEncrypt` and `rcEncryptMsg` becomes a `SizedBuilder`.
A caller that holds a ByteString passes `bytes s`.
`padMaxLenBS` (Crypto.hs:1153-1157) writes its length, message and fill into one buffer of `2 + len + max 0 padLen` bytes, the bytes of master for every input, `unsafeMaxLenBS` values longer than `maxLength` included.
Its length prefix is `word16 (fromIntegral len)`, as master's `encodeWord16 (fromIntegral len)`.

### crypto_box output with the tag in place

- crypton 2.3.0 `combine` (Crypto/Cipher/Salsa.hs:59-80, re-exported by XSalsa.hs:13-18) allocates its output with `alloc n` of its argument's type `ba`, reads the input with `withByteArray` and tests it with `null`.
- `alloc` calls `allocRet` of that type (ram 0.22.1 Data/ByteArray/Methods.hs:60-64; class at Data/ByteArray/Types.hs:39-45).
- `Simplex.Messaging.Crypto` defines a type whose allocation reserves 16 bytes before the data:

```haskell
data Headroom = Headroom Int ByteString

instance ByteArrayAccess Headroom where
  length (Headroom h s) = B.length s - h
  withByteArray (Headroom h s) f = BA.withByteArray s $ \p -> f (p `plusPtr` h)

instance ByteArray Headroom where
  allocRet n f = second (Headroom 16) <$> BA.allocRet (n + 16) (\p -> f (p `plusPtr` 16))
```

- `xSalsa20` is generalised to `ByteArray ba`; `cryptoBox` passes `Headroom 0 s`, computes the Poly1305 tag over the ciphertext, writes it into the 16 reserved bytes and returns the whole buffer.
- The reserved bytes are not initialised (`mallocByteString`, ram Types.hs:51-55): the tag is written in the same IO action that returns the buffer.
- `allocRet` is the only method of `ByteArray` (ram Types.hs:39-45), and every allocation of ram goes through it (Methods.hs:60-63, 85-86, 220-231, 316-317), so every `Headroom` that crypton allocates has 16 bytes of headroom.
- Risk: crypton returns its input in place of a new output; that output has no headroom, and the tag is then concatenated, as now, with the same bytes.
- A unit test checks that `XSalsa.combine` on `Headroom 0 s` returns 16 bytes of headroom, so a change of crypton within 2.3.* (simplexmq.cabal:428) that loses the saving fails the test.
- `Eq`, `Ord` and `Monoid` instances, superclasses of `ByteArray`, compare and join the data without headroom.

### Buffers that stay

```mermaid
flowchart LR
  AM["AgentMessage<br>builder"] --> P1["padded plaintext<br>buffer 1"]
  P1 --> G["AES-GCM<br>ciphertext 2"]
  G --> ERM["EncRatchetMessage<br>3"]
  ERM --> AME["AgentMsgEnvelope<br>4"]
  AME --> CM["ClientMessage<br>builder"]
  CM --> P2["padded plaintext<br>buffer 5"]
  P2 --> X1["XSalsa20 output<br>with the tag 6"]
  X1 --> CME["ClientMsgEnvelope<br>7"]
  CME --> T["SEND transmission<br>builder"]
  T --> FA["tForAuth 8"]
  T --> B["batch<br>builder"]
  FA --> AU["authenticator"]
  AU --> B
  B --> P3["padded block<br>buffer 9"]
  P3 --> X2["XSalsa20 output<br>with the tag 10"]
  X2 --> TLS["TLS records (Q1)"]
```

- Crypto calls read and write contiguous pinned memory: buffers 1, 2, 5, 6, 8, 9 and 10.
  Each padded buffer is written once from its builder, so a crypto input costs one allocation.
- Buffers 3, 4 and 7: record fields that hold an encoded message (section "Encoding class").
- Buffer 10 goes to `cPut` as one strict chunk: `tls` sends each chunk of a lazy ByteString as its own record (tls 2.6.4 Network/TLS/Core.hs:404).

## Output unchanged

Fixtures of master's bytes, in tests/CoreTests/EncodingTests.hs, added by pull request 1 before any instance is converted:

- One value per constructor of each type converted in pull requests 1–4: the base instances, `AgentMessage`, `AMessage`, `APrivHeader`, `AgentMsgEnvelope`, `EncRatchetMessage`, `EncMessageHeader`, `ClientMessage`, `PrivHeader`, `ClientMsgEnvelope`, `PubHeader`, every SMP command and broker message, the NTF and XFTP commands and responses.
- Transmissions and batches: `encodeTransmissionForAuth`, `tEncodeBatch1`, `batchTransmissions'` of 1, 2 and 255 transmissions.
- Padding: `pad` at lengths 0, `paddedLen - 2`, `paddedLen - 1` (error) and `maxMsgLen`, with the fill.
- crypto_box and secret_box with a fixed key and nonce (`cbEncrypt`, `sbEncrypt`, `cbEncryptMaxLenBS`, `cbAuthenticate`); the block of `tPutBlock` is taken at `sbEncrypt` with a fixed block key and nonce and a batch of one transmission, so the fixture needs no transport.
- `padMaxLenBS` at message lengths 0, `maxLength` and `maxLength + 1`, the last built with `unsafeMaxLenBS`, as the server's message store builds bodies (Server/MsgStore/Postgres.hs:260, read by Server.hs:2249).
- Values with keys and nonces use fixed constants.
- The fixture file is written by the test with an environment variable, as the sntrup761 fixtures (scripts/ci/README.md), from master's code, and compared in every later run.
- Cost: hand-written values, one per constructor, about 1 day; generators are not written.

Builder laws are QuickCheck properties on generated ByteStrings: `buildBytes (a <> b) == buildBytes a <> buildBytes b`; `builderLength b == B.length (buildBytes b)`.
The existing agent, server, XFTP and notification tests check interoperation.

## Pull requests

```mermaid
flowchart LR
  PR1["1 Encoding: SizedBuilder,<br>smpBuild, pad in place"] --> PR2["2 crypto_box output<br>with the tag in place"]
  PR2 --> PR3["3 SMP transmissions<br>and blocks as builders"]
  PR3 --> PR4["4 agent send path<br>as builders"]
  PR4 --> PR5["5 received transmission<br>not copied"]
  PR5 --> SC["simplex-chat on<br>the new simplexmq"]
```

| # | Change | Large objects removed per message (estimate from the census) |
|---|---|---|
| 1 | `SizedBuilder`, `smpBuild`, base instances; `pad` and the padded encryptions take builders; `padMaxLenBS` in one buffer; fixtures; the CODE.md rule | send: 4 (S07 2, S11 1, S17 1); NSE: 4 (two command blocks) |
| 2 | `Headroom`; `cryptoBox` writes the tag into the output; the unit test of the headroom | send: 2 (S12, S18); NSE: 2 (two command blocks) |
| 3 | `encodeProtocol`, `encodeTransmissionForAuth`, `encodeTransmission`, batches, `sndQ` and `tPutBlock` on builders | send: 5 (S14 2, S16 3) |
| 4 | agent instances define `smpBuild`; `agentCbEncrypt` and `rcEncryptMsg` take builders; delivery passes the `AgentMessage` builder | send: 1 at 150 B (S10); 4 at 12,000 B (S10, S01 3) |
| 5 | `RawTransmission.authorized` built only by the server's decoder (Protocol.hs:1836, 2475-2477); `tDecodeClient` reads no `authorized` (Protocol.hs:2489-2495) | NSE: 1; subscription receive: 1 |

Measured after each pull request:

- The census harness (fork branch `ep/encoders-census`) is merged with the pull request's head, its micro entries are adapted to the changed signatures, and workflow encoders-census.yml runs on the fork.
- The windows "send", "receive", "receive with receipt" and "receive by GET" are compared with run 50212543807: large pinned objects and bytes, small pinned bytes, allocated bytes per message.
- The pull request body states the result.

## Out of this plan

The second decryption of a fetched message (R03, 1 large object per NSE message).
A `MSG` response to `GET` is an event (Protocol.hs:1871-1873); the SMP client passes it to the request and to `msgQ` (Client.hs:726).
Two threads decrypt it: the caller of `GET` in `getQueueMessage`, for the message meta (Agent/Client.hs:1980), and the agent's subscriber in `processSMP`, for the agent message (Agent.hs:3703).
The SMP client holds no decryption key: `decryptSMPMessage` takes `rcvDhSecret` of the agent's `RcvQueue` (Agent/Client.hs:1989-1993).
One decryption shared by both threads needs a change of the GET flow and its lock (`getMsgLocks`, Agent/Client.hs:1975-1986), a design of its own.

## Alternatives

| Option | Cost | Not chosen because |
|---|---|---|
| `SizedBuilder`: length and writer composed together (chosen) | one module of about 60 lines; each converted instance rewritten | |
| bytestring's `Builder`, run by `toLazyByteStringWith (untrimmedStrategy n n)` with `n` from a size function | the same size code as the chosen option, plus a bounds check per write | size and builder are separate code: a wrong size adds a chunk and a copy without an error |
| `unsafeCreate` with hand-written `poke` offsets per type | offsets per type, without composition | most code; an offset error corrupts output |
| a library with a sized strict builder, as bytestring-strict-builder | a new dependency of the client library | its versions and bounds against GHC 9.14.2 unchecked; the chosen code is about 60 lines |
| the tag and ciphertext as two chunks to `cPut` | none in simplexmq | `tls` sends each chunk as a record: a 16-byte record per block |
| record fields with encoded messages as builders | `AgentMsgEnvelope`, `ClientMsgEnvelope` and `SEND` bodies as type parameters, used by the server and the decoders | 3 objects per sent message; reconsidered after pull request 4 |
| AES-GCM ciphertext with headroom for `EncRatchetMessage` | crypton's AEAD output path, not read | unexamined; reconsidered after pull request 4 |
