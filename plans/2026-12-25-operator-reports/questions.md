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
- Q22. Several links, some without a Spam or Content report. Settled by D10: such links do not have the same reason as the others, so nothing is preselected.
- Q23. Block on Add links. Settled by D8: Block keeps its own dialog, and its reason is preselected from the reports (D10); the Reason select of the tab is not used.

## Built, unconfirmed

- Q21. Q10 says the Block reason is read from the newest report through `last_report_id`; Q14 says the newest report with Spam or Content, which can be an older report. Built: the newest report with Spam or Content, with its own query. Option: the newest report only, so a newest report with Other preselects nothing.
- Q24. Form of the Reason select on Add links (D8). Built: a select "Reason" below the links field, empty at first, with Spam, Content and Other; the choice is kept until the operator logs out. Options: radio buttons as on `/report`; placement in the row of Review all.
- Q25. Block dialog without a preselected reason (D10). Built: the Reason select starts with an empty option. Option: a text such as "Choose a reason".
- Q26. "Operator" in the reports (D3). Built: `Operator · <reason> · <time>`. Option: another place or text.
- Q27. Texts of deletion (D7). Built: unchanged texts, "The link will stay blocked." for a blocked link; after the deletion of all reports, or of the last report, the list of the link is opened in every list. Option: a text that the link leaves the Blocked list and is found again through Add links.
- Q28. Records of the old server written since its last start are replayed with the rules of D7: a queue of In review, Reported again, Processed or Blocked whose last or all reports were deleted there is deleted, instead of getting a report of the operator (D9). Records written before the last start of the old server are compacted and get the report of D9. Option: a separate store log record for the deletion of a reported queue, so that old records keep their meaning.
- Q29. Names in the admin JSON. Built: `addLink` with `[link, reason]`, a new command `blockLink` with `[link, info]`, and `reportReason` of a link. Option: other names.
- Q30. Fields of the report of the operator (D4). Built: empty comment; the date is the time of the action. Option: a comment field on Add links.
- Q31. Down migration. Built: the reports of the operator added by the migration stay as reports with reason Other and the flag is dropped. Option: the down migration deletes them.
- Q32. Review or Block of a link whose queue is found only through its reported queue, for example after its link data was deleted. Built: a report of the operator is added as for other links (D11). Option: no report for such links.
- Q33. Block in the lists, Block selected, and blocks of the control port. Built: no report of the operator, as Q18 names only Add links; a block of the control port still creates no reported queue. Option: a report of the operator for every block of the admin page.
