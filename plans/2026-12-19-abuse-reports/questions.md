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
- Q6. Whether the server keeps the link of each reported link and the panel shows it (R14).
  - Around it: the link data on the server is encrypted with a key derived from the link, so the panel needs the link key to show the profile. The reporter sends the whole link with the report.
  - Keep the link and show it (recommended, built): the operator can open the group or channel to check its content.
  - Keep the link key only for the profile, and do not show the link.
- Q7. How long a blocked link stays in the panel.
  - Around it: reports are deleted 30 days after the decision that follows them, and the link leaves the panel with its last report.
  - Keep a blocked link with its reports until 30 days after it is unblocked (recommended): an operator can unblock a mistake in the panel at any time, and the status links work as long.
  - Delete as now: a blocked link leaves the panel after 30 days and is unblocked from the control port.
- Q8. The heading font of the pages.
  - Around it: the GT Walsheim folder of simplex-chat has a README: "these fonts are not free open-source and cannot be re-used in other projects". The server binary embeds the pages, and every operator distributes them. Manrope is under the SIL Open Font License; its licence is added beside the files.
  - Manrope for headings too (recommended): the gradient and sizes stay; the heading face changes.
  - GT Walsheim, once you confirm that its licence covers the server binary.

## Details

- Q4. Which servers a client notice of a block applies to.
  - Around it: R8 and the panel option "Prevent the owner's app from creating new links". The agent keeps one notice for all preset servers (`Agent.hs:1190-1200`): a notice from a preset server applies to link creation on all preset servers.
  - Keep the option for every server (recommended): the panel says where it applies, as the mockup shows.
  - Hide the option on preset servers: the notice stays a command-line choice there.
- Q5. When the daily block quota is reset.
  - Around it: R8. The counter of blocks is reset only by the stats logging thread (`Server.hs:495-498`, `Server.hs:558`). With stats logging off, the quota is never reset.
  - Reset it at midnight UTC in its own thread (recommended): the control port and the panel then share one daily quota.
  - Keep the reset in the stats thread: the panel shows "Blocks today" only when stats logging is on.
