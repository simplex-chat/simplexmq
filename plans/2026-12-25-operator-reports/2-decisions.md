# Decisions

Reports:

- D1 (R1). A reported queue without reports must not exist, and this is enforced by the database schema. 2026-12-25, conversation, message 54352.
- D2 (R2). The Block dialog inherits its default reason from the reports of the link. 2026-12-25, conversation, message 54352.
- D3 (R3). Reports have a boolean flag "submitted by operator"; its JSON name is `fromAdmin`. 2026-12-25, conversation, messages 54352 and 54391.
- D4 (R4). A link added by the operator also gets a report with the date. 2026-12-25, conversation, message 54325.
- D6 (Q10). The schema rule of D1 is a foreign key from `reported_queues (reported_queue_id, last_report_id)` to `queue_report_queues (reported_queue_id, queue_report_id)`, checked at commit; the memory store keeps the reports of a queue as `NonEmpty`. 2026-12-25, sh, conversation.
- D7 (Q11). The deletion of the last report, or Delete all reports, deletes the reported queue in every list; the link leaves the lists, and a blocked queue stays blocked. 2026-12-25, sh, conversation.
- D8 (Q12, Q20). The report of the operator has the reason chosen in one Reason select on the Add links tab, with Spam, Content and Other; it applies to Review and Review all of every link on the tab; Review buttons are disabled until a reason is chosen; Block keeps its own dialog. 2026-12-25, sh, conversation.
- D9 (Q13). At the migration, and at the restore of an old store log, a reported queue without reports gets a report of the operator with reason Other, dated with its last status change. 2026-12-25, sh, conversation.
- D10 (Q14, Q21). The Block dialog preselects the reason of the newest report that says Spam or Content; reports with Other are skipped; for several links, a reason is preselected only when all links have the same one; otherwise nothing is preselected and Block is disabled until a reason is chosen. 2026-12-25, sh, conversation.
- D11 (Q18). Review and Block on Add links always add a report of the operator, also for a queue with reports of people. 2026-12-25, sh, conversation.
- D12 (Q19). The report of the operator is not new. 2026-12-25, sh, conversation.
- D13. `queue_reports` holds the reports, one record for each submission: `queue_report_id`, `reason`, `comment`, `reported_at`, `from_admin`. The table `queue_report_queues` has only `queue_report_id` and `reported_queue_id` and links reports and reported queues, many to many. Existing data is migrated. 2026-12-25, ep, conversation, messages 54499 and 54508.
- D14 (Q33). Every block on the admin page, also Block in the lists and Block selected, adds a report of the operator, with a reason, a comment and `from_admin`. 2026-12-25, ep, conversation, message 54512.
- D15. After a restore, the next report number is greater than every restored report ID and every restored status report ID. 2026-12-25, ep, conversation, message 54515.
- D16. A report has up to 20 links; this replaces the limit of 10 of D25 and D29 of the plan of 2026-12-19. 2026-12-25, ep, conversation, message 54563.

Delivery:

- D5 (Q8). The reports changes and the webhook are delivered in one pull request. 2026-12-25, conversation.
