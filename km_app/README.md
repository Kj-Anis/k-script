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

### Release build with the fleet connection embedded

Create `secrets.json` next to `pubspec.yaml` (copy `secrets.example.json`
and fill in the key and fleet login; it is git-ignored and must never be
committed) and build with:

```powershell
flutter build windows --release --dart-define-from-file=secrets.json
```

The Appwrite project, API key and Realtime login are then compiled into
`km_app.exe` (`lib/core/fleet_defaults.dart`). A PC that gets the `Release`
folder and has no `settings.json` starts straight on the shared table with
live updates on; its computer name is used as `claimedBy` automatically.
A saved `settings.json` still wins field by field, so any PC can be pointed at
another project or key from the Settings page.

### Direct Turso fleet table (no Appwrite functions)

The same `secrets.json` can carry the direct Turso connection:

```json
"KM_TURSO_URL": "libsql://km-fleet-<org>.<region>.turso.io",
"KM_TURSO_TOKEN": "<database token>"
```

When those are present a fresh install defaults to the **Turso** source
(selectable in Settings -> Account source or Accounts -> Turso). Reads, claims,
releases and the 70-minute auto-release then go straight to Turso over its
`/v2/pipeline` HTTP API (`lib/services/turso_client.dart`,
`lib/services/turso_fleet_source.dart`); Wispbyte, Cloudflare Workers and
Appwrite Functions are not needed. Existing `settings.json` files keep their
saved Appwrite source until the Turso source is selected, which makes the
cutover per PC safe. See `tool/turso_fleet_probe.dart` for the live probe.

The API key and fleet password are readable inside any copy of the exe, and
the API key can read and write every token row, so the `Release` folder is
for the operator's PCs only and must not be shared publicly. Without the
`--dart-define-from-file` flag the build embeds nothing and needs the key in
Settings, as before.

### Bundled runtime (nothing to install on the other PC)

`km_app/bundled/` is copied into the `Release` folder by the Windows CMake
install step, so the folder is self-contained:

| In `Release/` | Why |
| --- | --- |
| `gh/gh.exe` | GitHub CLI 2.107.0 (official `gh_2.107.0_windows_amd64.zip`, SHA-256 `c3614688…c2135`) |
| `gh/ssh.exe`, `gh/ssh-keygen.exe`, `gh/libcrypto.dll` | OpenSSH client 9.5p2, which `gh codespace ssh` runs; `GhRunner` puts this folder first on `PATH` for the child process |
| `msvcp140.dll`, `vcruntime140.dll`, `vcruntime140_1.dll` | VC++ 14.44 runtime that `km_app.exe` imports; app-local, so no VC++ redistributable install |
| `data/`, `flutter_windows.dll` | Flutter engine and the AOT snapshot (with the embedded fleet connection) |

`GhLocator` looks beside the executable (`gh/gh.exe`) before `PATH` or a
system install, so the bundled copy wins; an explicit `gh executable` in
Settings or `GH_BIN`/`GH_PATH` still overrides it. `bundled/` is git-ignored
(binaries stay out of the repository); on a build machine recreate it from
the official GitHub CLI zip, `System32\OpenSSH\{ssh,ssh-keygen}.exe` +
`System32\libcrypto.dll`, and the three VC++ DLLs from `System32`.

A target PC needs only Windows 10 (1809+) / 11 x64 and internet access: copy
the whole `Release` folder, run `km_app.exe`, press Run. TLS uses the Windows
certificate store; no `gh`, OpenSSH or VC++ installer is needed.

Also the whole bundle can be compiled into one standalone installer with
Inno Setup 7 (`windows/installer/km_app.iss`):

```powershell
cd km_app\windows\installer
& "G:\win-apps\Inno Setup 7\ISCC.exe" km_app.iss
```

The result is `km_app\dist\KM-Fleet-Console-Setup-1.0.0.exe` (about 22 MB).
It installs per-user into `%LOCALAPPDATA%\Programs\KM Fleet Console` (no
admin prompt), adds Start-menu and desktop shortcuts, and offers to launch
the app. The installed folder is the same self-contained Release tree.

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
| `--stop-delay 40` | *Codespace timer*; each account queues `enteredAt + 40 min` as its own timer |
| `--stop-break 10` | *Rest after stop* before releasing its fleet row |
| `--max-cycles`, `--loops`, `--no-stop` | the round section of Settings |
| `--refresh`, `--stop-only`, `--quota-scan`, `--list` | the *What to do* selector |
| `--repo`, `--codespace`, `--machine`, `--port`, `--clone`, `--deploy`, `--worker` | the Pipeline section |
| `--retries`, `--retry-delay`, `--start-timeout`, `--port-timeout`, `--port-wait` | Retries and timeouts |
| `--insecure`, `--ca-bundle`, `--check-tls` | Settings → TLS |
| `--no-create`, `--require-port`, `--skip-deploy`, `--debug` | switches |

