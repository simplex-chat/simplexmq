# Decisions

- D1. A report goes only to the server that hosts the link. 2026-12-19.
- D2. The pages are server-rendered forms, in the style of the server information page with its theme switch. 2026-12-20.
- D3. `/report` and `/admin`, each with a page and a POST; `POST /admin` takes one command type and returns one response type. 2026-12-20.
- D4. The reporter sees only the link; the operator also sees the link content. 2026-12-20.
- D5. The reason is a `BlockingReason` or "Other". 2026-12-20.
- D6. Lists: New, In review, Blocked and Processed; Processed holds dismissed and unblocked links; Delete removes a record. 2026-12-20.
- D7. Protocol and apps are unchanged. 2026-12-20.
- D8. Haskell tests replace the mock server and the browser tests. 2026-12-20.
- D9. Alerts about new reports in a chat follow as a separate change. 2026-12-20.

Details:

- D10. Only short links are accepted.
- D11. Reports are accepted when `admin_password` is not set.
- D12. A blocked link is not deleted; it is unblocked first.
- D13. One password for all operators of a server.
- D14. The routes are served on every web port of the server.
