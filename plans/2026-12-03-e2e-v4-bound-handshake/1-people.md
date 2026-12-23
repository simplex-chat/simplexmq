# Verified handshake: end-to-end encryption version 4, the messaging library

Part 1 of the plan, for people. Decisions: [2-decisions.md](2-decisions.md). Open questions: [questions.md](questions.md).

This plan is the messaging library part (simplexmq) of the verified handshake. The apps part (simplex-chat) has its own plan, the apps plan: the security code, the publication of addresses at each start of the app, and the option in Developer tools. Both parts are built and tested as one change (D9).

How the change is released to users:

```mermaid
flowchart LR
  E["Earlier releases<br/>version 3"] --> F["First release<br/>everything built and tested<br/>version 4 off; on with the option<br/>in Developer tools, for testing"]
  F --> V["Release in which version 4 is turned on (Q1)<br/>one line changed:<br/>new connections at version 4"]
  V --> R["Release in which the refusal is turned on (Q2)<br/>one line changed:<br/>version 3 refused for new connections"]
```

Words used in this plan:
- Agent: the messaging library inside each app. It sets up connections and encrypts messages.
- Main app: the iOS, Android and desktop apps, the terminal app and bots; not the iOS notification and share extensions.
- Queue: a mailbox on a server through which the messages of a connection are delivered. Each queue has its own per-queue keys.
- Ratchet: the end-to-end encryption of one connection, the double ratchet. Its keys are changed as messages are exchanged; each change is a ratchet step. Its root key is the key from which the keys of its messages are derived.
- Setup: the exchange in which two agents create the first keys of a connection, or new keys for a working connection.
- Offer and reply: the two halves of a setup. The offer is a one-time link, an invitation, or the keys of an address. The reply is the other agent's answer, with its own keys and the version it chooses.
- Renegotiation: a setup for a working connection, started with "Fix connection" or in Chat console. Each agent sends a ratchet key message, a message with its new keys.
- Version 3: today's end-to-end encryption. Version 4: the verified handshake.
- Version range and maximum: the versions that an agent supports, and the highest of them. Each message has its sender's maximum in its header. A ratchet's current version is the version in its headers; it is raised when the other agent sends a higher maximum.
- X448 keys and DH outputs: the elliptic-curve keys of a setup and of each ratchet step, and the secrets computed from them.
- KEM key and KEM secret: the post-quantum key (sntrup761) of an agent, and the secret that the other agent creates for it, sent as a ciphertext. Each message is sent with KEM on or off, a setting by which post-quantum keys are used in the ratchet steps of a connection; it is stated in detail in the groups plan.
- Key set: the keys published with an address, with a version range, so that the person who connects encrypts the request from its first message. In the apps plan, it is called the bundle.
- Short link, link data and full link: a short link is the link to link data that a server stores, signed by the owner. Its fixed link data is never changed: it contains the connection request. A full link contains the connection request in the link itself.
- Transcript: the record of a setup: versions, public keys, queues and post-quantum keys. In version 4, the keys of a connection, and its security code, are derived from it.
- Current code: the security code the apps show today. Transcript code: the security code of a version-4 connection, computed from its transcript.
- Developer tools: the settings screen "Developer tools" of the Android and desktop apps; in the iOS app, the screen "Developer", opened from the app version row of the settings.
- Version 4 on: the agent offers and chooses version 4. It is off in the first release, unless it is turned on with the option in Developer tools. In the release in which version 4 is turned on, it is on in every app.
- The refusal: the refusal of version 3 for new connections, built in the first release and turned on in a later release.
- First release: the release that contains all of this change; earlier release: a release before it. Return: the installation of an earlier release in place of a later one.

The related changes of the post-quantum program: post-quantum contact addresses, with key sets for every user address (the addresses plan); post-quantum groups (the groups plan).

## 1. Problem

People compare security codes to check that both apps set up the same encryption. In version 4, the keys of each connection are derived from the whole setup that both apps exchanged: its versions, its public keys, its queues and its post-quantum keys. People with different releases keep connecting to each other, and keep their connections across updates and returns.

## 2. User stories

