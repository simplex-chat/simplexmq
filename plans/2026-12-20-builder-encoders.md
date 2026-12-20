# Each message written into one buffer by sized builders

## Problem

The agent, the SMP client and the transport build each message by concatenating ByteStrings.
Each intermediate ByteString is a pinned allocation, and pinned blocks fragment the heap, as with the long-lived values moved to ShortByteString in #2151.
Census of one message, simplexmq b1b0efd7, GHC 9.14.2, bytestring 0.12.2.0, crypton 2.3.0, tls 2.6.4 (fork runs [50211037863](https://github.com/evgeny-simplex/simplexmq/actions/runs/50211037863) and [50212543807](https://github.com/evgeny-simplex/simplexmq/actions/runs/50212543807), harness: fork branch `ep/encoders-census`, tests/EncodersCensus.hs):

| Window, per message | Large pinned objects | Large pinned bytes | Allocated bytes |
|---|---|---|---|
| send, 150 B, PQ off | 37 | 501,856 | 936,058 |
| send, 12,000 B, PQ off | 44 | 574,400 | 1,015,949 |
| receive (subscription), 150 B, PQ off | 27.1 | 306,710 | 899,507 |
| receive by GET (NSE), 150 B, PQ off | 46 | 543,664 | 1,301,254 |
| receive by GET (NSE), 12,000 B, PQ on | 51 | 606,120 | 1,431,920 |

An object of 3,277 B or more is a large object (80% of a 4 KiB block).

## Encoders of a sent message

Large pinned objects per call, census micro entries (run 50212543807, 150 B, PQ off; 12,000 B where it differs).
"After" counts the objects left after pull requests 1–3.

| Step | Code (master 72406cfd) | Now | After | Objects left |
|---|---|---|---|---|
| S01 AgentMessage encoded at enqueue, hashed | Agent.hs:2570-2571, 2582-2586 | 0 (2 at 12,000 B) | 0 (1) | the encoding, input of `sha256Hash` |
| S01 AgentMessage encoded at delivery | Agent.hs:2653 | 0 (2) | 0 (0) | |
| S07+S08 `rcEncryptMsg`: pad, AES-GCM, `EncRatchetMessage` | Ratchet.hs:961-965, 773-775; Crypto.hs:1069-1073, 1113-1119 | 5 | 3 | padded plaintext; ciphertext; `EncRatchetMessage` |
| S09 `AgentMsgEnvelope` | Agent.hs:2656-2658; Agent/Protocol.hs:897-903 | 1 | 1 | `sendAgentMessage` argument |
| S10 `ClientMessage` | Agent/Client.hs:2138-2139; Protocol.hs:1183-1184 | 1 | 0 | |
| S11+S12 `agentCbEncrypt`: pad, crypto_box | Agent/Client.hs:2263-2271; Crypto.hs:1322-1353 | 4 | 3 | padded plaintext; XSalsa20 output; tag and ciphertext |
| S13 `ClientMsgEnvelope` | Agent/Client.hs:2271; Protocol.hs:1159-1161 | 1 | 1 | `SEND` body |
| S14 `encodeTransmissionForAuth` of `SEND` | Client.hs:1428-1433; Protocol.hs:1907, 2420-2438 | 3 | 1 | `tForAuth`, input of the authenticator or signature |
| S15 `cbAuthenticate` | Client.hs:1450-1467; Crypto.hs:1399-1400 | 0 | 0 | |
| S16 `tEncodeBatch1` | Client.hs:1382; Protocol.hs:557-566, 2405-2415 | 3 | 0 | |
| S17+S18 `tPutBlock`: pad, secret_box | Client.hs:675-680; Protocol.hs:2365-2371; Transport.hs:724-731 | 4 | 3 | padded block; XSalsa20 output; tag and ciphertext |
| T01 TLS send of a block | Transport.hs:453-455; `tls` | 8 | 8 | `tls` record layer, outside this plan |
| sum of encoders (S01–S18) | | 22 (26) | 12 (13) | |

Per sent message: 37 → 27 large objects at 150 B, 44 → 31 at 12,000 B (estimate from the micro entries; measured after each pull request).

## Encoders of a message received by GET (NSE)

| Step | Code | Now | After |
|---|---|---|---|
| `GET` command block: transmission, pad, secret_box (S19) | Client.hs:909-913, 1371-1382; Transport.hs:724-731 | 5 | 3 |
| `ACK` command block (R13, S19) | Client.hs:1112-1116 | 5 | 3 |
| TLS send of the two blocks (T01) | | 16 | 16 |
| copy of each received transmission with the session ID (R02) | Protocol.hs:1836 | 1 | 0 (pull request 4) |
| second decryption of the fetched message (R03) | Client.hs:726; Agent/Client.hs:1980; Agent.hs:3703 | 1 | 0 (pull request 4) |

Per NSE message: 46 → 40 large objects.
Of the other 18 objects, 8 are TLS receive of two blocks (T02), 2 block decryption (R01), 1 ratchet decryption (R09) and 1 the ratchet state's JSON (R10); 6 are not attributed by the micro entries.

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

`word16` and `word32` write the bytes of `encodeWord16` and `encodeWord32` of network-transport, which the instances use now (Encoding.hs:75-85); the reference tests compare them.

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

- An instance on the message path defines `smpBuild` and drops `smpEncode`; its `smpEncode` then allocates once.
- Other instances are unchanged; `smpBuild` copies their `smpEncode`.
- The callers of `smpEncode` are unchanged.
- The tuple instances define `smpBuild` as the `<>` of the fields' builders, in place of `B.concat` of the fields' `smpEncode`.
- `Large s`: `word16 (length) <> bytes s`; `Tail s`: `bytes s`.
- `StrEncoding` is unchanged.

contributing/CODE.md, section "Encodings", gets one rule (Q2): an instance on the message path defines `smpBuild`.

### Protocol encoding

- `encodeProtocol :: Version v -> msg -> SizedBuilder` in class `ProtocolEncoding` (Protocol.hs:1878); the local `e = smpEncode` of each instance becomes `e = smpBuild`.
- Instances: SMP commands and broker messages (Protocol.hs:1885, 2033), NTF (Notifications/Protocol.hs:228, 334), XFTP (FileTransfer/Protocol.hs:217, 327).
- `TransmissionForAuth {tForAuth :: ~ByteString, tToSend :: SizedBuilder}`: `tForAuth` is allocated once, only when a key authorizes the command.
- `tEncode`, `tEncodeForBatch`, `tEncodeBatch1`, `batchTransmissions_` return builders; the length check of a batch reads `builderLength`.
- `sndQ` of `PClient` holds `(Maybe (Request err msg), SizedBuilder)`; `tPutBlock` takes a `SizedBuilder`.
- A proxied command's batch is written into the padded buffer of `cbEncrypt` (Client.hs:1247-1255); the census measured direct sends only.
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

The message argument of `pad`, `encryptAEAD`, `sbEncrypt_`, `cbEncrypt`, `sbEncrypt`, `kcbEncrypt` and `rcEncryptMsg` becomes a `SizedBuilder`.
A caller that holds a ByteString passes `bytes s`.

### Buffers that stay

```mermaid
flowchart LR
  AM["AgentMessage<br>builder"] --> P1["padded plaintext<br>buffer 1"]
  P1 --> G["AES-GCM<br>ciphertext 2"]
  G --> ERM["EncRatchetMessage<br>3"]
  ERM --> AME["AgentMsgEnvelope<br>4"]
  AME --> CM["ClientMessage<br>builder"]
  CM --> P2["padded plaintext<br>buffer 5"]
  P2 --> X1["XSalsa20 output 6<br>tag + ciphertext 7"]
  X1 --> CME["ClientMsgEnvelope<br>8"]
  CME --> T["SEND transmission<br>builder"]
  T --> FA["tForAuth 9"]
  T --> B["batch<br>builder"]
  FA --> AU["authenticator"]
  AU --> B
  B --> P3["padded block<br>buffer 10"]
  P3 --> X2["XSalsa20 output 11<br>tag + ciphertext 12"]
  X2 --> TLS["TLS records"]
```

- Crypto calls read and write contiguous pinned memory: buffers 1, 2, 5, 6, 9, 10 and 11.
  Each padded buffer is written once from its builder, so a crypto input costs one allocation.
- Buffers 3, 4 and 8 stay because a record field holds an encoded message as a ByteString (Q1).
- Buffers 7 and 12 stay: `cryptoBox` returns the tag and the ciphertext as one ByteString (Crypto.hs:1349-1353).
  `tPutBlock` passes the block to `cPut` as one strict ByteString (Transport.hs:453-455, 731).

## Output unchanged

Tests in tests/CoreTests/EncodingTests.hs, run with each pull request:

- Builder laws on generated ByteStrings: `buildBytes (a <> b) == buildBytes a <> buildBytes b`; `builderLength b == B.length (buildBytes b)`.
- `pad (bytes s) n` equals the formula of master, `encodeWord16 len <> s <> B.replicate padLen '#'`, for generated `s` and `n`, the error cases included.
- Each converted instance, on generated values: `smpEncode` equals the master encoder.
  The master encoders are kept as test-only reference functions in tests/CoreTests/EncodingReference.hs, copied from master in pull request 1.
- `encodeTransmissionForAuth`, `tEncodeBatch1`, `batchTransmissions'` and `tPutBlock` (fixed key and nonce): bytes equal the reference.
- One message through all layers with the fixed inputs of the census harness (`SendInputs`): every layer equals the reference.
- The existing agent, server, XFTP and notification tests check interoperation.

## Pull requests

```mermaid
flowchart LR
  PR1["1 Encoding: SizedBuilder,<br>smpBuild, pad in place"] --> PR2["2 SMP transmissions<br>and blocks as builders"]
  PR2 --> PR3["3 agent send path<br>as builders"]
  PR3 --> PR4["4 two copies on<br>receive dropped"]
  PR4 --> SC["simplex-chat on<br>the new simplexmq"]
```

| # | Change | Large objects removed per message (estimate from the census) |
|---|---|---|
| 1 | `SizedBuilder`, `smpBuild`, base instances; `pad` and the padded encryptions take builders; reference tests | send: 4 (S07 2, S11 1, S17 1); NSE: 4 (two command blocks) |
| 2 | `encodeProtocol`, transmissions, batches, `sndQ` and `tPutBlock` on builders | send: 5 (S14 2, S16 3) |
| 3 | agent instances on the send path define `smpBuild`; `agentCbEncrypt` and `rcEncryptMsg` take builders; delivery passes the `AgentMessage` builder | send: 1 at 150 B (S10); 4 at 12,000 B (S10, S01 3) |
| 4 | `RawTransmission.authorized` built only by the server's decoder (Protocol.hs:1836, 2475-2477); the fetched message decrypted once: a `MSG` response to `GET` is an event (Protocol.hs:1871-1873), passed both to the request and to `msgQ` (Client.hs:726), and decrypted by `getQueueMessage` (Agent/Client.hs:1980) and by `processSMP` (Agent.hs:3703) | NSE: 2; subscription receive: 1 |

Measured after each pull request:

- The census harness (fork branch `ep/encoders-census`) is merged with the pull request's head, its micro entries are adapted to the changed signatures, and workflow encoders-census.yml runs on the fork.
- The windows "send", "receive", "receive with receipt" and "receive by GET" are compared with run 50212543807: large pinned objects and bytes, small pinned bytes, allocated bytes per message.
- The pull request body states the result.

## Alternatives

| Option | Cost | Not chosen because |
|---|---|---|
| `SizedBuilder`: length and writer composed together (chosen) | one module of about 60 lines; each instance on the path rewritten | |
| bytestring's `Builder`, run by `toLazyByteStringWith (untrimmedStrategy n n)` with `n` from a size function | the same size code as the chosen option, plus a bounds check per write | size and builder are separate code: a wrong size adds a chunk and a copy without an error |
| `unsafeCreate` with hand-written `poke` offsets per type | offsets per type, without composition | most code; an offset error corrupts output |
| a library with a sized strict builder, as bytestring-strict-builder | a new dependency of the client library | its versions and bounds against GHC 9.14.2 unchecked; the chosen code is about 60 lines |
| ciphertext written into the next layer's buffer | crypton's C entry points, which crypton does not export | a fork of crypton |
| record fields with encoded messages as builders (Q1) | `AgentMsgEnvelope`, `ClientMsgEnvelope` and `SEND` bodies as type parameters, used by the server and the decoders | 3 more objects per sent message; decided by Q1 |
| `cryptoBox` returning the tag and the ciphertext as a builder | the result type of `cbEncrypt` and `sbEncrypt` changed at their 11 callers in src | 1 object per sent message (buffer 7); buffer 12 stays, as `cPut` takes one strict ByteString |

## Questions

Q1. Record fields that hold an encoded message.
`EncRatchetMessage` (in `AgentMsgEnvelope.encAgentMessage`), `AgentMsgEnvelope` (the body of `ClientMessage`) and `ClientMsgEnvelope` (the body of `SEND`) are allocated once each per sent message (buffers 3, 4 and 8).
These fields are ByteStrings in types that the receiving agent and the server also decode.
- A, recommended: pull requests 1–4 only; the three buffers are decided after the measurement of pull request 3.
  Types of the agent and SMP protocols stay unchanged.
- B: the three bodies become type parameters, a `SizedBuilder` when sent and a ByteString when received.
  This removes 3 more large objects per sent message (27 → 24 at 150 B) and changes types used by the server and the agent's decoders.

Q2. Rule in contributing/CODE.md, section "Encodings".
- A, recommended: one rule added: an `Encoding` instance of a type on the message path defines `smpBuild`, and `smpEncode` follows from it.
- B: no rule; reviewers check new instances.
