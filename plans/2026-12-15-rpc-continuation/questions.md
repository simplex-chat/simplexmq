# Streamed replies to service requests: questions

Words and paths as in [1-people.md](1-people.md). The recommended option is first.
Q1 to Q3 and Q7 are answered in [2-decisions.md](2-decisions.md): Q1 is D2; Q2 is D3; Q3 is D5; Q7 is D7.
The numbers continue in the directory search plan of simplex-chat, `plans/2026-12-15-directory-search/`.

## Q11. Notifications for a reply queue that waits for later blobs

Today: a reply queue is created with notifications off ([Agent.hs:1848][a1848], [Agent.hs:1861][a1861]),
and a queue gets a notifier on its router only when they are on ([Agent.hs:1180][a1180]).
An app that receives messages in the background only through push notifications, as the iOS app does,
receives a later blob only when it runs.
By D10, later blobs are events of the stored reply connection, and the app waits for them;
by U3, the steps of a name purchase that can take hours reach the app without polling.

| Option | Requester's agent | What people see |
|---|---|---|
| A. On at a first blob with more | turns them on for the reply queue | purchase steps in the background |
| B. On when the request asks | turns them on for a request that asks | as A, for the requests that ask |
| C. Off | as today | later blobs when the app runs |

- A: the agent turns notifications on as `toggleConnectionNtfs` does ([Agent.hs:3357-3373][a3356]):
  a notifier on the reply router, and a subscription on the notification server, deleted with the reply connection.
  The notification server then knows the reply queue with the device's token, as it knows a contact's queue,
  until the exchange ends. A directory search of more than one message, which ends within seconds,
  also gets a notifier and a subscription.
- B: the same for a request whose app asks, as a name purchase would; the request call takes one more parameter,
  and a directory search sets none.
- C: nothing changes; on iOS, the steps of a purchase arrive when the app is opened.

Recommendation: A. The steps of a long exchange reach the app as other messages do, with no choice for each request;
its cost for a short exchange is one notifier and one subscription for a few seconds.

[a1180]: ../../src/Simplex/Messaging/Agent.hs#L1180
[a1848]: ../../src/Simplex/Messaging/Agent.hs#L1848
[a1861]: ../../src/Simplex/Messaging/Agent.hs#L1861
[a3356]: ../../src/Simplex/Messaging/Agent.hs#L3357-L3373