| | Who, when | Outcome |
|---|---|---|
| U1 | Two users whose apps have version 4 on, when they connect by a link, an address or a group, with an offer made with version 4 on, or renegotiate | The keys of the connection are derived from the whole setup that both apps exchanged; a setup that differs between the two apps is not completed |
| U2 | Until the refusal is turned on, a user and a contact whose app has version 4 off or is of an earlier release, when they connect or renegotiate | They connect as today, at version 3 |
| U3 | A user whose app had version 4 on and then has it off: the option turned off, or a return from the release in which version 4 is turned on to the first release | The user keeps every connection, those made with version 4 on included |
| U4 | A user with connections made at version 3 | The user keeps these connections at version 3, and verified contacts stay verified (D5) |
| U5 | A user who renegotiates encryption with a contact or member, both apps with version 4 on: with "Upgrade security code" on the security code screen (apps plan Q1, recommended b), with "Fix connection" after decryption errors, or in Chat console | The new encryption is version 4 |
| U6 | A user who compares security codes | The code of a version-4 connection is computed from its whole setup |
| U7 | A user whose app has the refusal on (Q2), when connecting by a link or an address that the user offered with the refusal on, or that the other app offered | Every new connection is version 4 |
| U8 | A user who updates to the first release or later, and then returns to an earlier release | The user keeps every connection whose encryption was created at version 3 |
| U9 | A user who prepares a connection, such as a contact from a link or a member's offer to connect, and joins it after an update, after a change of the option, or after a return to the first release or later | The connection is set up at the version fixed when it was prepared |
| U10 | A tester who turns version 4 on in Developer tools in the first release | New connections and renegotiations with other apps with version 4 on are made at version 4, with the new security code; when the option is turned off, every connection is kept (U3) |

## 3. Product surface

The screens are kept as they are, with one new option in Developer tools. The rest of the change is in the agent.

| Where | What users get |
|---|---|
| Developer tools, in the first release | Version 4 is turned on with an option, for testing (U10). Its text and place are asked in the apps plan (Q5) |
| Connecting by a one-time link, an address or a group link | For an offer made with version 4 on, between apps with version 4 on, the connection is set up at version 4 (U1) |
| "Fix connection" in contact and member info and on decryption-error items, shown while renegotiation is allowed after decryption errors; `/sync` in Chat console of Developer tools | Between apps with version 4 on, the new encryption is version 4 (U5). Working version-3 connections are also moved to version 4 with "Upgrade security code" on the security code screen, shown when both apps have version 4 on (apps plan Q1, recommended b) |
| A setup or a renegotiation that the agent refuses; a message whose ratchet step the agent refuses | Shown as decided in Q4; recommended: as today for refused connections and for messages that cannot be decrypted |
| Security code | As today; the code of a version-4 connection is shown as stated in the apps plan (U6) |
| Turning version 4 off: the option turned off, or a return from the release in which it is turned on to the first release | The user keeps every connection (U3) |
| Returning to an earlier release | The user keeps every connection whose encryption was created at version 3 (U8); renegotiation is needed for a version-4 connection (Q1) |
| Joining a prepared connection after an update, a change of the option, or a return to the first release or later | The connection is set up at the version fixed when it was prepared (U9) |
| Addresses with key sets: user addresses made or changed with the option `pq_ratchet` or with `/_rotate_address_keys`, and the address of the store service. Key sets are given to user and business addresses by post-quantum contact addresses, and to the group links of groups without chat relays by post-quantum groups. The links of groups with chat relays, and the links and addresses of chat relays, are kept without key sets (groups plan D15; addresses plan R14) | Published again, with the same link and profile, at a start of the main app and when the option is changed, when the version range of their newest key set differs from the range that the agent offers, or when that key set has no record of publication (R15) |
| Protocol documents of simplexmq: protocol/pqdr.md, protocol/agent-protocol.md | Version 4 is described: the derivation over the transcript and in each step (R1 to R3), the version check (R4), the check of DH outputs (R7), the maximum in ratchet key messages (R14) and the refusal (R13) |
| The cryptographic primitive registry of simplexmq: protocol/crypto-registry.md | The domain-separation strings and the transcript hash of version 4 are listed, and X448 and the ratchet's authenticated encryption, AES-256-GCM with 16-byte IVs, are listed for version 4 (D7) |

## 4. Flows

### Releases (U2, U3, U7, U8, U10)

