# Brave GUI automation (`gui/`)

Windows automation for the daily **Brave -> GitHub Codespaces -> webtop** workflow.
It drives one Brave profile at a time over the DevTools protocol (CDP), so nothing
has to be clicked by hand:

1. start Brave in the requested profile(s) with DevTools on port 9222 (restarting
   Brave first when it runs without the port),
2. open the codespace from the dashboard (creating it from the template when needed),
3. write `docker-compose.yml` and start the webtop container,
4. wait for the forwarded port and open the remote desktop,
5. clone the repository inside the container and start the deploy,
6. on the last pass, recycle each profile's codespace once that profile's hour is
   up: one GitHub's idle timeout already stopped is deployed again, one that is
   still running is stopped and started as a fresh session. The new session gets
   its own hour, so this runs until the monthly quota is used up (Ctrl+C ends it,
   `--max-cycles N` limits it).

Everything here is browser UI automation. The browser-free REST/`gh` version of
the same pipeline lives in [`../cli/`](../cli/README.md).

## Files

| file | what it is |
| --- | --- |
| `brave_codespaces_auto.py` | the pipeline: CDP client, Brave launcher, dashboard/editor/terminal automation, quota, loops, check round |
| `brave_pat_tokens.py` | creates a classic GitHub PAT (no expiration, `codespace` scope) through each signed-in Brave profile and verifies it over REST |
| `brave_profile_switch.py` | reads Brave's profile registry and switches profiles by clicking the avatar menu; also a standalone tool |

`brave_codespaces_auto.py` adds its own folder to `sys.path`, so the three files
work both from the repository root and from inside `gui/`.

## Requirements

- Windows 10/11
- Python 3.9+ (tested on 3.11) — **standard library only, no `pip install`**
- Brave installed; DevTools runs on port 9222
- The GitHub account of every profile must already be signed in

## Usage

Run from the repository root (or `cd gui` and drop the `gui/` prefix):

```powershell
python gui/brave_codespaces_auto.py                 # asks for the profile count
python gui/brave_codespaces_auto.py --profiles 1-4  # no questions, profiles 1-4
python gui/brave_codespaces_auto.py --profile 3     # one profile only
python gui/brave_codespaces_auto.py --profiles 1-4 --loops 3
python gui/brave_codespaces_auto.py --loops 0       # endless passes (Ctrl+C stops)
python gui/brave_codespaces_auto.py --worker rig2   # another Kryptex worker name
python gui/brave_codespaces_auto.py --stop-delay 30 # check 30 min after entry
python gui/brave_codespaces_auto.py --max-cycles 4  # four checks, then exit
python gui/brave_codespaces_auto.py --no-stop       # leave the codespaces running
python gui/brave_codespaces_auto.py --refresh       # only redeploy the ones GitHub stopped
python gui/brave_codespaces_auto.py --stop-only     # stop them now, no deploy
python gui/brave_codespaces_auto.py --quota-scan-only  # quota CSV only, no deploy
```

`--profiles` accepts `6`, `1-4` or `1,3`; `--profile` is a single profile instead.
The loop question also accepts `0` for endless mode. The deploy command uses the
fixed Kryptex worker name `codespaces` (`--worker` changes it), so every codespace
is grouped under one worker instead of a random hostname.

| flag | meaning |
| --- | --- |
| `--port PORT` | forwarded port to open (default 6080) |
| `--cdp-port PORT` | DevTools port (default 9222) |
| `--url` / `--repo` / `--card` | dashboard URL, repository of the codespace, template card |
| `--keep-tabs` | do not close the other tabs |
| `--no-restart` | never restart an already running Brave |
| `--keep-brave` | leave Brave open at the end |
| `--debug` | save a screenshot after every step (`shots/`) |
| `--clone URL` / `--deploy CMD` | what runs inside the webtop (`--clone "" --deploy ""` skips the repo step) |
| `--stop-after dashboard\|codespace\|terminal\|port\|deploy` | stop early while tuning |
| `--retries N` / `--retry-delay SEC` | retry a failed profile (default 1 retry, 20 s) |
| `--stop-delay MIN` / `--no-stop` / `--refresh` | check-round behaviour (see below) |
| `--max-cycles N` | stop the recycling round after N checks (`0` = endless, until the quota is used up) |
| `--stop-only` / `--quota-scan-only` | maintenance runs without a deploy |

## The round after a pass

The default flow for 50 profiles is: deploy profile 1, then 2, ... then 50, and
start again at profile 1 as soon as number 50 is done. One pass takes about 200
minutes (4 minutes per profile), which is already longer than the one-hour timer
of the first profile, so there is **no pause between two passes**. Profile 1's
codespace has usually been stopped by GitHub's idle timeout by then, and the
second pass starts it again before deploying, so every pass gives every account
a fresh session.

Every profile has its own one-hour timer that starts when its codespace is
entered. On the last pass the script re-enters the profiles whose hour is up,
in timer order:

| state at the check | what the round does |
| --- | --- |
| stopped (`Shutdown`/`Stopped`) | GitHub's idle timeout closed it early, so the codespace is **started again and deployed** and the account keeps mining |
| running (`Active`, or still coming up) | the hour is up, so the codespace is **stopped** (`Stop codespace` in the row menu) and **started again as a fresh session** |
| `Shutting down` | waited out first, then handled like a stopped one |
| no codespace | dropped from the round; `--refresh` creates one instead |

Every session that is started again goes back into the queue with its own
one-hour timer, so the round is **endless by default** and keeps recycling the
profiles until GitHub reports the monthly quota as used up (that profile is
marked quota-blocked and dropped from the round). `Ctrl+C` ends the round and
`--max-cycles N` stops it after N checks. The round runs **only on the last
pass**; while another pass follows it would just stop or redeploy what the next
pass starts again moments later, so it is skipped with a log line instead.

