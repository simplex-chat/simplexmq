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

## Built, unconfirmed

Escalated, with an effect on security:

- Q54. Storage of reports without links. A queue keeps up to 200 links; above that, the oldest link without a comment is removed, and by D20 its report stays. Before this change that report was deleted, so the reports of one queue were bounded. Now each form on `/report` adds a report that stays after its link is removed, so the store grows with every form, limited only by the rate limit of `/report`. Built: as D20 says, the report stays. Options:
  - the removal of the oldest link deletes a report that it leaves without links; a report left without links by "Remove from all reports" stays (recommended);
  - a limit on the number of reports without links on the server.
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
- Q42. A comment longer than 1000 characters in an admin command (Q38, Q40). Built: the command is refused with the error "The comment is longer than 1000 characters.", the text of `/report`. Option: the comment is cut.
- Q29. Names in the admin JSON. Built: `addLink` with `[link, reason, comment, report ID]`; `block` with `[link, info, comment, report ID]`, which replaces `block` with a queue ID; `getReport` and `deleteReport` with a report ID; `removeFromReports` with a queue ID, which replaces `deleteReports`; responses `reportAdded` and `report`; `reportReason` of a link. Option: other names.
- Q56. Review all, Block all and Block selected send the report ID of the first link with each further link. Built: with a report ID, the reason and comment of the command are not used; the comment length is still checked. Option: a separate command that links a report.

Reports and links:

- Q30. Date of the report of the operator (D4). Built: the time of the action. Option: another date.
- Q32. Review or Block of a link whose queue is found only through its reported queue, for example after its link data was deleted. Built: a report of the operator is added as for other links (D11). Option: no report for such links.
- Q43. A report linked to a queue whose status changed after the report was made, for example a form whose queues are reported while the operator acts. Built: the link is counted, but not as new. Option: it is counted as new.
- Q52. Limit of D16. Built: the limit counts the entered links, also two links of one queue; the same limit applies to Add links. Option: distinct queues are counted.
- Q57. A block whose report is then refused by the store, for example after a database error. Built: the queue stays blocked without the report, and the error is shown. Option: the block is undone.

Store and upgrade:

- Q41. Store log records (D17). Built: `RNEW` adds a report, `RLINK` links it to a queue, `RDROP` deletes a report, and `RUNLINK` removes a queue from all its reports. The records `REPORT`, `RREMOVE` and `RDELETE` are only read from old store logs, with the meaning they had on the old server. Option: other names.
- Q31. Down migration. Built: the reports of the operator stay as reports with their reason, the flag is dropped, a report linked to several queues becomes one copy for each queue, and a report without links is deleted. Option: the down migration deletes the reports of the operator.
- Q58. Import of a store log into PostgreSQL. Built: reports keep their IDs, and reported queues get new IDs, as before this change, so a saved address `#reports=<id>` can open another queue. Option: reported queues keep their IDs.
- Q44. Schema dump test. Built: the down migration of `20261225_operator_reports` is in the list of migrations whose down schema is not compared, as `reported_queue_id` returns at the end of `queue_reports`; the other entries of that list have a comment, this one has none, as comments need approval. Option: the down migration rebuilds `queue_reports` with its old column order.