```mermaid
flowchart LR
  S0["Earlier release<br/>version 3"] --> S1["First release<br/>version-4 derivation and the refusal built<br/>version 4 off, on with the option<br/>all-zero DH outputs refused"]
  S1 --> S2["Release in which version 4 is turned on (Q1)<br/>version 4 offered and chosen"]
  S2 --> S3["Release in which the refusal is turned on (Q2)<br/>version 3 refused for new connections"]
  S1 -.->|"option turned on and off:<br/>every connection kept (R10)"| S1
  S2 -.->|"user returns: every connection kept (R10);<br/>across the changes made for post-quantum groups<br/>in how post-quantum keys are proposed and answered,<br/>as stated in the groups plan"| S1
  S1 -.->|"user returns: version-3 connections kept (R17)"| S0
```

![Version of a new ratchet by what the two apps have on](images/1-01-compatibility.svg)

### A setup on paths 1 to 3 (U1, U2, U9)

```mermaid
sequenceDiagram
  participant O as Offering agent
  participant R as Replying agent
  Note over O: offer's keys created, its range kept with them (R5)
  O->>R: Offer: version range, two X448 keys, KEM key if any
  Note over R: reply's keys created, at preparation for a prepared connection:<br/>the highest common version and R's maximum kept with them (R5)
  R->>O: Reply: chosen version, two X448 keys, KEM ciphertext and key if any,<br/>with a message under the new keys, its header with R's maximum (R5)
  Note over O: reply version within the kept range (R5)<br/>keys derived over the same transcript (R1)<br/>chosen version checked (R4)
  alt same transcript, version accepted
    O->>R: Confirmation with the offering agent's information; the setup is completed
  else the message cannot be decrypted, or its version is below both maxima
    Note over O: setup refused, error reported to the app (Q4)
  end
```

The four ways in which a setup is made, the paths:

| Path | Offering agent | Offer in | Replying agent | Reply in |
|---|---|---|---|---|
| 1. One-time link | the creator of the link | the link, or its short link data | the joining app | the confirmation, its first message |
| 2. Address request without a key set | the requester | the requester's invitation, sent to the address | the address owner, on accept | the confirmation |
| 3. Address request with a key set | the address owner | the connection request in the address's fixed link data, with a key set and its range from the user data of the link data or from the full link (R15) | the requester | the contact request |
| 4. Renegotiation | both agents | each ratchet key message, with the agent's maximum (R14) | both agents | each ratchet key message |

On paths 1 to 3, the reply includes the first message under the new keys. On path 4, the first messages under the new keys are sent after the ratchet key messages, in the order shown in section 6.

### A ratchet over time (U3, U4, U5)

```mermaid
stateDiagram-v2
  [*] --> V3: created at version 3
  [*] --> V4: created at version 4
  V3 --> V3: version 4 in a header of the other agent, current version raised, version-3 derivation kept (R8)
  V4 --> V4: each step bound to its DH keys, KEM key and ciphertext (R3)
  V3 --> [*]: replaced in a renegotiation
  V4 --> [*]: replaced in a renegotiation
```

## 5. Principles and rules

Threat model of this change (D8): the parties against which the properties of version 4 hold.

| Party | What it can do | Property of this change |
|---|---|---|
| An attacker on the channel where a link is shared, or that reads its short link data | Substitute or modify the link, or offer another form of it | With codes compared, a version-4 setup is verified as a whole: keys, versions, post-quantum keys and the queues of the offer (R1; apps plan). A lowered version is refused also when codes are not compared (R4). When an offer is answered in a form other than the one created, or with other queues, different keys are derived on the two sides (R1). |
| An attacker with the per-queue keys of a connection's queues | Read and modify the messages of those queues | With codes compared, a version-4 renegotiation is verified as a whole (R1; apps plan). A renegotiation below the lower of the two maxima is refused (R4, R14, R16). |
| The other party of the connection | Send any keys and messages | A degenerate DH output is refused (R7); the other party can disrupt only its own connection. |
| An adversary that records traffic now, to decrypt it later with a quantum computer | Attack the recorded DH exchanges | The keys of a setup, and of each step with a KEM secret, depend on that secret, its key and its ciphertext (R1, R3). |
| Servers | Drop, delay or reorder messages; store and serve link data | As today: setups and ratchet key messages are end-to-end encrypted per queue. A request made through an earlier key set of an address is refused when the version agreed through it is lower than the highest version common to the newest key set recorded as published and to the requester, or when the KEM key of that key set is absent from it while the requester proposes one (R4). |
| Out of scope of this change | A compromised device; side channels of the implementation, addressed in the program's work on the sntrup761 implementation | |