`--refresh` keeps only the first row of the table: a codespace GitHub already
stopped is started and deployed, a codespace that is still running is left
alone, and the round ends after one pass instead of recycling. `--refresh` and
`--no-stop` cannot be combined.

Keep in mind that the endless round deliberately uses the monthly 120 core-hours
as fast as possible; `--max-cycles` or `--no-stop` bound the run.

## Codespaces quota per profile

The quota is checked per profile, when the profile is entered: the dashboard is
opened for the deploy anyway, so the script reads GitHub's quota banner right
there and writes `codespaces-quota.csv` (and `codespaces-quota.json`) into the
working directory (the repository root in the examples above). There is no
separate scan pass over all profiles first.

| column | meaning |
| --- | --- |
| `profile` | Brave profile name (`1`, `2`, ...) |
| `brave_profile` | Brave profile folder (`Profile 4`, ...) |
| `github_account` | GitHub login shown on the dashboard |
| `codespace_quota` | `ok`, `blocked` or `unknown` |
| `checked_at` | when the dashboard was read |
| `skip_until` | first day of next month while the account is blocked |
| `note` | GitHub's banner line |

A personal account gets 120 core-hours and 15 GB-month of storage per billing
cycle. When that is used up (or a spending budget is reached) GitHub disables
"Start" and shows *"You are out of monthly free usage or have exceeded your
budget for Codespaces."* Such a profile is **skipped without retry** until the
1st of the next month, and the other profiles keep running; the account is
written to the CSV immediately. Once every profile has been visited this way,
later passes and later runs read the saved status and skip the blocked profiles
without opening Brave for them. If every selected profile is blocked the run
stops with a message. `--quota-scan-only` collects the status of every profile
on its own (no deploy) and writes the CSV.

The CSV is portable, so it can be copied to another machine/VPS together with
the scripts. When `codespaces-quota.json` is missing the script rebuilds the
state from the CSV, so both files carry the same information; delete both to
force a fresh check.

The script does not trust the device clock: at startup (and every six hours) it
reads the current time from the HTTP `Date` header of `api.github.com` /
`github.com` and advances it with the monotonic clock. The quota reset is
evaluated against GitHub's UTC date, so a VPS whose clock is days off cannot
skip an account for an extra month or unblock it too early. The device clock is
used only when every server is unreachable (the run logs a warning then).

`python gui/brave_codespaces_auto.py --help` lists every option.

## Tokens for `gh` / the REST API

`brave_pat_tokens.py` creates the token each account needs when the Codespaces
work is driven from the command line (`../cli/`) instead of the browser. It uses
the Brave profile that is already signed in, so there is no password prompt and
no device flow:

```powershell
python gui/brave_pat_tokens.py --profile 3          # one profile
python gui/brave_pat_tokens.py --profiles 1-50      # every profile
python gui/brave_pat_tokens.py --test               # verify the saved tokens only
python gui/brave_pat_tokens.py --token ghp_xxx      # verify one token
```

For each profile it opens `https://github.com/settings/tokens/new?scopes=codespace`,
fills the note, clicks **No expiration**, leaves only the `codespace` scope
checked and clicks **Generate token**; the token is then read back from the page,
checked against `GET /user` (account name) and `GET /user/codespaces` (the scope
works), and written to `codespaces-tokens.json`. With several profiles the script
relaunches Brave into each profile on the same DevTools port and works through
them one after another.

GitHub asks for sudo mode on that page when the session is a few hours old. The
script clicks **Verify via email** and takes the six-digit code from
`--sudo-code`, from a file it watches (`--sudo-code-file code.txt`, handy for a
long run: drop the next code in whenever the log asks) or from the console
prompt when it runs interactively.

| flag | meaning |
| --- | --- |
| `--force` | create a new token even when the profile already has one |
| `--retest` | verify the saved token of every profile that is skipped |
| `--scopes codespace,repo` | exactly the scopes to leave checked |
| `--note` | token note (default `codespaces-auto` + profile number) |
| `--out` | another token file |
| `--sudo-code` / `--sudo-code-file` | email code for sudo mode |
| `--debug` | screenshot every step into `shots/pat/` |

`codespaces-tokens.json` lives in the repository root (shared with `cli/`) and is
in `.gitignore`. Only the first 12 characters of a token are ever logged. Treat it
like a password file: anyone holding it can start, stop and exec into that
account's codespaces.

Tokens you already have can instead be stored by hand with
[`../cli/add_tokens.py`](../cli/README.md), which checks each one against
`GET /user` and `GET /user/codespaces` before writing the same file.

## Output files

| path | content |
| --- | --- |
| `logs/run-<date>-<time>.log` | mirrored console output of a run |
| `shots/<profile>/` | screenshots, and `99-failed.png` for a failed profile |
| `shots/pat/` | screenshots of the token flow (`--debug`) |
| `codespaces-quota.csv` / `.json` | per-profile quota state (shared with `cli/`) |
| `codespaces-tokens.json` | one PAT per profile (shared with `cli/`, git-ignored) |

All of them are written to the working directory (the repository root when the
scripts are started from there) and are ignored by git except the scripts
themselves.

## Brave tab notes

Brave restores the tab of the previous run when a profile is entered again. A tab
that survived the hard kill (`taskkill`) still shows up in the DevTools target
list with its old URL, but its renderer is gone, so every command sent to it
hangs. The script closes such a tab and opens a fresh dashboard instead of waiting
out the socket timeout, and it suppresses the "restore pages" bubble at startup.
When it closes leftover tabs it opens the new tab first: closing the last tab
makes Brave exit and the CDP port disappears.
