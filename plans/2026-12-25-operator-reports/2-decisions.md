# Decisions

Reports:

- D1 (R1). A reported queue without reports must not exist, and this is enforced by the database schema. 2026-12-25, conversation, message 54352.
- D2 (R2). In the Block dialog, the default reason is taken from the reports of the link. 2026-12-25, conversation, message 54352.
- D3 (R3). Reports have a boolean flag "submitted by operator"; its JSON name is `fromAdmin`. 2026-12-25, conversation, messages 54352 and 54391.
- D4 (R4). A link added by the operator also gets a report with the date. 2026-12-25, conversation, message 54325.
- D6 (Q10). The schema rule of D1 is a foreign key from `reported_queues (reported_queue_id, last_report_id)` to `queue_report_queues (reported_queue_id, queue_report_id)`, checked at commit; the memory store keeps the reports of a queue as `NonEmpty`. 2026-12-25, sh, conversation.
- D7 (Q11). A reported queue whose last report is deleted is deleted in every list; the link leaves the lists, and a blocked queue stays blocked. This replaces R8 and D33 of the plan of 2026-12-19, where a blocked link with its reports deleted stays in Blocked. 2026-12-25, sh, conversation.
- D8 (Q12, Q20). The report of the operator has the reason chosen in one Reason select on the Add links tab, with Spam, Content and Other; it applies to Review and Review all of every link on the tab; Review buttons are disabled until a reason is chosen; Block is confirmed in its own dialog. 2026-12-25, sh, conversation.
- D9 (Q13). At the migration, and at the restore of an old store log, a reported queue without reports gets a report of the operator with reason Other, dated with its last status change. 2026-12-25, sh, conversation.
- D10 (Q14, Q21). In the Block dialog, the reason of the newest report with the reason Spam or Content is preselected; reports with Other are skipped; for several links, a reason is preselected only when all links have the same one; otherwise nothing is preselected and Block is disabled until a reason is chosen. 2026-12-25, sh, conversation.
- D11 (Q18). Review and Block on Add links always add a report of the operator, also for a queue with reports of people. 2026-12-25, sh, conversation.
- D12 (Q19). The report of the operator is not new. 2026-12-25, sh, conversation.
- D13. `queue_reports` holds the reports, one record for each submission: `queue_report_id`, `reason`, `comment`, `reported_at`, `from_admin`. The table `queue_report_queues` has only `queue_report_id` and `reported_queue_id` and links reports and reported queues, many to many. Existing data is migrated. 2026-12-25, ep, conversation, messages 54499 and 54508.
- D14 (Q33). Every block on the admin page, also Block in the lists and Block selected, adds a report of the operator, with a reason, a comment and `from_admin`. 2026-12-25, ep, conversation, message 54512.
- D15. After a restore, the next report number is greater than every restored report ID and every restored status report ID. 2026-12-25, ep, conversation, message 54515.
- D16. A report has up to 20 links; this replaces the limit of 10 of D25 and D29 of the plan of 2026-12-19. 2026-12-25, ep, conversation, message 54563.
- D17. A report is what a person submits, and a queue is a queue; a report has one or more queues, and a queue can be in several reports. Code, records and tests whose only purpose is the earlier model are removed; the upgrade loads old data. 2026-12-25, ep, conversation, message 54528.
- D18 (Q36). The address `#report=<id>` shows the report and its links. 2026-12-25, ep, conversation, message 54524.
- D19 (Q37). Review all and Block all on Add links create one report of the operator. 2026-12-25, ep, conversation, message 54524.
- D20 (Q35). A report left without links is kept. 2026-12-25, ep, conversation, message 54524.
- D21 (Q34). A report is deleted only on its page `#report=<id>`, also when it is shown in the list of reports on a queue's page. The queue's page has an action that removes the queue from all its reports, in place of the earlier action that deleted all reports of a queue: all links of that queue are removed, its record is deleted, a blocked queue stays blocked, and the reports stay. 2026-12-25, ep, conversation, message 54536.
- D22. With that action, the queue is removed from all its reports at once; its confirmation states that the link leaves the lists and that a blocked link stays blocked. 2026-12-25, ep, conversation, message 54555.
- D23. With the deletion of a report, all its links are removed, and the record of every queue left without reports is deleted. 2026-12-25, ep, conversation, message 54559.
- D24. Tables and code keep their names. Visible texts never say "queue report": a submission is a "report", "user report" is said only where needed, and a report of the operator is marked "Operator". 2026-12-25, ep, conversation, messages 54541 and 54546.
- D25 (Q54). A report whose last link is removed under the limit of 200 links of a queue is deleted, as before this change; a report left without links by the removal of a queue from all its reports stays (D20). 2026-12-25, sh, conversation.
- D38. The comment of a report of the operator is optional, on Add links and in the Block dialog. 2026-12-25, sh, design page.
- D39. The limit of D16 counts the links as typed, so two links of one queue count as two; the links field of Add links has the same limit. 2026-12-25, sh, design page.

