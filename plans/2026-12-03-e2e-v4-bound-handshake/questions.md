# Verified handshake: end-to-end encryption version 4, the messaging library: open questions

Principles first, as a decision tree, then details. The recommended option is marked; the plan is based on it until the project lead answers. The words of these questions are explained at the top of part 1. A control to move working connections to version 4 is asked in the apps plan, as its Q1, and the option in Developer tools as its Q5.

```mermaid
flowchart TD
  Q1["Q1 · When version 4 is turned on<br/>recommended: a"]
  Q2["Q2 · When the refusal of version 3<br/>is turned on<br/>recommended: a"]
  Q2 -->|"a or b"| Q3["Q3 · Repair with older apps<br/>after the refusal is turned on<br/>recommended: a"]
  Q4["Q4 · What a user sees when a setup, a renegotiation<br/>or a ratchet step is refused<br/>recommended: a"]
  Q7["Q7 · Through which full links with a key set<br/>requests are answered<br/>needed before the key sets are built<br/>recommended: a"]
```

The threat model of this change is decided (D8).

## Principles

### Q1. When is version 4 turned on?

Open: whether version 4 is turned on only after an external review of the complete code, which the first release contains with version 4 off, and how many releases with version 4 off come first. That number is how many releases back a user can return and keep every connection.

Around it:
- The whole change is built and tested as one scope, and its parts are turned on in later releases (D9); two security codes are supported for some time (D3).
- In the first release, testers turn version 4 on with the option in Developer tools (apps plan Q5).
- An agent with version 4 off continues every version-4 ratchet stepped under the rules of its own release for how the post-quantum keys of a ratchet are proposed and answered at its steps (R10); a return across the changes made in these rules for post-quantum groups is stated in the groups plan.
- Post-quantum groups need only the first release (part 1, section 6). They are released with post-quantum contact addresses or after them (groups plan R18, Q24 a), and those with the first release or after it (addresses plan R17). So the earliest release of post-quantum groups is set by the answer only under groups plan Q24 b, where the release in which post-quantum keys are turned on in groups is made after version 4 is turned on.
- Every connection set up with an offer or a choice made with version 4 off is made at version 3, and is kept at version 3 until the user renegotiates it (R5, R9, R11). So the setups with a post-quantum key in post-quantum groups (groups plan D20, D22) are made at version 3 until the offer and the choice are both made by apps with version 4 on (groups plan R18). Their connections are kept at version 3, and R1 to R3 apply neither to them nor to the later steps of their ratchets. The later version 4 is turned on, the more of these connections there are.
- A release in which the version-4 derivation is changed before version 4 is turned on is a new first release (R10). A return from it to an earlier release has the consequences of a return to a release before the first release, and renegotiation can be needed after it for the version-4 connections that testers made with the option on.
- After a return to an earlier release, the app keeps every connection whose ratchet was created at version 3 (R17). A version-4 connection can be used until the next ratchet step; then decryption errors are shown, and renegotiation is needed. A version-4 ratchet that such an app saved is taken as version 3 after the next update, and renegotiation is needed for it too.
- An app of an earlier release refuses setups made at version 4. After a return to it, a connection cannot be set up through an invitation that the user created with version 4 on and that an app with version 4 on answers at version 4. A connection that the user prepared at version 4 cannot be set up when it is joined. Requests from apps with version 4 on to the user's addresses whose key set was published with version 4 on are refused until each address is published again, as it is at a change of the profile or of the address settings; the requesters' contacts stay pending (Q4). After the next update, each address with key sets is published again at the first start (R15, R17).
- While a user has version 4 off, a renegotiation with a contact with version 4 on is made at version 3 (R10, R14), and both apps then show the current code.

| Option | Consequences for users |
|---|---|
| **a. After an external review of the complete code, in the first release after the review is completed. Recommended.** | Users get version 4 later, by the duration of the review. Version 4 is changed for a finding of the review before any version-4 connection exists outside testing; with such a change, a new first release is made. A user can return to any release with version 4 off and the same version-4 derivation, one release back at least, and keep every connection. |
| b. In the release after the first release, with the review in parallel. | Users get version 4 earlier, by the duration of the review. After version 4 is turned on, a finding in the derivation is addressed only by version 5, with its own releases. A user can return by one release and keep every connection. |
| c. As a, with at least two releases with version 4 off before it is turned on. | A user can return by two releases and keep every connection. When the review is completed within one release, users get version 4 one release later than with a. |