One knob has no CLI flag: **Accounts to run**. It picks the first N eligible
accounts from the selected source (default 200; `0` means all of them), and the
live `[k/N]` progress label is the same one `main()` prints.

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
  request, the later pages are fetched in parallel (up to 6 at a time), and
  claim transactions run through a bounded pool of 6 workers. That is Dart
  async concurrency, not OS threads: the work is network I/O, so a single
  isolate keeps many requests in flight without isolates.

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
   another PC holds. The account limit counts only rows actually claimed: a
   skipped `quota = no` row does not use up one of the N slots, so the scan
   keeps going and fills the run with the next usable rows. When `resetAt`
   passes, the row is put back to `quota = yes` and joins the pool again with
   no manual step.
3. Claim through an Appwrite transaction: the claim is staged, then committed.
   If another PC committed the same row first, the server answers
   `409 transaction_conflict`, so exactly one PC gets the account and the other
   moves on to the next one.
4. Deploy the claimed accounts (the parallel pool still applies). The moment
   an account's codespace is entered, `CodespaceTimerService` gives that
   account its own independent timer at `stopDelayMinutes` (40 min by default
   from entry). A timer firing for one account calls
   `CodespaceStopService`, which stops only that account's codespace with its
   own GitHub token, so deploy/start work for the other accounts is never
   blocked or serialized behind a timer. After `stopBreakMinutes` (10 min rest)
   its claim is released back to `status = inactive` with `claimedBy` cleared
   and quota kept (`lastResult: session cycle complete`). Quota exhaustion
   writes `quota = no` + `resetAt` (1st of next month) immediately; a dead token
   becomes `status = suspend`. With `loops = 1` the Run ends after all account
   timers finish (press Run again to scan and claim afresh); `loops = 0`
   (endless) or `>1` starts the next cycle by scanning the table again and
   claiming up to the account limit. The optional `keepaliveMinutes` touches
   each codespace during the deploy pass and while waiting for its timer so
   GitHub's default 30-minute idle timeout stays untouched but never stops it
   early.
5. A claim older than the *stale claim* window (4 h by default, Settings →
   Fleet identity) is treated as abandoned by a crashed PC and may be taken
   over. An active row is kept until its per-account timer releases it or the
   server-side 70-minute fallback auto-release returns it to `inactive`.

*Save to token file* copies the free, in-quota fleet accounts into the shared
JSON so the CLI and the browser GUI see the same list; busy, suspended and
out-of-quota rows are not copied.

Each PC needs its own name in *Fleet identity* (empty means the Windows
computer name). Two machines with the same name cannot tell their claims apart.

Tokens that only exist locally are added with *Add token*: the token is
verified against GitHub first, then published as a new row.

### Why one account cannot be used twice

`claimedBy` is not an advisory label, it is the result of a compare-and-set:

* Two PCs that both see a row as `inactive` stage their claim in their own
  Appwrite transaction and then commit. The first commit applies, the second is
  answered with `409 transaction_conflict`; the loser returns nothing from
  `FleetSource.claimRow` and the ledger picks the next candidate.
* On a server without the transactions API the claim falls back to
  "write, then read back", which is what earlier versions did.
* A PC that crashes mid-run leaves `status = active` behind. The next PC takes
  the row over only after the stale window, and only then.
* Every claim is given back after its session-hour cycle and in a `finally`
  when the run ends, so an account is never held past its cycle/run. The one
  exception is Stop while a codespace is already entered: that row is left
  `active` (its codespace is still running on GitHub) and the server-side
  70-minute timer returns it to `inactive`; claims that never entered a
  codespace are released immediately.

### Local 40-minute codespace shutdown timers (per account)

Each account gets its own in-app timer as soon as its codespace is entered.
The timer manager (`lib/services/codespace_timer_service.dart`) runs all
accounts' timers concurrently and independently; when one fires,
`lib/services/codespace_stop_service.dart` stops that account's codespace via
GitHub's stop-codespace endpoint using that account's own token (with a few
retries for transient failures). This happens while the deploy pass is still
starting later accounts, so one account's timer never delays the sequence of
the other 99 accounts. The timer length is *Codespace timer (min)* in Settings
(default 40; old saved 60 defaults are migrated once to 40). After the optional
rest (`stopBreakMinutes`) the fleet row is conditionally released to
`inactive` using the claim stamp guard.

### Server-side 70-minute auto-release (per account, from codespace start)

