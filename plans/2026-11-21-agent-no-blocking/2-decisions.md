# Decisions

## Scope

D1. In scope: server requests without any held lock that other calls take; the acknowledgement deadlock, with acknowledgements ordered through the database; the crash window in message storage. Rotation defects move out (D36). Rules R1, R2, R4, R7.

D2. Out of scope: API calls that wait for space in the event queue while the app holds its own locks.

D3. Out of scope: the order of link data. It is a separate change, with versioned link data and RKEY.

D4. The protocol client is solid in its reviewed form; a further change to it is raised with ep.

D5. Connection deletion keeps master's structure. Deletions are not moved to command rows. A queue already marked deleted is deleted with its connection, by a fix without command rows. Rule R12.

D6. Downgrade is not a design case. Rule R11.

## Objective

D22. No regression from master; every common problem in scope is solved; an edge case may be left only when it is complex to solve. All rules.

D23. The one edge case accepted: a receipt is skipped when the next message of the queue starts ratchet synchronization before the receipt is stored. Ratchet synchronization is reworked separately. Rule R4.

D24. Accept becomes asynchronous. A failed acceptance is retried by the agent, and when it fails for good it is shown as a state of the contact, not as an alert. Rule R9.

D32 (Q13). Reject without a notice stays synchronous: it deletes the request and sends nothing. A reject with a notice is asynchronous (D40). Rule R9.

D33 (Q14). Accept returns at once; bots wait for ContactSndReady before they send, as the apps do. Rule R9.

D34 (Q16). A queue's recipient key is stored with a record of the queue before NEW is sent; the record is removed on the response, used to delete the queue after a late response, or removed by the cleanup manager. Rule R8.

D37 (Q18). A manual accept whose confirmation expires after the acceptance ended is accepted as a rare case: the contact never connects and "failed to accept" is not shown. The code marks it with a TODO for the separate work that bounds unbounded cases in time. Rule R9.

D38. The chat commands that hold a group lock across synchronous agent network calls (adding a member, adding a member via a group, joining a group, creating a group link, adding relays) validate under the lock, call the agent without it, and check again and commit under it, in the chat pull request of this change. Rule R9.

D40. A reject with a notice is an asynchronous command: the chat calls rejectContactAsync, the agent stores the notice with its command row and retries it, and the synchronous reject functions take no notice. A failure is a state, as for accept: the CLI shows it as an event (a CEvt constructor where the command result was a CR), the apps update the state instead of showing an alert, and temporary errors are never shown. It is built in the chat pull request, before this change is merged. Replaces the synchronous notice of D32. The rejection is done when the user rejects: the chat deletes the request when rejectContactAsync returns; the agent emits no OK; a later failure of the notice is shown only in the CLI, as an event. Rule R9.

D39. Races of master in message delivery that this change also removes, by cause: in simplexmq, resuming stored deliveries and commands without waiting for every server's subscriptions (C2), deleting a queue created while its connection is deleted (C6), the gaps of connection deletion (C7) and running commands in the order they were created (C10); in simplex-chat, an event never lowering a ready connection (C3). The redelivered direct message (C4), a queue whose message failed before its acknowledgement was stored (C8, found by review, not observed) and C9 go to separate pull requests. Rules R2, R5, R12.

D35 (Q16). Commands that wait for space in a full send buffer are dropped when their callers time out; the callers' retries send them again. Rule R1.

D25. A queue whose creation response never arrives, because the session ended or the app stopped, stays on the server, documented; a later change can make the client choose queue ids, as for short links.

D26. Late responses are processed in every agreed case, NEW included, because retries cost more: they hold later commands of the queue, delay delivery and add traffic. Rule R8.

D27. A second join of one invitation waits, as on master. Rule R1.

D28. Synchronous calls get no command rows, because after D13 and D24 they are not needed. Replaces the rows of synchronous calls of D8.

D30. Agent versions below 8 stay supported. Rule R11.