Webhook:

- D26 (R15). Each report gets one webhook call: a form submitted on `/report`, or a report of the operator on the admin page. The call has all the saved links of the report. One worker sends the calls one at a time, oldest first. 2026-12-25, ep, conversation, messages 54221 and 54352.
- D27 (R16). Each call is retried until the receiver accepts it with a 2xx status, with `withRetryInterval` of Agent/RetryInterval.hs: initial interval 5 s, `increaseAfter` 0, maximal interval 10 min, as Notifications/Server/Env.hs uses it. 4xx responses are retried too. 2026-12-25, ep, message 54221; sh, conversation.
- D28 (R16). Calls survive a restart. Each report has a "sent" mark in PostgreSQL and in the store log, set when its call is accepted; after a restart, the worker continues with the oldest unsent report. 2026-12-25, sh, conversation.
- D29 (R15). The request is a POST with the JSON body `{"report": {"id", "queues": [{"link", "content"}], "reason", "comment", "fromAdmin", "reportedAt"}}`; `reason` is `"spam"`, `"content"` or `"other"`; `reportedAt` is a UTC time such as `"2026-12-25T10:20:00Z"`. The server host is left out of the body. 2026-12-25, ep, messages 54391 and 54485; sh, conversation.
- D30 (R15). `content` is the profile of the link, the LinkContent of Server/Reports.hs without `image`: `displayName`, `fullName`, `shortDescr`, `description` and `message`. It is left out when the link has no profile or the profile cannot be read. 2026-12-25, sh, conversation.
- D31 (Q64). `link` is the link saved for the reported queue: the first link reported for it, replaced by a short link once one is reported. This replaces the link as typed in the form. 2026-12-26, sh, conversation.
- D32. The call has the report number only, without a link to the admin page. 2026-12-25, sh, conversation.
- D33 (R15). The call has only saved links; a form without a saved link gets no call. 2026-12-25, sh, conversation.
- D34. The response timeout is 10 s, without a setting. 2026-12-25, sh, conversation.
- D35 (R18). `[WEB]` has the settings `report_webhook`, the URL, and `report_webhook_auth`. They are checked as `resolver_endpoint` and `resolver_auth` are, with `validateUrl` and `parseRpcAuth` of Main.hs: http with authorization only to localhost, user info in the URL refused, and smp-server does not start with an invalid value. Redirects are not followed. Without `report_webhook`, nothing is sent. Both settings are written as comments into the generated ini file. 2026-12-25, sh, conversation.
- D36 (R19). Calls about Dismiss, Unblock or deletions, and actions taken from the receiver, are out of scope. 2026-12-25, sh, conversation.
- D37 (R15, Q39, Q65). The admin page sends all links of Review all, Block all and Block selected in one request; the server creates one report of the operator linked to all of them and returns the result of each link, as the page shows it. The report ID is not passed between requests. A call is due as soon as its report is complete: after all links of a form, or of an admin request, are processed; the worker never reads a report whose links are still being added. 2026-12-26, sh, conversation; the chosen option named Review all, Block all and Block selected.

Details, each with its options and their costs; the decided option is listed first. Lead, 2026-12-26, details are decided:

- D40 (Q29). The commands of the admin JSON are named by their actions: `addLinks` with `[links, reason, comment]` in place of `addLink`; `block` with `[links, info, comment]` in place of `block` with a queue ID; `getReport` and `deleteReport` with a report ID; `removeFromReports` with a queue ID in place of `deleteReports`; the responses `linkErrors` and `report`; `reportReason` of a link.
  - names of the actions in place of the old commands: one name for each action; admin.js and the server are changed together, as admin.js is served by smp-server.
  - old names with new arguments: `deleteReports` for an action after which the reports are kept, a misleading name for a reader of the JSON.
  - old commands beside the new ones: a second code path for each action, without a caller on the page.
  - The others cost more: a misleading name, or code without a caller.
