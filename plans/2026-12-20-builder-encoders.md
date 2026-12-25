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
After the change, `smpEncode` of a field allocates no pinned memory, except the library outputs of section "ByteStrings that remain": a `SizedBuilder` is an ordinary heap value, moved by the copying collector; pinned memory is allocated by `buildBytes`, padding, crypto outputs and those library outputs.
The tables below count large objects; small pinned bytes are measured before and after the change.

## Encoders of a sent message

Large pinned objects per call, census micro entries (150 B, PQ off; 12,000 B where it differs).
"After" counts the objects left after the whole change; "Part" names the part of the change that removes each object (section "Pull requests").

| Step | Code (master 72406cfd) | Now | After | Part | Objects left |
|---|---|---|---|---|---|
| S01 AgentMessage encoded at enqueue, hashed | Agent.hs:2570-2571, 2582-2586 | 0 (2 at 12,000 B) | 0 (1) | builders 0 (1) | the encoding, input of `sha256Hash` |
| S01 AgentMessage encoded at delivery | Agent.hs:2653 | 0 (2) | 0 (0) | builders 0 (2) | |
| S07+S08 `rcEncryptMsg`: pad, AES-GCM, `EncRatchetMessage` | Ratchet.hs:961-965, 773-775; Crypto.hs:1069-1073, 1113-1119 | 5 | 2 | builders 2, message bodies 1 | padded plaintext; ciphertext |
| S09 `AgentMsgEnvelope` | Agent.hs:2656-2658; Agent/Protocol.hs:897-903 | 1 | 0 | message bodies 1 | |
| S10 `ClientMessage` | Agent/Client.hs:2138-2139; Protocol.hs:1183-1184 | 1 | 0 | builders 1 | |
| S11+S12 `agentCbEncrypt`: pad, crypto_box | Agent/Client.hs:2263-2271; Crypto.hs:1322-1353 | 4 | 2 | builders 1, Headroom 1 | padded plaintext; XSalsa20 output with the tag |
| S13 `ClientMsgEnvelope` | Agent/Client.hs:2271; Protocol.hs:1159-1161 | 1 | 1 | | `SEND` body (section "Message bodies") |
| S14 `encodeTransmissionForAuth` of `SEND` | Client.hs:1428-1433; Protocol.hs:1907, 2420-2438 | 3 | 1 | transmissions 2 | `tForAuth`, input of the authenticator or signature |
| S15 `cbAuthenticate` | Client.hs:1450-1467; Crypto.hs:1399-1400 | 0 | 0 | | |
| S16 `tEncodeBatch1` | Client.hs:1382; Protocol.hs:557-566, 2405-2415 | 3 | 0 | transmissions 3 | |
| S17+S18 `tPutBlock`: pad, secret_box | Client.hs:675-680; Protocol.hs:2365-2371; Transport.hs:724-731 | 4 | 2 | builders 1, Headroom 1 | padded block; XSalsa20 output with the tag |
| T01 TLS send of a block | Transport.hs:453-455; `tls` | 8 | 8 | | section "TLS records" |
| sum of encoders (S01–S18) | | 22 (26) | 8 (9) | builders 5 (8), Headroom 2, transmissions 5, message bodies 2 | |

Per sent message: 37 → 23 large objects at 150 B, 44 → 27 at 12,000 B (estimate from the micro entries; measured before and after the change).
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

| Step | Code | Now | After | Part |
|---|---|---|---|---|
| `GET` command block: transmission, pad, secret_box | Client.hs:909-913, 1371-1382; Transport.hs:724-731 | 5 | 2 | builders 2, Headroom 1 |
| `ACK` command block (R13, S19) | Client.hs:1112-1116 | 5 | 2 | builders 2, Headroom 1 |
| TLS send of the two blocks (T01) | | 16 | 16 (section "TLS records") | |
| copy of each received transmission with the session ID (R02) | Protocol.hs:1836 | 1 | 0 | received transmission 1 |

The `GET` block has no micro entry; its count is taken from the `ACK` block entry S19 (harness line 367).
Per NSE message: 46 → 39 large objects.
Of the other 19 objects, 8 are TLS receive of two blocks (T02), 2 block decryption (R01), 2 decryption of the server layer, in `getQueueMessage` and in `processSMP` (R03, section "Out of this plan"), 1 decryption of the end-to-end layer (R05), 1 ratchet decryption (R09) and 1 the ratchet state's JSON (R10); 4 are not attributed by the micro entries.

## Server

Code at 9a6f7a6d9.
The SMP server delivers `MSG` and responses by `tPut` of `encodeTransmission` (Server.hs:1293; Protocol.hs:2356-2371, 2428-2433), with `encodeProtocol` of `BrokerMsg` (Protocol.hs:2033), and encrypts each delivered message body with `cbEncryptMaxLenBS`, which pads with `padMaxLenBS` (Server.hs:2300; Crypto.hs:1153-1157, 1345-1346).
The relay's forwarded responses use `batchTransmissions` of `encodeTransmission` (Server.hs:2232); the notification server uses `tPut` of `encodeTransmission` (Notifications/Server.hs:796).
The parts builders, Headroom and transmissions apply to these paths: per delivered message, the message body is padded in place with its tag in place, and the transmission and batch are written into the padded block.
The census does not measure the server.
ServerTests, SMPProxyTests and BatchingTests check the server's blocks against the client's parser.

## Design

### Principle

- Inside simplexmq and simplex-chat, every encoding is a `SizedBuilder`: `smpEncode`, `strEncode`, `bshow`, the length-prefixed forms, Text (`text`), and every helper that builds part of an encoding.
- A ByteString or lazy ByteString remains only where a third-party library takes or returns one: crypto, ASN.1, x509, aeson, http-types, the network and the database drivers.
- A library's output is written into the builder directly, by `byteArray`, `lazyBytes` or `bytes`, without a conversion between ByteString types; a library's input is produced by `buildBytes` once.
- Values of our types stored as bytes (decoded fields, keys, nonces, bodies from the parser) are written by `bytes`, which copies them and allocates nothing.

### Builder type

`smpEncode` returns a `SizedBuilder`: the length and bytestring's `Builder`, as two fields (decided by the user, 23 Dec).

```haskell
module Simplex.Messaging.Encoding.Builder
  ( SizedBuilder,
    builderLength,
    toBuilder,
    buildBytes,
    bytes,
    lazyBytes,
    text,
    byteArray,
    shortBytes,
    char,
    word8,
    word16,
    word32,
    int64,
    fill,
    base64Url,
    joinWith,
  )

data SizedBuilder = SizedBuilder Int Builder

builderLength :: SizedBuilder -> Int
builderLength (SizedBuilder n _) = n

toBuilder :: SizedBuilder -> Builder
toBuilder (SizedBuilder _ b) = b

instance Semigroup SizedBuilder where
  SizedBuilder l1 b1 <> SizedBuilder l2 b2 = SizedBuilder (l1 + l2) (b1 <> b2)

instance Monoid SizedBuilder where
  mempty = SizedBuilder 0 mempty

instance IsString SizedBuilder where
  fromString s = SizedBuilder (length s) (string8 s)
  {-# INLINE fromString #-}

bytes :: ByteString -> SizedBuilder
bytes s = SizedBuilder (B.length s) (byteStringCopy s)

lazyBytes :: LB.ByteString -> SizedBuilder
lazyBytes s = SizedBuilder (fromIntegral $ LB.length s) (lazyByteStringCopy s)

text :: Text -> SizedBuilder
text t = SizedBuilder (lengthWord8 t) (encodeUtf8Builder t)

byteArray :: ByteArrayAccess ba => ba -> SizedBuilder
byteArray a = SizedBuilder n $ primBounded (boundedPrim n copy) a
  where
    n = BA.length a
    copy x p = BA.withByteArray x (\s -> copyBytes p s n) $> p `plusPtr` n

fill :: Int -> Char -> SizedBuilder
fill n c = SizedBuilder n' $ primBounded (boundedPrim n' set) (c2w c)
  where
    n' = max 0 n
    set w p = fillBytes p w n' $> p `plusPtr` n'

shortBytes :: ShortByteString -> SizedBuilder
char :: Char -> SizedBuilder
word8 :: Word8 -> SizedBuilder
word16 :: Word16 -> SizedBuilder
word32 :: Word32 -> SizedBuilder
int64 :: Int64 -> SizedBuilder

buildBytes :: SizedBuilder -> ByteString
buildBytes (SizedBuilder 0 _) = B.empty
buildBytes (SizedBuilder n b) = LB.toStrict $ toLazyByteStringWith (untrimmedStrategy n n) LB.empty b
```