D31. Frequent messages keep master's single read of their connection; rare messages whose decisions use state that steps under the connection lock change read the connection again after the lock and decide on that read, so that no such step changes it between that read and the message's last write. Rule R2.

## Design

D7. The change is the minimal one that solves every problem in scope, creates no new problem and keeps every guarantee. A corner case leads to a redesign, not to an added mechanism. A design with a known problem is not implemented. Rules R1 to R13.

D8. The design has three changes: connection locks never cover network requests; command records track concurrent processing; late responses are processed comprehensively. Its fourth change, command records for synchronous calls, is replaced by D28. Rules R2, R3, R8.

D9. A lock that, by design, only operations of the same kind take may be held across a request. Rules R1, R13.

D10. Late responses to ACK and DEL are processed, as late SUB responses are, including deletions made outside command rows. Rule R8.

D11. Message delivery order and acknowledgement order are kept. Rules R3, R4.

## Acknowledgements

D12. Acknowledgements stay asynchronous, through stored commands. The receipt is stored by the worker, after the server ACK as on master, and is skipped while ratchet synchronization is in progress. Rule R4.

## API and costs

D13. Synchronous agent functions that the chat does not use are removed, except those used inside asynchronous commands; at the least they are no longer exported. Tests are moved to the functions in use, after a coverage analysis. Rule R9.

D14. Every added store read and transaction is counted and its cost estimated. Rule R10.

## Protocol client

D15. A request whose caller stopped waiting is kept until its response arrives or its session ends. Rule R8.

D16. The thread that fills a response for its caller also writes the response's message to msgQ, before it fills the response variable; the requester writes nothing to msgQ. Sending fails at once when the client is disconnected, also after the send queue was full. Rule R1.

## Rotation

D17. This change fixes the crash window in message storage, in the code it rewrites. Rotation defects move to a separate rethink of queue rotation (D36). Rule R7.

D36. Queue rotation behaves as on master. Its steps that wait for a server, its start and the abort take a lock of the connection that message processing does not take; each step checks again, after its request, the state master checks before it. Rotation defects are fixed in a separate rethink of queue rotation. Replaces D18 and D29. Rule R6.

D41. The rotation steps that send a rotation message after their request (ICQSecure: KEY, then QUSE; ICQSndSecure: SKEY, then QEND) wait for ratchet synchronization: each checks the ratchet synchronization state before and after its request; while the ratchet does not allow sending it writes nothing and keeps its row; the selection of its worker's next row skips the connection's KEY and SKEY rows while the ratchet does not allow sending, so the other rows of the worker run, and a write of RSOk or RSAllowed wakes the workers of those rows; after the synchronization, it repeats its request with the same key and continues with the new ratchet. "Fix connection" is never delayed, and no synchronization leaves the step's own QUSE or QEND refused, in any order of events, including the case stuck on master; the contact's rotation messages received during a synchronization are refused as on master (D36). Refines D36. Rule R6.

## Connection establishment

D19. The KEY handshake of connection establishment is removed; SMP client version 3, with sender-secured queues, is the minimum. Rotation with peers below agent version 8 keeps QKEY. Rule R11.

D20. A connection in the middle of the KEY handshake at the upgrade ends with a version error, and joining an invitation without a sender-secured queue is refused. Rule R11.

D42. A contact link whose queue has SMP client versions below 3, or no version, is joined at version 3: the version check of a contact link raises the minimum of its queue's range to 3, as the agent range of a contact link is raised when the link is read. The link itself is not changed, so the chat's hashes of links stay the same. Invitation links stay refused (D20). Rule R11.

D43. The change is reduced where its behaviour stays: the JOIN step of a service request keeps master's check of the waiting call, and a reply queue created after the call is refused by the connection deletion; step commits run only for a found row; the queue creation record type, a duplicate test helper and three helper functions are removed. An ICAllowSecure step whose connection is deleted waiting for delivery during SKEY ends without an error, and its confirmation is not sent; an AUTH response to the DEL of ICQDelete is not reported, as the queue is gone. Rules R2, R3, R8.