### Q2. When is the refusal of version 3 for new connections turned on?

Open: the refusal is built in the first release and turned off (D9, R13); the release in which it is turned on is open.

Around it:
- Existing version-3 connections are kept until the user renegotiates (D5).
- Without the refusal, a setup with an offer made with version 4 on, between apps with version 4 on, is made at version 4 (R9), and a version-3 result is refused by the version check (R4).

Once the refusal is on, between an app with the refusal on and an app with version 4 off or of an earlier release, whichever of the two offers:
- one-time links: the app that joins shows "Invalid connection link", also when it is the app with the refusal on;
- addresses with a key set: a requester that reads the key set shows "Invalid connection link". This holds for a requester of v7.1 or later with version 4 off that reads a key set offered with the refusal on, and for a requester with the refusal on that reads a key set offered by an app with version 4 off. A requester before v7.1 sends its request through its invitation, as to an address without a key set;
- addresses without a key set: the address owner sees the request, and when the owner accepts it, "Error accepting contact request" is shown;
- group links: the user who joins is not connected to the group;
- members introduced in a group: the two members do not connect, and each is shown as "connecting" or "failed" in the other's member list;
- groups with chat relays, channels and public groups: members and chat relays of these releases do not connect;
- renegotiation is as decided in Q3.

The range of each offer made before the refusal is turned on is kept (R13).

