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
* **Appwrite** — the shared fleet table. KM talks to the Appwrite TablesDB REST
  API directly (`GET/POST/PATCH /tablesdb/{db}/tables/{table}/rows`) with a
  project id and an API key that can read and write rows (`rows.read`,
  `rows.write`). Every response carries
  `X-Appwrite-Response-Format: 1.8.0`; without it this Appwrite build answers
  the rows route with 404. The endpoint, project, key, database and table id are
  configured in *Appwrite settings*; reading is paginated at 100 rows per
  request and the mapping skips rows without a token.

## The fleet table

`github_accounts` is shared by every PC that runs KM. The columns the GitToken
app owns (`login`, `token`, `userId`, `firstVerifiedAt`, `lastVerifiedAt`) are
never touched; KM only writes the columns it added:

| Column | Values | Meaning |
| --- | --- | --- |
| `status` | `active` / `inactive` / `suspend` | who may use the account |
| `quota` | `yes` / `no` | whether the monthly Codespaces budget is left |
| `resetAt` | datetime | when `quota` comes back (1st of next month) |
| `claimedBy` | machine name | which PC is driving the account now |
| `claimedAt` | datetime | when that claim was written |
| `lastRunAt` | datetime | when the account last ran (oldest first) |
| `lastResult` | text | the last outcome, e.g. `no quota until 2027-01-01` |

The rules a run follows:

1. Read the table and sort the usable rows oldest `lastRunAt` first.
2. Skip `suspend`, skip `quota = no` until `resetAt` has passed, skip rows
   another PC holds.
3. Claim with a `PATCH` that writes `status = active`, `claimedBy` and
   `claimedAt`, then read the row back; a lost race simply means another PC
   won, so this one moves on to the next account.
4. Run the claimed accounts (the parallel pool still applies), then give each
   row back: `status = inactive`, `claimedBy` cleared, `quota = no` + `resetAt`
   when GitHub said the budget is gone, `status = suspend` when the token is
   dead.
5. Re-write `claimedAt` every five minutes during a long run. A claim older
   than the *stale claim* window (4 h by default, Settings → Fleet identity) is
   treated as abandoned by a crashed PC and may be taken over.

*Save to token file* copies the free, in-quota fleet accounts into the shared
JSON so the CLI and the browser GUI see the same list; busy, suspended and
out-of-quota rows are not copied.

Each PC needs its own name in *Fleet identity* (empty means the Windows
computer name). Two machines with the same name cannot tell their claims apart.

The table starts empty. Tokens that only exist locally are added with *Add
token*: the token is verified against GitHub first, then published as a new row.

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
                 QuotaStore, TokenStore, AppwriteSource (TablesDB rows),
                 FleetLedger (claim/release/quota policy), Pipeline,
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
