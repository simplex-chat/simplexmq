# Questions

## Principles

- Q1. What the app shows when a proxy refuses a listed server.
  - Around it: D8 asks for an error with the abuse reason "and message or something".
  - Reason only (recommended): the proxy sends the block reason (spam, content) in the existing `ERR PROXY (PROTOCOL (BLOCKED info))`. Every supported client parses it, so no version change is needed. The app shows its own translated text for the reason.
  - Reason and the operator's text: one more field, gated by a new SMP version. Apps show another operator's words untranslated, in the place where app text is shown.
- Q2. Whether the app may send a message directly when the proxy refuses the destination.
  - Around it: R11, and the agent's private routing settings, which allow direct sending in some modes.
  - No direct sending (recommended): the refusal is final for that proxy. The message is marked failed and shows the reason.
  - Direct sending allowed: the message is delivered directly when the settings allow it, and the refusal changes only the route.
- Q3. What members of a group whose link was blocked see. This question is open on the decision page.
  - Apps show the block and offer to leave (recommended): channel relays also stop serving the channel. Needs app and relay changes outside this plan.
  - Only new joins stop: the group keeps working for its members.

## Details

- Q4. Which servers a client notice of a block applies to.
  - Around it: R8 and the panel option "Prevent the owner's app from creating new links". The agent keeps one notice for all preset servers (`Agent.hs:1190-1200`), so a notice from one preset server stops link creation on every preset server, including those of other operators.
  - Keep the option for every server (recommended): the panel says where it applies, as the mockup shows.
  - Hide the option on preset servers: the notice stays a command-line choice there.
- Q5. When the daily block quota is reset.
  - Around it: R8. The counter of blocks is reset only by the stats logging thread (`Server.hs:495-498`, `Server.hs:558`). With stats logging off, the quota is never reset.
  - Reset it at midnight UTC in its own thread (recommended): the control port and the panel then share one daily quota.
  - Keep the reset in the stats thread: the panel shows "Blocks today" only when stats logging is on.