- D41 (Q30). The report of the operator is dated with the time of the action; with Block, the same time is saved as the time of the status change.
  - time of the action: one clock reading for the report and the status.
  - another date, such as that of the earlier reports of the link: a further read, and a report dated before the action of the operator.
  - The other costs more: a further read for a date unrelated to the action.
- D42 (Q32). With Review or Block, a report of the operator is added for a link whose queue is found only through its reported queue, as for other links (D11, D14).
  - report added: the same steps for every link.
  - report left out: one more branch, and the action is missing from the history of the link.
  - The other costs more: a branch against D11 and D14.
- D43 (Q41). Store log records: `RNEW` for a new report, `RLINK` for the link of a report to a queue, `RDROP` for a deleted report, `RUNLINK` for a queue removed from all its reports, `RLAST` for the last report ID, `RQLAST` for the last reported queue number (Q84). `REPORT`, `RREMOVE` and `RDELETE` are read only from old store logs, with their meaning on the old server.
  - new names for the new records: the meaning of each record is known from its name at the restore.
  - old names with new contents: the versions told apart by the contents of each record at the restore.
  - The other costs more: a second parse for each old name.
- D44 (Q44). The down migration of `20261225_operator_reports` is added to the list of migrations whose down schema is not compared by the schema dump test, without a comment, as code comments need approval; `reported_queue_id` is added back at the end of `queue_reports` by it.
  - entry in the list: one line of the test, as for two earlier migrations.
  - down migration that rebuilds `queue_reports` with its old column order: a copy of the table and its keys at every downgrade.
  - The other costs more: a table copy in the migration.
- D45 (Q46). The status is kept for each queue (D17). The counts of a queue are the number of reports linked to it and the number of those since its last status change; a report of several links is counted for each of its queues.
  - status and counts for each queue: two counts of `reported_queues`, changed with each link and each status change.
  - status for each report: Block or Dismiss of a link applied to every report of the link, and a report of several links shown in several lists at once.
  - The other costs more: a status write for each report of a link, against D17.
- D46 (Q70). A report cut off by a restart, mid-form or mid-request, is kept with the links saved before the restart, and no call is made for it, as a report is saved as sent and marked unsent in one step after its last link (D37).
  - no call: the mark of D37 is kept as saved.
  - call after the restart: a second mark for incomplete reports, and a search for them at each start.
  - The other costs more: a second mark and a search at each start.
- D47 (Q74). In PostgreSQL, a report under the limit of 200 links of a queue is deleted only when it is held by no other transaction (`SKIP LOCKED`); when no queue is linked to such a report by the other action, the report is kept without links and is opened only by its address (D20, Q55).
  - `SKIP LOCKED`: one clause of the query, and a report without links in rare cases, as D20 allows.
  - lock and check again: a wait on the other transaction inside the deletion, and a further order of locks across two actions.
  - The other costs more: a wait and a lock order between two actions.
- D48 (Q81). The response timeout of D34 is a field of the webhook configuration, set to 10 s by smp-server and to 1 s in the timeout test, without an ini setting.
  - field of the configuration: one field, and the timeout branch tested in 1 s.
  - constant: the timeout branch untested, or a test of 10 s.
  - ini setting: a setting shown to operators, against D34.
  - The others cost more: a slow or missing test, or a visible setting.
- D49 (Q83). Both settings checked by `validateUrl`, `resolver_endpoint` and `report_webhook`, are named in its comment in Main.hs.
  - comment changed: one line, with both checked settings named.
  - earlier comment: only `resolver_endpoint` named, while `report_webhook` is checked too.
  - comment removed: a removal of a line not added by this change.
  - The others cost more: a wrong comment, or a change outside the scope.
- D50 (Q66). The sent mark of D28 is the column `webhook_sent` of `queue_reports`, added by the migration `20261226_report_webhook`; in the store log, it is the token `unsent` of `RNEW` and the records `RSENT` and `RUNSENT`.
  - these names: one meaning, sent or unsent, in each name, as used in the migration, the schema dump, the store log and the tests.
  - other names: the same meanings, with renames in the migration, the schema dump, the store log and the tests.
  - The other costs more: the renames.

Delivery:

- D5 (Q8). The reports changes and the webhook are delivered in one pull request. 2026-12-25, conversation.
