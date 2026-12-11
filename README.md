# k-script

Windows automation for the daily **Brave -> GitHub Codespaces -> webtop** workflow.
It drives one Brave profile at a time over the DevTools protocol:

1. start Brave in the requested profile(s),
2. open the codespace from the dashboard (creating it from the template when needed),
3. write `docker-compose.yml` and start the webtop container,
4. wait for the forwarded port and open the remote desktop,
5. clone the repository inside the container and start the deploy,
6. after the timer (on the last pass), stop the codespace again.

Several profiles can be run in one pass, with an optional loop over the whole
program. Passes run back to back: one pass over 50 profiles takes about 200
minutes, which is already longer than the one-hour timer of the first profile.

Brave restores the tab of the previous run when a profile is entered again. A
tab that survived the hard kill (`taskkill`) still shows up in the DevTools
target list with its old URL, but its renderer is gone, so every command sent
to it hangs. The script closes such a tab and opens a fresh dashboard instead
of waiting out the socket timeout, and it suppresses the "restore pages"
bubble at startup.

## Requirements

- Windows 10/11
- Python 3.9+ (tested on 3.11) - **standard library only, no `pip install`**
- Brave installed; DevTools runs on port 9222
- The GitHub account of every profile must already be signed in

## Usage

```powershell
python brave_codespaces_auto.py                 # asks for the profile count
python brave_codespaces_auto.py --profiles 1-4  # no questions, profiles 1-4
python brave_codespaces_auto.py --profiles 1-4 --loops 3
python brave_codespaces_auto.py --loops 0       # endless passes (Ctrl+C stops)
python brave_codespaces_auto.py --worker rig2   # another Kryptex worker name
python brave_codespaces_auto.py --stop-delay 30 # stop 30 min after entry
python brave_codespaces_auto.py --no-stop       # leave the codespaces running
python brave_codespaces_auto.py --refresh       # restart the ones GitHub stopped
python brave_codespaces_auto.py --stop-only     # stop them now, no deploy
python brave_codespaces_auto.py --quota-scan-only  # quota CSV only, no deploy
```

The loop question also accepts `0` for endless mode. The deploy command uses the
fixed Kryptex worker name `codespaces` (`--worker` changes it), so every
codespace is grouped under one worker instead of a random hostname.

## The round after a pass

The default flow for 50 profiles is: deploy profile 1, then 2, ... then 50, and
start again at profile 1 as soon as number 50 is done. One pass takes about 200
minutes (4 minutes per profile), which is already longer than the one-hour timer
of the first profile, so there is **no pause between two passes**. Profile 1's
codespace has usually been stopped by GitHub's idle timeout by then, and the
second pass starts it again before deploying, so every pass gives every account
a fresh session.

Every profile has its own one-hour timer that starts when its codespace is
entered. On the last pass the script re-enters the profiles whose hour is up:

| mode | what the round does |
| --- | --- |
| default | stops the codespace of every expired profile (`Stop codespace` in the row menu) |
| `--refresh` | the opposite: a codespace GitHub already stopped is **started again and deployed**, a codespace that is still running is left alone |
| `--no-stop` | no round at all; the codespaces are left to GitHub's idle timeout |

The round runs **only on the last pass**. While another pass follows it would
just stop the codespaces that the next pass starts again moments later, so it is
skipped with a log line instead.

`--refresh` is meant for a single pass or for accounts whose idle timeout stops
the codespace before the next pass reaches them: instead of a profile sitting
dead until the loop comes around again, it is brought back as soon as its hour is
up. A half-stopped row ("Shutting down") is waited out first, then started.
`--refresh` and `--no-stop` cannot be combined.

Keep in mind that a codespace is billed while it runs, so keeping all of them
alive burns the monthly 120 core-hours faster; the refresh round never starts a
profile that is already running.

## Codespaces quota per profile

The quota is checked per profile, when the profile is entered: the dashboard is
opened for the deploy anyway, so the script reads GitHub's quota banner right
there and writes `codespaces-quota.csv` (and `codespaces-quota.json`) next to
the script. There is no separate scan pass over all profiles first.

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

`python brave_codespaces_auto.py --help` lists every option.

## Tokens for `gh` / the REST API

`brave_pat_tokens.py` creates the token each account needs when the Codespaces
work is driven from the command line instead of the browser. It uses the Brave
profile that is already signed in, so there is no password prompt and no device
flow:

```powershell
python brave_pat_tokens.py --profile 3          # one profile
python brave_pat_tokens.py --profiles 1-50      # every profile
python brave_pat_tokens.py --test               # verify the saved tokens only
python brave_pat_tokens.py --token ghp_xxx      # verify one token
```

For each profile it opens `https://github.com/settings/tokens/new?scopes=codespace`,
fills the note, clicks **No expiration**, leaves only the `codespace` scope
checked and clicks **Generate token**; the token is then read back from the page,
checked against `GET /user` (account name) and `GET /user/codespaces` (the scope
works), and written to `codespaces-tokens.json`.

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
| `--debug` | screenshot every step into `shots/pat/` |

`codespaces-tokens.json` is in `.gitignore` and only the first 12 characters of
a token are ever logged. Treat it like a password file: anyone holding it can
start, stop and exec into that account's codespaces.

Screenshots (`shots/`) and run logs (`logs/`) are written next to the scripts
for debugging; both folders are ignored by git.