- The constructor `SizedBuilder` is not exported, and the two fields are read by functions, not record labels, which would allow a record update: a `SizedBuilder` is made only by the primitives, `<>`, `mempty` and literals, so lengths are correct by construction.
- Correct lengths matter beyond the buffer: `pad`, `padMaxLenBS`, `Large` and batch fitting write `builderLength` into the bytes.
- The primitives are bytestring's: `byteStringCopy`, `shortByteString`, `char8`, `word8`, `word16BE`, `word32BE`, `int64BE`, `string8` (bytestring 0.12.2.0 Data/ByteString/Builder.hs:312, 377-387, 425, 430; Builder/Internal.hs:872, 958), with their lengths.
- `byteArray` and `fill` are `BoundedPrim`s of their exact size (`boundedPrim`, Data/ByteString/Builder/Prim/Internal.hs:236, an exposed module, bytestring.cabal:134; `primBounded`, Builder/Prim.hs:536-545): one `copyBytes` or one `fillBytes` call, without a ByteString and without a value per byte.
- `byteArray` writes a value of a crypton or ram type in the instance of its own form or inside `lenPrefixed` and `largePrefixed`, as the auth tag, signatures and KEM fields, without `BA.convert` to a ByteString; it reads the value by `withByteArray`, the method used by `Headroom` (ram 0.22.1 Data/ByteArray/Types.hs:39-45).
- `byteArray`, `fill` and `base64Url` request their whole size at once (`ensureFree`, Builder/Internal.hs:820), where `byteStringCopy` copies across buffers (937-950): a driver of `toBuilder` other than `buildBytes` must give a buffer of that size, as `toLazyByteString` does (`max minSize bufSize`, 1191).
- The `toBuilder` sites of the server write store logs by `hPutBuilder` (Server.hs:2415, 2523; Server/MsgStore/Postgres.hs:288), and a message body's base64url is up to about 22 KB: `hPut` replaces a handle buffer smaller than the request with one of the requested size (Builder/Internal.hs:669-672). A test runs these primitives across the buffers of `toLazyByteString`.
- A string literal writes its characters by `string8`, without a ByteString; `string8` keeps the low 8 bits of each character, as `B.pack`. With `fromString` INLINE, bytestring's rule rewrites `string8` of a literal to `cstring`, which writes it from static memory (Builder.hs:435-441).
- Simplex.Messaging.Encoding exports `lenPrefixed` and `largePrefixed` (section "Encoding class"); it and Simplex.Messaging.Encoding.String re-export `SizedBuilder`, `builderLength`, `buildBytes` and `toBuilder`. A module that writes primitives imports Simplex.Messaging.Encoding.Builder qualified as `BB` (`BB.bytes`, `BB.fill`, `BB.text`), in both repositories (the user's review: "fill without prefix is confusing, I'd always use our builder qualified with BB outside of it's own module"); bytestring's Builder is imported as `BLD`. simplex-chat compiles with `-Werror=name-shadowing` (simplex-chat.cabal:377), and its record puns bind `text`, so a re-export of `text` would fail each such module.
- `joinWith sep = mconcat . intersperse sep` joins the string forms of lists and tuples, in place of `B.intercalate` and `B.unwords`.
- The library defines no `Eq` and `Show` of `SizedBuilder`: each would build the bytes, an allocation hidden from the reader. The tests define them as orphan instances in tests/Util.hs, to compare encodings with literals, as `strEncode x \`shouldBe\` "literal"`.
- `lazyBytes` writes a lazy ByteString without `toStrict` (`lazyByteStringCopy`, bytestring Builder/Extra.hs:30, Builder/Internal.hs:997-999).
- `text` writes the UTF-8 array of a `Text` without `encodeUtf8`: text 2.1.2 (simplexmq.cabal:460, `text ==2.1.*`) `encodeUtf8Builder` copies the array (Data/Text/Encoding.hs:404-416), and `lengthWord8` is its length in bytes, O(1) (Data/Text/Unsafe.hs:150-151, exported by Data/Text/Foreign.hs:29).
- `bytes` copies its ByteString (`byteStringCopy`): bytestring's `byteString` inserts a ByteString over 8,160 B as its own chunk (Builder/Internal.hs:1017, 1037-1038), which would split the buffer.
- `buildBytes` allocates one buffer of `n` bytes, the first buffer of `untrimmedStrategy n n` (Builder/Internal.hs:1091-1095; `sanitize`, at least 8 bytes, 1076-1079), and returns its one chunk: `untrimmedStrategy` never trims the last buffer (Builder/Internal.hs:204-209, 239-243), and `LB.toStrict` of a single chunk does not copy (Lazy/Internal.hs:335-336).
- `buildBytes` of an empty builder allocates nothing; `sanitize 0` would allocate 8 bytes.
- `toBuilder` is used where bytestring's `Builder` takes an `smpEncode`: simplex-chat Remote/Protocol.hs:274 and Remote/Transport.hs:33; Server.hs:2416, 2523 and Server/MsgStore/Postgres.hs:289, which take `strEncode`.

The length is carried because 4 kinds of site need it before the content or need an exact buffer:

| Site | Why the length | Code |
|---|---|---|
| a batch's transmissions | `Large` writes the length before each transmission; `batchTransmissions_` fits transmissions into a block by their lengths | Protocol.hs:557-566, 2405-2415 |
| hashing, signing, unpadded encryption, database fields, record fields | one contiguous buffer, allocated once at its exact size | section "Uses" |
| padding | the length is written before the message, and the maximum length is checked before writing (`CryptoLargeMsgError`) | Crypto.hs:1113-1119 |
| `padMaxLenBS` | its buffer size depends on the message length | Crypto.hs:1153-1157 |

A plain `Builder` materialised by `toLazyByteString` allocates a first buffer of 4,080 B (`safeStrategy smallChunkSize defaultChunkSize`, Builder/Internal.hs:1120-1122; `smallChunkSize = 4 * 1024 - 16`, Lazy/Internal.hs:250-256), a large object at any length; a value over 4,080 B takes a second buffer of 32,752 B, its trimmed copy when it is less than half full (`2 * used < size`, Builder/Internal.hs:1108-1111, 204-209), and the copy of `BL.toStrict` into one strict ByteString.
Every value on the send path from `EncRatchetMessage` on is about 16 KB, so each materialisation costs 4 large objects where a `SizedBuilder` costs 1 (section "Alternatives").

### Strict lengths

The finished change decides by measurement between two variants, which differ in one line under `StrictData` (simplexmq.cabal:354):

| Variant | Definition |
|---|---|
| strict length | `data SizedBuilder = SizedBuilder Int Builder` |
| lazy length | `data SizedBuilder = SizedBuilder ~Int Builder` |

Two hypotheses, both tested:

- Strict length: a `<>` adds two evaluated lengths, so no chain of `(+)` thunks holds the parts until the length is read; every length is read, as `buildBytes` allocates by it first and `pad`, `largePrefixed`, `lenPrefixed` and batch fitting write it.
- Lazy length (the user's case, 23 Dec): "evaluating length eagerly would result in early instantiation of parts and lazybytestring is stil bytestring inside". With a lazy length, the parts, such as a lazy ByteString whose chunks are strict pinned ByteStrings, are evaluated only when `buildBytes` reads the length, not when the builder is made.
- The difference is largest where a builder is made long before it is written: the caller makes the transmission builder, and the send thread writes it after the queue `sndQ` (Client.hs:675-682). With strict lengths, the parts are evaluated before the queue and live across it.
- Lazy inputs of encodings, all small and produced in full by their library before the encoding: aeson's `J.encode` (Protocol.hs:1803; Server/QueueStore.hs:310; Server/QueueStore/QueueInfo.hs:84; Agent/Protocol.hs:2295; RemoteControl/Invitation.hs:73) and `encodeASN1 DER` of keys (Crypto.hs:1566). Writing them copies them in full anyway.
- No file data passes through `smpEncode` or `strEncode`: XFTP encrypts file chunks outside the encodings; its encodings there are the length (`smpEncode len`, Crypto/Lazy.hs:77) and the file header (FileTransfer/Crypto.hs:43-44). Forcing a length at construction changes no streaming.
- Measurement: the census harness (fork branch `ep/encoders-census`, tests/EncodersCensus.hs) on the finished change, once per variant, as two fork branches that differ in that line, run by workflow encoders-census.yml.
- Measured per message, for each window and micro entry: allocated bytes, large pinned objects and bytes, small pinned bytes.
- The send window covers the queue path: `A.sendMessage` through the SMP client's send thread (tests/EncodersCensus.hs:467). The harness adds `max_live_bytes` and `max_mem_in_use_bytes` of `RTSStats` (GHC.Stats, which it reads at 578 and 585) to each window.
- Time per message: the windows record their wall time (`seconds`, tests/EncodersCensus.hs:593); the harness adds the time of each micro entry by `getMonotonicTimeNSec` (GHC.Clock), as micro entries record no time now (tests/EncodersCensus.hs:157-176). simplexmq has no benchmark suite (simplexmq.cabal has no `benchmark` stanza).
- The variant with fewer allocated bytes, pinned objects and live bytes per message is kept; time per message decides between equal ones. The pull request body states both results.

### Encoding class

```haskell
class Encoding a where
  {-# MINIMAL smpEncode, (smpDecode | smpP) #-}
  smpEncode :: a -> SizedBuilder
  smpDecode :: ByteString -> Either String a
  smpP :: Parser a
```

- Every instance writes into the builder; every instance and caller uses the same `smpEncode`, `<>` and string literals; an instance that composes `smpEncode` of its fields is unchanged.
- The length-prefixed forms are defined once, in Encoding.hs, and used by every instance and by the batch (section "Protocol encoding"):

```haskell
lenPrefixed :: SizedBuilder -> SizedBuilder
lenPrefixed b = word8 (fromIntegral $ builderLength b) <> b

largePrefixed :: SizedBuilder -> SizedBuilder
largePrefixed b = word16 (fromIntegral $ builderLength b) <> b
```

- Changed instances in Encoding.hs: `Char` (`char`), `Word16`, `Word32`, `Int64` (`int64`, the bytes of `w32` of the high word and the low word), `ByteString` (`lenPrefixed . bytes`), `ShortByteString` (`lenPrefixed . shortBytes`, the length prefix of master's `smpEncode . SB.fromShort`), `Maybe` (`"1" <> smpEncode a`), `Tail` (`bytes`), `Large` (`largePrefixed . bytes`), `Text` (`lenPrefixed . text`), `String` (`lenPrefixed . fromString`), `smpEncodeList` and the tuple instances (`mconcat` in place of `B.cons` and `B.concat`).
- `fromIntegral` truncates the length as master's `lenEncode` and `fromIntegral` do (Encoding.hs:116-118, 143).
- A ByteString is produced by `buildBytes` only where bytes are consumed; the compiler finds every such site, listed in section "Uses".
- The change adds a rule to contributing/CODE.md, section "Encodings": an `Encoding` or `StrEncoding` instance composes forms with `<>` and calls `buildBytes` only for the input of a function that transforms bytes (query-string escaping, hex, base64); elsewhere `buildBytes` is called only where bytes are consumed. The string forms of links call `buildBytes` for each query value, as http-types' `renderSimpleQuery` takes ByteStrings, and the secp256k1 signature for its hex form.

Instances outside Encoding.hs edited by hand, as their encodings are ByteStrings or ByteString functions (paths under src/Simplex/Messaging):

| Instance | Code | Edit |
|---|---|---|
| `IV`, `CbNonce` | Crypto.hs:987, 1473 | `bytes` |
| `AuthTag` | Crypto.hs:1008 | `byteArray . unAuthTag` |
| public keys | Crypto.hs:595, 632, 1565-1566 | `lenPrefixed . pubKeyBuilder`: `pubKeyBuilder` writes `encodeASN1 DER` of the key by `lazyBytes`, without `toStrict`; `encodePubKey` stays for database fields, signing input and `strEncode` |
| signatures | Crypto.hs:833-835, 850-851, 876-878 | `CryptoSignature` gains `signatureBuilder :: s -> SizedBuilder`: `byteArray` of crypton's `Ed25519.Signature` and `Ed448.Signature`, both `ByteArrayAccess` (crypton 2.3.0 Crypto/PubKey/Ed25519.hs:64-65, Ed448.hs:68-69), `mempty` for `Nothing`; the instance is `lenPrefixed . signatureBuilder`; `signatureBytes` stays for library inputs: base64 in `strEncode` (838) and x509 signing (1228) |
| KEM secret key | Crypto/SNTRUP761/Bindings.hs:105 | `largePrefixed . byteArray` of its `ScrubbedBytes`, in place of `smpEncode . Large . BA.convert` |
| KEM public key, ciphertext | Crypto/SNTRUP761/Bindings.hs:113, 121 | `smpEncode . Large` of the field, without `BA.convert`: their fields are ByteStrings (Bindings.hs:36, 42), which `BA.convert` copied |
| KEM shared key | Crypto/SNTRUP761/Bindings.hs:125 | `lenPrefixed . byteArray`, in place of `smpEncode . BA.convert` |
| secp256k1 signature | Crypto/Secp256k1.hs:99 | `bytes rsR <> bytes rsS <> word8 (27 + rsRecId)` |
| Ethereum `Address` | Eth/Address.hs:53 | `bytes` |
| `QueueInfo` | Server/QueueStore/QueueInfo.hs:84 | `lazyBytes . J.encode`, without `LB.toStrict` |
| `ClientMessage` | Protocol.hs:1184 | `smpEncode h <> smpEncode body` (section "Message bodies") |
| name query domain | Protocol.hs:1669 | `text` in place of `encodeUtf8` |
| SMP error types | Protocol.hs:1694, 1701, 2185, 2217 | `bshow` returns `SizedBuilder` (section "bshow"); `text` in place of `encodeUtf8` |
| transport error types | Transport.hs:728; FileTransfer/Transport.hs:286 | as SMP error types |
| `SignedObject` | Crypto.hs:1290 | unchanged: `smpEncode . Large` of `X.encodeSignedObject` is `largePrefixed . bytes` |
| `Entitlement` | Crypto/Entitlement.hs:77 | `strEncode` returns `SizedBuilder` (section "StrEncoding"); `text` in place of `encodeUtf8` |
| `crClientData` | Agent/Protocol.hs:1267 | `LargeBuilder . text`, in place of `Large . encodeUtf8`: `LargeBuilder` is the form of `Large` over a builder, with the decoder of `Large`; simplex-chat's `encodeBinaryBatch` writes its elements by it |
| `smpEncode` through `strEncode` | Protocol.hs:1810; SimplexName.hs:140; Transport/Client.hs:79; Agent/Protocol.hs:904; Crypto/Entitlement.hs:77 | composes: `strEncode` returns `SizedBuilder` |
| `legacyEncodeServer`, used by `SMPQueueInfo` | Protocol.hs:1418-1435; Agent/Protocol.hs:1451 | returns `SizedBuilder` |
| `RLPItem` | Eth/RLP.hs:21-33 | rewritten, below |

`RLPItem` is rewritten to write the payload into the builder:

- `lengthPrefixed offset payload` takes the payload as a `SizedBuilder` and reads `len = builderLength payload`.
- A short form writes `word8 (offset + fromIntegral len) <> payload`.
- A long form writes the prefix byte `offset + 55 + k`, then the `k` bytes of `B.dropWhile (== 0) . buildBytes $ smpEncode (fromIntegral len :: Word32)`, then the payload: master's length bytes (Eth/RLP.hs:31-33) through the `Word32` instance, at the cost of a 4-byte buffer per item of 56 bytes or more.
- `RLPBytes b` of one byte below 0x80 writes `bytes b`.
- The vectors of tests/CoreTests/EthCryptoTests.hs:324-361 check it.

### ByteStrings that remain

Each remaining ByteString inside an encoding is a library boundary or a stored value of our types (section "Principle"):

| ByteString | Code | Boundary | Per message |
|---|---|---|---|
| stored values of our types: `IV`, `CbNonce`, `Address`, secp256k1 `rsR` and `rsS`, `Tail`, the `ByteString` and `Large` instances, decoded bodies | Crypto.hs:987, 1473; Eth/Address.hs:53; Crypto/Secp256k1.hs:99; Encoding.hs | produced by crypton (random bytes, crypto outputs) or by attoparsec (decoded slices); `bytes` copies them and allocates nothing | 0 new |
| `encodeASN1 DER` of keys | crypton-asn1-encoding 0.11.0 (simplexmq.cabal:436): `putHeader`, `B.concat` (src/Data/ASN1/Serialize.hs:86-87); `L.fromChunks` (src/Data/ASN1/BinaryEncoding/Writer.hs:28-41) | the library returns a lazy ByteString; `lazyBytes` copies it without `toStrict` | the library's small objects for 1 key per ratchet header (`msgDHRs`, Crypto/Ratchet.hs:733-734); no large object |
| aeson's `J.encode` | Protocol.hs:1803; Server/QueueStore.hs:310; Server/QueueStore/QueueInfo.hs:84; Agent/Protocol.hs:2295; RemoteControl/Invitation.hs:73 | the library returns a lazy ByteString; `lazyBytes` copies it without `LB.toStrict` | 0 |
| `X.encodeSignedObject` | Crypto.hs:1290 | a field of x509's `SignedExact` that holds the signed structure's bytes (crypton-x509 1.11.1, simplexmq.cabal:438, Data/X509/Signed.hs:78, set at 212); `bytes` copies it | 0; handshakes |
| query strings (`QSP`) | Agent/QueryString.hs:19-30, used by links (Agent/Protocol.hs:1238-1247; FileTransfer/Description.hs:285-288; RemoteControl/Invitation.hs:73) | http-types' `renderSimpleQuery` takes and returns ByteStrings (`Q.SimpleQuery`): each value is `buildBytes` of its builder, and the result is written by `bytes` | 0; links |

`encodeUtf8` (text's, Data.Text.Encoding) in simplexmq src at 9a6f7a6d9: 92 lines without imports and comments.

| Use | Lines | Change |
|---|---|---|
| feeds an encoding | 17 | `text` in place of `encodeUtf8` |
| a value for http-types' query string | 2 | stays: library input |
| input of a parser or decoder (attoparsec, aeson, base16, base64, our decoders over attoparsec) | 35 | stays: library input |
| input of another library: hashing, x509, HTTP headers, BBS signing, SQLite and LibPQ, PostgreSQL connection strings | 13 | stays: library input |
| values of our types typed ByteString, not encodings: server web page templates (`render`, Server/Web.hs:349), config fields, the error text of `SEInternal`, a word map's keys | 25 | unchanged in this plan: data types outside the encodings |

- Feeds an encoding, `text`: FileTransfer/Types.hs:320, 321; Messaging/Protocol.hs:1669, 1701, 2185, 2217, 2298, 2299, 2336, 2337, 2341; Messaging/Encoding.hs:171; Messaging/SimplexName.hs:126; Messaging/Agent/Protocol.hs:1267; Messaging/Crypto/Entitlement.hs:77; Messaging/Encoding/String.hs:115; RemoteControl/Types.hs:102 (paths under src/Simplex).
- http-types' query string: FileTransfer/Description.hs:288; Messaging/Agent/Protocol.hs:1247.
- Parser and decoder inputs: the `FromField` instances (Notifications/Protocol.hs:439, 633; Notifications/Types.hs:186; Notifications/Server/Store/Postgres.hs:777, 782, 786, 798; Server/QueueStore.hs:354, 358; Server/QueueStore/Postgres.hs:909, 919, 932; Server/QueueStore/QueueInfo.hs:67; Agent/Protocol.hs:647, 679, 712, 778; Agent/Store/AgentStore.hs:2222, 2230, 2242; SimplexName.hs:165); JSON parsers (Notifications/Protocol.hs:466, 642; Agent/Protocol.hs:1387; Encoding/String.hs:261; Util.hs:364); INI and CLI values (FileTransfer/Server/Main.hs:236; Server/Main.hs:347, 570, 729, 1022; Server/CLI.hs:378); base64 and base16 inputs (Server/Reports.hs:83; Notifications/Server/Store/Postgres.hs:243); a link parser (Server/Web/Reports.hs:589); under src/Simplex/Messaging.
- Other library inputs: SimplexName.hs:87 (Keccak); Notifications/Server/Push/APNS.hs:361 (HTTP header); Transport/Credentials.hs:65 (x509); Server/CLI.hs:431, 432 (PostgreSQL); Server/Web/Reports.hs:326 (password comparison); Server/Names/HttpResolver.hs:108, 110, 118 (HTTP); Agent/Store/SQLite.hs:215 (SQLite C string); Agent/Store/Postgres/Migrations.hs:55 (LibPQ); Crypto/Entitlement.hs:105 (BBS disclosed messages); Notifications/Protocol.hs:467 (the push token as `ShortByteString`); under src/Simplex/Messaging.
- Values of our types: Server/Web.hs:278-317 (18 lines) and Server/Web/Reports.hs:635 (templates); Server/Main.hs:449, 453, 566 and Notifications/Server/Main.hs:191 (config); Agent/Store/AgentStore.hs:369 (`SEInternal`); Crypto/BIP39.hs:140 (word map); under src/Simplex/Messaging.
- simplex-chat src: 15 lines feed `strEncode` and take `text` in its pull request: Protocol.hs:300, 736, 1289; Messages.hs:980, 1079, 1080, 1081, 1097; Types.hs:1046, 1067, 1087; Badges/Code.hs:176; Badges/Types.hs:442, 444, 446 (under src/Simplex/Chat); its other 54 lines are outside the encodings.
- `bshow` writes the `String` of `show` by `fromString`, without a ByteString.

### StrEncoding

- The change makes `strEncode :: a -> SizedBuilder` together with `smpEncode`: every instance of both classes writes into the builder, and a form defined through the other class composes (`strEncode = smpEncode` at 13 lines, `smpEncode` through `strEncode` at 5 lines, section "Uses").
- It removes the concatenations of composite string forms: links, server addresses, store log lines (Server/StoreLog.hs:282), statistics (Notifications/Server/Stats.hs:243-267), and the JSON of links and keys in simplex-chat's API responses (`strToJSON`).
- On the message path, `strEncode` encodes only an invitation's link (Agent/Protocol.hs:904), once per connection: no large object per message.
- `strEncode` of a ByteString is `base64Url`, a `BoundedPrim` of the builder module over `U.encodeInto`, which writes the base64url form, with padding, into the buffer by the loop and table of `U.encode`; a property test compares the two.
- `U.encodeInto` and `U.encodedLength` are added to base64-bytestring by [simplex-chat/base64-bytestring#1](https://github.com/simplex-chat/base64-bytestring/pull/1): `encodeWith` and `encodeIntoWith` share the encoding loop, inlined into both, so `encode` allocates and runs as in 1.2.1.0. cabal.project of both repositories pins its squash commit on `simplex` (7d4eb383), and simplex-chat's scripts/nix/sha256map.nix has its hash.
- The first version wrote `bytes . U.encode`. The census showed its cost: the ratchet state's JSON, encoded at each sent and received message (S05, R10), copied each key's base64 form once more than master, +1 KB of small pinned memory per message without PQ and +8 KB with PQ; `base64Url` removes that copy.
- The pull request lists the `strEncode` lines that produce bytes by file and line, after reading each; section "Uses" gives their counts by the text of each line.

### bshow

- `bshow :: Show a => a -> SizedBuilder`, `bshow = fromString . show` (master: `B.pack . show`, Util.hs:122-123).
- `SizedBuilder` and its primitives are in a new module, Simplex.Messaging.Encoding.Builder, which imports no simplexmq module: Util imports it, and Encoding, which imports Util (Encoding.hs:38), re-exports it; the modules form no cycle.
- 49 uses in simplexmq src, without the definition:
  - 14 compose: 3 in `Encoding` instances (Protocol.hs:1694; Transport.hs:728; FileTransfer/Transport.hs:286), 11 in `StrEncoding` instances (Encoding/String.hs:156, 162; FileTransfer/Description.hs:318-321, 358; Agent/Protocol.hs:2157, 2158; Transport/Client.hs:84, 85).
  - 35 consume bytes, with `buildBytes`: 17 error values (`SEInternal`, `NSErr`, `Left`: Agent/Store.hs:846, 847; Agent/Client.hs:2497, 2501, 2503; Agent/Store/AgentStore.hs:365, 1129, 1711, 1861, 2060, 2105, 2699, 3094, 3098; Notifications/Server.hs:625; FileTransfer/Server/StoreLog.hs:149, 150); 12 logs and text (Agent.hs:3396, 3679; Agent/Client.hs:964, 1132, 1149, 1860, 1938, 2197; Server.hs:792, 797, 798; FileTransfer/Server/StoreLog.hs:117); 4 session keys (Client.hs:477, 479, 480, 481); 1 hash input (Server/Web/Reports.hs:447); 1 body framing (Agent/Protocol.hs:2362).
- A use that consumes bytes allocates one ByteString, as master's `B.pack`; a use that composes allocates none.
- `showServer :: ProtocolServer p -> SizedBuilder` is defined once, in Protocol.hs, in place of the two `ByteString` copies in Agent/Client.hs and Client/Agent.hs; `logServer` and `logServer'` take builders, so the agent's log lines, including the `bshow` uses of Agent.hs and Agent/Client.hs, are built once, by the `buildBytes` of `logServer'`.
- The `B.unpack . buildBytes $ strEncode x` sites, which give `String` error values, stay.

### Message bodies

Record fields that hold an encoded message, ByteStrings on master:

| Field | Code | Sender | Receiver |
|---|---|---|---|
| `encAgentMessage` of `AgentMsgEnvelope` | Agent/Protocol.hs:877, 901-902, 916-917 | Agent.hs:2436-2438 | Agent.hs:3491, 3506 (hash), 3593 (decryption) |
| the body of `ClientMessage` | Protocol.hs:1166, 1183-1185 | Agent/Client.hs:1956, 1963, 2122 | Agent.hs:3686 |
| the body of `SEND` (`MsgBody`) | Protocol.hs:618, 1907, 2007 | Client.hs:1067, 1072 | Server.hs:1692, stored |

- The part "message bodies" gives `AgentMsgEnvelope` and `ClientMessage` a type parameter for the body: `Tail` from the decoder and for stored ByteStrings, `TailBuilder` on send.
  - `newtype TailBuilder = TailBuilder SizedBuilder`, with `smpEncode (TailBuilder b) = b` and `smpP = TailBuilder . bytes <$> A.takeByteString`: the tail form of a builder, as `Tail` is of a ByteString (Encoding.hs:133-139).
  - One instance per type, `Encoding b => Encoding (AgentMsgEnvelope b)` and `Encoding b => Encoding (ClientMessage b)`, encodes the body by `smpEncode` of `b` and parses it by `smpP` of `b`.
  - Every tail field of `AgentMsgEnvelope` has type `b`: `encConnInfo`, `encAgentMessage`, `connInfo`, `info`. A parameter on `encAgentMessage` alone leaves the other constructors' `b` ambiguous at each `smpEncode`.
  - The parser of `TailBuilder` parses: it reads the rest of the input, as `Tail`'s, and `smpEncode <$> smpP` returns the bytes it read; a round-trip property tests it. Production code parses only `Tail`.
  - `rcEncryptMsg` and `agentRatchetEncrypt` return the `EncRatchetMessage` builder; the sender composes it into `AgentMsgEnvelope`, then into `ClientMessage`, then into the padded buffer of `agentCbEncrypt`. `sendAgentMessage` takes a `SizedBuilder`; a stored body is passed as `bytes`.
  - Confirmations and contact requests compose the builder of `agentRatchetEncrypt` by `TailBuilder` before `buildBytes` of the stored body or the padded buffer of `agentCbEncryptOnce`; `sendInvitation` takes `AgentMsgEnvelope TailBuilder`.
  - The receiver's types are `AgentMsgEnvelope Tail` and `ClientMessage Tail`: hashing and decryption read the decoded bytes, as now.
  - Removes the `EncRatchetMessage` and `AgentMsgEnvelope` buffers of master (S07, S09): 2 large objects per sent message; section "Buffers that stay" shows them as builders.
  - Cost: the two types and their mentions in src (Agent.hs, Agent/Client.hs, Agent/Protocol.hs, Protocol.hs).

Alternatives for the body type, with costs:

| Option | Cost | Not chosen because |
|---|---|---|
| a type parameter, `Tail` on receive and `TailBuilder` on send (chosen) | one newtype and instance, 3 lines; the parameter on 2 types | |
| a new class of the tail form, with instances for `ByteString` and `SizedBuilder` | a class and 2 instances | repeats `Tail`, which is already the tail form of `Encoding` |
| an encode-only superclass of `Encoding` | `smpEncode` moves to the superclass: every instance of `Encoding`, 158 in simplexmq src and 11 in simplex-chat, splits into two instances | the largest change, for 2 types |
| an encode-only function for the send type | none beyond the function | an encoding outside the type's instance, against contributing/CODE.md "Encodings" |
| a sum type of bytes and builder in the field, one instance | one type; receivers read bytes through a function that builds a builder | the receiver's type admits a builder; the type parameter keeps bytes on receive by type |
- The body of `SEND` stays a ByteString (buffer 7, 1 large object per sent message).
  - Defence: `SEND` is a constructor of the `Command` GADT (Protocol.hs:618), which the client encodes (1907), the server decodes (2007) and the server stores as the message body (Server.hs:1692). A builder body needs a type parameter on `Command` and on every type that holds a command: the transmission types of client and server and the `ProtocolEncoding` instances of SMP, NTF and XFTP.
  - The body is the `ClientMsgEnvelope` with the XSalsa20 output (buffer 6): writing it into the transmission without buffer 7 saves 1 object per sent message.

### Protocol encoding

- Part "builders": `encodeProtocol :: Version v -> msg -> SizedBuilder` in class `ProtocolEncoding` (Protocol.hs:1878); the instances' local `e = smpEncode` are unchanged. The transmission encoders keep their ByteString types and apply `buildBytes` (8 lines, section "Uses"); tests/SMPNamesTests.hs:140-149 apply `buildBytes`.
- Part "transmissions": the transmission encoders return builders, as below, and the `buildBytes` of part "builders" at those 8 lines go.
- Instances: SMP commands and broker messages (Protocol.hs:1885, 2033), NTF (Notifications/Protocol.hs:228, 334), XFTP (FileTransfer/Protocol.hs:217, 327).
- `TransmissionForAuth {tForAuth :: ~ByteString, tToSend :: SizedBuilder}`: `tForAuth` is built once, only when a key authorizes the command.
- `encodeTransmission` returns a `SizedBuilder`, and `SentRawTransmission = (Maybe TAuthorizations, SizedBuilder)` (Protocol.hs:575, 2428-2433): the server's transmissions are written into the padded block, as the client's.
- `tEncode`, `tEncodeForBatch`, `tEncodeBatch1`, `batchTransmissions_` return builders; the length check of a batch reads `builderLength`.
- `sndQ` of `PClient` holds `(Maybe (Request err msg), SizedBuilder)`; `tPutBlock` takes a `SizedBuilder`.
- The send thread (Client.hs:675-682) then runs the builders when it writes the block: the writing of bytes, and any exception of an encoder's `Builder`, move from the caller to that thread; lengths are computed by the caller (`StrictData`, simplexmq.cabal:354).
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

The message argument of `pad`, `encryptAEAD`, `sbEncrypt_`, `kcbEncrypt` (Crypto/SNTRUP761.hs:30-31), `cbEncrypt`, `sbEncrypt`, `rcEncryptMsg`, `agentRatchetEncrypt` and `agentCbEncrypt` becomes a `SizedBuilder`; their callers pass `smpEncode` of the message; `kcbEncrypt` has no callers in simplexmq and simplex-chat, and its type follows `sbEncrypt_`.
`encodeAgentMsgStr` (Agent.hs:2363-2367) returns a `SizedBuilder`: delivery passes it to `rcEncryptMsg`; at enqueue, `buildBytes` at Agent.hs:2351 gives the input of `sha256Hash` (2352), and `rcCheckCanPad` (2355) reads `builderLength`.
`fill` writes the padding by one `fillBytes` call (section "Builder type"): about 15.6 KB per ratchet message (`e2eEncAgentMsgLength PQSupportOff = 15840`, Agent/Protocol.hs:354-358) and about 16.2 KB per block, without a value per byte.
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
- The reserved bytes are not initialised (`mallocByteString`, ram Types.hs:51-55): `cryptoBox` writes the tag in `unsafeDupablePerformIO` before it returns the buffer, after `combine` returned it; only `cryptoBox` holds the buffer until then, and two threads that evaluate the same result write the same tag.
- `allocRet` is the only method of `ByteArray` (ram Types.hs:39-45), and every allocation of ram goes through it (Methods.hs:60-63, 85-86, 220-231, 316-317), so every `Headroom` that crypton allocates has 16 bytes of headroom.
- Risk: crypton returns its input in place of a new output; that output has no headroom, and the tag is then concatenated, as now, with the same bytes.
- For an empty input, `combine` returns ram's `empty` (crypton Salsa.hs:69; ram Methods.hs:85-86), a value that GHC may share between calls: `cryptoBox` writes into the buffer only for a non-empty input, and concatenates the tag otherwise.
- A unit test checks that `XSalsa.combine` on `Headroom 0 s` returns 16 bytes of headroom, so a change of crypton within 2.3.* (simplexmq.cabal:428) that loses the saving fails the test.
- `Eq`, `Ord` and `Monoid` instances, superclasses of `ByteArray`, compare and join the data without headroom.

### Buffers that stay

```mermaid
flowchart LR
  AM["AgentMessage<br>builder"] --> P1["padded plaintext<br>buffer 1"]
  P1 --> G["AES-GCM<br>ciphertext 2"]
  G --> ERM["EncRatchetMessage<br>builder"]
  ERM --> AME["AgentMsgEnvelope<br>builder"]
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
- Buffer 7: the body of `SEND` (section "Message bodies"); the `EncRatchetMessage` and `AgentMsgEnvelope` of master are builders.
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

| What the change requires | Lines | Part |
|---|---|---|
| composes: helpers used by instances, `e = smpEncode` of `encodeProtocol`, `encodeAgentMsgStr` | 12 | builders |
| padded encryption input: a builder | 9 | builders |
| transmission encoders: builders | 8 | transmissions |
| `strEncode` through `smpEncode`: composes | 13 | builders |
| bytes: hashing, HMAC, signing | 6 | builders |
| bytes: unpadded encryption, nonce | 5 | builders |
| bytes: ByteString values, record fields, `MaxLenBS`, lengths | 19 | builders; 3 of them (Agent.hs:2438; Messaging/Crypto/Ratchet.hs:965; the `ClientMessage` at Agent/Client.hs:1963) builders in part "message bodies" |
| bytes: database fields | 21 | builders |
| bytes: JSON | 2 | builders |
| bytes: text | 2 | builders |
| bytes: network write | 1 | builders |

Simplexmq src lines that produce bytes, each given `buildBytes` (paths under src/Simplex):

- hashing, HMAC, signing: FileTransfer/Description.hs:254 (257 composes into it); Messaging/Agent.hs:1427; Messaging/Crypto/BIP32.hs:76; Messaging/Crypto/ShortLink.hs:66, 71, 79.
- unpadded encryption, nonce: Messaging/Client.hs:1292; Messaging/Server.hs:2243; FileTransfer/Crypto.hs:43; Messaging/Crypto/Lazy.hs:77; Messaging/Protocol.hs:733.
- ByteString values: Messaging/Agent.hs:2182, 2438, 4192, 4197, 4230, 4234, 4251, 4253; Messaging/Agent/Client.hs:2255, 2268; Messaging/Crypto/Ratchet.hs:912, 965; Messaging/Protocol.hs:859, 862, 1836; FileTransfer/Agent.hs:469; FileTransfer/Client/Main.hs:293; Messaging/Crypto/ShortLink.hs:102; Messaging/Eth/Transaction.hs:100.
- database fields: Messaging/Notifications/Protocol.hs:635; Messaging/Notifications/Types.hs:56, 188; Messaging/Notifications/Server/Store/Postgres.hs:779, 788, 808; Messaging/Server/QueueStore/Postgres.hs:913, 917, 934, 960; Messaging/Server/QueueStore/QueueInfo.hs:69; Messaging/Agent/Protocol.hs:1219; Messaging/Agent/Store/AgentStore.hs:2177, 2220, 2256; Messaging/Eth/Address.hs:56; Messaging/Crypto/Ratchet.hs:216, 399, 630, 1223; Messaging/Crypto/Secp256k1.hs:126.
- JSON: Messaging/Notifications/Protocol.hs:638, 639.
- text: Messaging/Agent/Client.hs:1300; Messaging/Server/Names.hs:75.
- network write: RemoteControl/Client.hs:370.
- transmission encoders, builders in part "transmissions": Messaging/Protocol.hs:559, 561, 562, 2410, 2424, 2430, 2437; Messaging/Transport.hs:896.
- `strEncode` through `smpEncode`, composes, as `strEncode` returns `SizedBuilder`: Messaging/Protocol.hs:498, 957, 2226, 2300; Messaging/Notifications/Protocol.hs:550, 609, 630; Messaging/Agent/Protocol.hs:2078; Messaging/Encoding/String.hs:144, 150; Messaging/Server/QueueStore.hs:132; Messaging/Server/StoreLog.hs:121; Messaging/Crypto/Secp256k1.hs:116.

Padded encryption input, a builder: Messaging/Agent/Client.hs:1957, 1963, 2123; Messaging/Agent.hs:1591; Messaging/Crypto/Ratchet.hs:939; Messaging/Server.hs:2208; FileTransfer/Client.hs:192; FileTransfer/Server.hs:265; RemoteControl/Client.hs:313.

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
The `strEncode` lines are listed by file and line in the pull request, after each is read.

## simplex-chat

- One simplex-chat pull request follows the simplexmq pull request (`DO NOT MERGE` until simplexmq merges): simplex-chat does not compile against the changed classes.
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
- It also changes its 183 `strEncode` lines, its uses of `bshow`, and the 15 `encodeUtf8` lines of section "ByteStrings that remain".
- The parts Headroom, transmissions, received transmission and message bodies change no type that simplex-chat uses: it calls none of `pad`, `cbEncrypt`, `sbEncrypt`, `encryptAEAD`, `encodeTransmission`, `tPut`, `tPutBlock` (independent review of 74f4555fd).

## Output unchanged

Fixtures of master's bytes, in tests/CoreTests/EncodingTests.hs, added as the first commit of the pull request, before the class changes:

- One value per constructor of each type on the changed paths: the base instances, `AgentMessage`, `AMessage`, `APrivHeader`, `AgentMsgEnvelope`, `EncRatchetMessage`, `EncMessageHeader`, `ClientMessage`, `PrivHeader`, `ClientMsgEnvelope`, `PubHeader`, every SMP command and broker message, the NTF and XFTP commands and responses.
- Transmissions and batches: `encodeTransmissionForAuth`, `tEncodeBatch1`, `batchTransmissions'` of 1, 2 and 255 transmissions.
- Padding: `pad` at lengths 0, `paddedLen - 2`, `paddedLen - 1` (error) and `maxMsgLen`, with the fill.
- crypto_box and secret_box with a fixed key and nonce (`cbEncrypt`, `sbEncrypt`, `cbEncryptMaxLenBS`, `cbAuthenticate`); the block of `tPutBlock` is taken at `sbEncrypt` with a fixed block key and nonce and a batch of one transmission, so the fixture needs no transport.
- `padMaxLenBS` at message lengths 0, `maxLength` and `maxLength + 1`, the last built with `unsafeMaxLenBS`, as the server's message store builds bodies (Server/MsgStore/Postgres.hs:260, read by Server.hs:2300, at 9a6f7a6d9).
- One value per instance edited by hand (section "Encoding class"): `IV`, `CbNonce`, `AuthTag`, the secp256k1 signature, `Address`, `QueueInfo`, `ClientMessage`, the name query domain, the SMP, transport and XFTP error types, `SMPQueueInfo` with `legacyEncodeServer`, and `RLPItem`.
- `RLPItem`, besides the vectors of EthCryptoTests.hs:324-361 (one long form, a 56-byte string): a string of 256 bytes or more (two length bytes) and a list over 55 bytes (prefix 0xf8 or above).
- The SMP and XFTP handshakes (Transport.hs:612-632; FileTransfer/Transport.hs:157-171), each version branch.
- One value per `StrEncoding` instance, and `bshow` of the types its uses show.
- Values with keys and nonces use fixed constants.
- The fixture file is written by the test with an environment variable, as the sntrup761 fixtures (scripts/ci/README.md), from master's code, and compared in every later run.
- Cost: hand-written values, one per constructor, about 1 day; generators are not written.
- Written by master's code: 184 entries.
  - The first 143 are from b2a8e46fe.
  - 41 more were added after the code review:
    - `AgentInvitation`, `AgentContactRequest`, `AgentRatchetKey`, `OwnerAuth`;
    - `ContactLinkData` with an owner, a relay link and ratchet keys;
    - the four KEM types;
    - two `TransportError` and two `XFTPErrorType` values;
    - the string forms of an invitation and a contact `ConnectionRequestUri`, a `ConnShortLink`, an `E2ERatchetParamsUri`, two store log records and the two `Message` export forms;
    - `RLPItem`: a string of 300 bytes and a list of 62 bytes;
    - `ConnReqUriData`;
    - NTF commands `TCRN` and `SCHK`, responses `NRTknId` and `NRErr`;
    - XFTP commands `FADD` and `FGET`, responses `FRSndIds`, `FRFile` and `FRErr`, and `XFTPClientHandshake`;
    - `QueueInfo`;
    - the string forms of `ServerStatsData` and `FileServerStatsData` of new stats, and of `NLRv1`;
    - `serializeCommand` of `ACK`, `LET` and `SWCH`.
- Not in the fixtures:
  - the SMP handshakes, as Transport.hs does not export their types, and `XFTPServerHandshake`, which needs a certificate chain; their decoders are unchanged, and the SMP, XFTP and notification server tests connect through them;
  - `NtfServerStatsData`: Notifications/Server/Stats.hs is built only with `server_postgres`, and the fixtures run in the default build.

Builder laws are QuickCheck properties on generated ByteStrings and every primitive: `buildBytes (a <> b) == buildBytes a <> buildBytes b`; `builderLength b == B.length (buildBytes b)`; `toLazyByteStringWith (untrimmedStrategy n n)` of each primitive and of their `<>` gives at most one chunk.
The existing agent, server, XFTP and notification tests check interoperation.

## Pull requests

Decision (the user, 23 Dec): "it's all one change - one pr to simplexmq, another to simplex-chat - I am not goint to review it piecemeal"; "reviewability comes from holistic changes that are thought through together".

```mermaid
flowchart LR
  MQ["simplexmq pull request:<br>builders, Headroom,<br>transmissions,<br>received transmission,<br>message bodies"] --> SC["simplex-chat pull request:<br>Encoding, StrEncoding,<br>bshow, text sites"]
  TLS["tls upstream<br>pull request"] -.- MQ
  B64["base64-bytestring<br>pull request:<br>encodeInto"] --> MQ
```

- One simplexmq pull request holds the whole change; one simplex-chat pull request follows it; the `tls` pull request is separate (section "TLS records").
- The base64-bytestring pull request into simplex-chat/base64-bytestring precedes both: `base64Url` calls its `U.encodeInto` (section "StrEncoding").
- The parts of the change, named in the tables above:

| Part | Change | Large objects removed per message (estimate from the census) |
|---|---|---|
| builders | fixtures; module Encoding.Builder: `SizedBuilder`, `lazyBytes`, `text`, `byteArray`, `fill`; `lenPrefixed`, `largePrefixed`; `smpEncode`, `strEncode`, `bshow` and `encodeProtocol` return it; every instance writes into the builder, `RLPItem` rewritten; `buildBytes` at the byte sites; `pad`, the padded encryptions, `rcEncryptMsg` and `agentCbEncrypt` take builders; delivery passes the `encodeAgentMsgStr` builder; `padMaxLenBS` in one buffer; the CODE.md rule | send: 5 at 150 B (S07 2, S10 1, S11 1, S17 1); 8 at 12,000 B (with S01 3); NSE: 4 (two command blocks) |
| Headroom | `Headroom`; `cryptoBox` writes the tag into the output; the unit test of the headroom | send: 2 (S12, S18); NSE: 2 (two command blocks) |
| transmissions | `encodeTransmissionForAuth`, `encodeTransmission`, batches (`largePrefixed` of each transmission), `sndQ` and `tPutBlock` on builders | send: 5 (S14 2, S16 3) |
| received transmission | `RawTransmission.authorized :: ~ByteString`, a lazy field: the copy with the session ID (Protocol.hs:1836) is built only when the server reads it (Protocol.hs:2475-2477); `tDecodeClient` reads no `authorized` (Protocol.hs:2489-2495) | NSE: 1; subscription receive: 1 |
| message bodies | `AgentMsgEnvelope` and `ClientMessage` with a body type parameter; `rcEncryptMsg` returns the `EncRatchetMessage` builder (section "Message bodies") | send: 2 (S07 1, S09 1) |

After the change, per sent message: 37 → 23 large objects at 150 B, 44 → 27 at 12,000 B; encoders S01–S18: 22 → 8 (26 → 9); per NSE message: 46 → 39.
Small pinned objects removed per message besides the field encodings: the `toStrict` copy of `msgDHRs`, 2 auth tags (`BA.convert`), with PQ on 2 KEM fields, and per NSE message 2 signatures.

Measured before and after the change:

- The census harness (fork branch `ep/encoders-census`) is merged with the pull request's head, its micro entries are adapted to the changed signatures, and workflow encoders-census.yml runs on the fork.
- The windows "send", "receive", "receive with receipt" and "receive by GET" are compared with run 50212543807: large pinned objects and bytes, small pinned bytes, allocated bytes per message.
- The strict and lazy lengths are compared on the finished change (section "Strict lengths").
- The pull request body states the results.

### Measured

Census of fork runs, GHC 9.14.2, -O2, the same harness before and after (fork branches `ep/encoders-census-before`, master 9a6f7a6d9, run [51478203291](https://github.com/evgeny-simplex/simplexmq/actions/runs/51478203291); `ep/encoders-census-after-strict`, run [51482347499](https://github.com/evgeny-simplex/simplexmq/actions/runs/51482347499); `ep/encoders-census-after-lazy`, run [51478202669](https://github.com/evgeny-simplex/simplexmq/actions/runs/51478202669)).
The harness accepts confirmations and acknowledges messages by the asynchronous agent functions, as master removed the synchronous ones (#2161), so its numbers differ from run 50212543807.

Per message, 150 B, before → after:

| Window | PQ | Large pinned objects | Large pinned bytes | Small pinned bytes | Allocated bytes |
|---|---|---|---|---|---|
| send | off | 37 → 23 | 501,856 → 276,608 | 59,893 → 56,045 | 936,019 → 709,846 |
| send | on | 41 → 27 | 545,560 → 324,760 | 121,395 → 97,498 | 1,075,687 → 833,221 |
| receive (subscription) | off | 27.9 → 23.9 | 308,600 → 243,835 | 87,531 → 85,988 | 1,111,188 → 1,049,795 |
| receive (subscription) | on | 31.9 → 27.9 | 359,031 → 294,266 | 120,172 → 118,701 | 1,229,682 → 1,168,289 |
| receive with receipt | off | 65.2 → 47.2 | 814,988 → 523,890 | 141,607 → 135,502 | 1,969,018 → 1,679,934 |
| receive by GET (NSE) | off | 47 → 40 | 547,768 → 433,456 | 105,129 → 102,216 | 1,517,932 → 1,406,998 |
| receive by GET (NSE) | on | 51 → 44 | 598,136 → 483,824 | 137,688 → 134,811 | 1,636,585 → 1,525,586 |

- At 12,000 B, send without PQ: 44 → 27 large pinned objects.
- Strict and lazy lengths give the same pinned objects at the same simplexmq commit 1ad8accc9 (strict: run [51478202592](https://github.com/evgeny-simplex/simplexmq/actions/runs/51478202592)); the lazy variant allocates more bytes per message (send without PQ 715,832 against 714,563) and reaches a higher `max_live_bytes` at the end of the run (12,763,112 against 10,309,824): the strict length is kept.
- Wall times of different fork runs are not compared: the runs ran on different runners.

Time per message on one machine: box 2 (c6i.2xlarge, 8 vCPUs), GHC 9.14.2, both harnesses built in one session with the optimization of simplexmq.cabal.
Before: branch `ep/encoders-census-before` at 183563a0e (master 9a6f7a6d9); after: `ep/encoders-census-after-strict` at d1eb409e5 (f367f657d, the code of 82e4f3f27).
Each was run 5 times, before and after alternating, with `+RTS -N1 -A2G -I0` and 100 messages per window.
The harness writes the CPU time of the agent process per message (`cpu_ns` of `getRTSStats`); the server and the peer run in other processes.
Values: median (min–max) of 5 runs.

| Window | PQ | Size, B | Wall ms, before | Wall ms, after | CPU ms, before | CPU ms, after |
|---|---|---|---|---|---|---|
| send | off | 150 | 26.4 (26.2–26.7) | 26.0 (25.8–26.3) | 2.56 (2.52–2.59) | 2.36 (2.34–2.50) |
| receive (subscription) | off | 150 | 36.3 (36.2–36.4) | 36.0 (35.7–36.2) | 3.37 (3.30–3.39) | 3.34 (3.32–3.37) |
| receive with receipt | off | 150 | 85.1 (84.9–85.5) | 84.7 (84.3–84.7) | 5.68 (5.66–5.70) | 5.58 (5.48–5.64) |
| send | off | 12,000 | 27.2 (27.1–27.9) | 27.6 (27.4–27.8) | 2.64 (2.58–2.84) | 2.54 (2.50–2.61) |
| receive (subscription) | off | 12,000 | 37.0 (36.7–37.2) | 37.4 (37.2–37.7) | 3.38 (3.33–3.42) | 3.37 (3.29–3.45) |
| receive with receipt | off | 12,000 | 85.0 (84.6–85.4) | 85.3 (84.5–85.6) | 5.82 (5.74–5.84) | 5.64 (5.62–5.72) |
| send | on | 150 | 27.1 (26.8–27.4) | 27.2 (26.9–27.4) | 2.79 (2.77–2.88) | 2.65 (2.63–2.77) |
| receive (subscription) | on | 150 | 36.7 (36.4–37.1) | 36.9 (36.7–37.0) | 3.55 (3.52–3.60) | 3.51 (3.49–3.53) |
| receive with receipt | on | 150 | 85.7 (84.9–85.9) | 85.6 (85.3–85.9) | 6.17 (6.13–6.22) | 6.03 (5.97–6.12) |
| send | on | 12,000 | 27.2 (27.1–27.4) | 27.2 (27.0–27.8) | 3.02 (2.95–3.05) | 2.88 (2.85–2.91) |
| receive (subscription) | on | 12,000 | 36.8 (36.5–37.2) | 37.3 (37.2–37.7) | 3.74 (3.70–3.76) | 3.69 (3.67–3.81) |
| receive with receipt | on | 12,000 | 85.1 (85.0–85.3) | 85.7 (85.3–86.6) | 6.48 (6.39–6.53) | 6.25 (6.18–6.39) |
| receive by GET (NSE) | off | 150 | 29.9 (29.6–30.1) | 29.7 (29.6–29.9) | 4.14 (4.06–4.16) | 4.03 (3.96–4.08) |
| receive by GET (NSE) | off | 12,000 | 30.3 (30.2–30.5) | 30.2 (29.2–30.3) | 4.18 (4.16–4.24) | 4.12 (4.10–4.15) |
| receive by GET (NSE) | on | 150 | 30.1 (30.0–30.2) | 30.0 (29.9–30.1) | 4.37 (4.32–4.39) | 4.33 (4.29–4.42) |
| receive by GET (NSE) | on | 12,000 | 30.3 (30.3–30.5) | 30.3 (30.1–30.5) | 4.47 (4.46–4.49) | 4.44 (4.37–4.53) |

- These runs give the large pinned objects per message of the fork runs above (send without PQ at 150 B: 37 → 23), and allocated bytes within 0.1% of them.
- The fork census of the same after commit, d1eb409e5 (run [51496683006](https://github.com/evgeny-simplex/simplexmq/actions/runs/51496683006)), gives the large pinned objects and bytes of the table above, and allocated bytes within 0.1% of it; f367f657d is the library code of the pull request's head, as later commits change only tests and documents.
- Wall time per message changes by −1.6% to +1.4%, within the spread: the agent's CPU time is 6–15% of it, and the rest is spent waiting for the server and the peer.
- CPU time per message, by medians: send 3.8–7.5% lower; receive with receipt 1.8–3.6% lower, the ranges apart; receive and GET 0.3–2.6% lower, the ranges overlapping except GET at 12,000 B without PQ.
- The micro census of the same builds (5 runs each, 1,000 iterations per entry), at 150 B without PQ: `rcEncryptMsg` 39.6 → 17.4 µs, `cbEncrypt` of the client message 59.0 → 46.6 µs, `sbEncrypt` of the block 66.2 → 49.9 µs; Ratchet JSON with PQ keys 45.7 → 52.7 µs, with the earlier loop of `base64Url` (base64url below).

base64url, a micro benchmark on box 2 (role `base64` of the census harness, -O2, 20 runs of each), two builds run alternately: the pull request's head (ae16ad39, the library files of 7d4eb383) with `base64Url` over `U.encodeInto`, and base64-bytestring 1.2.1.0 with the earlier `base64Url` loop. The pull request's head:

| Input | `base64Url` into the buffer | `U.encode` copied into the buffer: master inside an encoding | `U.encode` alone |
|---|---|---|---|
| 32 B | 131 ns (126–292); 1 small object | 187 ns (184–219); 2 small objects | 106 ns (103–107); 1 small object |
| 1 KB | 1.64 µs (1.63–1.67); 1 small object | 2.55 µs (2.52–2.57); 2 small objects | 1.68 µs (1.68–1.69); 1 small object |
| 16 KB | 21.1 µs (21.0–21.4); 1 large object | 32.6 µs (32.6–32.8); 2 large objects | 22.3 µs (22.3–22.4); 1 large object |

- Against master's path inside an encoding, `base64Url` is faster by 30% at 32 B, 36% at 1 KB and 35% at 16 KB, with one buffer in place of two.
- Against `U.encode` alone, which also writes one buffer, it is slower by 24% (25 ns) at 32 B and faster by 2.5% at 1 KB and 5.4% at 16 KB; it allocates 184 B more per call.
- Where master passed the result of `U.encode` to `decodeLatin1` (`strToJSON`), the change adds 25 ns per call at 32 B and saves 0.04 ns per input byte at 1 KB and 0.07 ns at 16 KB.
- The earlier `base64Url`, a loop of the builder module that looked up each output byte, took 117 ns, 2.24 µs and 31.1 µs at these sizes and allocated 232 B less per call.
- `U.encode` of the pinned commit allocates the same bytes per call as 1.2.1.0 (424, 1,748 and 22,232), and its time is within 1.2% of it: 106 and 106 ns, 1.68 and 1.70 µs, 22.3 and 22.6 µs.

## Out of this plan

Code at 72406cfd.
The second decryption of a fetched message (R03, 1 large object per NSE message).
A `MSG` response to `GET` is an event (Protocol.hs:1871-1873); the SMP client passes it to the request and to `msgQ` (Client.hs:726).
Two threads decrypt it: the caller of `GET` in `getQueueMessage`, for the message meta (Agent/Client.hs:1980), and the agent's subscriber in `processSMP`, for the agent message (Agent.hs:3703).
The SMP client holds no decryption key: `decryptSMPMessage` takes `rcvDhSecret` of the agent's `RcvQueue` (Agent/Client.hs:1989-1993).
One decryption shared by both threads needs a change of the GET flow and its lock (`getMsgLocks`, Agent/Client.hs:1975-1986), a design of its own.

## Alternatives

Large objects of the encoders per sent message (S01–S18), 150 B (12,000 B), with `Headroom`:

| Option | Objects | Cost | Not chosen because |
|---|---|---|---|
| `SizedBuilder`: the length and bytestring's `Builder` as two fields (chosen by the user) | 10 (11) | about 55 lines; bytestring's primitives and bounds checks | |
| `smpEncode` returns `Builder`; bytes by `toLazyByteString` and `BL.toStrict` at every byte site, padding and `Large` included | 45 (51) | none beyond the class change | rule: a materialisation costs 1 large object up to 4,080 B and 4 above (a 4,080 B buffer, a 32,752 B buffer, its trimmed copy, the copy of `BL.toStrict`; section "Builder type"); a crypto output costs 1; a padded value is a materialisation of about 16 KB; per step: S01 at enqueue, the hash input, 1 (4); S01 at delivery, the `AgentMessage` for its length, 1 (4); S07+S08 9 (padded 4, ciphertext 1, `EncRatchetMessage` 4); S09 4; S10 4 (`ClientMessage` for its length); S11+S12 5 (padded 4, XSalsa20 output 1); S13 4; S14 4 (`tForAuth`); S16 8 (the transmission for its `Large` length 4, the batch for its length 4); S17+S18 5 (padded 4, XSalsa20 output 1); more than master's 22 (26) |
| `smpEncode` returns `Builder`; own runners: the padded buffer with the length written after the content, the block with each `Large` length written after its transmission and a transmission that does not fit written again into the next block, hashing over 1 KiB chunks, record fields and `tForAuth` in buffers of their maximum size | 10 (10) | three runners on `runBuilder` (Extra.hs:92-136); batching rewritten as writing until the block is full; each record field and `tForAuth` holds a buffer of its maximum size; a small value off the message path costs a first chunk and a copy | more code than the chosen option for 1 object at 12,000 B; buffers of maximum size hold memory longer than exact ones |
| the length and a `Ptr Word8 -> IO ()` writer (the first version of this plan) | 10 (11) | about 60 lines; own primitives in place of bytestring's | a wrong length in a primitive writes out of the buffer, where bytestring's primitives check the space; the primitives repeat bytestring's |
| the chosen type with a second constructor for one ByteString, which `buildBytes` returns without a copy | 10 (11) | a branch in `<>` and in `builderLength` | saves a copy only where one ByteString is consumed alone, as `strToJSON` of a key; not two fields |
| `smpBuild :: a -> SizedBuilder` beside `smpEncode :: a -> ByteString` | 10 (11) on the converted path | each instance converted by hand | every instance and call site not converted still allocates per field (rejected by the user, 23 Dec) |
| `unsafeCreate` with hand-written `poke` offsets per type | 10 (11) | offsets per type, without composition | most code; an offset error corrupts output |
| a library with a sized strict builder, as bytestring-strict-builder | 10 (11) | a new dependency of the client library | its versions and bounds against GHC 9.14.2 unchecked; the chosen code is about 55 lines |
| several pull requests, each part reviewed alone | as the chosen | conversions between ByteString and builder between the parts, such as 18 for `StrEncoding` | the user reviews the change whole (section "Pull requests") |
| the body of `SEND` as a builder on send | 7 (8) | a type parameter on `Command` and every type that holds a command, in client, server, NTF and XFTP | section "Message bodies" |
| the tag and ciphertext as two chunks to `cPut` | | none in simplexmq | `tls` sends each chunk as a record: a 16-byte record per block |
| AES-GCM ciphertext with headroom | | crypton's AEAD output path, not read | unexamined; reconsidered after the measurement of the change |
