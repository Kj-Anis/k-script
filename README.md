# k-script

Windows automation for the daily **Brave -> GitHub Codespaces -> webtop** workflow.
It drives one Brave profile at a time over the DevTools protocol:

1. start Brave in the requested profile(s),
2. open the codespace from the dashboard (creating it from the template when needed),
3. write `docker-compose.yml` and start the webtop container,
4. wait for the forwarded port and open the remote desktop,
5. clone the repository inside the container and start the deploy,
6. after the timer, stop the codespace again.

Several profiles can be run in one pass, with an optional loop over the whole
program and a random pause between passes.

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
python brave_codespaces_auto.py --stop-only     # stop them now, no deploy
```

The loop question also accepts `0` for endless mode. The deploy command uses the
fixed Kryptex worker name `codespaces` (`--worker` changes it), so every
codespace is grouped under one worker instead of a random hostname.

`python brave_codespaces_auto.py --help` lists every option.

Screenshots (`shots/`) and run logs (`logs/`) are written next to the scripts
for debugging; both folders are ignored by git.
