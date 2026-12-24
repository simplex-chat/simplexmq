# Decisions

Reports:

- D1. A report goes only to the server that hosts the link. 2026-12-19.
- D4. The reporter sees only the link; the operator also sees the link content. 2026-12-20.
- D44. The link content shown to the operator is read without checking the signatures of the link data. 2026-12-22.
- D5. The reason is a `BlockingReason` or "Other". 2026-12-20. `BRContent` is shown as "Content" in the reasons and in `/admin`, and in full in the blocked message. 2026-12-21.
- D7. Protocol and apps are unchanged. 2026-12-20.
- D9. Operators are alerted about new reports by their monitoring, from a Prometheus metric with the number of reported links in each list. 2026-12-21.
- D20. Reports are throttled by IP address and by network in the first version. 2026-12-21.
- D22. Throttling as in the store service of simplex-chat: 5 reports a minute per address (IPv4, IPv6 /64), 30 per network (IPv4 /24, IPv6 /48). 2026-12-21.

Public pages:

- D2. `/report` is a server-rendered form, in the style of the server information page with its theme switch. 2026-12-20.
- D23. The link page has the report link at all widths, and warns before `/report` is opened. 2026-12-21.
- D24. Public pages have no admin scripts and are the same for the operator. 2026-12-21.
- D25. A report has up to 10 links, one per line; with more, a warning is shown and "Send report" is disabled. 2026-12-21.
- D26. The report page shows the operator's SimpleX address, email and GPG key: the complaints contacts, else the administrative contacts, else no section. 2026-12-21.
- D42. Links of the public pages to another host open in a new tab; links to the server's own site, `mailto:` and `simplex:` links open in the same tab. 2026-12-22.

Admin page:

- D3. `POST /admin` takes one command type and returns one response type. 2026-12-20.
- D27. `/admin` is a single-page application at one address; only the part after `#` changes. It uses no cookies. 2026-12-21.
- D28. An optional page token in the ini file is required to open the page and in every admin request. The password is still required. The token stays in the address and is not stored by the page. 2026-12-21.
- D34. Password attempts are limited to 3 an hour per address and per network. 2026-12-21.
- D6. Lists: New, In review, Blocked and Processed; Processed holds dismissed and unblocked queues. 2026-12-20.
- D17. The operator sees reported queues with report counts and opens all reports of a queue. 2026-12-20.
- D29. The operator adds links received elsewhere on a page of `/admin`, up to 10 at once, and sees their content before acting. 2026-12-21.
- D30. All actions look like links; images are 48 px wide. 2026-12-21.
- D35. Pictures of links are blurred until pointed to. 2026-12-21.
- D37. "Deleted" is shown only to the operator, for links with reports. Everyone else sees that the link does not exist. 2026-12-21.
- D36. The short description and the description are both shown. 2026-12-21.
- D31. Block is confirmed once, Delete twice. 2026-12-21.
- D40. A link is blocked with a notice of 1 day, 1 week, 1 month or 1 year, or without a notice; 1 week is the default. 2026-12-21.
- D41. The daily block quota is reset at 0:00 UTC, with and without the statistics log. 2026-12-21.
- D43. Links of a list are selected and blocked in one step; the blocks left today are shown in the bar and in the Block confirmation. The quota is unchanged. 2026-12-22.
- D32. Each report can be deleted, and new reports are marked. 2026-12-21.
- D33. Reports of blocked links can be deleted. 2026-12-21.

Store:

- D15. Reports are part of the queue store: tables with PostgreSQL, records of the store log with the memory store. 2026-12-20.
- D16. Reports are kept after the queue is deleted. 2026-12-20.
- D18. At most 200 reports are stored per queue. Above it, the oldest report without a comment that is older than 72 hours is dropped, else the oldest report. Both report counts stay. 2026-12-21.
- D38. Reports are accepted for any number of links. 2026-12-21.
- D19. A queue has two report counts: total and since the last decision. A dismissed or unblocked queue keeps its status when reported again and is listed in Reported again. 2026-12-20.
- D21. Reported queues have sequential IDs; the recipient ID is set to NULL when the queue record is removed, and the reported link is kept. 2026-12-21; foreign key 2026-12-22.

Tests:

- D8. Haskell tests replace the mock server and the browser tests. 2026-12-20.

Details:

- D10. Short and full contact links are accepted, with any domain and with `simplex:`; invitation links are not. 2026-12-21.
- D39. For full links of queues without a mode, the operator is warned to verify the link by connecting to it. 2026-12-21.
- D11. Reports are accepted when `admin_password` is not set.
- D13. One password for all operators of a server.
- D14. The routes are served on every web port of the server.
