# Decisions

- D1. A report goes only to the server that hosts the link. 2026-12-19.
- D2. The pages are server-rendered forms, in the style of the server information page with its theme switch. 2026-12-20.
- D3. `/report` and `/admin`, each with a page and a POST; `POST /admin` takes one command type and returns one response type. 2026-12-20.
- D4. The reporter sees only the link; the operator also sees the link content. 2026-12-20.
- D5. The reason is a `BlockingReason` or "Other". 2026-12-20.
- D6. Lists: New, In review, Blocked and Processed; Processed holds dismissed and unblocked queues; Delete removes the reports of a queue. 2026-12-20.
- D7. Protocol and apps are unchanged. 2026-12-20.
- D8. Haskell tests replace the mock server and the browser tests. 2026-12-20.
- D9. Alerts about new reports in a chat follow as a separate change. 2026-12-20.
- D15. Reports are part of the queue store: tables with PostgreSQL, records of the store log with the memory store. 2026-12-20.
- D16. Reports are kept after the queue is deleted. 2026-12-20.
- D17. The operator sees reported queues with report counts and opens all reports of a queue. 2026-12-20.
- D18. At most 200 reports are stored per queue. 2026-12-20.
- D19. A queue has two report counts: total and since the last decision. A dismissed or unblocked queue keeps its status when reported again and is listed in Reported again. 2026-12-20.
- D20. Throttling of reports by IP address and by network follows after the MVP. 2026-12-20.
- D21. Reported queues have sequential IDs; the recipient ID is set to NULL when the queue is deleted, and the reported link is kept. 2026-12-21.
- D22. Throttling as in the store service of simplex-chat: 5 reports a minute per address (IPv4, IPv6 /64), 30 per network (IPv4 /24, IPv6 /48). 2026-12-21.

Details:

- D10. Only short links are accepted.
- D11. Reports are accepted when `admin_password` is not set.
- D12. A blocked queue is not deleted; it is unblocked first.
- D13. One password for all operators of a server.
- D14. The routes are served on every web port of the server.