| | Rule |
|---|---|
| R1 (U1) | **Keys from the whole setup.** In a version-4 setup, the keys are derived from the DH outputs and the KEM secret, with the hash of the transcript as context. The transcript contains the suite, labels of the offering and of the replying role, the offer and the reply, each as the two agents sent and received them. The offer is the connection request as the offering agent created it. The scheme of its link, which the apps change, is left out, and so is its agent version range, from which neither a key nor an encryption version is set. The offer contains its queues, each with its server, sender ID, per-queue DH key, queue mode and version range; its client data; and its encryption parameters: the offered versions, two X448 public keys, and the KEM key, if any. On path 2, the offer is the requester's invitation. On path 3, it is the connection request of the address with the key set with which the request is made, without the profile in the address's link data. The reply contains the chosen version, two X448 public keys, and the KEM key and ciphertext; the reply's queue information is sent under the new keys. Both agents hash one canonical encoding of the offer: the offering agent the offer as created, the replying agent the offer as parsed. In it, each server is identified by its key hash, without its hosts and port; each version range is entered by its maximum, which is changed in parsing only when it is below version 3 (R13), never in an offer made from the first release; the scheme is left out; every other value is entered as it is in the request. From the first release, a short link is refused when the key hash of its server differs from that of the server in its link data, whatever versions are offered in it, as a link with another host or sender ID is refused today. When a KEM key is offered in a version-4 invitation, it is in the link and in its short link data. In a renegotiation, the transcript contains both ratchet key messages with their maxima. KEM keys are only proposed there, so the keys of a renegotiation are derived without a KEM secret, as today. |
| R2 (U1) | **Suite label.** The transcript begins with the suite label, in which the algorithms of the setup are named; sntrup761 is named when the setup has a KEM secret. Version 4 is used with and without a KEM secret. |
| R3 (U1) | **Each step bound too.** In every derivation of the root key of a version-4 ratchet, the keys also depend on a label for a derivation with a KEM secret, or another for one without it, on the DH public keys of that derivation and, with a KEM secret, on its KEM key and ciphertext. This holds in the first derivation, made when the agent that sends first creates the ratchet, and in both derivations of each step. A KEM key proposed in an earlier step and kept until it is answered, as proposed in the groups plan for groups above a group size that the groups plan's benchmark may set (groups plan R9, D21), is bound in the same way. |
| R4 (U1, U2) | **Version check.** An agent that sent an offer refuses a setup agreed below the lower of two maxima: the maximum of its offer (R5), and the maximum in the header of the other agent's first message under the new keys. On path 3, the newest key set recorded as published is used in the check (R15), whichever key set the request is made with: the maximum of the offer is the maximum of that key set, or version 3 when no key set is recorded. When that key set has a KEM key, a request made through a key set created before it without a KEM key is refused if a KEM key is proposed in the reply. The check is made from the first release. With version 4 off, the maximum of an offer is version 4 only for an offer made while version 4 was on: on paths 1, 2 and 4, and on path 3 while a key set made with version 4 on is the newest recorded as published; the agent then refuses what an agent with version 4 on refuses. On paths 1 to 3, the offering agent applies the check; in a renegotiation, both agents apply it, as both send an offer (R14). |
| R5 (U1, U3, U9) | **Versions fixed with the keys.** Each agent fixes its versions for a setup when it creates the keys of its offer, reply or ratchet key message, and keeps them with those keys. For an offer, it keeps the offer as created, its connection request with its queues and ranges included. For a reply, it keeps the chosen version and its maximum, at preparation for a connection prepared before it is joined. These values are taken in every use in that setup: the offer, the version of the reply, the transcript, the version check (R4), and the header of the agent's first message under the new keys. The offering agent accepts a reply only at a version within the range of its kept offer; for an address, within the range of the key set with which the request is made (R15), while the maximum of the newest key set recorded as published is taken in the version check. On path 3, the offer as created is the connection request in the address's fixed link data, with the key set with which the request is made; the key set is in the user data of the link data and in the full link. When a short link is added to an address made from the first release without one, its fixed link data contains the request kept with the address, the one of its full link, so a request through the full link has the same offer. None of these values is changed by an update, a change of the option, or a return to the first release or later, between the creation of the keys and the end of the setup. |
| R6 (U1, U2, U5) | **Every path.** R1 to R5 hold on the four paths of section 4: one-time links, address requests through the requester's invitation, address requests with a key set, and renegotiation. |
| R7 (U1, U2) | **Results of key exchanges checked.** From the first release, the agent refuses an all-zero X448 output in setups and ratchet steps of both versions. A message whose ratchet step is refused is not delivered; users see it as decided in Q4. |
| R8 (U3, U4) | **Derivation by creation version.** The derivation of a ratchet is the one of the version it was created with. The derivation is not changed when the ratchet's current version is raised by the headers of the other agent. |
| R9 (U1, U2) | **When version 4 is used.** Version 4 is used when the offer and the choice are both made by agents with version 4 on. Otherwise, a setup on any path is made at version 3, within the limits of the refusal (R13). |
| R10 (U3, U9) | **Version 4 off.** An agent with version 4 off includes the version-4 derivation. It uses version 3 as its maximum in its offers, choices and ratchet key messages, and in the headers of its messages on ratchets created at version 3, also when their current version was raised while version 4 was on. The header of a setup's first message is the exception: it has the maximum kept with the keys (R5). The agent continues every version-4 ratchet stepped under the rules of its own release for how the post-quantum keys of a ratchet are proposed and answered at its steps. It completes every version-4 setup whose keys it created while version 4 was on: offers, address key sets and prepared replies. A return across the changes made in these rules for post-quantum groups is stated in the groups plan. A release in which the version-4 derivation is changed before version 4 is turned on is a new first release (Q1). |
| R11 (U4, U5) | **Version-3 connections kept.** A connection made at version 3 is kept at version 3, with its current code, until the user renegotiates it (D5; apps plan Q1). In a renegotiation between agents with version 4 on, a version-4 ratchet is created (R14). |
| R12 (U5, U6) | **Codes.** From the first release, the agent returns, as today, the current code of every connection and the post-quantum code where it exists, which the apps do not show. For each version-4 connection, it also returns the transcript code: 32 bytes, as the current code, and equal on both devices of one setup. For each version-3 connection, it returns whether the connection can be upgraded to version 4: the agent has version 4 on, and the maximum in the header of the other agent's last message is 4 or higher. The apps show the codes, and the action that upgrades a connection, as stated in the apps plan (its R8). The associated data, the two public keys from which the current code is computed, is kept in version 4. So the current code, the badges and link signatures bound to it, and the binding of service request signatures are unchanged (D3, D4). |
| R13 (U7) | **The refusal, built and off.** The refusal of version 3 for new connections is built in the first release and turned off (D9); it is turned on in a later release (Q2). With it on, new connections by links and addresses are set up only at version 4: the agent offers only version 4, and refuses to reply to an offer whose maximum is below version 4. An agent with the refusal on has version 4 on. In the range of versions that the agent supports, version 3 is kept as the minimum, for the connections kept at version 3 (D5); only the versions offered and accepted for new connections are restricted by the refusal. The versions of offers made and replies prepared before the refusal is turned on are kept (R5), and such setups are completed. Renegotiation with older apps is as decided in Q3. |
| R14 (U1, U2, U5) | **Version of a renegotiation.** In a renegotiation, the keys of each ratchet key message have version 3, which agents of earlier releases accept. Each agent also sends its maximum in the renegotiation information of that message, in a field that agents of earlier releases skip; a message without it is taken as version 3. Each agent creates the new ratchet at the lower of the two maxima. So both agents create one version, whichever agent starts, and when both start. |
| R15 (U1, U3) | **Key sets of addresses.** A key set of an address, or of another link with key sets, is published with one version range, kept with its keys (R5). A request is checked against the range of the key set with which it is made. Key sets are ordered by creation: the newest key set is the one created last, whether it is recorded as published or not. A key set is published when the server accepts the link data that contains it; the agent then records it as published (R4). In each publication of a link with key sets, the newest key set is used when its range is the range that the agent offers (R10), and otherwise a new key set. A new key set has a KEM key when the newest key set before it has one, and with `/_rotate_address_keys` the agent creates a new key set with a KEM key, as today; so a key set created after one with a KEM key has one too. The agent keeps every key set that it sent for publication until three newer key sets are recorded as published. It answers a request made with any kept key set, and refuses a request made with a removed one. The full links with a key set through which requests are answered are decided in Q7; with its option b, the agent also keeps the key set of each full link for the life of that link. At each start of the main app, and when the option of version 4 is changed, a link is published again when the range of its newest key set differs from the range that the agent offers, or when that key set has no record of publication. A failed update is thus repeated at the next start, with the same key set while the range that the agent offers is unchanged. The link and its profile are kept. So every link with key sets is published again at the first start of the first release, and when version 4 is turned on or off. |
| R16 (U1, U5) | **Refused renegotiation.** In a renegotiation, the agent replaces the ratchet when it processes the other agent's ratchet key message, as today. When the other agent's first message under the new ratchet is refused by the version check, the agent uses that ratchet neither to decrypt nor to send, and a new renegotiation is required for the connection. The other agent stays in the state of an agreed renegotiation, in which sending is prohibited, until a new ratchet key message is received. Users see it as decided in Q4. |
| R17 (U8) | **Storage and returns.** All storage of this change is added in the first release, so it is kept when version 4 is turned off, by the option or by a return from the release in which it is turned on. The creation version is stored only for version-4 ratchets, in a field that agents of earlier releases skip. The maximum in the header of the other agent's last message is stored per ratchet, in such a field too (R12). A value absent from storage is read as follows: a ratchet without a creation version was created at version 3; a ratchet without a stored maximum of the other agent has maximum 3; for an offer or a key set without a kept range, versions 3 to 3 are offered; a key set without a record of publication is counted as unpublished (R4, R15); an offer whose encryption parameters were created before the first release, a link, an invitation or an address key set, is completed at version 3, without a transcript; a prepared reply without kept versions is made at version 3; and for a connection without a transcript code, the current code is shown. After a return to an earlier release, every connection whose ratchet was created at version 3 is kept. Setups at version 4 that are not completed, offers and prepared replies among them, cannot be completed after such a return (Q1). |

