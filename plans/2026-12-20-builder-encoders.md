# Each message written into one buffer by sized builders

## TLS records

- Decision (23 Dec): an upstream pull request to `tls`, used once released; simplexmq holds no patch to `tls`.
- TLS takes 8 large pinned objects per 16 KB block sent (T01, 82,128 B) and 4 per block received (T02): 8 of 37 per sent message and 24 of 46 per NSE message.
- The allocations are in the record layer of `tls` 2.6.4: each lazy chunk becomes a record (Network/TLS/Core.hs:404), the AEAD ciphertext and tag are concatenated (Record/Encrypt.hs:125-126), and the header and record are concatenated (Record/Send.hs:25).
- The upstream change, for blocks sent: 8 → about 2 large objects per block; 6 fewer per sent message and 12 fewer per NSE message.

## Problem

The agent, the SMP client and the transport build each message by concatenating ByteStrings.
Each intermediate ByteString is a pinned allocation, large or small, and pinned blocks fragment the heap, as with the long-lived values moved to ShortByteString in #2151.
The benefit of this plan is fewer pinned allocations per message, and so less fragmented memory, in every process that runs the agent: the apps, the Android service and the NSE.
In the NSE, encoders and TLS together can take at most about 0.25 MiB off the NSE's peak, as a minor collection starts after every 256 KiB of large objects (`-A256k`, measured 18 Dec).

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
Small pinned bytes are the filled bytes of small pinned blocks; every `smpEncode` of a field and every `encodeWord16` allocates one now (bytestring Data/ByteString/Internal/Type.hs:781-782).
After pull request 1, `smpEncode` allocates no pinned memory: a `SizedBuilder` is an ordinary heap value, moved by the copying collector; pinned memory is allocated only by `buildBytes`, padding and crypto outputs.
The tables below count large objects; small pinned bytes are measured after each pull request.

## Encoders of a sent message

Large pinned objects per call, census micro entries (150 B, PQ off; 12,000 B where it differs).
"After" counts the objects left after pull requests 1–3.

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
| T01 TLS send of a block | Transport.hs:453-455; `tls` | 8 | 8 | section "TLS records" |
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
| TLS send of the two blocks (T01) | | 16 | 16 (section "TLS records") |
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

### Builder type

`smpEncode` returns a `SizedBuilder`: the length and bytestring's `Builder`, as two fields (decided by the user, 23 Dec).

```haskell
-- Simplex.Messaging.Encoding
data SizedBuilder = SizedBuilder
  { builderLength :: Int,
    toBuilder :: Builder
  }

instance Semigroup SizedBuilder where
  SizedBuilder l1 b1 <> SizedBuilder l2 b2 = SizedBuilder (l1 + l2) (b1 <> b2)

instance Monoid SizedBuilder where
  mempty = SizedBuilder 0 mempty

instance IsString SizedBuilder where
  fromString s = SizedBuilder (length s) (string8 s)

bytes :: ByteString -> SizedBuilder
bytes s = SizedBuilder (B.length s) (byteStringCopy s)

shortBytes :: ShortByteString -> SizedBuilder
char :: Char -> SizedBuilder
word8 :: Word8 -> SizedBuilder
word16 :: Word16 -> SizedBuilder
word32 :: Word32 -> SizedBuilder
int64 :: Int64 -> SizedBuilder
fill :: Int -> Char -> SizedBuilder

buildBytes :: SizedBuilder -> ByteString
buildBytes (SizedBuilder n b) = LB.toStrict $ toLazyByteStringWith (untrimmedStrategy n n) LB.empty b
```

- The primitives are bytestring's: `byteStringCopy`, `shortByteString`, `char8`, `word8`, `word16BE`, `word32BE`, `int64BE`, `string8` (bytestring 0.12.2.0 Data/ByteString/Builder.hs:312, 377-387, 425, 430; Builder/Internal.hs:872, 958), with their lengths.
- `fill n c` writes `max 0 n` bytes `c` by `primUnfoldrFixed char8` (Builder/Prim.hs:487-488, 597-610), without a ByteString of the fill.
- A string literal writes its characters by `string8`, without a ByteString; `string8` keeps the low 8 bits of each character, as `B.pack`.
- `bytes` copies its ByteString (`byteStringCopy`): bytestring's `byteString` inserts a ByteString over 8,160 B as its own chunk (Builder/Internal.hs:1017, 1037-1038), which would split the buffer.
- `buildBytes` allocates one buffer of `n` bytes, the first buffer of `untrimmedStrategy n n` (Builder/Internal.hs:1091-1095; `sanitize`, at least 8 bytes, 1076-1079), and returns its one chunk: `untrimmedStrategy` never trims the last buffer (Builder/Internal.hs:204-209, 239-243), and `LB.toStrict` of a single chunk does not copy (Lazy/Internal.hs:335-336).
- A wrong length cannot corrupt output: each write checks the space left in the buffer. A length too small adds a second buffer and the copy of `LB.toStrict`; a length too large leaves unused bytes in the buffer.
- `toBuilder` is used where bytestring's `Builder` is consumed now: Server.hs:2416, 2523; Server/MsgStore/Postgres.hs:289; FileTransfer/Server.hs:265; simplex-chat Remote/Protocol.hs:274, Remote/Transport.hs:33.

