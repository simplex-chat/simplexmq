# Questions

Q8 and Q10 to Q20 are numbered as on the design page. Each question below "Built, unconfirmed" is built as described and needs confirmation before the merge; another answer changes the pull request.

## Decided

- Q8. Pull requests. Decided by sh on 2026-12-25: one pull request with the reports changes and the webhook (D5).
- Q10. Schema rule. Decided by sh on 2026-12-25: foreign key (D6).
- Q11. Delete of the last report, and Delete all reports. Decided by sh on 2026-12-25: the link leaves the lists (D7). This replaces R8 and D33 of the plan of 2026-12-19, where a blocked link stays in Blocked when its reports are deleted.
- Q12. Reason of the report of the operator. Decided by sh on 2026-12-25: chosen on Add links (D8).
- Q13. Reported queues without reports at the upgrade. Decided by sh on 2026-12-25: each gets a report of the operator, reason Other, dated with its last status change (D9).
- Q14. Reason preselected in the Block dialog. Decided by sh on 2026-12-25: the newest report; for several links with different reasons, nothing is preselected (D10).
- Q18. Report of the operator for a link with reports of people. Decided by sh on 2026-12-25: always (D11).
- Q19. The report of the operator in the counts. Decided by sh on 2026-12-25: not new (D12).
- Q20. Place of the reason on Add links. Decided by sh on 2026-12-25: one select on the tab (D8).
- Q21. Which report preselects the Block reason. Decided by sh on 2026-12-25: the newest report that says Spam or Content; reports with Other are skipped (D10).
- Q22. Several links, some without a Spam or Content report. Settled by D10: such links do not have the same reason as the others, so nothing is preselected.
- Q23. Block on Add links. Settled by D8: Block keeps its own dialog, and its reason is preselected from the reports (D10); the Reason select of the tab is not used.
- Q33. Block in the lists, Block selected, and blocks of the control port. Decided by ep on 2026-12-25: every block on the admin page adds a report of the operator with a reason and a comment (D14). A block of the control port still creates no reported queue.

## Built, unconfirmed

- Q24. Form of the Reason select on Add links (D8). Built: a select "Reason" below the links field, empty at first, with Spam, Content and Other; the choice is kept until the operator logs out. Options: radio buttons as on `/report`; placement in the row of Review all.
- Q25. Block dialog without a preselected reason (D10). Built: the Reason select starts with an empty option. Option: a text such as "Choose a reason".
- Q26. "Operator" in the reports (D3). Built: `Operator · <reason> · <time>`. Option: another place or text.
- Q27. Texts of deletion (D7). Built: unchanged texts, "The link will stay blocked." for a blocked link; after the deletion of all reports, or of the last report, the list of the link is opened in every list. Option: a text that the link leaves the Blocked list and is found again through Add links.
- Q28. Records of the old server written since its last start are replayed with the rules of D7: a queue of In review, Reported again, Processed or Blocked whose last or all reports were deleted there is deleted, instead of getting a report of the operator (D9). Records written before the last start of the old server are compacted and get the report of D9. Option: a separate store log record for the deletion of a reported queue, so that old records keep their meaning.
- Q29. Names in the admin JSON. Built: `addLink` with `[link, reason, comment, report ID]`; `block` with `[link, info, comment, report ID]`, which replaces `block` with a queue ID; `getReport` with a report ID; responses `reportAdded` and `report`; `reportReason` of a link. Option: other names.
- Q30. Date of the report of the operator (D4). Built: the time of the action. Option: another date.
- Q31. Down migration. Built: the reports of the operator stay as reports with reason Other, the flag is dropped, and a report linked to several queues becomes one copy for each queue. Option: the down migration deletes the reports of the operator.
- Q32. Review or Block of a link whose queue is found only through its reported queue, for example after its link data was deleted. Built: a report of the operator is added as for other links (D11). Option: no report for such links.
- Q34. Delete on a queue's page (D13). Built: Delete of a report removes only the link of that queue; Delete all reports removes all links of that queue; D7 applies to a queue left without links. Option: the report is deleted for all its queues.
- Q35. A report left without links (D13). Built: it is deleted. Option: it is kept and shown on its page.
- Q36. Page of a report (D13). Built: the address `#report=<id>` shows the reason, comment, time and the operator mark of the report, and each of its queues with profile, list and the actions of the queue's own view; each report on a queue's page has a link "Open report". `#reports=<queue ID>` is unchanged. Option: another address or placement of the link.
- Q37. Review all and Block all on Add links (D13). Built: one report of the operator linked to all those queues; a single Review or Block creates one report with one link. Option: one report for each queue.
- Q38. Comment in the Block dialog (D14). Built: a Comment field, optional, up to 1000 characters as on `/report`. Option: a required comment.
- Q39. Block selected and Block all (D14). Built: one report of the operator linked to all blocked queues, as Q37. Option: one report for each queue.
- Q40. Comment on Add links (D14). Built: one Comment field for the page, optional, below its Reason select; Review and Block there use it as the comment of their report; the Block dialog opened there starts with that comment. Option: the comment of the dialog is empty.
- Q41. Store log of links (D13). Built: `REPORT` adds a report with its first link and `RLINK` adds a further link, so a record of an old store log keeps its meaning. Option: a record of the report alone and a record for each link.
- Q42. A comment longer than 1000 characters in an admin command (Q38, Q40). Built: the command is refused with the error "The comment is longer than 1000 characters.", the text of `/report`. Option: the comment is cut.
- Q43. A report linked to a queue whose status changed after the report was made, for example a form whose queues are reported while the operator acts. Built: the link is counted, but not as new. Option: it is counted as new.
- Q44. Schema dump test. Built: the down migration of `20261225_operator_reports` is in the list of migrations whose down schema is not compared, as `reported_queue_id` returns at the end of `queue_reports`; the other entries of that list have a comment, this one has none, as comments need approval. Option: the down migration rebuilds `queue_reports` with its old column order.