## 6. System design

```mermaid
flowchart LR
  subgraph Chat["simplex-chat, the apps plan"]
    App["App core<br/>option of version 4 from Developer tools<br/>at each start and when the option is changed,<br/>publishes again the links whose newest key set<br/>has a range other than the one that the agent offers,<br/>or has no record of publication (R15)"]
  end
  subgraph Agent["simplexmq agent"]
    API["Agent API"]
    Paths["Four setup paths<br/>offer, reply, version check R4<br/>renegotiation version R14<br/>version 4 on or off R9, R10<br/>refusal R13, off"]
    Offers[("Keys of unfinished setups<br/>range of an offer, versions of a reply R5<br/>address key sets with ranges R15")]
    Ratchet["Ratchet<br/>transcript derivation R1, R2<br/>step derivation R3<br/>DH output check R7"]
    Store[("Ratchets<br/>creation version R8, R17<br/>codes R12")]
  end
  Peer["Agent of the other app"]
  App -->|"connect, prepare, accept, renegotiate,<br/>publish link data, version 4 on or off"| API
  API -->|"codes, errors and sync states (Q4)"| App
  API --> Paths
  Paths <--> Offers
  Paths --> Ratchet
  Ratchet --> Store
  Paths <-->|"offer, reply, ratchet key messages, first messages"| Peer
```

