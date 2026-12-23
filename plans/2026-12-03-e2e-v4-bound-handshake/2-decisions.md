# Bound handshake: end-to-end encryption version 4: decisions

The project lead's decisions for this plan, for the agents who implement and review it. Each entry: the decision, its date, its place, and the rules of part 1 shaped by it. "Item" is the message number in the project lead's SimpleX conversation with the agents. A program question is a question of the post-quantum program, of which this change and four others are part; the questions of this plan are in [questions.md](questions.md).

## Scope

### D1. The program is a series of changes grouped by mechanism, each self-contained and of value
- Decision: the post-quantum program is a series of low-risk, mid-size changes, grouped by mechanism or by area rather than by audit finding; each change is logically self-contained and of value.
- Date: 2026-12-02
- Place: SimpleX conversation with the agents, items 28760 and 29221
- Shapes: R1, R2, R3 and R7, the derivation of the handshake and of the ratchet steps and the check of DH outputs, in one change

### D2. Only the audit findings left open in the published response belong to the program
- Decision: only the audit findings left open in the published response belong to the program.
- Date: 2026-12-02
- Place: SimpleX conversation with the agents, item 29265
- Shapes: the scope of the program, of which this plan is a part

### D6. Part 1 plans for all parts of the program
- Decision: part 1 plans are prepared for all parts of the post-quantum program.
- Date: 2026-12-03
- Place: SimpleX conversation with the agents, item 30672
- Shapes: the preparation of this part 1

### D9. One scope: the whole change is built and tested together, and parts of it are turned on in later releases
- Decision: the whole change, the library and the apps parts, is built and tested as one scope, the offer and choice of version 4 and the refusal of version 3 for new connections included. The first release includes all of it, with parts of the UI or of the logic hidden; turning a part on in a later release is a change of one line or block of code. People get an option in Developer tools to unhide hidden parts.
- Date: 2026-12-22
- Place: SimpleX conversation with the agents, item 85284
- Shapes: sections 3 and 4 of part 1, the releases; U3, U9, U10; R4, R5, R9, R10, R13, R15, R17; questions Q1, Q2 and Q7; in the apps plan, the option in Developer tools, and its Q3, made moot by this decision

## Rollout

### D3. The change is released in stages, with two security codes for a time
- Decision: the bound handshake and its security code are rolled out in stages, and two security codes are supported for some time.
- Date: 2026-12-02
- Place: SimpleX conversation with the agents, item 29268
- Shapes: R9, R10, R12, R13; the releases of section 4 of part 1; questions Q1 and Q2

### D4. Users of old and new versions verify each other; the security code is kept as the binding of badges; this change is made first
- Decision: users of old and new app versions must still verify each other, and the security code is still used as the context to which badges and similar uses are bound; the work is done on this change first, then on contact addresses, then on groups; the change may be split in two after analysis.
- Date: 2026-12-02
- Place: SimpleX conversation with the agents, item 29272
- Shapes: R12; the order of work: this change, then post-quantum contact addresses, then post-quantum groups

### D5 (program question Q5). Existing version-3 connections are kept until the user renegotiates
- Decision: existing connections are kept at version 3, with the current security code, until the user renegotiates the connection; contacts verified with the current code are kept verified.
- Date: 2026-12-02
- Place: SimpleX conversation with the agents, item 29540, the answers to the program questions
- Shapes: U4, R11; questions Q2 and Q3, and Q1 of the apps plan

## Encryption

### D7 (Q9). The authenticated encryption and the key agreement of version 3 are kept in version 4
- Decision: option a of Q9: in version 4, AES-256-GCM with 16-byte IVs, the authenticated encryption of version 3, and X448 are kept, and both are listed for version 4 in the cryptographic primitive registry, with the written justification and the review of a maintainer responsible for cryptography required by the registry. Option b, the registry's default XSalsa20-Poly1305 in version 4, is not chosen.
- Date: 2026-12-18
- Place: SimpleX conversation with the agents, item 75157, the project lead's answer, in which AES-256-GCM is named, and item 75164, the agents' statement that under option a X448 is also kept and the registry's justification and review are added, to which the project lead did not object
- Shapes: section 3 of part 1, the row of the registry; R1 to R3, by which only the derivation of keys is changed

## Threat model and publication

### D8 (Q8). The threat model of section 5 of part 1
- Decision: option a of Q8, as summarized on that page: the properties of version 4 hold against an attacker on the channel where a link is shared, or that reads its short link data; an attacker with the per-queue keys of a connection; the other party of the connection; an adversary that records traffic now to decrypt it later with a quantum computer; and servers. A compromised device is out of scope. Option b, with a compromised device in scope, is not chosen.
- Date: 2026-12-22
- Place: the project lead's page of the verified handshake, 2026-12-22: the answer to its decision 3
- Shapes: section 5 of part 1, the threat model; R1 to R17; Q7

### D10. Plans and pull requests describe behaviour
- Decision: pull requests are public as a rule; plans, pull requests and commits describe the behaviour of a change, and the premises of a fix beyond its behaviour are kept on the project lead's pages, outside the repositories. Each case is aligned with the project lead.
- Date: 2026-12-22
- Place: the project lead's page of the verified handshake, 2026-12-22: the answer to its decision 2
- Shapes: every part of this plan
