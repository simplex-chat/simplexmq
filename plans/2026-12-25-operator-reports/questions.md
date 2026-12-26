# Questions

Q8 and Q10 to Q20 are numbered as on the design page. Each question below "Built, unconfirmed" is built as described and needs confirmation before the merge; another answer changes the pull request.

## Decided

- Q8. Pull requests. Decided by sh on 2026-12-25: one pull request with the reports changes and the webhook (D5).
- Q10. Schema rule. Decided by sh on 2026-12-25: foreign key (D6).
- Q11. Delete of the last report. Decided by sh on 2026-12-25: the link leaves the lists (D7). This replaces R8 and D33 of the plan of 2026-12-19, where a blocked link stays in Blocked when its reports are deleted.
- Q12. Reason of the report of the operator. Decided by sh on 2026-12-25: chosen on Add links (D8).
- Q13. Reported queues without reports at the upgrade. Decided by sh on 2026-12-25: each gets a report of the operator, reason Other, dated with its last status change (D9).
- Q14. Reason preselected in the Block dialog. Decided by sh on 2026-12-25: the newest report; for several links with different reasons, nothing is preselected (D10).
- Q18. Report of the operator for a link with reports of people. Decided by sh on 2026-12-25: always (D11).
- Q19. The report of the operator in the counts. Decided by sh on 2026-12-25: not new (D12).
- Q20. Place of the reason on Add links. Decided by sh on 2026-12-25: one select on the tab (D8).
- Q21. Which report preselects the Block reason. Decided by sh on 2026-12-25: the newest report that says Spam or Content; reports with Other are skipped (D10).
- Q22. Several links, some without a Spam or Content report. Settled by D10: such links do not have the same reason as the others, so nothing is preselected.
- Q23. Block on Add links. Settled by D8: Block keeps its own dialog, and its reason is preselected from the reports (D10); the Reason select of the tab is not used.
- Q28. Old store log records that leave a queue without reports: the deletion of the last report of a queue outside New, and Delete all reports of a blocked queue that exists. Settled by D9: the old server kept such a queue with 0 reports, so at the restore it gets a report of the operator. The same records for a queue in New, or for a queue that is not blocked, delete it, as on the old server.
- Q33. Block in the lists, Block selected, and blocks of the control port. Decided by ep on 2026-12-25: every block on the admin page adds a report of the operator with a reason and a comment (D14). A block of the control port still creates no reported queue.
- Q34. Delete on a queue's page. Decided by ep on 2026-12-25: a report is deleted only on its own page, for all its queues (D21, D23).
- Q35. A report left without links. Decided by ep on 2026-12-25: it is kept (D20).
- Q36. Page of a report. Decided by ep on 2026-12-25: `#report=<id>` shows the report and its links (D18).
- Q37. Review all and Block all on Add links. Decided by ep on 2026-12-25: one report of the operator (D19).
- Q45. Delete all reports. Decided by ep on 2026-12-25: replaced by "Remove from all reports" on the queue's page (D21, D22).
- Q54. Storage of reports without links. Decided by sh on 2026-12-25: when the limit of 200 links of a queue removes the last link of a report, the report is deleted (D25).
- Q56. Report ID sent with each further link of Review all, Block all and Block selected. Settled by D37: all links are sent in one request.
- Q64. `link` of a queue. Decided by sh on 2026-12-26: the link saved for the reported queue (D31).
- Q65. Time of the call. Decided by sh on 2026-12-26: Review all, Block all and Block selected send one request, and a call is due as soon as its report is complete (D37).

## Built, unconfirmed

Reports without links:

- Q55. A report without links is found only by its address `#report=<id>`. Built: no list of such reports. Option: a list of reports without links.

Admin page:

- Q24. Form of the Reason select on Add links (D8). Built: a select "Reason" below the links field, empty at first, with Spam, Content and Other; the choice is kept until the operator logs out. Options: radio buttons as on `/report`; placement in the row of Review all.
- Q25. Block dialog without a preselected reason (D10). Built: the Reason select starts with an empty option. Option: a text such as "Choose a reason".
- Q26. "Operator" in the reports (D3, D24). Built: `Operator · <reason> · <time>`, on a queue's page and on a report's page. Option: another place or text.
- Q38. Comment in the Block dialog (D14). Built: a Comment field, optional, up to 1000 characters as on `/report`. Option: a required comment.
- Q39. Block selected (D14). Built: one report of the operator linked to all blocked queues, as D19. Option: one report for each queue.
- Q40. Comment on Add links (D14). Built: one Comment field for the page, optional, below its Reason select; Review and Block there use it as the comment of their report; the Block dialog opened there starts with that comment. Option: the comment of the dialog is empty.
- Q46. Status and counts (D17). Built: the status belongs to the queue; the counts of a queue are the reports that include it, all of them and those since its last status change. Option: other counts.
- Q47. Reports on a queue's page (D18, D21). Built: each report shows "New" when it is new, its reason, time and comment, and a link "Open report" to `#report=<id>`. Option: another text of the link.
- Q48. Report page (D18). Built: "Back to the list", which opens New; the reason, time, comment and "Operator" mark of the report; the button "Delete report"; each link of the report with its profile, list and the actions of a link in a list; "No links in this report." for a report without links. Option: another layout.
- Q49. "Remove from all reports" (D21, D22). Built: the button on a queue's page; a confirmation with the heading "Remove from all reports?", the text "The link will be removed from all its reports and will leave the lists. The reports will stay." followed by "The link will stay blocked." for a blocked link or "The link itself will not be deleted or blocked." for another link, and the button "Remove from all reports"; afterwards, the list of the link is opened. Option: other texts.
- Q50. "Delete report" (D21, D23). Built: a confirmation with the heading "Delete this report?", the text "The report will be deleted for all its links. A link left without reports will leave the lists; a blocked link will stay blocked.", the warning "A deleted report cannot be restored." and the button "Delete report"; afterwards, the list New is opened. Option: other texts.
- Q42. A comment longer than 1000 characters in an admin command (Q38, Q40). Built: the comment is cleaned as on `/report`, then a longer one is refused with the error "The comment is longer than 1000 characters.", the text of `/report`. Option: the comment is cut.
- Q29. Names in the admin JSON. Built: `addLinks` with `[links, reason, comment]`, which replaces `addLink`; `block` with `[links, info, comment]`, which replaces `block` with a queue ID; `getReport` and `deleteReport` with a report ID; `removeFromReports` with a queue ID, which replaces `deleteReports`; responses `linkErrors` and `report`; `reportReason` of a link. Option: other names.
- Q71. Size of one request (D37). Block selected can send every shown link of a list, 100 or more. Built: the limit of 64 KB of a request is kept, so links with a total length above it, such as many full links of up to 4096 characters, are refused, and the page shows "Server error: 413.". Option: a larger limit for admin requests.
- Q69. Results of one request with several links (D37). Built: `linkErrors` lists each failed link with its error, which the page shows as before, one line per link; a link that fails for the block quota stops the request, and the further links are not processed, as the page stopped before. Option: the further links get an error each.

