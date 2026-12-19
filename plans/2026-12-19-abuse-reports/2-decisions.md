# Decisions

## Where reports go

- D1 (R1). A report goes only to the server that hosts the link; reports are not forwarded through another operator. 2026-12-19, conversation. The user's words: "Don't like your proposal, we then centralize everything by us." The user then chose "Hosting server only".
- D2 (R2). Group, channel and contact links can be reported. 2026-12-19, decision page. The user chose "Group, channel and contact links".

## The panel

- D3 (R7). Each operator logs in with a name and password. 2026-12-19, decision page. The user chose "A name and password for each person".
- D4. smp-server does not get its web certificate itself; operators keep using Caddy or certbot. 2026-12-19, decision page. The user chose "No, operators keep using Caddy or certbot".
- D5 (R13). The web interface is built with mockups, its API and a mock server to run and test it locally. 2026-12-19, conversation. The user's words: "start implementing the web interface part ... Create mockups, interfaces, etc. and a way to run and test the interface locally (like mock server or something)".
- D6. The pages follow the SimpleX Chat design of the badges and domains web apps and of the main site. 2026-12-19, conversation. The user's words: "Design of web panel should be inline with SimpleX Chat branding, Analyze badges/domains webapps + our main site".
- D9. The pages have a theme switch, which shares its choice with the server information page. 2026-12-19, conversation. The user's words: "Please add theme switching".
- D10. The feature is one pull request with the plan, the pages and the server changes. 2026-12-19, conversation. The user's words: "make this PR like a whole feature, so name accordingly".

## Forwarding

- D7 (R10). An operator's servers may stop forwarding to a server that ignores abuse, each operator for its own servers. 2026-12-19, decision page. The user chose "Yes, each operator for its own relays".
- D8 (R10, R11). The panel holds the servers this server does not forward to, by host name or IP address, and the proxy answers the app with an error that carries the reason. 2026-12-19, conversation. The user's words: "We also should have an ability to "defereate" the ips or domains in the web panel I think. Like a protocol change - proxy will send to smp-server connection error with abuse reason and message or something."
