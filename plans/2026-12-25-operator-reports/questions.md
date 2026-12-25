# Questions

Q8 and Q10 to Q20 are numbered as on the design page. Each one marked "built" is built as recommended and needs confirmation before the merge; another answer changes the pull request.

## Decided

- Q8. Pull requests. Decided by sh on 2026-12-25: one pull request with the reports changes and the webhook (D5).

## Built as recommended

- Q10. Schema rule (D1). Built: `reported_queues.last_report_id BIGINT NOT NULL` with a foreign key `(reported_queue_id, last_report_id)` to `queue_reports (reported_queue_id, queue_report_id)`, checked at commit; a unique constraint on these columns of `queue_reports`; the memory store keeps reports as `NonEmpty`. Option: a constraint trigger checked at commit.
- Q11. Delete of the last report, and Delete all reports. Built: the reported queue is deleted with them in every list; a blocked queue stays blocked and leaves the Blocked list. Option: the last report cannot be deleted. This replaces R8 and D33 of the plan of 2026-12-19, where a blocked link stays in Blocked when its reports are deleted.
- Q12. Report of the operator (D4). Built: reason chosen on Add links; shown as "Operator". Option: no reason (Other).
- Q13. Reported queues without reports, at the migration and when an old store log is restored. Built: a report of the operator is added, reason Other, empty comment, dated `status_at`; it is not new. Option: they are deleted.
- Q14. Reason preselected in the Block dialog (D2). Built: the reason of the newest report with Spam or Content; for several links, that reason when all links have the same one, otherwise none and Block is disabled until a reason is chosen. Option: the reason of most reports.
- Q18. Block and Review on Add links. Built: both add a report of the operator, also for a queue with reports; Block uses the reason of its dialog. Option: only for a link without reports.
- Q19. The report of the operator in the counts. Built: not new; the status changes at the same moment. Option: new, as reports of people.
- Q20. Reason on Add links. Built: one Reason field for the page; Review and Review all are enabled once it is chosen. Option: a Review dialog with Reason.

## New questions

- Q21. Q10 says the Block reason is read from the newest report through `last_report_id`; Q14 says the newest report with Spam or Content, which can be an older report. Built: Q14, with its own query. Option: the newest report only, so a newest report with Other preselects nothing.
- Q22. Several links, some without a Spam or Content report (Q14). Built: nothing is preselected unless every link has the same reason. Option: links without such a report are skipped, and the reason of the others is preselected.
- Q23. Block on Add links. Built: the reason is preselected from the reports (Q14); the Reason field of the page is not used. Option: the Reason field of the page is preselected.
- Q24. Form of the Reason field on Add links (Q20). Built: a select "Reason" below the links field, empty at first, with Spam, Content and Other; it is kept until the operator logs out. Options: radio buttons as on `/report`; placement in the row of Review all.
- Q25. Block dialog without a preselected reason (Q14). Built: the Reason select starts with an empty option. Option: a text such as "Choose a reason".
- Q26. "Operator" in the reports (Q12). Built: `Operator · <reason> · <time>`. Option: another place or text.
- Q27. Texts of deletion (Q11). Built: unchanged texts, "The link will stay blocked." for a blocked link; after the deletion of all reports, or of the last report, the list of the link is opened in every list. Option: a text that the link leaves the Blocked list and is found again through Add links.
- Q28. Records of the old server written since its last start are replayed with the rules of Q11: a queue of In review, Reported again, Processed or Blocked whose last or all reports were deleted there is deleted, instead of getting a report of the operator (Q13). Records written before the last start of the old server are compacted and get the report of Q13. Option: a separate store log record for the deletion of a reported queue, so that old records keep their meaning.
- Q29. Names in the admin JSON. Built: `addLink` with `[link, reason]`, a new command `blockLink` with `[link, info]`, and `reportReason` of a link. Option: other names.
- Q30. Fields of the report of the operator (D4). Built: empty comment; the date is the time of the action. Option: a comment field on Add links.
- Q31. Down migration. Built: the reports of the operator added by the migration stay as reports with reason Other and the flag is dropped. Option: the down migration deletes them.
- Q32. Review or Block of a link whose queue is found only through its reported queue, for example after its link data was deleted. Built: a report of the operator is added as for other links (Q18). Option: no report for such links.
- Q33. Block in the lists, Block selected, and blocks of the control port. Built: no report of the operator, as Q18 names only Add links; a block of the control port still creates no reported queue. Option: a report of the operator for every block of the admin page.