Reports and links:

- Q30. Date of the report of the operator (D4). Built: the time of the action. Option: another date.
- Q32. Review or Block of a link whose queue is found only through its reported queue, for example after its link data was deleted. Built: a report of the operator is added as for other links (D11). Option: no report for such links.
- Q43. A report linked to a queue whose status changed after the report was made, for example a form whose queues are reported while the operator acts. Built: the link is counted, but not as new, as the status change records the last report ID of the server. Option: it is counted as new.
- Q52. Limit of D16. Built: the limit counts the entered links, also two links of one queue; the same limit applies to Add links. Option: distinct queues are counted.
- Q57. A block whose report is then refused by the store, for example after a database error. Built: the queue stays blocked without the report, and the error is shown. Option: the block is undone.

Store and upgrade:

- Q41. Store log records (D17). Built: `RNEW` adds a report, `RLINK` links it to a queue, `RDROP` deletes a report, `RUNLINK` removes a queue from all its reports, and `RLAST` keeps the last report ID, so that the ID of a deleted report is not given again after a restart. The records `REPORT`, `RREMOVE` and `RDELETE` are only read from old store logs, with the meaning they had on the old server. Option: other names.
- Q31. Down migration. Built: the reports of the operator stay as reports with their reason, the flag is dropped, each link becomes a row of its queue with a new ID in the order of the reports, `status_report_id` of each queue is set to its newest row made before the status change, and a report without links is deleted; the counts of the queues are kept. Option: the down migration deletes the reports of the operator.
- Q58. Import of a store log into PostgreSQL. Built: reports keep their IDs, and reported queues get new IDs, as before this change, so a saved address `#reports=<id>` can open another queue. Option: reported queues keep their IDs.
- Q44. Schema dump test. Built: the down migration of `20261225_operator_reports` is in the list of migrations whose down schema is not compared, as `reported_queue_id` returns at the end of `queue_reports`; the other entries of that list have a comment, this one has none, as comments need approval. Option: the down migration rebuilds `queue_reports` with its old column order.

Webhook:

- Q59. Reports saved before the upgrade (D28). Built: they are marked sent by the migration and at the restore of old store logs, so the upgrade sends no backlog. Option: they are sent after the upgrade.
- Q60. Reports made while `report_webhook` is unset (D28, D35). Built: they are marked sent when they are saved, so a webhook set later sends no backlog. Option: they are sent when the webhook is set.
- Q61. A report deleted before its call (D26). Built: it gets no call. A report whose links were all removed by "Remove from all reports" is sent with an empty `queues`. Option: such a report gets no call.
- Q62. Time of `link` and `content` (D30, D31). Built: they are read when the call is sent; when the queue of a link no longer exists, `content` is left out. Option: they are saved with the report.
- Q63. A URL setting with an empty port, such as `https://host:/x` (D35). Built: the server stops at start with the error "empty port", for `report_webhook` and `resolver_endpoint`. Option: the default port is used.
- Q70. A restart while the links of a report are saved (D37). A report is saved as sent and is marked unsent in one step after its last link. Built: a report cut off mid-form or mid-request keeps the links saved so far and gets no call. Option: such a report is sent after the restart with the links saved so far.
- Q66. Names (D28). Built: the column `webhook_sent`, the migration `20261226_report_webhook`, the store log token `unsent` in `RNEW` and the records `RSENT` and `RUNSENT`, the settings comments "Each new report is sent to this address as a JSON POST request, retried until it is accepted." and "Authorization of these requests: basic <user>:<password> or bearer <token>. http is allowed with it only to localhost." Option: other names or texts.
- Q67. Errors of `validateUrl` (D35). Built: the texts name "the auth setting" in place of `resolver_auth`, as the function checks both settings: "userinfo (user:pass@) not allowed; put credentials in the auth setting" and "http with the auth setting on a non-loopback host not allowed (the Authorization header would travel in cleartext); use https, or drop the auth setting". Option: each text names its own setting.
- Q68. A call accepted by the receiver whose sent mark is then not saved, for example after a database error (D27). Built: the call is sent again. Option: the mark is retried without a new call.