The length is carried because 4 kinds of site need it before the content or need an exact buffer:

| Site | Why the length | Code |
|---|---|---|
| a batch's transmissions | `Large` writes the length before each transmission; `batchTransmissions_` fits transmissions into a block by their lengths | Protocol.hs:557-566, 2405-2415 |
| hashing, signing, unpadded encryption, database fields, record fields | one contiguous buffer, allocated once at its exact size | section "Uses" |
| padding | the length is written before the message, and the maximum length is checked before writing (`CryptoLargeMsgError`) | Crypto.hs:1113-1119 |
| `padMaxLenBS` | its buffer size depends on the message length | Crypto.hs:1153-1157 |

A plain `Builder` materialised by `toLazyByteString` allocates a first buffer of 4,080 B (`safeStrategy smallChunkSize defaultChunkSize`, Builder/Internal.hs:1120-1122; `smallChunkSize = 4 * 1024 - 16`, Lazy/Internal.hs:250-256), a large object at any length; a value over 4,080 B takes a second buffer of 32,752 B and a copy into one strict ByteString.
Every value on the send path from `EncRatchetMessage` on is about 16 KB, so each materialisation costs 3 large objects where a `SizedBuilder` costs 1 (section "Alternatives").

### Encoding class

```haskell
class Encoding a where
  {-# MINIMAL smpEncode, (smpDecode | smpP) #-}
  smpEncode :: a -> SizedBuilder
  smpDecode :: ByteString -> Either String a
  smpP :: Parser a
```

- Every instance and caller uses the same `smpEncode`, `<>` and string literals; the instance code of compound types is unchanged.
- Changed instances in Encoding.hs: `Char` (`char`), `Word16`, `Word32`, `Int64` (`int64`, the bytes of `w32` of the high word and the low word), `ByteString` (`word8 len <> bytes s`), `ShortByteString` (`shortBytes`), `Maybe` (`"1" <> smpEncode a`), `Tail` (`bytes`), `Large` (`word16 len <> bytes s`), `smpEncodeList` and the tuple instances (`mconcat` in place of `B.cons` and `B.concat`).
- A ByteString is produced by `buildBytes` only where bytes are consumed; the compiler finds every such site, listed in section "Uses".
- Pull request 1 replaces the rule of contributing/CODE.md, section "Encodings": an `Encoding` instance composes forms with `<>` and calls no `buildBytes`; `buildBytes` is called only where bytes are consumed.
- Record fields that hold an encoded message stay ByteStrings: `encAgentMessage` of `AgentMsgEnvelope`, the body of `ClientMessage`, the body of `SEND`, as the decoders produce them.
  Their 3 objects per sent message are reconsidered with the measurement after pull request 3.

### StrEncoding

- Pull request 5 changes `strEncode :: a -> SizedBuilder`, with the same mechanics: composition by `<>`, `buildBytes` where bytes are consumed.
- It follows the message path because it removes no large object per message: on the message path, `strEncode` encodes only an invitation's link (Agent/Protocol.hs:904), once per connection.
- It removes the concatenations of composite string forms: links, server addresses, store log lines (Server/StoreLog.hs:282), statistics (Notifications/Server/Stats.hs:243-267), and the JSON of links and keys in simplex-chat's API responses (`strToJSON`).
- Until pull request 5, a form defined through the other class converts: `strEncode = buildBytes . smpEncode` at 13 lines, `smpEncode = bytes . strEncode` at 5 lines (section "Uses").
- `strEncode` of a ByteString becomes `bytes . U.encode`; where it is consumed alone, as in `strToJSON` of a key, `buildBytes` copies the base64 string once more than master.

### Protocol encoding

