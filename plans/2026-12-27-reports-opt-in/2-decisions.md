# Decisions

- D1 (R1). Reports are turned on and off by a setting of its own, independent of the settings of the admin page. ep, conversation, 2026-12-27.
- D2 (R4). Reports are also turned on and off through the control port. This is a pull request of its own, after the pull request of operator reports. ep, conversation, 2026-12-27.
- D3 (R1). When the setting is missing, reports are accepted, so that servers set up before this change keep reports; only new servers may have reports off. ep, conversation, 2026-12-27.
- D4 (R2). Interactive setup asks whether to accept reports; yes is the default. ep, conversation, 2026-12-27.
- D5 (R3). Setup by a script requires an option that states on or off explicitly, and refuses to complete without it. ep, conversation, 2026-12-27.
- D6 (R6). With reports off, `/report` is answered as a page that does not exist. ep, conversation, 2026-12-27.
- D7 (R4). A change through the control port lasts until the next start of the server. ep, conversation, 2026-12-27.
- D8 (R5). The server logs at each start whether reports are on or off. ep, conversation, 2026-12-27.
- D9 (R3). In Docker, the variable is `ACCEPT_REPORTS`, commented out in `docker-compose-smp.env`, so that it is set explicitly and the container refuses its first start without it. sh, conversation, 2026-12-28.