### The version check (R4, R5)

```mermaid
flowchart TD
  M["The other agent's first message under the new keys"] --> V{"Reply version within<br/>the kept range of the own offer?"}
  V -->|"no"| X
  V -->|"yes"| K{"Path 3: the newest key set recorded as published has a KEM key,<br/>the request is made with a key set created before it without one,<br/>and a KEM key is proposed in the reply?"}
  K -->|"yes"| X
  K -->|"no, or paths 1, 2 and 4"| C{"Decrypted, and the agreed version not below<br/>the lower of the own offer's maximum (R5),<br/>on path 3 that of the newest key set recorded as published,<br/>and the maximum in the message header?"}
  C -->|"no"| X["Setup refused (R4)<br/>paths 1 to 3: error reported (Q4)<br/>path 4: ratchet unused, a new renegotiation required (R16)"]
  C -->|"yes"| OK["Setup completed"]
```

### Renegotiation: both agents (R14, R16)

Each agent sends a ratchet key message with its maximum, creates the new ratchet when it processes the other agent's message, and checks the other agent's first message under the new ratchet. The first message under the new ratchet is EREADY. The agent whose keys have the greater hash sends the first EREADY, and the other agent answers it with its own EREADY; this is the same whichever agent started. When both start, both messages are offers, and each agent creates its ratchet from the other's offer, at the same version.

