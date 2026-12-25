# Decisions

Reports:

- D1 (R1). A reported queue without reports must not exist, and this is enforced by the database schema. 2026-12-25, conversation, message 54352.
- D2 (R2). The Block dialog inherits its default reason from the reports of the link. 2026-12-25, conversation, message 54352.
- D3 (R3). Reports have a boolean flag "submitted by operator"; its JSON name is `fromAdmin`. 2026-12-25, conversation, messages 54352 and 54391.
- D4 (R4). A link added by the operator also gets a report with the date. 2026-12-25, conversation, message 54325.

Delivery:

- D5 (Q8). The reports changes and the webhook are delivered in one pull request. 2026-12-25, conversation.
