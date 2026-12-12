# k-script

Windows automation for the daily **GitHub Codespaces -> webtop -> deploy**
workflow, in two independent flavours:

| folder | entry point | how it drives GitHub |
| --- | --- | --- |
| [`gui/`](gui/README.md) | `gui/brave_codespaces_auto.py` | Brave profiles over the DevTools protocol (dashboard, editor, terminal, remote desktop clicked through the browser) |
| [`cli/`](cli/README.md) | `cli/codespaces_cli.py` | REST API + `gh codespace ssh` + `docker exec`; no browser at all |

Both run the same pipeline per account: pick/create the codespace, start it,
write `docker-compose.yml`, start the webtop container, wait for the forwarded
port, clone the repository inside the container and start
`CPU_PERCENT=75 WORKER=codespaces bash deploy-kryptex.sh` detached. Both share
the loop and the recycling hour-check round (stopped early -> deploy again, still
running -> stop and restart, endless until the monthly quota is used up) plus the
quota bookkeeping.

## Layout

```
gui/
  brave_codespaces_auto.py    main browser pipeline (CDP client, Brave launcher, automation)
  brave_pat_tokens.py         create a classic PAT per signed-in Brave profile
  brave_profile_switch.py     Brave profile registry + avatar-menu switching
  README.md                   usage, hour-check round, quota, tokens
cli/
  codespaces_cli.py           browser-free pipeline over REST + gh + docker
  add_tokens.py               store PATs by hand, verified over the REST API
  README.md                   usage, options, keepalive, forwarded-port caveat
README.md                     this file
```

- The GUI scripts need Brave, a signed-in profile per account and DevTools on
  port 9222.
- The CLI script needs the `gh` CLI in `PATH` and an SSH key registered on the
  account, but no browser.
- `gui/brave_pat_tokens.py` creates the tokens the CLI uses, so the GUI folder is
  the natural place to start even for a CLI-only setup.

## Quick start

```powershell
# browser version: asks for the profile count, then loops
python gui/brave_codespaces_auto.py

# create PATs for every signed-in profile (writes ../codespaces-tokens.json)
python gui/brave_pat_tokens.py --profiles 1-50

# or store existing tokens by hand: asks how many, checks each one, saves them
python cli/add_tokens.py

# browser-free version with those tokens
$env:GH_TOKEN = "ghp_xxx"
python cli/codespaces_cli.py --token-file codespaces-tokens.json
```

Every command in the two READMEs can be run from this directory with the folder
prefix shown above, or from inside the folder without it.

## Shared files

These live in the directory the script is started from (this repository root in
the examples) and are ignored by git:

| path | written by | content |
| --- | --- | --- |
| `codespaces-quota.csv` / `.json` | both | per-account quota state and the monthly skip date |
| `codespaces-tokens.json` | `gui/brave_pat_tokens.py`, `cli/add_tokens.py` | one PAT per profile, read by `cli/codespaces_cli.py` |
| `logs/run-*.log` | GUI | mirrored console output of a browser run |
| `logs/cli-*.log` | CLI | mirrored console output of a CLI run |
| `shots/` | GUI | step screenshots (`--debug`), `99-failed.png` per failed profile |

Both scripts check `codespaces-quota.json` before they touch an account: an
account GitHub refused (quota used up) is skipped without a single API call and
tried again on the 1st of the next month. The CLI looks for the file in the
current directory and then in the repository root, so starting it from `cli/`
still sees a block written from the root. Delete `codespaces-quota.*` to force a
fresh quota check. `codespaces-tokens.json` is a password file: only its first
12 characters are ever logged.

## Requirements

- Windows 10/11
- Python 3.9+ (tested on 3.11) — **standard library only, no `pip install`**
- GUI: Brave installed and every profile already signed in to GitHub
- CLI: [`gh` CLI](https://cli.github.com) and an SSH key registered on the account

`python gui/brave_codespaces_auto.py --help` and
`python cli/codespaces_cli.py --help` list every option.