```mermaid
sequenceDiagram
  participant A as Agent A, starts, its key hash greater
  participant B as Agent B
  Note over A: Ok, Allowed or Required, then Started
  A->>B: Ratchet key message: keys, A's maximum
  Note over B: new ratchet at the lower maximum (R14)<br/>old ratchet replaced, Agreed
  B->>A: Ratchet key message: keys, B's maximum, hash of A's keys
  Note over A: new ratchet at the lower maximum (R14)<br/>old ratchet replaced, Agreed
  A->>B: EREADY, header with A's maximum
  alt accepted by the version check
    Note over B: Ok
    B->>A: EREADY, header with B's maximum
    Note over A: accepted by the check with the same two maxima: Ok
  else refused by the version check
    Note over B: ratchet unused, Required (R16)
    Note over A: stays Agreed, sending prohibited,<br/>until a new ratchet key message
  end
```

When B's key hash is greater, B sends the first EREADY, and the roles in the last steps are exchanged.

Each agent keeps a synchronization state for each connection: Ok; Allowed or Required, after decryption errors, when "Fix connection" is shown; Started, after the agent sent its ratchet key message; Agreed, after it created the new ratchet. The refusal by the version check is a new transition; the other transitions exist today, and the version and its check are added by R14 and R4:

```mermaid
stateDiagram-v2
  [*] --> Ok
  Ok --> Allowed: decryption error
  Ok --> Required: decryption error
  Allowed --> Required: decryption error
  Required --> Allowed: decryption error
  Allowed --> Ok: a message decrypted
  Required --> Ok: a message decrypted
  Allowed --> Started: Fix connection, or sync with force
  Required --> Started: Fix connection, or sync with force
  Ok --> Started: sync with force in Chat console
  Started --> Started: sync with force
  Agreed --> Started: sync with force
  Started --> Agreed: other agent's ratchet key message, new ratchet (R14)
  Ok --> Agreed: other agent's ratchet key message answered
  Allowed --> Agreed: other agent's ratchet key message answered
  Required --> Agreed: other agent's ratchet key message answered
  Agreed --> Agreed: other agent starts again, its ratchet key message answered
  Agreed --> Ok: a message decrypted with the new ratchet, the first one accepted by the version check
  Agreed --> Required: another reply to the own keys, as today, or (new) the other agent's first message refused by the version check (R16)
```

Links to the other changes:
- The apps plan: the app core reads the codes of R12, and whether a version-3 connection can be upgraded, through the agent API; which code users see, and when "Upgrade security code" is shown, is decided in the apps plan. Its rule that both devices create the encryption with one version holds on path 4 by R14.
- The option in Developer tools is in the apps plan (Q5): the app core passes it to the agent, and the agent offers and chooses version 4 while it is on.
- The start step of R15 is implemented in the apps plan, for the links that already have key sets: user addresses made or changed with `pq_ratchet` or `/_rotate_address_keys`, and the address of the store service. It is in the first release, so links are also published again at its first start, when the option is changed, and after a return to it. It is extended to user and business addresses by post-quantum contact addresses, and to the group links of groups without chat relays by post-quantum groups. The links of groups with chat relays, and the links and addresses of chat relays, are kept without key sets (groups plan D15; addresses plan R14).
- The connections of post-quantum contact addresses and of post-quantum groups are created on paths 1 to 3; R1 to R17 hold for them unchanged.
- In post-quantum groups, how the post-quantum keys of a ratchet are proposed and answered at its steps is changed: a proposed key is answered unless the app's last own message in that connection was sent with KEM off (groups plan R27), and, in groups above a group size that the groups plan's benchmark may set, it is kept until it is answered (groups plan R9). These changes are made on the ratchet of the first release, and the derivation of version 4 is kept: a key kept across steps is bound by R3 in the derivation of its secret. Only the first release is required by post-quantum groups: their group links are given key sets under R15 and are published again by the start step of the apps plan (groups plan R2, R3). Once version 4 is on, their new connections whose offer and choice are both made by apps with version 4 on are made at version 4 (R9). Every connection set up with an offer or a choice made with version 4 off is made at version 3 and is kept at version 3 until the user renegotiates it (R5, R9, R11). So the setups with a post-quantum key in post-quantum groups (groups plan D20, D22) are made at version 3 until the offer and the choice are both made by apps with version 4 on (groups plan R18); their connections are kept at version 3, and R1 to R3 apply neither to them nor to the later steps of their ratchets. Post-quantum groups are released with post-quantum contact addresses or after them (groups plan R18, Q24 a), and post-quantum contact addresses with the first release or after it (addresses plan R17). Under groups plan Q24 b, the release in which post-quantum keys are turned on in groups is made after version 4 is turned on. A return from a release with these changes to an earlier release is stated in the groups plan (R10).
- R7 is the check of simplexmq#1921, an open pull request, in which a refused ratchet step is reported as a malformed message; under Q4 a, the refusal is reported as a message that cannot be decrypted.

