# KM — the Codespaces desktop app

A Windows desktop rewrite of `cli/codespaces_cli.py` and `cli/add_tokens.py`,
built with Flutter and **pure Dart**. There is no Python subprocess and no
shelling out to the CLI: the pipeline, the quota journal, the session-hour
round, the parallel pool, the retries and the token store are all re-implemented
in `lib/`, and the tests prove the same steps in the same order.

## Run it

```powershell
cd G:\github-brave-management\km_app
flutter run -d windows
```

Build a release:

```powershell
flutter build windows --release
.\build\windows\x64\runner\Release\km_app.exe
```

Tests analyse and exercise the pipeline without GitHub, without `gh` and
without waiting:

```powershell
flutter analyze
flutter test
```

## What it does

The dashboard is the `main()` of the CLI:

| CLI | App |
| --- | --- |
| `--parallel 3` | *Parallel accounts* (max 3, 30–60 s between starts) |
| `--stop-delay 60` | *Session hour*; the round queues `enteredAt + 60 min` |
| `--stop-break 10` | *Rest before restart* |
| `--max-cycles`, `--loops`, `--no-stop` | the round section of Settings |
| `--refresh`, `--stop-only`, `--quota-scan`, `--list` | the *What to do* selector |
| `--repo`, `--codespace`, `--machine`, `--port`, `--clone`, `--deploy`, `--worker` | the Pipeline section |
| `--retries`, `--retry-delay`, `--start-timeout`, `--port-timeout`, `--port-wait` | Retries and timeouts |
| `--insecure`, `--ca-bundle`, `--check-tls` | Settings → TLS |
| `--no-create`, `--require-port`, `--skip-deploy`, `--debug` | switches |

One knob has no CLI flag: **Accounts to run**. It picks the first N eligible
accounts from the selected source (`0` means all of them), and the live
`[k/N]` progress label is the same one `main()` prints.

Keyboard: `F5` / rail play button starts, `Esc` stops, `Ctrl+1…5` switches
pages, `Ctrl+,` opens Settings.

## Account sources

Both sources feed the same run:

* **Token file** — the shared `codespaces-tokens.json` the CLI and the browser
  GUI already use. The file is found next to the repository marker
  (`cli/codespaces_cli.py`), the working directory, or the executable's
  parents; it can also be pinned in Settings.
* **Appwrite** — tokens read over the Appwrite REST API
  (`GET /databases/{db}/collections/{collection}/documents`) with a project id
  and an API key that has `documents.read`. The endpoint, project, key,
  database, collection and the attribute names are configured in
  *Appwrite settings*; reading is paginated at 100 documents per request and
  the mapping skips documents without a token. *Save to token file* merges the
  fetched accounts into the shared JSON.

Tokens are never printed: every log line and label goes through
`maskToken()`.

## Layout

```
lib/
  core/          clock, internet time, sleeper, cancellation, runtime, pool,
                 CSV, shell quoting, paths, formatting, errors
  models/        one class (or enum) per file: Account, Codespace, states,
                 PipelineConfig, RunProgress, AccountRoundRow, AppwriteConfig…
  services/      GitHubApi (CodespacesApi), SystemGhRunner, TLS trust,
                 QuotaStore, TokenStore, AppwriteSource, Pipeline,
                 DeployRunner, RoundRunner, SettingsStore, gh locator
  controllers/   AppController (composition root), AccountsController,
                 RunController, LogsController — all ChangeNotifier
  ui/            AppScope (InheritedNotifier), theme, views, widgets, dialogs
```

`AppController` composes the stores and services; `AppScope` injects it once
above `MaterialApp`; each controller notifies independently, so a log line does
not rebuild the account table.

The pipeline is injected, not hard-coded: `Pipeline` takes a `CodespaceApi`, a
`GhRunner`, a `WebProbe` and a `RunRuntime` (clock, sleeper, cancellation, log).
The tests substitute scripted fakes, which is how the step order, the compose
file, the docker conflict retry, the port fallback and the quota handling are
verified.

## Shared state on disk

| File | Purpose |
| --- | --- |
| `codespaces-tokens.json` | shared token store (key = login) |
| `codespaces-quota.json` | quota journal, source of truth |
| `codespaces-quota.csv` | rewritten in the same pass for `gui/` |
| `%APPDATA%\km_app\settings.json` | app settings, Appwrite config, theme |

A quota block is written with `until = 1st of next month`; when the date has
passed the block is cleared in memory on the next lookup, exactly like
`load_quota_state()` / `account_blocked()`.

## Requirements

* Flutter 3.47 / Dart 3.13 (this machine: `G:\Android-Setup\flutter`).
* `gh` 2.x on `PATH`, via `GH_BIN`, or the portable copy at
  `G:\win-apps\Github-Cli\bin\gh.exe` — needed for `gh codespace ssh`, the
  forwarded port and the log tail.
* Windows: the certificate store is used by default. A trimmed store can point
  at a PEM bundle in Settings, or verification can be disabled as a last
  resort, mirroring `--ca-bundle` / `--insecure`.
