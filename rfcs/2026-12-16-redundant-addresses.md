---
Proposed: 2026-12-16
Protocol: agent-protocol (link data fields); simplex-messaging (owners' consensus; later, PQ extension)
---

# Redundant addresses: several links with one identity

## Problem

A contact address, a channel link or a service address is a record attached to one queue on one SMP router,
and that router is named in the link.
While the router is down, nobody can open the link; when the router loses the queue, the address is lost.

Two needs require the address to exist on several routers:

- Joiners: a join must succeed while any one router of the address answers.
- Channel owners: several owners of a channel order owner-level changes (owners, profile, relays, the role-change term)
  by a distributed consensus protocol run over the channel's link records, each record one acceptor.
  With one record there is no consensus, and the channel's owner-level changes stop while its one router is down.

The address must also keep one identity across its routers, and a text link that combines its links must not let
anyone without the owner's key attach an unrelated address to it.

## Solution

A redundant address is several ordinary single-router links with one identity:

- Each link is a contact-mode queue with link data, created, read, written and deleted as today.
  Each has its own fixed data, so its own link key, link ID, sender ID and encryption key.
- All links of an address have the same root key and entity ID in their fixed data.
  The entity ID is the SHA-256 of the root key, set at creation today
  (simplex-chat Library/Commands.hs:2567-2568, 2847-2849).
- The address's record (profile, owners, relays, and the fields below) is the same plaintext in every link,
  encrypted under each link's own key with a new nonce, so each router holds a different ciphertext.
- Each link is certified for the address: its fixed data is signed by the root key,
  and the certified links are listed, as their fixed data, in every record of the address.
  A joiner uses a link only when it has the root key of the text link's first link (Q4).
- People see one text link: each link is shortened by today's shorten function, and all are joined in one text.
- Rotation is adding a link and removing a link.

The address itself needs no router change.
The channel owners' consensus, designed separately, requires two router changes, stated here as its requirements
on the link records: a conditional write on the hash of the stored ciphertext, and a synced store log.
The extended link data for signatures safe against quantum computers is a later router change, reserved here.

```mermaid
flowchart TB
  A["address: root key R, entity ID E = SHA-256(R)"]
  A --> L1["link 1: fixed data 1 = queue on router 1, R, E; signed by R<br>key 1 = SHA3-256(fixed data 1)"]
  A --> L2["link 2: fixed data 2 = queue on router 2, R, E; signed by R<br>key 2 = SHA3-256(fixed data 2)"]
  A --> L3["link 3: fixed data 3 = queue on router 3, R, E; signed by R<br>key 3 = SHA3-256(fixed data 3)"]
  V["value, signed by R or an owner:<br>profile, owners, relays, links = fixed data 1-3,<br>consensus fields, PQ extension descriptor"]
  L1 --> S1["router 1: link ID 1, sender ID 1,<br>value encrypted under key 1"]
  L2 --> S2["router 2: link ID 2, sender ID 2,<br>value encrypted under key 2"]
  L3 --> S3["router 3: link ID 3, sender ID 3,<br>value encrypted under key 3"]
  V --> S1
  V --> S2
  V --> S3
```

## Facts from the code

Code at simplexmq ab2e289d and simplex-chat 7232f692d; the released app is simplex-chat v7.1.9, with simplexmq 30d3edf0.

- Fixed data: agent version range, root key, connection request and entity ID (Agent/Protocol.hs:1903-1909).
  It is signed by the root key; its SHA3-256 is the link key (Crypto/ShortLink.hs:62-65).
  A reader checks the hash and the signature (Crypto/ShortLink.hs:110-111).
- The link ID and the encryption key are derived from the link key (Crypto/ShortLink.hs:48-51).
  The sender ID is the first 24 bytes of the SHA3-384 of a random nonce (Agent.hs:1122-1124).
  So a link ID is known only to whoever has the fixed data, after the owner has made it.
- User data: `direct`, owners, relays, application data, address ratchet keys (Agent/Protocol.hs:1944-1953, 2081-2088).
  It is signed by the root key or by an owner whose authorization chain starts at the root key of the fixed data
  it is read with (Crypto/ShortLink.hs:112-116; Agent/Protocol.hs:2012-2026).
- Sizes: the fixed data is padded to 2,008 bytes and the user data to 13,784 bytes before encryption
  (Crypto/ShortLink.hs:42-46). Both are sent in one 16,384-byte block (Transport.hs:156-157), in `LSET` and `LNK`
  (Protocol.hs:603, 754). A proxied response is padded to 16,226 bytes (Protocol.hs:334-335).
  The router stores one pair of encrypted fixed and user data per queue (Protocol.hs:671; QueueStore/STM.hs:167-187).
- `LSET` overwrites the user data and refuses another fixed data or link ID
  (Server.hs:1671-1675; QueueStore/STM.hs:167-187; QueueStore/Postgres.hs:206-221).
  Recipient commands are verified with any of the queue's recipient keys (Server.hs:1282); `RKEY` replaces that list
  (Server.hs:1670; QueueStore/STM.hs:199-205).
- Released parsers skip bytes after the entity ID in the fixed data and after the ratchet keys in the user data
  (30d3edf0 Agent/Protocol.hs:2036-2037, 2087-2089); the parsers from simplex-chat v6.5.0 skip them as well
  (simplexmq ba6af65c Agent/Protocol.hs:1842, 1895).
- Released apps read only `h`, `p` and `c` from the query of a short link (30d3edf0 Agent/Protocol.hs:1780-1788),
  accept the record only from the router of the fixed data's first queue with its sender ID (30d3edf0 Agent.hs:1361),
  and send a request to that queue (30d3edf0 Agent.hs:1608).
- Shorten replaces a preset router by its first host alone, without port and key hash
  (Agent/Protocol.hs:1832-1850); restore replaces such a host by the preset router with that first host
  (Agent/Protocol.hs:1852-1864). The app shortens each created link and restores each link before reading it
  (simplex-chat Library/Internal.hs:1727-1733, 1788-1792).
- Readers of a channel link check that the entity ID equals the channel's identity in its profile
  (simplex-chat Library/Commands.hs:2038-2040, 2405-2411).

## Design

Syntax uses ABNF with the case-sensitive strings extension, as the agent protocol does.

### Links

Each link of an address is a contact-mode queue with link data on its own router.

- The owner's app prepares each link without network: its queue keys and nonce, its fixed data, its link key
  (Agent.hs:1117-1128). The root key and the entity ID are parameters today (Agent.hs:1069-1076).
- A link is created by `NEW` with link data, as today.
- The owner's app subscribes to the queue of each link of a contact address; a request received on any of them is
  a request to the address.
- The links of a channel are records only: joiners connect through relays, and owners read and write the records
  (simplex-chat Library/Internal.hs:1712, 1756-1763; Library/Commands.hs:2428-2429).
  Their queues are created without subscription, as the owners' consensus requires.
- Each owner uses its own recipient key for each link, so that routers do not relate the links by a common key.

### Fixed data

A reserved field is appended to the fixed data, after the entity ID; released parsers skip it:

```abnf
fixedData = agentVersionRange rootKey linkConnReq linkEntityId pqRootCommit
pqRootCommit = %s"0" / (%s"1" length 32*32 OCTET) ; SHA3-256 of the root's PQ public key, reserved
```

- The address's root key and entity ID are in the fixed data of every link.
  The record's owners are checked against the root key of the fixed data it is read with, by released apps too
  (Agent/Protocol.hs:2012-2026), so links with different root keys cannot share one record.
- The fixed data of every link is signed by the root key, as today.
  So a link is added only by a holder of the root private key (Open questions, Q3).
- A link added to an address created before entity IDs is given the SHA-256 of the root key as its entity ID.
  The entity ID is always written in new links, so the reserved field never follows an absent entity ID.
- `pqRootCommit` is `0` in this version (section PQ extension).

Size: about 280 bytes for a contact address and 340 bytes for a channel, 345 and 405 with the signature
(estimated from the encodings: Agent/Protocol.hs:1248-1265, 1552-1561, 2028-2031; Protocol.hs:1333-1335).

### Record

Two fields are appended to the user data, after the ratchet keys; released parsers skip them:

```abnf
userContactData = direct ownersList relaysList userLinkData ratchetKeys links pqExtension
links = length 1*linkFixedData ; the address's certified links, current ones, in order
linkFixedData = largeString ; the fixed data of a link, without its signature
pqExtension = %s"0" / (%s"1" pqExtensionRef) ; reserved, see PQ extension
```

- Every link of the address is listed in the record of every link, its own included.
- With Q4's second option, a link is listed as its binary short link (server and key) instead of its fixed data.
- The fields of the owners' consensus are appended after these fields.
- The value is the same in every record, except the address ratchet keys of a contact address:
  each link's connection has its own keys, as each is its own agent connection.
- The record is signed by the root key or by an owner, as today.
- Size: each listed link is 280-340 bytes as fixed data, about 55 bytes as a short link.
  For a channel with 3 links, 6 owners and 3 relays, the fields beside the profile are about 3.1 KB:
  - links: about 1 KB (about 0.17 KB with Q4's second option);
  - owners: 6 × 124 bytes;
  - relays: about 0.45 KB;
  - consensus fields: about 0.85 KB.
  With the record's signature and its other fields, about 400 bytes remain of the 3,544 left beside a profile of
  10,240 bytes, the size above which the profile is compressed (simplex-chat Library/Internal.hs:1765-1773).
- Limits: an address has at most 4 links. The owner's app refuses a change (a link, an owner, a relay or the profile)
  whose user data exceed 13,784 bytes, and states what to remove; the encryption refuses such data
  (Crypto.hs:1110-1113, 1333-1334; Crypto/ShortLink.hs:96-100).

### Certification

A link is certified for an address when both hold:

- its fixed data has the address's root key and entity ID and is signed by the root key (immutable, in the link);
- its fixed data is listed in a record of the address, signed by the root key or by an owner (mutable,
  in every record).

The listing is written by any owner, in the owners' consensus where a channel has several owners.
The signature of the fixed data is made by the holder of the root key when the link is prepared.

A record in which a link's fixed data is listed is a certificate of that link, checked with one read:

- the SHA3-256 of the listed fixed data is the link's key, so the listed root key and entity ID are those of that link;
- the record's own signature is verified with the root key, or with the key of an owner chained to it;
- when the link itself is read, its fixed data's signature is verified with its root key, as today.

The address of a text link is that of its first link (Q4). A joiner uses a link only when it has the first link's
root key and entity ID, known from the first link's fixed data, read directly or found listed, by its hash,
in the record read. A link of another address has another root key; a copy of this address's root key in another
fixed data has no valid signature by it (Crypto/ShortLink.hs:111).

### Removed links and lost keys

- A removed link is no longer listed, and it is absent from its own record before its queue is deleted.
  Readers then read the next link. A text link in which it is not first keeps working; a text link in which it is
  first is rejected once it can neither be read nor found listed (Q4).
  A holder follows a rotation while one of the links it holds exists.
- A lost root key: no link can be certified any more. Owners still write the records, and links can be removed but not
  added, so the address ends when its last router is lost; a new address has a new identity (Q3).
- A compromised root key: see the threat model.
- A lost or removed owner key: the owner is removed from the owners in the value, and, with Q2, its recipient keys from
  the queues in the same write. No certification is affected: links are certified by the root key and listed by any
  owner, and in the next write they are listed again under a current owner's signature.

### Text link

The links of an address are written as one text link, the first link whole and each other in the `s` parameter:

```abnf
shortLink = shortLinkScheme "/" linkType "#" [linkId "/"] linkKey ["?" linkParam *("&" linkParam)]
linkParam = hostParam / portParam / keyHashParam / otherLinksParam ; otherLinksParam only in contact links
otherLinksParam = %s"s=" otherLink *("," otherLink)
otherLink = otherHost "/" linkKey
otherHost = bareName / presetHost
bareName = 1*(ALPHA / DIGIT / "-") ; a host under the first host's parent domain, without dots
presetHost = <full first host of a preset router>
```

Example, with the first host's operator: `https://smp8.simplex.im/a#‹key1›?s=smp9/‹key2›`;
with another operator: `https://smp8.simplex.im/a#‹key1›?s=smp3.simplexonflux.com/‹key2›`.

- Each link is shortened by today's shorten function; a link in `s` is then written as its host and its key,
  the host as a bare name when it is under the first host's parent domain.
- At restore, a bare name is expanded with the first host's parent domain, and each link is restored by today's
  restore function.
- Only preset routers are written in `s`; a link on another router can be only the first, with `h`, `p` and `c`.
  An entry unknown to the app is skipped.
- All links are of the first link's type.
- `/` and `,` are written unescaped (QueryString.hs:22-30).
- Length: 69 characters for one link, 120 for two, 170 for three, 138 for two with another operator's host.
- `s` exists only in the text form. Binary forms (relay lists, chat messages) are single links;
  in records, links are listed as their fixed data.

### Router changes for the owners' consensus

The address itself needs none of these. They are the requirements of the channel owners' consensus, designed
separately, on the link records; Q1 and Q2 are its questions.

Owners write records by `LSET` with the hash of the encrypted user data they last read or wrote on that queue.
In the new SMP version:

```abnf
setShortLink = %s"LSET " linkId encFixedData encUserData expectedHash recipientKeys
expectedHash = %s"0" / (%s"1" length 32*32 OCTET) ; SHA3-256 of the stored encrypted user data; "0": unconditional
recipientKeys = %s"0" / (%s"1" recipientKeysList) ; depends on Q2
```

- With `expectedHash`, the router compares the SHA3-256 of its stored encrypted user data with it.
  On a match it stores the new user data and responds `OK`; otherwise it stores nothing and responds `ERR CONFLICT`,
  a new error distinct from `AUTH`.
- The comparison and the store are one atomic step per queue:
  in the STM store in the queue record's transaction (QueueStore/STM.hs:167-187),
  in the PostgreSQL store in the update's transaction (QueueStore/Postgres.hs:206-221).
- Each router hashes its own ciphertext, so the hashes of an address's records are unrelated.
- The router responds `OK` to a link write only after the record is synced to its store log on disk.
- Depends on Q2: the optional list of recipient keys replaces the queue's keys in the same atomic step,
  and `RKEY` is refused on a queue with link data.
- The router refuses a write that changes the fixed data or the link ID, as today,
  and a write not signed by one of the queue's recipient keys, as today.
- A new SMP version; the owners write records directly, not through a proxy, as `LSET` today.

## Algorithms

### Create

1. Generate the root key pair; the entity ID is the SHA-256 of the root public key.
2. Choose the routers: the first by the existing rule, the others among the user's preset storage routers,
   another operator's first; 2 links for a contact address, 3 for a channel.
3. Prepare each link: its queue keys and nonce, its fixed data with the root key and entity ID, signed by the root key,
   its link key.
4. Make the value, with every prepared link listed.
5. `NEW` on each router, with that link's fixed data and the value encrypted under that link's key.
6. When a `NEW` fails, the value without that link is written to the created links.
   A `NEW` repeated after a lost response is refused as a duplicate (Server.hs:1734-1736), so the link is prepared
   again with new keys.
7. Shorten each link and join them into the text link.

### Certify a link (add)

1. The holder of the root key prepares the new link: its own queue, the address's root key and entity ID, signed by
   the root key.
2. `NEW` on its router with the value that lists the new link. With several owners, `NEW` carries the current value,
   as the consensus requires, and the new link is not shared before step 3.
3. The value with the new link listed is written to every current link, by conditional writes;
   with several owners, through the consensus, one link per write, the new link included.
4. The new text link is shared: in the profile, in contacts' profile updates, in the channel profile, and in
   name records by the owner.

### Remove a link

1. The value without the link is written to every current link and to the removed one, by conditional writes;
   with several owners, through the consensus, one link per write.
2. The removed link's queue is deleted; the deletion is retried until the router responds that the queue is gone.
3. The new text link is shared, as after an addition.

```mermaid
sequenceDiagram
  participant O as Owner's app
  participant N as New router
  participant C as Current routers
  O->>O: prepare link 3, sign its fixed data with the root key
  O->>N: NEW with the value listing links 1-3
  O->>C: conditional LSET, value listing links 1-3
  O->>O: share the text link with links 1-3
  O->>C: conditional LSET, value listing links 2-3
  O->>C: DEL of link 1's queue, retried until it is gone
```

### Read (join)

A joiner holds a text link of links 1..n.

As recommended in Q4:

1. Restore each link.
2. Read the links in order, through a proxy as today, until one link answers with a record that passes today's checks:
   link r. A link absent from its own record's list was removed: the next link is read.
3. The address is that of the first link: its root key and entity ID are taken from the first link's fixed data,
   read directly (also when that link was removed), or found in the record of link r as listed fixed data whose
   SHA3-256 is the first link's key. When neither, the text link is rejected.
4. Link r must have that root key and entity ID; otherwise the text link is rejected.
5. For each other link of the text link, the record of link r is searched for listed fixed data whose SHA3-256 is
   that link's key:
   - found, with that root key and entity ID: certified, without a read;
   - found, with another root key or entity ID: the text link is rejected;
   - not found: the link is read; when it answers with another root key or entity ID, the text link is rejected;
     when it answers with the same ones, or does not answer, it is dropped.
6. The request is sent to the queue of link r, as today.
7. The app keeps, as the address, the links listed in the record of link r, not the text link.
   It recognizes the address by the first link's key before a read, and by the entity ID after.

What it misses: a text link whose first link can neither be read nor be found listed in the record read is rejected.
This happens after the owner removed that link, or when the record read is older than that link (Q4).

Cost: see Costs. A dropped link with the same root key was added after the record of link r was written, or was
removed; an added link is learned from a later record. So a joiner uses only links listed in the record it read.

```mermaid
flowchart TD
  R["read links in order until one answers: link r"] --> A{"first link's fixed data:<br>read, or listed in r's record by its hash?"}
  A -- "neither" --> X["reject the text link"]
  A -- "known: root key R, entity ID E" --> M{"link r has R and E?"}
  M -- "no" --> X
  M -- "yes" --> E{"each other link: listed in r's record?"}
  E -- "listed with R and E" --> OK["certified, no read"]
  E -- "listed with another root key" --> X
  E -- "not listed" --> RD["read it"]
  RD -- "answers with another root key" --> X
  RD -- "answers with R, or no answer" --> D["dropped"]
  OK --> J["join through link r; keep the links listed in its record"]
  D --> J
```

### Follow (holders of older links)

Channel subscribers when they open the channel, relays every 15 minutes, and apps that refresh a stored link read
any link they hold, by the rules of Read, and keep the links listed in the newest record they read.
A holder follows a rotation while one of its links exists.

### Write

Each owner write is a conditional `LSET` to every current link, with the hash of that record's ciphertext
that the owner last read or wrote. On `CONFLICT` the owner reads that record again.
The rounds, the ballots, and when a write is complete are defined by the owners' consensus.

## Released apps

- A text link is parsed as its first link; `s` is ignored.
- The first link's record is read; the new fields are skipped; its owners are valid, as the root key is the same.
- Requests go to the first link's queue.
- A link they share is re-encoded without `s` (simplex-chat v7.1.9 Markdown.hs:561), so they pass on the first link.
- Their stored link is replaced from a channel profile with a new text link, and only its first link is kept
  (simplex-chat v7.1.9 Library/Subscriber.hs:3858-3867).
- When the first link of their text link is removed, the address is lost for them with that text link.
- Apps before v6.5.0 already cannot read fixed data with an entity ID: bytes after the queue list are refused by their
  parser (simplexmq 9346b85c Agent/Protocol.hs:1731-1733; Encoding.hs:44).

## PQ extension

Signatures of the fixed data and of records are Ed25519.
This version reserves fields for a signature safe against quantum computers, such as ML-DSA (FIPS 204);
no client of this version produces or requires it, and a later version can implement it separately.

### Fields of this version

- `pqRootCommit` in the fixed data of new links: the SHA3-256 of the root's PQ public key; `0` in this version.
- `pqExtension` in the record:

  ```abnf
  pqExtensionRef = pqAlgorithm partCount extensionHash
  pqAlgorithm = %s"D2" / %s"D3" ; ML-DSA-44 / ML-DSA-65
  partCount = 1*1 OCTET ; 1-4
  extensionHash = length 32*32 OCTET ; SHA3-256 of the extension's plaintext
  ```

- Clients of this version parse both fields and keep them.
  They do not fetch the extension, and they do not write the records of an address whose fixed data has
  `pqRootCommit`, as the extension is required in those records.

### The extension

```abnf
extension = rootPQKey ownerPQEntries recordPQSignature
rootPQKey = largeString ; the root's PQ public key; its SHA3-256 is pqRootCommit
ownerPQEntries = length *ownerPQEntry
ownerPQEntry = ownerId ownerPQKey authPQSig
ownerId = shortString ; as in ownerAuth
ownerPQKey = largeString ; the owner's PQ public key
authPQSig = largeString ; PQ signature of (ownerId || ownerPQKey || ownerKey) by the root's or an earlier owner's PQ key
recordPQSignature = signerId largeString ; PQ signature of the record plaintext without its pqExtension field
signerId = shortString ; an ownerId, empty for the root
```

Sizes, from FIPS 204: ML-DSA-44 public key 1,312 bytes, signature 2,420; ML-DSA-65 public key 1,952, signature 3,309.

| Address | ML-DSA-44 | ML-DSA-65 |
|---|---|---|
| contact address, records signed by the root | 3.7 KB, 1 part | 5.3 KB, 1 part |
| channel with 6 owners | 26.1 KB, 2 parts | 36.8 KB, 3 parts |

### Extended link data

The extension does not fit in today's link data: the user data are 13,784 bytes before encryption, and `LSET` and
`LNK` carry the fixed and user data in one 16,384-byte block each way (Crypto/ShortLink.hs:42-46; Transport.hs:156-157;
Protocol.hs:603, 754); the router stores one such pair per queue (Protocol.hs:671).
So a later SMP version stores the extension with the link as numbered parts:

```abnf
setLinkPart = %s"LSETX " partNo encPart expectedHash ; recipient command
getLinkPart = %s"LGETX " partNo ; link client command, through a proxy as LGET
linkPartResponse = %s"LNKX " partNo encPart
partNo = 1*1 OCTET ; 0-3
encPart = largeString ; encrypted padded(part, 13784), as the user data, with a new nonce
```

- The router stores up to 4 parts per link, deletes them with the link data, and accepts `LSETX` only when the
  SHA3-256 of the stored encrypted user data is `expectedHash`, the same check as the conditional write.
- Parts are written after the record in which they are named, so a writer that lost the conditional write cannot
  overwrite them.
- When the SHA3-256 of the parts read is not `extensionHash`, the reader reads again; until then, the extension is
  pending.
- Each part is one more read, through a proxy.

### What a later version switches on

- A commitment to the root's PQ key is written in the fixed data of new addresses and new links.
- Owners have PQ keys, and the extension is written with every record.
- Readers verify the extension, and require it when a commitment to a PQ root key is in the fixed data read or in any
  fixed data listed in the record.
- An existing address gains PQ protection by rotation: links with a commitment to a PQ root key are added, and the
  others are removed.
- The new primitive and its domain strings are added to protocol/crypto-registry.md.

## Threat model

**Compromised SMP router of one link**

can:
- delete the record, withhold it from some readers, or serve an older copy of it;
- refuse or ignore writes;
- see the IP address and timing of owners' writes, which are not proxied.

cannot:
- read the fixed data or the record, or change them undetected;
- relate the address's links by link IDs, sender IDs, keys or ciphertexts, which all differ;
- see the root key or the entity ID, which are inside encrypted fixed data;
- add a link to the address.

Several colluding routers can relate the links by the IP address and timing of owners' writes,
and by a recipient key that an owner reuses on two links.

**A stranger who has a link of the address**

can:
- read every record of the address, as anyone with the link can today;
- make its own address and write a text link that combines it with links of this address.

cannot:
- have its link certified: it has neither the root key to sign fixed data nor an owner key to sign records;
- make a joiner use its link with a text link whose first link is of this address, also when that first link does not
  answer: the joiner uses only links with the first link's root key, taken from that link or from its fixed data
  listed, by its hash, in the record read; the stranger's link has another root key, or a copy of this one without
  a valid signature (Q4);
- take a link ID before the owner creates it, as the ID is derived from fixed data that the owner makes.

A text link whose first link is the stranger's is the stranger's address: links of this address in it are rejected
when they answer and dropped when they do not, and the joiner recognizes the address by the stranger's link and
entity ID, not by this address's.

**A removed owner**

can:
- read the records, as any holder of a link;
- with Q2 not adopted, overwrite records until each router has its recipient key removed.

cannot:
- add a certified link without the root key;
- with Q2, write a record after the write that removed it, on a router that stored that write.

**The holder of the root key, removed or compromised**

can:
- certify new links and sign their records, so joiners whose text link starts with such a link follow it (Q3).

cannot:
- write records on the address's routers once its recipient keys are removed (Q2);
- have its links used by joiners that read a link of the address first, as they are not listed in the owners' value.

**Quantum computers**

- Bound by hash: each fixed data to its link key; through listed fixed data, every link of a text link to the first
  link's root key and entity ID (with Q4's second option, every root key to the entity ID in the text link).
- Bound by an Ed25519 signature: who made a fixed data, who wrote a record, and so the list of current links,
  the owners, the profile and the relays, as today. From a later version, they are also bound by ML-DSA through
  the PQ extension.

## Costs

- Text link: about 50 characters per extra link of the first host's operator, about 70 with another operator's host;
  with Q4's second option, about 25 more for the entity ID.
- Record: 280-340 bytes per listed link (about 55 with Q4's second option).
- Joiners: one read for a current text link of a contact address, as today, and one for each link of the text link
  that the record read does not list. A joiner of a channel with several owners reads 2 records, and a third when
  they differ, as the consensus readers do.
- Owners: one queue per link, and each record write sent once per link.
  The subscriber count of a channel is written at every join, removal and leave
  (simplex-chat Library/Internal.hs:1630-1639), so with 3 links the owner's writes and the routers' storage for them
  are tripled.
- Routers, for the owners' consensus: one hash comparison per conditional write, and one sync of the store log per
  link write, so for a channel one per subscriber join, removal and leave on each of its links.

## Open questions

Q1 and Q2 are questions of the owners' consensus; Q3 is shared with it.

- Q1. May the design assume that routers keep every write they acknowledged, the store log on and no restore to an
  older state? The consensus needs it; a router that forgets is an acceptor that forgets.
- Q2. Do owners' recipient keys change in the same conditional write, with `RKEY` refused on a queue with link data?
- Q3. Who holds the root key: the creator alone, every owner, or nobody once a second owner is added?
- Q4. How does a joiner check that all links of a text link belong to one address?
  - Recommended: against the first link. Every link used must have the root key and entity ID of the first link's
    fixed data, read directly or listed in the record read, where its SHA3-256 must be the first link's key.
    No longer link and no extra read; every record lists the links' fixed data, 280-340 bytes each.
    Missed: a text link whose first link can neither be read nor be found listed is rejected. This happens after the
    owner removed its first link, so updated apps then lose that text link, as released apps do, and when the record
    read is older than the first link.
  - The entity ID in the text link: every link used must have a root key whose SHA-256 is that entity ID.
    About 25 more characters with 16 bytes (145 for two links, 195 for three), or 46 with 32 bytes.
    Each link is checked alone, so old text links work while any of their links answers, and the list in the record
    is each link's server and key, about 55 bytes per link.
  - As the first, and a removed link stays listed as retired until the owner drops it.
    No longer link; old text links work while any of their links answers.
    Each retired link takes 280-340 bytes in every record: for a channel with 3 links, 6 owners and 3 relays, about
    400 bytes remain beside a profile of 10,240 bytes, so one retired link at most.
- Q5. Does an operator's block of one link stop joins through the other links?
  Recommended: a joiner that receives `BLOCKED` stops and shows it.
- Q6. When a link is removed, is its queue deleted at once (recommended), or kept for 30 days?
- Q7. Which ML-DSA parameter set does the PQ extension use?
- Relay addresses stay single links: relay links are listed in a channel record in binary form, and released apps
  read that list element by element (Agent/Protocol.hs:1791-1809, 2081-2088).
