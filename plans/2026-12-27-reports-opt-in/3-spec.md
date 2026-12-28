# Specification

## Types

```haskell
-- Simplex.Messaging.Server.Main.Init
data InitOptions = InitOptions
  { ...
    acceptReports :: Maybe Bool,
    ...
  }

iniFileContent :: FilePath -> FilePath -> InitOptions -> Bool -> HostName -> Maybe BasicAuth -> Maybe (Text, Text) -> Text

-- Simplex.Messaging.Server.Env.STM
data ServerConfig s = ServerConfig {..., acceptReports :: Bool, ...}
data Env s = Env {..., reportsAccepted :: TVar Bool, ...}

-- Simplex.Messaging.Server.Control
data ControlProtocol = ... | CPReports Bool
```

`InitOptions.acceptReports` is the parsed option; the `Bool` of `iniFileContent` is the choice after the prompt or the check.

## Flows

```mermaid
sequenceDiagram
  participant O as Operator
  participant S as smp-server
  participant B as Browser
  O->>S: start
  S->>S: reportsAccepted := accept_reports (on when missing)
  S-->>O: "reports about links accepted" / "NOT accepted"
  O->>S: control port: reports off
  S->>S: reportsAccepted := False
  B->>S: GET /c (link page)
  B->>S: HEAD /report
  S-->>B: 404 (static files)
  B->>B: report link stays hidden
```

## Changes by module

- `Server/Main/Init.hs`:
  - `InitOptions.acceptReports :: Maybe Bool`;
  - `iniFileContent` writes, in `[WEB]` before `admin_password`:
    ```
    # Accept reports about links on the page /report: on or off.
    # Reports are accepted when this setting is missing.
    accept_reports = on
    ```
  - the line "Reports are accepted on the page /report also without it." is removed.
- `Server/Main.hs`:
  - `initP`: `--accept-reports on|off`, optional, metavar `ON_OFF`;
  - scripted init: without the option, `exitError "Error: non-interactive initialization requires --accept-reports on or --accept-reports off"`;
  - interactive init: `onOffPrompt "Accept reports about links on the page /report" (fromMaybe True acceptReports)`, after the prompt of the static path;
  - `serverConfig`: `acceptReports = fromMaybe True $ iniOnOff "WEB" "accept_reports" ini`;
  - `runServer`: after "creating new queues ...", `"reports about links " <> if acceptReports cfg then "accepted" else "NOT accepted"`.
- `Server/Env/STM.hs`: the field of `ServerConfig`, the field of `Env`, `newEnv` sets the `TVar` from the config.
- `Server/Control.hs`: `CPReports Bool`, `reports on` and `reports off`.
- `Server.hs`: `CPReports on` with the user role sets `reportsAccepted` and answers `ok, reports about links are accepted until restart` or `ok, reports about links are not accepted until restart`; `help` lists `reports`.
- `Server/Web/Reports.hs`: `reportsMiddleware` passes `/report` to the next application when `reportsAccepted` is `False`.
- `apps/common/Web/static/media/contact.js`: `showReportLinks` requests `HEAD /report` with `cache: "no-store"` and shows the links only for a successful response.
- `scripts/docker/entrypoint-smp-server`: `ACCEPT_REPORTS` is `on` or `off` and is passed as `--accept-reports`; otherwise the script prints `Please specify $ACCEPT_REPORTS environment variable: on or off.` and exits with 1 (Q1, D9).
- `scripts/docker/docker-compose-smp-*.yml`: `ACCEPT_REPORTS: ${ACCEPT_REPORTS:-}`, so that a container set up earlier starts without it; `docker-compose-smp.env`: `#ACCEPT_REPORTS=on`, commented out under the mandatory variables (D9); `README.md`: `-e "ACCEPT_REPORTS=on_or_off"` in the `docker run` of smp-server.
- `tests/`: `--accept-reports on` in every `init -y` of smp-server; `acceptReports = True` in the test config.

## Tests

- R1 with the setting missing: `SMP server CLI`, static files: the `[WEB]` section is written without `accept_reports`, and `/report` returns the page.
- R1, R5: `SMP server CLI`: `accept_reports = on` after `init -y --accept-reports on` and the start line "reports about links accepted"; `off` and "reports about links NOT accepted" after `--accept-reports off`.
- R2: `SMP server CLI`: interactive init with the default answer writes `on`, with `n` writes `off`.
- R3: `SMP server CLI`: `init -y` without the option exits with 1 and the error, and writes no ini file.
- R4, R6: `Abuse reports`: with `acceptReports = False`, `GET`, `HEAD` and `POST /report` are passed to the next application (in the test, an application that answers 404; on the server, the static files, which answer 404 to GET and HEAD and 405 to POST); the control port command `reports on` makes `GET /report` return the page; `reports off` returns 404 again; `/admin` returns the page in both states.
- R6 (link page): browser check of a link page of a local server with reports on and off.

## Order of work

One pull request: the plan, then the code with its tests.