- `encodeProtocol :: Version v -> msg -> SizedBuilder` in class `ProtocolEncoding` (Protocol.hs:1878); the instances' local `e = smpEncode` are unchanged.
- Instances: SMP commands and broker messages (Protocol.hs:1885, 2033), NTF (Notifications/Protocol.hs:228, 334), XFTP (FileTransfer/Protocol.hs:217, 327).
- `TransmissionForAuth {tForAuth :: ~ByteString, tToSend :: SizedBuilder}`: `tForAuth` is built once, only when a key authorizes the command.
- `encodeTransmission` returns a `SizedBuilder`, and `SentRawTransmission = (Maybe TAuthorizations, SizedBuilder)` (Protocol.hs:575, 2428-2433): the server's transmissions are written into the padded block, as the client's.
- `tEncode`, `tEncodeForBatch`, `tEncodeBatch1`, `batchTransmissions_` return builders; the length check of a batch reads `builderLength`.
- `sndQ` of `PClient` holds `(Maybe (Request err msg), SizedBuilder)`; `tPutBlock` takes a `SizedBuilder`.
- A proxied command's batch is written into the padded buffer of `cbEncrypt` (Client.hs:1247-1255).
- Callers of the transmission encoders: Client.hs, Server.hs, Notifications/Server.hs, FileTransfer/Protocol.hs, Transport.hs, and tests BatchingTests, ServerTests, NtfServerTests, RSLVTests, SMPProxyTests, XFTPWebTests.

### Padding in place

```haskell
pad :: SizedBuilder -> Int -> Either CryptoError ByteString
pad msg paddedLen
  | len <= maxMsgLen && padLen >= 0 = Right . buildBytes $ word16 (fromIntegral len) <> msg <> fill padLen '#'
  | otherwise = Left CryptoLargeMsgError
  where
    len = builderLength msg
    padLen = paddedLen - len - 2
```

