# Streamed replies to service requests: open questions

Words and paths as in [1-people.md](1-people.md). The recommended option is first.
Q1 to Q3 are answered in [2-decisions.md](2-decisions.md): Q1 is D2; Q2 is D3; Q3 is D5.
The numbers continue in the directory search plan of simplex-chat, `plans/2026-12-15-directory-search/`.

## Q7. Progress from a service before its reply

Today: a service sends one reply, and nothing before it ([Agent.hs:1798-1812][a1798]).
By D5, large responses are streamed. By D6, MCP is paused; its tools are what send progress.
The directory sends a page of results at once, as one reply.

| Option | Service's agent API | Requester |
|---|---|---|
| A. One reply, cut into full messages by the agent | the calls of today, for any length | parts as they arrive |
| B. Separate replies over time | a call for each later reply, marked final or not | each reply as it arrives |

- A: every message is full, and the agent stores all parts before the reply queue is secured,
  so they are delivered in order. Progress before the reply is left out; a call for it can be added later.
- B: a service can send progress, then the result; each later reply is a call of its own,
  so the agent keeps the reply connection between calls until the final one, and each message is filled by the service.

Recommendation: A. It serves the directory search and large replies with the API of today;
progress belongs to MCP, which is paused.

[a1798]: ../../src/Simplex/Messaging/Agent.hs#L1798-L1812
