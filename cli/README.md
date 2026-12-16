# Browser-free CLI (`cli/`)

The same pipeline as [`../gui/`](../gui/README.md) — codespace -> docker ->
webtop -> forwarded port -> clone + deploy — but without Brave, DevTools or any
browser UI.

GitHub is driven over the REST API; the setup steps run over `gh codespace ssh`,
and the webtop commands over `docker exec`. One `--token` (or a token file
written by `gui/brave_pat_tokens.py`) is enough.

## Requirements

- Python 3.9+ (standard library only)
- the [`gh` CLI](https://cli.github.com) (the script passes the PAT as
  `GH_TOKEN`, so no separate `gh auth login` is needed). It is looked up in
  `GH_BIN`, then `PATH`, then the usual install folders
  (`%LOCALAPPDATA%\GitHubCLI\bin`, `%PROGRAMFILES%\GitHub CLI`, and the portable
  `G:\win-apps\Github-Cli\bin`); `--gh PATH` picks a specific one:
  `winget install --id GitHub.cli -e` or a portable release zip works.
- an SSH key registered on the account — `gh codespace ssh` offers to create one
  on first use
- a repository with a codespace (the default template is
  `github/codespaces-jupyter`)

## Quick start

From the repository root (or `cd cli` and drop the `cli/` prefix):

```bash
export GH_TOKEN=ghp_xxx          # keeps the token out of history and ps
python cli/codespaces_cli.py                 # deploy, then recycle until the quota is gone
python cli/codespaces_cli.py --no-stop       # deploy, leave the codespace running
python cli/codespaces_cli.py --max-cycles 3  # three checks, then exit
```

One run is enough: the deploy is started detached inside `debian_gui`
(`docker exec -d ... > /root/deploy.log`), so closing the SSH connection, the
terminal or the script does not stop the miner. Only `docker compose down`, a
codespace stop or GitHub's idle timeout ends it.

The default run does not exit after the last pass: the check round below keeps
recycling the accounts until GitHub reports the monthly quota as used up.
Ctrl+C ends it; `--no-stop`, `--refresh` and `--max-cycles N` give a shorter run.

## Which account

The token comes from one of:

| source | how |
| --- | --- |
| `--token ghp_xxx` | a single PAT, used for every run |
| `GH_TOKEN` / `GITHUB_TOKEN` | read only when no token file exists |
| `--token-file codespaces-tokens.json` | the file `gui/brave_pat_tokens.py` or `add_tokens.py` writes, one entry per profile |
| `--profile "Profile 4"` | pick one entry of the token file (key or profile name) |