The server-side timer is a crash fallback, independent of the local 40-minute
codespace shutdown timer. Each account gets its **own** timer started when its
codespace is entered, so an active row goes back to `inactive` 70 minutes later
even if KM is closed or crashed. When `DeployRunner` reports an account as entered (`result.ok` with
`enteredAt`), `RunController` calls `AppController._scheduleAccountRelease`,
which logs in as the fleet user (`AppwriteSession`) and calls the existing
`wallet-actions` function's `schedule-fleet-release` action with:

```
{ action: "schedule-fleet-release",
  machine: "kj-anis",
  rows: [{ id: "login", claimStamp: "<row lastRunAt>", startedAt: "<enteredAt>" }],
  delayMinutes: 70 }
```

The API key has no `functions.*` scope, but the function is executable by
signed-in users. `wallet-actions` uses its own `executions.write` scope to
schedule one `verify-tokens` execution at `startedAt + 70 min` (rounded up to
Appwrite's minute precision). That execution releases only rows that are still
`active`, still `claimedBy` the same machine and still on the same claim
(`lastRunAt` matches `claimStamp`, so a row released and re-claimed meanwhile
is skipped). The local session-hour cycle releases at the same ~70-minute
mark, so whichever fires first wins and the other is an idempotent skip. When
the user presses Stop, rows whose codespaces were already entered are not
rewritten to `inactive`; they stay held until this server timer fires (or the
4-hour stale window, if the timer could not be queued). The timer is queued the
moment a codespace is entered, even if the pipeline fails or is stopped before
it finishes. The source lives in
`G:\AndroidStudioProjects\GitToken\functions\wallet-actions`
and `...\verify-tokens`. Both functions are deployed on Token-1, the active
primary project, with the read-only `km-fleet` user (listed in
`FLEET_USER_IDS`) as the fleet login. Any fallback project used for claims needs
the same two functions deployed there too.

`test/fleet_claim_test.dart` starts a local stand-in for the TablesDB API and
runs two claims concurrently: it asserts one winner, one `null`, one applied
write and a rolled-back loser.

### Live updates (Realtime)

With *Settings → Fleet identity → Live updates* on, KM subscribes to
`tablesdb.<db>.tables.<table>.rows` over Appwrite Realtime, so a claim, a
release or a quota write made on another PC appears without pressing *Fetch*.

Realtime refuses API keys ("We currently are not offering access to realtime
with Server SDKs and an API key"), so the socket is opened with a user session:
KM logs in as a read-only fleet user and passes that cookie on the WebSocket
handshake. The email and password live in Settings (`fleetEmail`,
`fleetPassword`). Reads and writes still use the API key; the user only reads.

The table must grant that user read access, and row-level security must be off
so rows created later inherit it:

```
rowSecurity: false
permissions: ["read(\"user:km-fleet\")"]
```

Nothing else may read the table: there is no `any`/`users` role, so the tokens
stay behind the API key and that one account.

`lib/services/fleet_realtime.dart` speaks the protocol directly over
`dart:io` (`connected` → `subscribe` → `event`), reconnects with a doubling
delay and stops cleanly; `lib/models/fleet_event.dart` turns a frame into a row
change and folds it into the snapshot on screen. A repeat event that carries the
same values is ignored, so the table is not rebuilt.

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
                 QuotaStore, TokenStore, AppwriteSource (TablesDB rows,
                 transactional claim), FleetLedger (claim/release/quota
                 policy), FleetRealtime (WebSocket) + AppwriteSession, Pipeline,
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

## Check the live fleet by hand

`tool/live_check.dart` runs the real path once against the project in
`settings.json`: it reads the table, opens Realtime, claims one row through a
transaction, waits for the claim and the release event, then re-reads the row.

```powershell
dart run tool/live_check.dart
```

It needs *Live updates* on with the fleet login filled in, and it is not part of
`flutter test` (that run never touches the network).

## Requirements

* A target PC: Windows 10 (1809+) or 11 x64, internet access, and the
  `Release` folder copied whole — it carries `gh`, OpenSSH `ssh` and the
  VC++ runtime (see *Bundled runtime* above).
* Building from source: Flutter 3.47 / Dart 3.13 (this machine:
  `G:\Android-Setup\flutter`), `secrets.json` for the embedded connection,
  and a populated `km_app/bundled/` folder. A separate `gh` on `PATH`, via
  `GH_BIN` or in Settings, is still used when present (and is never needed
  with the bundled folder).
* Windows: the certificate store is used by default. A trimmed store can point
  at a PEM bundle in Settings, or verification can be disabled as a last
  resort, mirroring `--ca-bundle` / `--insecure`.