| Option | Consequences for users |
|---|---|
| **a. In a release the project lead names when apps without version 4 on are rare, as with the removal of versions before 07/2024 (simplexmq#1841). Recommended.** | Users meet the consequences above when such apps are rare. |
| b. A fixed number of releases after the release in which version 4 is turned on, such as two. | Users and developers know the release in advance. Users who update rarely meet the consequences above sooner. |
| c. Kept off in this program; turning it on is planned with a later removal of old versions. | Users of older apps keep connecting with updated users. Between apps with version 4 on, setups with offers made with version 4 on are made at version 4, by R9 and R4. |

### Q3. After the refusal is turned on, can a user repair a connection with a contact whose app has version 4 off?

Asked when Q2 is a or b.

Open: whether version 3 is accepted in renegotiation, with which a connection is repaired, once the refusal is on.

Around it:
- Existing version-3 connections are kept until the user renegotiates (D5).
- A renegotiation is made at the lower of the two agents' maxima (R14).

| Option | Consequences for users |
|---|---|
| **a. Version 3 stays accepted in renegotiation with older apps. Recommended.** | A user can repair every connection, whatever the release of the contact. Between apps with version 4 on, a renegotiation is made at version 4 by R14, and a lower version is refused by the version check (R4). |
| b. Version 4 is required in renegotiation once the refusal is on. | Once repair is needed, a connection with an older app is unusable until the contact updates. |

### Q4. What does a user see when the agent refuses a setup, a renegotiation or a ratchet step?

Open: the display of a setup refused by the version check or by the kept range (R4, R5), of a setup whose transcripts differ between the two apps (R1), of a refused renegotiation (R16), and of a message whose ratchet step is refused (R7).

Around it, today:
- One-time links and address requests without a key set: the chat core records a non-temporary agent error on a connection that is not ready as a failed connection. The apps show a failed connection only for group members, chat relays included: "failed" in the member, support chat and relay lists, the count of failed relays in a channel, and "Connection failed" with the error text in member info. A pending contact stays "connecting…", or "contact should accept…" after a request to an address, in both apps. The title of a failed connection that has no contact yet, such as the user's own one-time link, is kept until the chat list is loaded again; the connection is then listed as "connection established", or under its alias.
- Address requests with a key set: an invalid request is recorded on the user's address connection as a failed status. Neither app shows it on its screens; the error is listed only in Chat console. Requests to the address are still received; the address owner sees no request, and the requester's contact stays pending.
- Renegotiation: the old encryption is replaced when the ratchet key messages are processed, and the agreement of the new encryption is shown in the conversation. While a renegotiation is agreed and not yet completed, sending is prohibited: for a contact, the apps show "not synchronized" in place of the message field; for a group member, the group's message field is unchanged, and in member info the actions of sending to that member are disabled.
- A message that cannot be decrypted: a decryption-error item, on which "Fix connection" is offered while renegotiation is allowed, as in contact and member info.
- In simplexmq#1921, an open pull request with the check of R7, a refused ratchet step is reported as a malformed message, which the apps do not show in the conversation.

| Option | Consequences for users |
|---|---|
| **a. As today. Recommended.** | The apps are unchanged. On paths 1 and 2, a setup refused by the version check or by the kept range is reported with the incompatible-version error, and a setup whose transcripts differ with a decryption error; both are recorded as a failed connection. On path 3, a refused request is recorded as other invalid requests are. Each is shown as above for its path. A refused renegotiation and a refused ratchet step are shown as messages that cannot be decrypted, with "Fix connection"; for a refused ratchet step, the error of simplexmq#1921 is changed to the error of a message that cannot be decrypted. After a refused renegotiation, the other app stays in that state, with "not synchronized" for a contact and disabled actions in member info for a member, until the user who sees "Fix connection" renegotiates. A request through an earlier key set of an address that is refused by the version check, such as one of a contact prepared before the address was published again, is recorded as other invalid requests are, and the requester's contact stays pending. |
| b. As a, and the apps also show the failure on a pending contact, with an action to delete it. | The user whose app refused the setup sees why the contact does not connect; on the other app, the contact stays pending. A simplex-chat change with mockups, planned separately. |
| c. The agent completes the setups that would be refused by the version check, and the app shows a warning. | The user gets a version-3 connection and decides on the warning; a lowered version is then refused only when the user acts on the warning, a change of the threat model's first row. This option does not apply to differing transcripts, where the two apps derive different keys, or to refused ratchet steps. |

### Q7. Through which full links with a key set are requests answered?

Answered before the key sets of addresses are built, in the one scope of D9: when version 4 is turned on, a new key set is published for every link with key sets (R15; apps plan R13).

Open: the full link of an address made with `pq_ratchet`, the address of the store service among them, contains the key set of the address at its creation. That full link is kept with the address: both apps show it with Developer tools, and bots print it as the "Full contact address for old clients". Apps of v7.1 and later that open it make their request with its key set. Older apps send their request through their own invitation, as to an address without a key set, and are answered whatever key sets are kept with the address. The agent keeps each key set sent for publication until three newer ones are recorded as published, and refuses a request made with a removed one (R15). A new key set is published at each start of the main app, and at each change of the option, at which the version range of the newest key set differs from the range that the agent offers (R15; apps plan R13), and with `/_rotate_address_keys`. A refused request is not answered: the owner sees no request, and the requester's contact stays as after sending the request.

Around it: the links of an address are kept (R15). A request is checked against the version range of the key set with which it is made (R15). In the version check, the maximum and the KEM key of the newest key set recorded as published are taken, so a request through a key set in which less is offered is refused: from an app with version 4 on, at a lower version; from an app of v7.1 or later, without the KEM key of that key set (R4). Requests from apps with version 4 on through a full link made with version 4 off are therefore answered until the address is first published with version 4 on. Through the full link of an address made with `pq_ratchet=off`, no request from an app of v7.1 or later is answered after `/_rotate_address_keys`, in both options.

| Option | Consequences for users |
|---|---|
| **a. A request through such a full link is answered while its key set is kept with the address, until three newer ones are recorded as published (R15), and as allowed by the version check. Recommended.** | Apps of v7.1 and later are answered through the full link while its key set is kept with the address, and while that key set has, up to the app's own maximum version, the versions of the newest key set recorded as published, and a KEM key when the newest has one (R4). Then a request through it is not answered, and the owner shares the short link, or the full link of a new address; apps before v7.1 are still answered. One rule holds for every key set. |
| b. The key set of the full link is kept for the life of that full link, which is the life of the address, beside the key sets kept under R15. | As a, without the limit of three newer key sets: apps of v7.1 and later are answered through the full link for its whole life, within the limit of the version check (R4). The agent keeps one more key set for such an address, an exception to R15. |