The default token file is `codespaces-tokens.json` in the current directory, then
the repository root (where `gui/brave_pat_tokens.py` puts it), then next to this
script. With several accounts in the file, each one is run in the same pass
(three at a time by default, see [Parallel accounts](#parallel-accounts)) and
gets its own quota entry (the key is the token-file key; for a single `--token`
the key is the GitHub login).

## Adding tokens by hand (`add_tokens.py`)

`add_tokens.py` stores PATs in the same file without Brave, for tokens you
already have (for example from `github.com/settings/tokens`):

```bash
python cli/add_tokens.py                   # asks how many, then one token per line
python cli/add_tokens.py --token ghp_xxx   # check and store one token directly
```

It asks **how many accounts** you want to add, then prompts for one token per
account (the token is echoed so the paste can be checked; an empty Enter skips
that slot). Every token is checked before it is written:

| check | meaning |
| --- | --- |
| `GET /user` | the token is alive and names the account |
| `GET /user/codespaces` | the `codespace` scope works |

A rejected token is not written; the same slot is asked again (5 tries, then it
is skipped). A token for an account that already has an entry updates that entry
in place, so an entry created by `gui/brave_pat_tokens.py` keeps its `Profile N`
key and `--profile` still finds it. The file is rewritten sorted and atomically,
and only the first 12 characters of a token are printed.

`--ca-bundle PATH` and `--insecure` work here too; a machine without a CA store
(otherwise every check fails with `CERTIFICATE_VERIFY_FAILED`) needs
`apt install ca-certificates` or one of those flags. On a **Windows** host the
same error means the Python reads no usable roots — either it does not read the
Windows store at all (conda/msys2/source build) or the store is trimmed (an old
Server image with a few dozen roots and no root for GitHub's chain).
`python cli/add_tokens.py --check-tls` prints the Python/OpenSSL version, the
paths it would use, `certifi`, pip's own bundle, the number of certificates in
the `ROOT` store and one real handshake, so the cause is visible before any
token is pasted. It also prints `trust source` / `trusted CAs` and, when a
source cannot verify GitHub, moves on to the next one. A bundle can exist and
still lack the root (an old pip copy on a trimmed image), so the request path
walks the same list: `SSL_CERT_FILE` → OpenSSL defaults → `certifi` → pip's
bundle → the distribution bundles → the system store.

Both scripts fall back to `certifi` and then to the bundle pip vendors
(`pip/_vendor/certifi/cacert.pem`), so the usual fix is offline-safe too:

```powershell
python -m pip install certifi          # pip verifies its own downloads
python cli\add_tokens.py --check-tls   # must end with "TLS ok"

# no pip, or no download: use pip's bundle directly (path from --check-tls)
python cli\add_tokens.py --ca-bundle "C:\...\pip\_vendor\certifi\cacert.pem" --token ghp_...
```

Exporting the Windows store to a PEM only helps when the missing root is in it:

```powershell
$out = "C:\certs\windows-roots.pem"
New-Item -ItemType Directory (Split-Path $out) -Force | Out-Null
Get-ChildItem Cert:\LocalMachine\Root, Cert:\CurrentUser\Root |
  ForEach-Object { "-----BEGIN CERTIFICATE-----";
                   [Convert]::ToBase64String($_.RawData, 'InsertLineBreaks');
                   "-----END CERTIFICATE-----" } |
  Set-Content -Path $out -Encoding ascii
```

A root store that misses GitHub's root is fixed system-wide by turning on the
*Root Certificates* component in Windows Update (or copying a fresh
`cacert.pem` from another machine).

## Common commands

```bash
python cli/codespaces_cli.py --list                    # read-only overview
python cli/codespaces_cli.py --stop-only               # stop the codespace now
python cli/codespaces_cli.py --exec "docker ps"        # one command inside
python cli/codespaces_cli.py --no-stop --port-wait 5   # quick deploy, no port wait
python cli/codespaces_cli.py --stop-after port         # setup to webtop, no deploy
python cli/codespaces_cli.py --stop-after codespace    # only start + ssh
python cli/codespaces_cli.py --loops 3                 # three passes back to back
python cli/codespaces_cli.py --loops 0                 # endless passes
python cli/codespaces_cli.py --refresh                 # redeploy only the ones GitHub stopped
python cli/codespaces_cli.py --max-cycles 3            # recycle for three checks, then exit
python cli/codespaces_cli.py --stop-break 5            # rest 5 min after a stop, not 10
python cli/codespaces_cli.py --quota-scan-only         # saved quota + state only
python cli/codespaces_cli.py --no-stop --keepalive 20  # hold the idle timer off
python cli/codespaces_cli.py --parallel 3 --parallel-gap 30-60  # three at a time
python cli/codespaces_cli.py --parallel 1              # strictly one by one
```

## Parallel accounts

By default three accounts are handled at the same time (`--parallel 3`) and the
starts are spaced out: the first one starts immediately, every following start
waits a random `--parallel-gap` seconds after the previous one (`30-60` by
default), so three accounts never hit GitHub in the same second:

```text
[09:12:00] [0/3] deploying 3 account(s), 3 at a time, starts 30-60s apart.
[09:12:00] [Michal6693] codespace ...
[09:12:41] [anis42] codespace ...
[09:13:14] [siyam] codespace ...
```

- Every log line of a parallel account is prefixed with `[login]`, so the three
  interleaved accounts stay readable.
- The quota state and the log file are written under one lock, so two workers
  never corrupt `codespaces-quota.json` / `.csv`.
- A codespace is never handled by two workers at once: the first pass deploys
  every account once, and in the round a codespace is put back into the queue
  only after its check has finished.
- `--parallel 1` restores the old, strictly sequential behaviour (no gap).
- `--refresh` uses the same limit and gap.

## Progress in the terminal (`[3/5]`)

Every pass starts with a `[0/N]` line (N = the accounts of this pass) and prints
one line each time an account finishes, so the count goes `[1/5]`, `[2/5]`, ...
as the deploys complete:

```text
[09:12:00] [0/5] deploying 5 account(s), 3 at a time, starts 30-60s apart.
[09:13:02] [1/5] siyam: ok - https://siyam-...-6080.app.github.dev
[09:13:10] [2/5] anis42: ok - https://anis42-...-6080.app.github.dev
[09:13:24] [3/5] bob: FAILED - https://bob-...-6080.app.github.dev
[09:14:02] [4/5] Michal6693: ok - https://Michal6693-...-6080.app.github.dev
[09:14:05] [5/5] rafi: ok - https://rafi-...-6080.app.github.dev
[09:14:05] [5/5] deploy finished: 4 ok, 1 failed.
```

- The counter follows the finish order, not the account order (three accounts run
  at the same time), and each line names the account, so it is clear which one
  deployed and which one failed.
- An account GitHub reports as quota-blocked is not part of the total: it gets
  its own `... no quota left; skipped until ...` line and N counts the accounts
  that actually deploy. A deploy that discovers the quota is gone shows up in
  the counter as `no quota left; skipped until <date>` instead of `FAILED`.
- The round after the pass has its own log line per check and the `round report`
  table at the end (see below).

## Options

| flag | meaning |
| --- | --- |
| `--token T` / `--token-file F` / `--profile P` | which account(s) to run |
| `--version` | print this build and exit (`2026-12-16.2`); a copy that does not know the flag is an old ZIP |
| `--gh PATH` | which `gh` binary to use (default: `GH_BIN`, `PATH`, then the install folders) |
| `--ca-bundle PEM` | trust this PEM bundle for HTTPS (`SSL_CERT_FILE`) — for a VPS with no CA store |
| `--insecure` | skip TLS verification, last resort: the tokens can be intercepted |
| `--codespace NAME` | use this codespace instead of picking one by `--repo` |
| `--repo OWNER/REPO` | repository whose codespace is used/created (`github/codespaces-jupyter`) |
| `--machine NAME` | machine type when a codespace has to be created |
| `--no-create` | fail instead of creating a codespace |
| `--idle-timeout MIN` | patch GitHub's idle timeout (max 240; `0` leaves it alone) |
| `--start-timeout SEC` | how long to wait for `Available` after a start (600) |
| `--port PORT` / `--port-wait SEC` / `--port-timeout SEC` / `--require-port` | forwarded-port handling (6080, 90 s, 900 s) |
| `--clone URL` / `--deploy CMD` / `--worker NAME` | what runs inside `debian_gui` |
| `--stop-after codespace\|terminal\|port\|deploy` | stop early (useful while tuning; `deploy` is the default) |
| `--stop-delay MIN` / `--no-stop` | minutes after entry when the round checks the codespace (60), or leave it running |
| `--stop-break MIN` | minutes a still-running codespace rests after the stop before it is started again (10) |
| `--max-cycles N` | stop the recycling round after N checks (`0` = endless, until the quota is used up) |
| `--refresh` | redeploy the codespaces GitHub stopped early, leave the running ones alone |
| `--loops N` | passes in a row (`0` = endless) |
| `--keepalive MIN` | touch the codespace every N minutes so the idle timer never fires (needs `--no-stop`) |
| `--retries N` / `--retry-delay SEC` | retry a failed account (1 retry, 20 s) |
| `--parallel N` | accounts handled at the same time (`3`; `1` = strictly one by one) |
| `--parallel-gap MIN-MAX` | seconds between two parallel starts, picked at random from the range per start (`30-60`) |
| `--list` / `--exec CMD` / `--stop-only` / `--quota-scan-only` | read-only or maintenance runs |
| `--debug` / `--quiet` | remote command output / no console output |

The deploy command defaults to
`CPU_PERCENT=75 WORKER=codespaces bash deploy-kryptex.sh`, and `--worker` changes
only the worker name. The clone defaults to `https://github.com/Kj-Anis/psm2.git`
inside `/root/psm2`.

## What a pass does

1. find the codespace by `--repo` (create it when `--no-create` is not set),
2. start it when GitHub stopped it, including waiting out `Shutting down`,
3. wait for the state `Available` and for SSH,
4. write `docker-compose.yml` and run `docker compose down` / `up -d`,
5. wait for `debian_gui`, verify the webtop (`127.0.0.1:6080`),
6. clone `--clone` inside the container,
7. start `--deploy` detached (`/root/deploy.log` in the container).

A failure is retried `--retries` times, then reported and the next account
continues. With `--loops` the whole account list runs again immediately; the round
runs **only on the last pass** — while another pass follows it would stop what the
next pass starts again, so it is skipped with a log line.

## The recycling check round (default)

The timer of an account starts when its codespace becomes `Available` — the
moment its session (and therefore its running hour) starts — and is written down
as *entry time*. A check is due `--stop-delay` minutes later (60 by default), so
it happens one full session hour after the start, not one hour after the whole
deploy pass ended. The round waits for that moment; at the end of the deploy it
only prints when the first check is, and the round itself says so too:

```text
Michal6693: codespace timer: check at 13:57 (in 57 min)
first check at 13:57 (in 57 min); the others follow when their hour is up.
```

Checks run up to `--parallel` at a time (default 3), started `--parallel-gap`
seconds apart. GitHub's idle timeout normally stops a codespace about 30 minutes
after the setup finishes, long before the hour, so the round does not simply
stop everything; what it does depends on the state it finds:

| state at the check | what happens |
| --- | --- |
| stopped (`Shutdown`/`Stopped`) — the idle timeout closed it early | started again right away and `--deploy` is run, so the account keeps working |
| running (`Available`) or still coming up | stopped, left alone for `--stop-break` minutes (default 10), then started again as a fresh session (no session runs past its hour) |
| `ShuttingDown` | waited out, then treated like stopped |
| `Deleted`/`Failed`/`Archived` | dropped from the round |

Every session that is started again goes back into the queue with its own
`--stop-delay` timer, so the round recycles the accounts until GitHub refuses a
start because the monthly quota is used up (that account is marked blocked and
dropped from the round). A codespace goes back into the queue only after its
check has finished, so a parallel round never checks the same codespace twice at
the same time. The round is **endless by default**: Ctrl+C ends it,
`--max-cycles N` stops it after N checks, and `--no-stop` skips it entirely.

### The report at the end of a round

When the round ends (queue empty, `--max-cycles`, or Ctrl+C) every account that
was handled gets one line in the terminal and in the log file:

```text
[04:31:07] round: 3 check(s), 2 deployed again, 1 stopped, 0 skipped.
[04:31:07] round report:
[04:31:07]   account          codespace                      checks deploy fail stop  result
[04:31:07]   Michal6693       congenial-space-succotash-pg9      3      2    0    1  deployed, next 05:31
[04:31:07]   anis42           orange-spoon-964g7x664x6437j       1      0    1    0  FAILED
[04:31:07]   siyam            refactored-enigma-rrw4pvq657g      1      0    0    0  quota used up, dropped
```

- `checks` — how many times the round looked at that account;
- `deploy` — deploys that finished ok, `fail` — failed attempts (after the
  retries), `stop` — codespaces the round stopped;
- `result` — `deployed, next HH:MM` (the next check of that codespace),
  `FAILED`, `quota used up, dropped`, `dropped (<state>)`, `still running,
  left alone` (`--refresh`) or `could not read it`.

`--refresh` prints the same table after its single pass.

`--refresh` keeps only the first row of the table: stopped codespaces are
deployed again, running ones are left alone, and the round ends after one pass
instead of recycling. `--refresh` cannot be combined with `--no-stop` or
`--stop-only`.

## Quota, logs and state

Quota skipping, the internet clock and the `codespaces-quota.csv` / `.json`
files behave like the browser version, and `gui/` and `cli/` share the same
files:

- before an account is touched its entry in `codespaces-quota.json` is checked:
  a blocked account is skipped right away, without a single GitHub call, and
  the log says when it will be tried again (`no quota left; skipped until
  2027-01-01`);
- quota is detected both when a `Start` is rejected and when GitHub refuses to
  *create* the codespace, so an account whose codespace was deleted no longer
  gets a create attempt on every run;
- GitHub's `HTTP 402 ... Usage of this codespace is currently disallowed:
  There is a billing issue` reply counts as quota too: it is what the API
  returns when the monthly free usage is gone (the web UI shows the quota as
  used up), so the account is written as blocked instead of failing on every
  run. Any `402` counts, whatever the text: a create is refused with the short
  `{"message": "Usage not allowed"}`, with no billing sentence at all;
- the account is then written as blocked until the 1st of the next month
  (`until`), so later passes, later loops and later runs try it again on that
  date, not before. When every selected account is blocked, the run exits
  immediately with `every account is out of quota; nothing to run before
  <date>.`;
- the JSON entry carries both `"quota": "blocked"` (this script) and
  `"blocked": true` / `"checked"` (what `gui/brave_codespaces_auto.py` reads),
  so a block written by either script stops the account in both;
- the state folder is the current directory, or the repository root when the
  file lives there, so running from `cli/` or from the root sees the same
  block; if only the CSV exists it is read instead;
- the endless check round deliberately burns the monthly quota: every account
  is redeployed until GitHub refuses, then it is marked blocked and dropped
  from the round; `--max-cycles` bounds the run;
- `--quota-scan-only` only reads the saved state;
- logs go to `logs/cli-<date>-<time>.log`;
- `--keepalive` runs after the summary and keeps touching the codespaces
  (SSH, container, miner) so GitHub's idle timeout never fires; it needs
  `--no-stop` and runs until Ctrl+C.

If an account starts working again before the 1st (for example after adding
paid usage), delete its entry from `codespaces-quota.json` (or set
`"until": ""`); the next run picks it up again.

## Forwarded port caveat

GitHub only adds a port to the codespace tunnel when an editor client
(VS Code/web) is attached or `.devcontainer/devcontainer.json` lists it in
`forwardPorts`. Without a client, `gh codespace ports` stays empty and
`https://NAME-PORT.app.github.dev` answers 404 even though the container is
healthy. The CLI verifies the webtop from inside the codespace and continues with
the deploy. For a public URL add:

```json
"forwardPorts": [6080],
"portsAttributes": { "6080": { "visibility": "public" } }
```

to the devcontainer config and use `--require-port`. For a local URL:
`gh codespace ports forward 6080:6080 -c NAME`.

## Troubleshooting

| symptom | cause / fix |
| --- | --- |
| `the gh CLI is required` | install `gh` and put it in `PATH` |
| `token ... rejected` | the PAT is expired or lacks the `codespace` scope; create a new one with `gui/brave_pat_tokens.py` |
| `repository ... is not visible with this token` | the account cannot see `--repo`; pass another `--repo` or `--codespace` |
| SSH never answers | no SSH key registered for the account, or the codespace is still starting; check `gh codespace ssh -c NAME` by hand |
| port 404 / empty `gh codespace ports` | see the forwarded port caveat above |
| `Conflict. The container name "/debian_gui" is already in use` | a container from an older run holds the fixed name; the deploy now runs `docker rm -f debian_gui` before `docker compose up -d`, so it clears by itself (if it still happens, stop the codespace once and deploy again) |
| `HTTP 402 ... There is a billing issue` | the API reply when the monthly free usage is gone: it is treated as quota, so the account is marked blocked until the 1st and skipped (if the payment method is the real problem, fix it in GitHub billing and delete the account's entry from `codespaces-quota.json`) |
| `HTTP 402 /user/codespaces: Usage not allowed` on a create | the same quota answer in its short form (GitHub sends no billing text on a create); any 402 is treated as quota, so the account is blocked until the 1st instead of being retried and counted as a failure. A brand-new account can also get it when GitHub has flagged the account, which does not clear on the 1st |
| `no token in ...` | the token file is empty or `--profile` matches nothing |
| `[SSL: CERTIFICATE_VERIFY_FAILED] ... unable to get local issuer certificate` | the Python has no usable trust store. Linux: install `ca-certificates` (`apt install ca-certificates` / `apk add ca-certificates`), or `--ca-bundle`, or `pip install certifi`. Windows: run `python cli/add_tokens.py --check-tls`; `pip install certifi` (pip brings its own bundle) or `--ca-bundle` pointing at pip's `cacert.pem` fixes it, exporting the store only helps when the root is in the store. Both scripts also use `certifi` and pip's vendored bundle automatically; `--insecure` is the last resort |
| the TLS hint mentions no `pip certifi` line, or `--version` / `--check-tls` is an unknown option | the copy is an old ZIP download; `git clone`/`git pull` the current `main` (a ZIP is frozen at the moment it was downloaded) |
