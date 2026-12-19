# Server web pages

`static/` holds the server information page and the link pages of smp-server and xftp-server, and the report page (`report.html`) and moderation panel (`moderation.html`) of smp-server. The report page and the panel call the JSON API of the server; `mock/` implements the same API in Node.js with example data.

Node.js 22.2 or later is needed; the folder has no dependencies.

## Mock server

```sh
npm run mock --prefix apps/common/Web
```

It prints the address of the report page with an example link, and of the panel. The panel logins are `alice` with `alice-password` and `bob` with `bob-password`. `PORT` sets the port, 8080 by default. The data is kept in memory and reset on restart. The theme switch in the header stores its choice in `localStorage` under `theme`, the key of the server information page.

## Tests

```sh
npm test --prefix apps/common/Web
```

The tests of `test/pages.test.mjs` open the pages in Chrome through the DevTools protocol. Chrome is looked up in `CHROME` and then in the usual paths; without it these tests are skipped.

## Screenshots

```sh
CHROME=<path to Chrome> npm run screenshots --prefix apps/common/Web -- <output folder>
```

It writes the screenshots of the plan into the folder, a path relative to `apps/common/Web`, as `../../../plans/2026-12-19-abuse-reports/images`.