## 7. Core types

```haskell
-- the input of the version-4 setup derivation, computed alike by both agents (R1, R2)
data SetupTranscript
  = ConnectTranscript -- paths 1 to 3, in the fixed order of the offering and the replying role
      { suite :: E2ESuite,
        offerRequest :: ConnReqUriData, -- queue URIs (server by key hash, sender ID, per-queue DH key, queue mode, version range) and client data, as the offering agent created them; ranges by their maxima; agent version range, hosts, ports and scheme left out
        offer :: E2ERatchetParamsUri 'RKSProposed 'X448, -- version range, two X448 keys, KEM key if any: of the request, or of the key set on path 3
        reply :: AE2ERatchetParams 'X448 -- chosen version, two X448 keys, KEM ciphertext and key if any
      }
  | RenegotiationTranscript -- path 4: both ratchet key messages, in the order of their key hashes
      { suite :: E2ESuite, -- without sntrup761: the keys of a renegotiation are derived without a KEM secret
        keyMessages :: (RatchetKeyMessage, RatchetKeyMessage)
      }

data RatchetKeyMessage = RatchetKeyMessage
  { keyParams :: E2ERatchetParams 'RKSProposed 'X448, -- version 3, two X448 keys, KEM key if any (R14)
    maxVersion :: VersionE2E -- the sender's maximum (R14)
  }

data E2ESuite = SuiteX448 | SuiteX448SNTRUP761

-- the renegotiation info of a ratchet key message, between agents
data RatchetInfo = RatchetInfo
  { answeredKeyHash :: Maybe ByteString, -- as today
    maxVersion :: Maybe VersionE2E -- new: the sender's maximum (R14); skipped by agents of earlier releases; absent: version 3
  }

-- set by the app core; both off in the first release (D9; R9, R10, R13)
data E2EVersionSwitches = E2EVersionSwitches
  { version4On :: Bool, -- version 4 offered and chosen; on with the option in Developer tools, and in every app from a later release
    refuseVersion3 :: Bool -- version 3 refused for new connections; on from a later release, and with the option only under apps plan Q5 b
  }

-- kept with the keys of an unfinished setup until it is completed (R5, R15)
data SetupVersions
  = OfferVersions VersionRangeE2E -- a link, an invitation, an address key set, or up to the maximum of a ratchet key message
  | ReplyVersions
      { chosen :: VersionE2E,
        maxVersion :: VersionE2E -- fixed when the reply's keys are created, at preparation for a prepared connection
      }

-- new fields of each ratchet
data Ratchet a = Ratchet
  { ...,
    rcCreatedVersion :: Maybe VersionE2E, -- Just 4 for a version-4 ratchet; absent: created at version 3; the derivation of the ratchet is the one of this version (R8, R17)
    rcPeerMaxVersion :: Maybe VersionE2E -- the maximum in the header of the other agent's last message; absent: 3 (R12, R17)
  }

-- returned to the app (R12)
data ConnVerifyCodes = ConnVerifyCodes
  { codeAD :: ByteString, -- every connection, as today
    codePQ :: Maybe ByteString, -- as today
    codeTranscript :: Maybe ByteString -- new: present for version-4 connections, 32 bytes, equal on both devices; optional, for compatibility of the agent API
  }

-- new: returned with the codes
data ConnVerifyCodesInfo = ConnVerifyCodesInfo
  { verifyCodes :: ConnVerifyCodes,
    upgradeVersion4 :: Bool -- a version-3 connection, version 4 on, and the other agent's last header maximum at least 4 (apps plan R8)
  }
```

The synchronization states that the agent returns to the app are unchanged; the state in which "Fix connection" is offered is used in R16. The type names are illustrative; they are fixed in part 3.
