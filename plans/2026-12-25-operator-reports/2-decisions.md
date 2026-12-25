# Decisions

Reports:

- D1 (R1). A reported queue without reports must not exist, and this is enforced by the database schema. 2026-12-25, conversation, message 54352.
- D2 (R2). The Block dialog inherits its default reason from the reports of the link. 2026-12-25, conversation, message 54352.
- D3 (R3). Reports have a boolean flag "submitted by operator"; its JSON name is `fromAdmin`. 2026-12-25, conversation, messages 54352 and 54391.
- D4 (R4). A link added by the operator also gets a report with the date. 2026-12-25, conversation, message 54325.
- D6 (Q10). The schema rule of D1 is a foreign key from `reported_queues (reported_queue_id, last_report_id)` to `queue_reports (reported_queue_id, queue_report_id)`, checked at commit; the memory store keeps reports as `NonEmpty`. 2026-12-25, sh, conversation.
- D7 (Q11). The deletion of the last report, or Delete all reports, deletes the reported queue in every list; the link leaves the lists, and a blocked queue stays blocked. 2026-12-25, sh, conversation.
- D8 (Q12, Q20). The report of the operator has the reason chosen in one Reason select on the Add links tab, with Spam, Content and Other; it applies to Review and Review all of every link on the tab; Review buttons are disabled until a reason is chosen; Block keeps its own dialog. 2026-12-25, sh, conversation.
- D9 (Q13). At the migration, and at the restore of an old store log, a reported queue without reports gets a report of the operator with reason Other, dated with its last status change. 2026-12-25, sh, conversation.
- D10 (Q14). The Block dialog preselects the reason of the newest report with Spam or Content; for several links, a reason is preselected only when all links have the same one; otherwise nothing is preselected and Block is disabled until a reason is chosen. 2026-12-25, sh, conversation.
- D11 (Q18). Review and Block on Add links always add a report of the operator, also for a queue with reports of people. 2026-12-25, sh, conversation.
- D12 (Q19). The report of the operator is not new. 2026-12-25, sh, conversation.

Delivery:

- D5 (Q8). The reports changes and the webhook are delivered in one pull request. 2026-12-25, conversation.