The message argument of `pad`, `encryptAEAD`, `sbEncrypt_`, `cbEncrypt`, `sbEncrypt`, `rcEncryptMsg`, `agentRatchetEncrypt` and `agentCbEncrypt` becomes a `SizedBuilder`; their callers pass `smpEncode` of the message.
A caller that holds a ByteString passes `bytes s`.
`padMaxLenBS` (Crypto.hs:1153-1157) is `buildBytes` of its length, message and `fill padLen '#'`: one buffer of `2 + len + max 0 padLen` bytes, the bytes of master for every input, `unsafeMaxLenBS` values longer than `maxLength` included (master's `B.replicate` of a negative length is empty, as `fill`).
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
  X2 --> TLS["TLS records"]
```

- Crypto calls read and write contiguous pinned memory: buffers 1, 2, 5, 6, 8, 9 and 10.
  Each padded buffer is written once from its builder, so a crypto input costs one allocation.
- Buffers 3, 4 and 7: record fields that hold an encoded message (section "Encoding class").
- Buffer 10 goes to `cPut` as one strict chunk: `tls` sends each chunk of a lazy ByteString as its own record (tls 2.6.4 Network/TLS/Core.hs:404).

## Uses

Lines that contain `smpEncode` or `strEncode`: simplexmq origin/master 9a6f7a6d9 (src and tests), simplex-chat 53cece058 (src).
A line inside an instance's method definition composes; other lines are read one by one for `smpEncode`, and classified by their text for `strEncode`.

### smpEncode

| Area | Lines | Method definitions | Inside definitions | Other lines |
|---|---|---|---|---|
| simplexmq src | 402 | 158 | 103 | 141 |
| simplexmq tests | 157 | 0 | 0 | 157 |
| simplex-chat src | 59 | 11 | 6 | 42 |

Lines contain the word `smpEncode`; `smpEncodeList` alone is not counted.
The 141 other lines of simplexmq src, without 41 lines of pragmas, the class signature and imports, and 2 comments:

| What the change requires | Lines | Pull request |
|---|---|---|
| composes: helpers used by instances, `e = smpEncode` of `encodeProtocol` | 11 | 1 |
| padded encryption input: a builder | 9 | 1 |
| transmission encoders: `buildBytes`, then builders | 8 | 1, then 3 |
| `strEncode` through `smpEncode`: `buildBytes`, then composes | 13 | 1, then 5 |
| bytes: hashing, HMAC, signing | 6 | 1 |
| bytes: unpadded encryption, nonce | 5 | 1 |
| bytes: ByteString values, record fields, `MaxLenBS`, lengths | 20 | 1 |
| bytes: database fields | 21 | 1 |
| bytes: JSON | 2 | 1 |
| bytes: text | 2 | 1 |
| bytes: network write | 1 | 1 |

Simplexmq src lines that produce bytes, each given `buildBytes` in pull request 1 (paths under src/Simplex):

- hashing, HMAC, signing: FileTransfer/Description.hs:254 (257 composes into it); Messaging/Agent.hs:1427; Messaging/Crypto/BIP32.hs:76; Messaging/Crypto/ShortLink.hs:66, 71, 79.
- unpadded encryption, nonce: Messaging/Client.hs:1292; Messaging/Server.hs:2243; FileTransfer/Crypto.hs:43; Messaging/Crypto/Lazy.hs:77; Messaging/Protocol.hs:733.
- ByteString values: Messaging/Agent.hs:2182, 2367, 2438, 4192, 4197, 4230, 4234, 4251, 4253; Messaging/Agent/Client.hs:2255, 2268; Messaging/Crypto/Ratchet.hs:912, 965; Messaging/Protocol.hs:859, 862, 1836; FileTransfer/Agent.hs:469; FileTransfer/Client/Main.hs:293; Messaging/Crypto/ShortLink.hs:102; Messaging/Eth/Transaction.hs:100.
- database fields: Messaging/Notifications/Protocol.hs:635; Messaging/Notifications/Types.hs:56, 188; Messaging/Notifications/Server/Store/Postgres.hs:779, 788, 808; Messaging/Server/QueueStore/Postgres.hs:913, 917, 934, 960; Messaging/Server/QueueStore/QueueInfo.hs:69; Messaging/Agent/Protocol.hs:1219; Messaging/Agent/Store/AgentStore.hs:2177, 2220, 2256; Messaging/Eth/Address.hs:56; Messaging/Crypto/Ratchet.hs:216, 399, 630, 1223; Messaging/Crypto/Secp256k1.hs:126.
- JSON: Messaging/Notifications/Protocol.hs:638, 639.
- text: Messaging/Agent/Client.hs:1300; Messaging/Server/Names.hs:75.
- network write: RemoteControl/Client.hs:370.
- transmission encoders, builders in pull request 3: Messaging/Protocol.hs:559, 561, 562, 2410, 2424, 2430, 2437; Messaging/Transport.hs:896.
- `strEncode` through `smpEncode`, composes in pull request 5: Messaging/Protocol.hs:498, 957, 2226, 2300; Messaging/Notifications/Protocol.hs:550, 609, 630; Messaging/Agent/Protocol.hs:2078; Messaging/Encoding/String.hs:144, 150; Messaging/Server/QueueStore.hs:132; Messaging/Server/StoreLog.hs:121; Messaging/Crypto/Secp256k1.hs:116.

Padded encryption input, a builder in pull request 1: Messaging/Agent/Client.hs:1957, 1963, 2123; Messaging/Agent.hs:1591; Messaging/Crypto/Ratchet.hs:939; Messaging/Server.hs:2208; FileTransfer/Client.hs:192; FileTransfer/Server.hs:265; RemoteControl/Client.hs:313.

Simplexmq tests: 156 lines and 1 comment; each line consumes bytes: comparisons with expected bytes, decoders, crypto inputs; 88 of them in XFTPWebTests.hs (`shouldBe` of `smpEncode val`), then FunctionalAPITests 10, XFTPServerTests 9, CryptoTests 9, DoubleRatchetTests 9, EthCryptoTests 8, SMPNamesTests 7, EncodingTests 6, 10 in 7 other modules.

### strEncode

| Area | Lines | At definitions | Other lines |
|---|---|---|---|
| simplexmq src | 620 | 400 | 220 |
| simplexmq tests | 108 | 0 | 108 |
| simplex-chat src | 183 | 74 | 109 |

The 218 other lines of simplexmq src without 2 comments, by their text: 36 pragmas and signatures, 64 text, 28 database fields, 8 JSON, 5 network writes, 3 hashing, 6 ByteString functions, 1 comparison, 28 `<>` (mostly multi-line instance definitions), 39 other, such as `B.writeFile` and lock keys.
The 109 other lines of simplex-chat src: 5 pragmas and imports, 69 text, 11 database fields, 2 JSON, 22 other.
`smpEncode` through `strEncode`: Messaging/Protocol.hs:1810; Messaging/SimplexName.hs:140; Messaging/Transport/Client.hs:79; Messaging/Agent/Protocol.hs:904; Messaging/Crypto/Entitlement.hs:77.
The `strEncode` lines are listed by file and line in pull request 5's plan, after each is read.

## simplex-chat

- Pull request 1 of simplexmq has a simplex-chat pull request at the same time (`DO NOT MERGE` until simplexmq merges): simplex-chat does not compile against the changed class.
- Its 11 instance definitions and 6 lines inside them compose unchanged.
- Its 37 other lines (without 5 imports), each given `buildBytes`, `mconcat` or `toBuilder`:
  - database fields: Protocol.hs:458; Store/Groups.hs:1658, 1740; Store/Messages.hs:261, 348, 630, 2844.
  - signing and verification input: Library/Commands.hs:4996, 5014; Library/Subscriber.hs:133.
  - chat binding bytes: Protocol.hs:483; Library/Commands.hs:5009, 5010; Library/Subscriber.hs:2324, 2325; Library/Internal.hs:482, 2433, 2434, 2447, 2449, 2451, 2459, 2468.
  - message bodies and batches: Protocol.hs:1063 (`mconcat`), 1149, 1687; Messages/Batch.hs:49, 128, 202.
  - remote control: Remote/Protocol.hs:262, 274 (`toBuilder`); Remote/Transport.hs:33 (`toBuilder`).
  - text: View.hs:287, 288.
  - `strEncode` with `smpEncode`: Protocol.hs:226; Badges.hs:330, 332.
- Paths are under src/Simplex/Chat.
- Pull requests 2–4 change no type that simplex-chat uses; its pull request moves simplexmq to each merged commit.
- Pull request 5 has its own simplex-chat pull request, for 183 `strEncode` lines.

## Output unchanged

Fixtures of master's bytes, in tests/CoreTests/EncodingTests.hs, added as the first commit of pull request 1, before the class changes:

- One value per constructor of each type on the paths of pull requests 1–3: the base instances, `AgentMessage`, `AMessage`, `APrivHeader`, `AgentMsgEnvelope`, `EncRatchetMessage`, `EncMessageHeader`, `ClientMessage`, `PrivHeader`, `ClientMsgEnvelope`, `PubHeader`, every SMP command and broker message, the NTF and XFTP commands and responses.
- Transmissions and batches: `encodeTransmissionForAuth`, `tEncodeBatch1`, `batchTransmissions'` of 1, 2 and 255 transmissions.
- Padding: `pad` at lengths 0, `paddedLen - 2`, `paddedLen - 1` (error) and `maxMsgLen`, with the fill.
- crypto_box and secret_box with a fixed key and nonce (`cbEncrypt`, `sbEncrypt`, `cbEncryptMaxLenBS`, `cbAuthenticate`); the block of `tPutBlock` is taken at `sbEncrypt` with a fixed block key and nonce and a batch of one transmission, so the fixture needs no transport.
- `padMaxLenBS` at message lengths 0, `maxLength` and `maxLength + 1`, the last built with `unsafeMaxLenBS`, as the server's message store builds bodies (Server/MsgStore/Postgres.hs:260, read by Server.hs:2249).
- Pull request 5 adds one value per `StrEncoding` instance, written from master's code in its first commit.
- Values with keys and nonces use fixed constants.
- The fixture file is written by the test with an environment variable, as the sntrup761 fixtures (scripts/ci/README.md), from master's code, and compared in every later run.
- Cost: hand-written values, one per constructor, about 1 day; generators are not written.

Builder laws are QuickCheck properties on generated ByteStrings and every primitive: `buildBytes (a <> b) == buildBytes a <> buildBytes b`; `builderLength b == B.length (buildBytes b)`; `toLazyByteStringWith (untrimmedStrategy n n)` of each primitive and of their `<>` gives at most one chunk.
The existing agent, server, XFTP and notification tests check interoperation.

## Pull requests

```mermaid
flowchart LR
  PR1["1 smpEncode returns<br>SizedBuilder; pad in place;<br>agent path"] --> PR2["2 crypto_box output<br>with the tag in place"]
  PR2 --> PR3["3 SMP transmissions<br>and blocks as builders"]
  PR3 --> PR4["4 received transmission<br>not copied"]
  PR4 --> PR5["5 strEncode returns<br>SizedBuilder"]
  PR1 -.- SC1["simplex-chat:<br>Encoding sites"]
  PR5 -.- SC5["simplex-chat:<br>StrEncoding sites"]
```

| # | Change | Large objects removed per message (estimate from the census) |
|---|---|---|
| 1 | fixtures; `SizedBuilder`; `smpEncode` returns it; base instances; `buildBytes` at the byte sites; `pad`, the padded encryptions, `rcEncryptMsg` and `agentCbEncrypt` take builders; delivery passes the `AgentMessage` builder; `padMaxLenBS` in one buffer; the CODE.md rule; simplex-chat pull request | send: 5 at 150 B (S07 2, S10 1, S11 1, S17 1); 8 at 12,000 B (with S01 3); NSE: 4 (two command blocks) |
| 2 | `Headroom`; `cryptoBox` writes the tag into the output; the unit test of the headroom | send: 2 (S12, S18); NSE: 2 (two command blocks) |
| 3 | `encodeProtocol`, `encodeTransmissionForAuth`, `encodeTransmission`, batches, `sndQ` and `tPutBlock` on builders | send: 5 (S14 2, S16 3) |
| 4 | `RawTransmission.authorized` built only by the server's decoder (Protocol.hs:1836, 2475-2477); `tDecodeClient` reads no `authorized` (Protocol.hs:2489-2495) | NSE: 1; subscription receive: 1 |
| 5 | `strEncode` returns `SizedBuilder`; `buildBytes` at its byte sites; simplex-chat pull request | 0 in the census windows; the concatenations of links, store log lines, statistics and the JSON of links |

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

Large objects of the encoders per sent message (S01–S18), 150 B (12,000 B), with `Headroom`:

| Option | Objects | Cost | Not chosen because |
|---|---|---|---|
| `SizedBuilder`: the length and bytestring's `Builder` as two fields (chosen by the user) | 10 (11) | about 40 lines; bytestring's primitives and bounds checks | |
| `smpEncode` returns `Builder`; bytes by `toLazyByteString` and `BL.toStrict` at every byte site, padding and `Large` included | 29 (33) | none beyond the class change | each materialisation: one 4,080 B buffer, and for a value over 4,080 B a 32,752 B buffer and a copy (section "Builder type"); per step: S01 1+1 (3+3), S07+S08 5, S09 3, S10 3, S11+S12 2, S13 3, S14 3, S16 6, S17+S18 2; more than master's 22 (26) |
| `smpEncode` returns `Builder`; own runners: the padded buffer with the length written after the content, the block with each `Large` length written after its transmission and a transmission that does not fit written again into the next block, hashing over 1 KiB chunks, record fields and `tForAuth` in buffers of their maximum size | 10 (10) | three runners on `runBuilder` (Extra.hs:92-136); batching rewritten as writing until the block is full; each record field and `tForAuth` holds a buffer of its maximum size; a small value off the message path costs a first chunk and a copy | more code than the chosen option for 1 object at 12,000 B; buffers of maximum size hold memory longer than exact ones |
| the length and a `Ptr Word8 -> IO ()` writer (the first version of this plan) | 10 (11) | about 60 lines; own primitives in place of bytestring's | a wrong length writes out of the buffer, where the chosen option copies; the primitives repeat bytestring's |
| the chosen type with a second constructor for one ByteString, which `buildBytes` returns without a copy | 10 (11) | a branch in `<>` and in `builderLength` | saves a copy only where one ByteString is consumed alone, as `strToJSON` of a key after pull request 5; not two fields |
| `smpBuild :: a -> SizedBuilder` beside `smpEncode :: a -> ByteString` | 10 (11) on the converted path | each instance converted by hand | every instance and call site not converted still allocates per field (rejected by the user, 23 Dec) |
| `unsafeCreate` with hand-written `poke` offsets per type | 10 (11) | offsets per type, without composition | most code; an offset error corrupts output |
| a library with a sized strict builder, as bytestring-strict-builder | 10 (11) | a new dependency of the client library | its versions and bounds against GHC 9.14.2 unchecked; the chosen code is about 40 lines |
| `strEncode` returns `SizedBuilder` in pull request 1 | as pull request 1 | 183 simplex-chat and 328 simplexmq `strEncode` lines in the first pull request | doubles pull request 1 for no object per message; pull request 5 does it |
| the tag and ciphertext as two chunks to `cPut` | | none in simplexmq | `tls` sends each chunk as a record: a 16-byte record per block |
| record fields with encoded messages as builders | 7 (8) | `AgentMsgEnvelope`, `ClientMsgEnvelope` and `SEND` bodies as type parameters, used by the server and the decoders | 3 objects per sent message; reconsidered after pull request 3 |
| AES-GCM ciphertext with headroom for `EncRatchetMessage` | | crypton's AEAD output path, not read | unexamined; reconsidered after pull request 3 |
