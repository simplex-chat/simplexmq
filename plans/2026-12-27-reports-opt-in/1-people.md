# Reports on and off

## Problem

An operator cannot turn off reports about links: the page `/report` accepts reports on every server with the web server running. A flood of reports cannot be stopped without a restart of the server with other settings.

## User stories

- U1. An operator who sets up a new server decides whether the server accepts reports.
- U2. An operator who sets up a server by a script states the choice in the script, and setup does not complete without it.
- U3. An operator of an upgraded server keeps reports as before, without a change of settings.
- U4. An operator turns reports off during a flood of reports, and on again, without a restart.
- U5. A person who opens a link page of a server without reports sees no report link.

## Product surface

Setup, interactive:

```
Accept reports about links on the page /report (Yn):
```

Setup, by a script:

```
smp-server init -y --accept-reports on
smp-server init -y --accept-reports off
```

Without the option:

```
Error: non-interactive initialization requires --accept-reports on or --accept-reports off
```

Docker, first start:

```
docker run -e "ADDR=..." -e "ACCEPT_REPORTS=on" ... simplexchat/smp-server:latest
```

Setting in `smp-server.ini`:

```
[WEB]
# Accept reports about links on the page /report: on or off.
# Reports are accepted when this setting is missing.
accept_reports = on
```

Start of the server:

```
reports about links accepted
reports about links NOT accepted
```

Control port:

```
> reports off
ok, reports about links are not accepted until restart
> reports on
ok, reports about links are accepted until restart
```

With reports off:

- `/report` is answered as a page that does not exist: 404 to GET and HEAD, and 405 "Only GET or HEAD is supported" to POST, as for any other missing page;
- link pages show no "Report this link to the server operator";
- `/admin` works as before, with the reports received earlier.

## Flows

```mermaid
flowchart LR
  init["smp-server init"] -->|interactive| ask["Accept reports? (Yn)"]
  init -->|"-y"| opt{"--accept-reports"}
  opt -->|missing| err["exit with error"]
  opt -->|"on / off"| ini
  ask --> ini["accept_reports = on / off"]
  ini -->|"each start"| state["reports on / off"]
  missing["setting missing"] -->|"each start"| on["reports on"]
  on --> state
  cp["control port: reports on / off"] --> state
  state --> page["/report: page or 404"]
  state --> link["link page: report link shown or hidden"]
```

## Principles and rules

- R1 (U1, U3). A server accepts reports when `[WEB] accept_reports` is `on` or missing, and refuses them when it is `off` (D3).
- R2 (U1). Interactive setup asks whether to accept reports, with yes as the default, and writes the answer to the setting (D4).
- R3 (U2). Setup by a script requires `--accept-reports on` or `--accept-reports off` and exits with an error without it (D5).
- R4 (U4). The control port turns reports on and off until the next start; at each start the setting applies (D2, D7).
- R5 (U4). The server logs at each start whether reports are accepted (D8).
- R6 (U5). With reports off, `/report` is answered as a page that does not exist, and link pages hide the report link; `/admin` is unchanged (D6).

## System design

```mermaid
flowchart TB
  ini["smp-server.ini: accept_reports"] --> cfg["ServerConfig.acceptReports"]
  cfg --> env["Env.reportsAccepted (TVar)"]
  cp["control port: reports on / off"] --> env
  env --> mw["reportsMiddleware: /report"]
  mw -->|on| route["report page and form"]
  mw -->|off| static["static files: 404"]
  js["contact.js on a link page"] -->|"HEAD /report"| mw
  js -->|"200"| shown["report link shown"]
  js -->|"other"| hidden["report link hidden"]
```

## Core types

```haskell
data ServerConfig s = ServerConfig
  { ...
    acceptReports :: Bool,
    ...
  }

data Env s = Env
  { ...
    reportsAccepted :: TVar Bool,
    ...
  }

data ControlProtocol
  = ...
  | CPReports Bool
```
