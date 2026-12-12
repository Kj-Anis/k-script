#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
codespaces_cli.py
=================

CLI replacement for `gui/brave_codespaces_auto.py`: the same pipeline
(codespace -> docker -> webtop -> forwarded port -> clone + deploy), but
without Brave, DevTools or any browser UI.

Everything that the dashboard used to be clicked through is done over the
GitHub REST API; the interactive terminal steps run over `gh codespace ssh`
(and `docker exec` for the webtop container).

Pipeline per account
--------------------
1. pick the codespace of `--repo` (or create one from that repository),
2. start it when GitHub stopped it and wait until it is available,
3. wait until SSH answers,
4. write `docker-compose.yml`, run `docker compose down` / `up -d`, wait for
   the `debian_gui` container,
5. wait for the forwarded port (default 6080), set it public, wait until the
   webtop answers,
6. clone `--clone` inside the container and start `--deploy` detached,
7. after the last pass, recycle every codespace `--stop-delay` minutes after it
   was entered: one that GitHub's idle timeout already stopped is deployed
   again right away, one that is still running has used its hour, so it is
   stopped and rests `--stop-break` minutes (default 10) before it is started as
   a fresh session. The new session goes back into the queue, so this runs until
   the monthly quota is used up (Ctrl+C, or `--max-cycles N`). When the round
   ends it prints one line per account (`round report`) with its checks, deploys,
   failures, stops and result. `--no-stop` skips the round, `--refresh` only
   restarts the stopped ones and leaves the running ones alone.

One account
-----------
The normal case this was written for is a single PAT and a single codespace
(run from the repository root; `cd cli` drops the `cli/` prefix):

    python cli/codespaces_cli.py --token ghp_xxx
    python cli/codespaces_cli.py --token ghp_xxx --max-cycles 3      # three checks
    python cli/codespaces_cli.py --token ghp_xxx --stop-after port   # no deploy
    python cli/codespaces_cli.py --token ghp_xxx --no-stop           # leave it running

More accounts (the `codespaces-tokens.json` written by gui/brave_pat_tokens.py or
by cli/add_tokens.py, which lives in the repository root) work as well:

    python cli/codespaces_cli.py --token-file codespaces-tokens.json
    python cli/codespaces_cli.py --token-file codespaces-tokens.json --profile "Profile 4"

Requirements
------------
Python 3.9+ (standard library only) and the `gh` CLI, authenticated by the PAT
itself (the script passes the token as GH_TOKEN to `gh`). `gh` is looked up in
GH_BIN, then PATH, then the usual install folders; `--gh PATH` picks one
explicitly. `gh codespace ssh` also needs an SSH key that is registered on the
account; gh offers to create one on first use.
"""

from __future__ import annotations

import argparse
import base64
import csv
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass, field
from datetime import date, datetime, timezone
from email.utils import parsedate_to_datetime
from pathlib import Path

API = "https://api.github.com"
USER_AGENT = "codespaces-cli/1.0"
MASK_CHARS = 12

DEFAULT_REPO = "github/codespaces-jupyter"
DEFAULT_CARD_REPO = "github/codespaces-jupyter"
DEFAULT_WORKER = "codespaces"
DEFAULT_PORT = 6080
DEFAULT_CONTAINER = "debian_gui"
DEFAULT_CLONE = "https://github.com/Kj-Anis/psm2.git"

DEPLOY_TEMPLATE = "CPU_PERCENT=75 WORKER={worker} bash deploy-kryptex.sh"

COMPOSE_TEXT = """\
services:
  debian-desktop:
    image: lscr.io/linuxserver/webtop:debian-xfce
    container_name: debian_gui
    privileged: true
    ports:
      - '6080:3000'
"""

# Codespace states as reported by GET /user/codespaces.
RUNNING_STATES = {"available"}
PENDING_STATES = {"created", "queued", "provisioning", "starting", "rebuilding",
                  "updating", "exporting", "awaiting"}
SHUTTING_DOWN_STATES = {"shuttingdown", "stopping"}
STOPPED_STATES = {"shutdown", "unavailable", "stopped"}
DEAD_STATES = {"deleted", "failed", "archived", "moved"}

QUOTA_RE = re.compile(
    r"out of monthly|monthly free|free usage|budget|spending limit|"
    r"codespaces usage|quota", re.I)

LOGS_DIR = Path.cwd() / "logs"
QUOTA_CSV = Path.cwd() / "codespaces-quota.csv"
QUOTA_STATE_FILE = Path.cwd() / "codespaces-quota.json"

# Portable gh on this workstation (G:\win-apps\Github-Cli\bin\gh.exe).
PORTABLE_GH_DIR = Path(r"G:\win-apps\Github-Cli")

LOG_FILE: Path | None = None
QUIET = False
QUOTA_STATE: dict[str, dict] = {}

def find_gh() -> str | None:
    """The gh CLI: GH_BIN/GH_PATH, then PATH, then the usual install folders."""
    for variable in ("GH_BIN", "GH_PATH"):
        value = os.environ.get(variable)
        if not value:
            continue
        path = Path(value).expanduser()
        if path.is_dir():
            path = path / ("gh.exe" if os.name == "nt" else "gh")
        if path.is_file():
            return str(path)
    found = shutil.which("gh") or shutil.which("gh.exe")
    if found:
        return found
    homes = [Path(os.environ[name]) for name in
             ("LOCALAPPDATA", "PROGRAMFILES", "PROGRAMFILES(X86)")
             if os.environ.get(name)]
    homes.append(PORTABLE_GH_DIR)
    for home in homes:
        for folder in (Path("GitHubCLI") / "bin", Path("Programs") / "GitHub CLI",
                       Path("GitHub CLI"), Path("bin"), Path(".")):
            path = home / folder / ("gh.exe" if os.name == "nt" else "gh")
            if path.is_file():
                return str(path)
    return None


_GH = find_gh()

GH_MISSING = (
    "the `gh` CLI was not found; it is needed for `gh codespace ssh` and the "
    "forwarded port.\n"
    "install it: winget install --id GitHub.cli -e\n"
    "or point at it: --gh \"C:\\path\\to\\gh.exe\" (the GH_BIN variable works "
    "too)")


# --------------------------------------------------------------------------- #
# Logging
# --------------------------------------------------------------------------- #

def _stamp() -> str:
    return datetime.now().strftime("%H:%M:%S")


def log(message: str) -> None:
    line = f"[{_stamp()}] {message}"
    if not QUIET:
        print(line, flush=True)
    if LOG_FILE is not None:
        try:
            with LOG_FILE.open("a", encoding="utf-8") as handle:
                handle.write(line + "\n")
        except OSError:
            pass


def start_log() -> None:
    global LOG_FILE
    try:
        LOGS_DIR.mkdir(parents=True, exist_ok=True)
        LOG_FILE = LOGS_DIR / f"cli-{datetime.now().strftime('%Y%m%d-%H%M%S')}.log"
    except OSError:
        LOG_FILE = None


def mask(token: str) -> str:
    return f"{token[:MASK_CHARS]}...({len(token)} chars)" if token else "-"


# --------------------------------------------------------------------------- #
# Internet time (the device clock is not trusted for the quota reset date)
# --------------------------------------------------------------------------- #

_internet_epoch: float | None = None
_sync_monotonic: float = 0.0


def sync_internet_time() -> None:
    global _internet_epoch
    for url in ("https://api.github.com", "https://github.com"):
        try:
            request = urllib.request.Request(url, method="HEAD",
                                             headers={"User-Agent": USER_AGENT})
            with urllib.request.urlopen(request, timeout=10) as response:
                header = response.headers.get("Date")
            if header:
                server = parsedate_to_datetime(header)
                if server.tzinfo is None:
                    server = server.replace(tzinfo=timezone.utc)
                _internet_epoch = server.timestamp()
                _sync_monotonic = time.monotonic()
                log(f"internet time: {internet_stamp()} "
                    f"(from {urllib.parse.urlparse(url).netloc})")
                return
        except (OSError, ValueError):
            continue
    log("internet time unavailable; using the device clock "
        "(the quota reset date may be wrong).")


def now() -> datetime:
    if _internet_epoch is None:
        return datetime.now(timezone.utc)
    return datetime.fromtimestamp(
        _internet_epoch + (time.monotonic() - _sync_monotonic), timezone.utc)


def internet_stamp() -> str:
    return now().strftime("%Y-%m-%d %H:%M:%S UTC")


def next_quota_reset(today: date | None = None) -> str:
    today = today or now().date()
    if today.month == 12:
        return date(today.year + 1, 1, 1).isoformat()
    return date(today.year, today.month + 1, 1).isoformat()


# --------------------------------------------------------------------------- #
# Quota state (same files/columns as the browser script)
# --------------------------------------------------------------------------- #

def load_quota_state() -> dict[str, dict]:
    state: dict[str, dict] = {}
    try:
        data = json.loads(QUOTA_STATE_FILE.read_text(encoding="utf-8"))
        if isinstance(data, dict):
            state = {str(k): v for k, v in data.items() if isinstance(v, dict)}
    except (OSError, ValueError):
        state = {}
    if state:
        return state
    try:
        with QUOTA_CSV.open(newline="", encoding="utf-8") as handle:
            for row in csv.DictReader(handle):
                key = (row.get("profile") or "").strip()
                if not key:
                    continue
                quota = (row.get("codespace_quota") or "").strip().lower() or "unknown"
                until = (row.get("skip_until") or "").strip()
                state[key] = {
                    "github_account": (row.get("github_account") or "").strip(),
                    "quota": quota,
                    "until": until if quota == "blocked" else "",
                    "note": (row.get("note") or "").strip(),
                    "checked_at": (row.get("checked_at") or "").strip(),
                }
    except (OSError, ValueError):
        pass
    return state


def save_quota_state() -> None:
    try:
        tmp = QUOTA_STATE_FILE.with_suffix(".json.tmp")
        tmp.write_text(json.dumps(QUOTA_STATE, indent=2, sort_keys=True) + "\n",
                       encoding="utf-8")
        tmp.replace(QUOTA_STATE_FILE)
    except OSError as error:
        log(f"could not write {QUOTA_STATE_FILE.name}: {error}")


def write_quota_csv(quiet: bool = False) -> None:
    if not QUOTA_STATE:
        return
    rows = []
    for key in sorted(QUOTA_STATE):
        entry = QUOTA_STATE[key]
        blocked = quota_blocked_until(key)
        quota = "blocked" if blocked else (entry.get("quota") or "unknown")
        rows.append({
            "profile": key,
            "brave_profile": "",
            "github_account": entry.get("github_account") or "",
            "codespace_quota": quota,
            "checked_at": entry.get("checked_at") or "",
            "skip_until": entry.get("until") if blocked else "",
            "note": entry.get("note") or "",
        })
    try:
        tmp = QUOTA_CSV.with_suffix(".csv.tmp")
        with tmp.open("w", newline="", encoding="utf-8") as handle:
            writer = csv.DictWriter(handle, fieldnames=[
                "profile", "brave_profile", "github_account", "codespace_quota",
                "checked_at", "skip_until", "note"])
            writer.writeheader()
            writer.writerows(rows)
        tmp.replace(QUOTA_CSV)
        if not quiet:
            log(f"quota status for {len(rows)} account(s) written to {QUOTA_CSV.name}")
    except OSError as error:
        log(f"could not write {QUOTA_CSV.name}: {error}")


def quota_blocked_until(key: str) -> str:
    entry = QUOTA_STATE.get(key) or {}
    if (entry.get("quota") or "").lower() != "blocked":
        return ""
    until = entry.get("until") or ""
    if until and until <= now().date().isoformat():
        entry["quota"] = "unknown"       # monthly reset passed; re-check on entry
        entry["until"] = ""
        return ""
    return until


def mark_quota_blocked(key: str, reason: str, account: str = "") -> None:
    entry = QUOTA_STATE.setdefault(key, {})
    entry.update({
        "github_account": account or entry.get("github_account") or "",
        "quota": "blocked",
        "until": next_quota_reset(),
        "checked_at": internet_stamp(),
        "note": reason[:300],
    })
    save_quota_state()
    write_quota_csv(quiet=True)
    log(f"quota-blocked until {entry['until']}: {key!r} ({reason[:160]})")


def mark_quota_ok(key: str, account: str = "") -> None:
    entry = QUOTA_STATE.setdefault(key, {})
    entry.update({
        "github_account": account or entry.get("github_account") or "",
        "quota": "ok",
        "until": "",
        "checked_at": internet_stamp(),
        "note": "",
    })
    save_quota_state()
    write_quota_csv(quiet=True)


# --------------------------------------------------------------------------- #
# REST client
# --------------------------------------------------------------------------- #

class ApiError(RuntimeError):
    def __init__(self, status: int, path: str, message: str):
        super().__init__(f"HTTP {status} {path}: {message}")
        self.status = status
        self.path = path
        self.message = message


def api(token: str, method: str, path: str,
        payload: dict | None = None, timeout: float = 30.0) -> tuple[int, dict, bytes]:
    body = None if payload is None else json.dumps(payload).encode("utf-8")
    request = urllib.request.Request(
        API + path, method=method, data=body,
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "Content-Type": "application/json",
            "User-Agent": USER_AGENT,
        })
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return response.status, dict(response.headers), response.read()
    except urllib.error.HTTPError as error:
        detail = error.read().decode("utf-8", "replace")
        try:
            message = (json.loads(detail) or {}).get("message") or detail
        except ValueError:
            message = detail
        raise ApiError(error.code, path, str(message)) from None
    except urllib.error.URLError as error:
        raise ApiError(0, path, str(error.reason)) from None


def api_json(token: str, method: str, path: str,
             payload: dict | None = None, timeout: float = 30.0) -> dict:
    status, _headers, body = api(token, method, path, payload, timeout)
    if not body:
        return {"status": status}
    try:
        data = json.loads(body)
    except ValueError:
        return {"status": status, "body": body.decode("utf-8", "replace")}
    return data if isinstance(data, dict) else {"data": data}


def github_login(token: str) -> str:
    return str(api_json(token, "GET", "/user").get("login") or "")


def list_codespaces(token: str) -> list[dict]:
    result: list[dict] = []
    page = 1
    while True:
        data = api_json(token, "GET", f"/user/codespaces?per_page=100&page={page}")
        chunk = data.get("codespaces") or []
        if not isinstance(chunk, list) or not chunk:
            break
        result.extend(item for item in chunk if isinstance(item, dict))
        if len(chunk) < 100:
            break
        page += 1
    return result


def get_codespace(token: str, name: str) -> dict:
    return api_json(token, "GET", f"/user/codespaces/{urllib.parse.quote(name)}")


def state_of(codespace: dict) -> str:
    return str(codespace.get("state") or "").strip().lower()


def repo_of(codespace: dict) -> str:
    repository = codespace.get("repository") or {}
    return str(repository.get("full_name") or repository.get("name") or "")


def find_codespace(token: str, name: str | None, repo: str) -> dict | None:
    if name:
        return get_codespace(token, name)
    candidates = [item for item in list_codespaces(token)
                  if not repo or repo_of(item) == repo
                  or repo_of(item).endswith("/" + repo)]
    if not candidates:
        return None

    def order(item: dict) -> int:
        state = state_of(item)
        if state in RUNNING_STATES:
            return 0
        if state in PENDING_STATES:
            return 1
        if state in STOPPED_STATES:
            return 2
        return 3

    # Newest first, then running before pending before stopped (stable sort).
    candidates.sort(key=lambda item: str(
        item.get("last_used_at") or item.get("created_at") or ""), reverse=True)
    candidates.sort(key=order)
    return candidates[0]


def create_codespace(token: str, repo: str, machine: str | None,
                     idle_timeout: int | None, display_name: str | None) -> dict:
    owner, name = repo.split("/", 1) if "/" in repo else ("", repo)
    try:
        repository = api_json(token, "GET", f"/repos/{owner}/{name}")
    except ApiError as error:
        raise RuntimeError(
            f"repository {repo!r} is not visible with this token: {error.message}") from None
    payload: dict = {"repository_id": repository.get("id")}
    if machine:
        payload["machine"] = machine
    if idle_timeout:
        payload["idle_timeout_minutes"] = idle_timeout
    if display_name:
        payload["display_name"] = display_name
    log(f"creating a codespace from {repo} ...")
    try:
        created = api_json(token, "POST", "/user/codespaces", payload, timeout=60)
    except ApiError as error:
        if error.status == 422 and "already exists" in error.message.lower():
            existing = find_codespace(token, None, repo)
            if existing:
                return existing
        raise
    name = created.get("name")
    if not name:
        raise RuntimeError(f"GitHub did not return a codespace name: {created}")
    log(f"codespace created: {name}")
    return created


def start_codespace(token: str, name: str) -> dict:
    return api_json(token, "POST",
                    f"/user/codespaces/{urllib.parse.quote(name)}/start", {})


def stop_codespace(token: str, name: str) -> bool:
    try:
        api(token, "POST", f"/user/codespaces/{urllib.parse.quote(name)}/stop", {})
    except ApiError as error:
        text = error.message.lower()
        if error.status in (404, 409) or "already" in text or "stopped" in text:
            return True
        raise
    return True


def set_idle_timeout(token: str, name: str, minutes: int) -> None:
    api(token, "PATCH", f"/user/codespaces/{urllib.parse.quote(name)}",
        {"idle_timeout_minutes": minutes})
    log(f"idle timeout set to {minutes} min")


# --------------------------------------------------------------------------- #
# gh CLI helpers (ssh + ports)
# --------------------------------------------------------------------------- #

def gh_env(token: str) -> dict:
    env = dict(os.environ)
    env["GH_TOKEN"] = token
    env.pop("GITHUB_TOKEN", None)
    env["GH_NO_UPDATE_NOTIFIER"] = "1"
    env["GH_PROMPT_DISABLED"] = "1"
    return env


def gh(token: str, args: list[str], timeout: float = 120.0,
       check: bool = False) -> tuple[int, str, str]:
    if not _GH:
        raise RuntimeError("the `gh` CLI was not found (it is needed for ssh and "
                           "ports; use --gh or set GH_BIN)")
    try:
        result = subprocess.run(
            [_GH] + args, capture_output=True, text=True, timeout=timeout,
            env=gh_env(token), stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        return 124, "", f"gh timed out after {timeout:g}s"
    if check and result.returncode != 0:
        raise RuntimeError(f"gh {' '.join(args[:3])} failed: "
                           f"{(result.stderr or result.stdout).strip()[:400]}")
    return result.returncode, result.stdout, result.stderr


def ssh(token: str, name: str, script: str, timeout: float = 300.0,
        check: bool = False) -> tuple[int, str, str]:
    # gh joins the trailing arguments with spaces before handing them to ssh,
    # so the whole script has to be a single argument (ssh runs it through the
    # remote login shell).
    code, out, err = gh(token, ["codespace", "ssh", "-c", name, "--", script],
                        timeout=timeout)
    # gh/ssh noise that is not a command failure
    cleaned = [line for line in err.splitlines()
               if "post-quantum" not in line and "store now, decrypt later" not in line
               and "openssh.com/pq.html" not in line]
    err = "\n".join(cleaned).strip()
    if check and code != 0:
        raise RuntimeError(f"remote command failed (rc={code}): "
                           f"{(err or out).strip()[:600]}")
    return code, out.strip(), err


def wait_ssh(token: str, name: str, timeout: float = 300.0) -> None:
    deadline = time.time() + timeout
    attempt = 0
    while time.time() < deadline:
        attempt += 1
        code, out, _err = ssh(token, name, "echo ready", timeout=40)
        if code == 0 and "ready" in out:
            return
        if attempt == 1 or attempt % 6 == 0:
            log(f"waiting for ssh ({attempt}) ...")
        time.sleep(5)
    raise TimeoutError(f"ssh did not answer within {timeout:g}s")


def codespace_ports(token: str, name: str) -> list[dict]:
    code, out, _err = gh(token, ["codespace", "ports", "-c", name,
                                 "--json", "sourcePort,visibility,browseUrl,label"],
                         timeout=60)
    if code != 0 or not out.strip():
        return []
    try:
        data = json.loads(out)
    except ValueError:
        return []
    return data if isinstance(data, list) else []


def set_port_visibility(token: str, name: str, port: int, visibility: str = "public") -> None:
    gh(token, ["codespace", "ports", "visibility",
               f"{port}:{visibility}", "-c", name], timeout=60)


def wait_port(token: str, name: str, port: int, timeout: float = 900.0) -> dict:
    deadline = time.time() + timeout
    started = time.time()
    attempt = 0
    while time.time() < deadline:
        attempt += 1
        for item in codespace_ports(token, name):
            try:
                source = int(item.get("sourcePort") or 0)
            except (TypeError, ValueError):
                source = 0
            if source == port:
                if str(item.get("visibility") or "") != "public":
                    try:
                        set_port_visibility(token, name, port, "public")
                    except RuntimeError as error:
                        log(f"could not make port {port} public: {error}")
                return item
        if attempt == 1 or int(time.time() - started) % 30 < 6:
            log(f"waiting for forwarded port {port} "
                f"({int(time.time() - started)}s/{int(timeout)}s) ...")
        time.sleep(5)
    raise TimeoutError(f"port {port} did not appear within {timeout:g}s")


def port_url(codespace: dict, port: int, item: dict | None = None) -> str:
    if item and item.get("browseUrl"):
        return str(item["browseUrl"])
    base = codespace.get("web_url")
    if base:
        return f"{base.rstrip('/')}-{port}.app.github.dev"
    return f"https://{codespace['name']}-{port}.app.github.dev"


def probe(url: str, timeout: float = 15.0) -> int | None:
    request = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            response.read(1)
            return response.status
    except urllib.error.HTTPError as error:
        return error.code
    except (urllib.error.URLError, OSError, ValueError):
        return None


def local_probe(token: str, name: str, port: int) -> int | None:
    """HTTP status of the app as seen from inside the codespace."""
    code, out, _err = ssh(
        token, name,
        f"curl -sS -o /dev/null -w '%{{http_code}}' --max-time 10 "
        f"http://127.0.0.1:{port}/ || true", timeout=60)
    try:
        return int(out.strip().splitlines()[-1])
    except (ValueError, IndexError):
        return None


def wait_app(url: str, timeout: float = 900.0) -> bool:
    deadline = time.time() + timeout
    last: int | None = None
    while time.time() < deadline:
        status = probe(url)
        if status is not None and 200 <= status < 400:
            return True
        if status != last and status is not None:
            log(f"forwarded app answers HTTP {status}; still waiting ...")
            last = status
        time.sleep(10)
    return False


# --------------------------------------------------------------------------- #
# Accounts
# --------------------------------------------------------------------------- #

@dataclass
class Account:
    key: str
    token: str
    login: str = ""
    note: str = ""

    def resolve(self) -> "Account":
        if not self.login:
            self.login = github_login(self.token)
        return self


def read_token_file(path: Path) -> dict[str, dict]:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        raise SystemExit(f"token file not found: {path}")
    except (OSError, ValueError) as error:
        raise SystemExit(f"could not read {path}: {error}")
    return data if isinstance(data, dict) else {}


def default_token_file() -> Path:
    local = Path("codespaces-tokens.json")
    if local.exists():
        return local
    # gui/brave_pat_tokens.py writes the shared file into the repository root.
    shared = Path(__file__).resolve().parent.parent / "codespaces-tokens.json"
    if shared.exists():
        return shared
    return Path(__file__).with_name("codespaces-tokens.json")


def select_accounts(args: argparse.Namespace) -> list[Account]:
    if args.token:
        return [Account(key="default", token=args.token)]
    env_token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    if not args.token_file and not default_token_file().exists() and env_token:
        return [Account(key="default", token=env_token)]
    path = (Path(args.token_file).expanduser() if args.token_file
            else default_token_file())
    data = read_token_file(path)
    accounts: list[Account] = []
    for key in sorted(data):
        record = data[key] if isinstance(data[key], dict) else {}
        token = str(record.get("token") or "")
        if not token:
            continue
        if args.profile and args.profile not in (key, str(record.get("profile") or "")):
            continue
        accounts.append(Account(key=key, token=token,
                                login=str(record.get("login") or ""),
                                note=str(record.get("note") or "")))
    if not accounts:
        raise SystemExit(f"no token in {path}"
                         + (f" matches {args.profile!r}" if args.profile else ""))
    return accounts


# --------------------------------------------------------------------------- #
# Pipeline
# --------------------------------------------------------------------------- #

@dataclass
class PipelineResult:
    ok: bool
    entered_at: float | None = None
    codespace: str = ""
    url: str = ""


def ensure_available(token: str, codespace: dict, start_timeout: float) -> dict:
    name = codespace["name"]
    state = state_of(codespace)

    # GitHub stops codespaces asynchronously; a start request during the
    # shutdown is answered with 409 "already running".
    if state in SHUTTING_DOWN_STATES:
        log(f"codespace is {state}; waiting for the shutdown to finish ...")
        deadline = time.time() + 300
        while state in SHUTTING_DOWN_STATES and time.time() < deadline:
            time.sleep(10)
            codespace = get_codespace(token, name)
            state = state_of(codespace)

    if state in STOPPED_STATES or state in DEAD_STATES:
        log(f"codespace {name} is {state or 'stopped'}; starting it ...")
        try:
            started = start_codespace(token, name)
            codespace = started if started.get("name") else get_codespace(token, name)
        except ApiError as error:
            if QUOTA_RE.search(error.message):
                raise QuotaBlocked(error.message) from None
            if error.status == 409 and "already running" in error.message.lower():
                codespace = get_codespace(token, name)
            else:
                raise

    deadline = time.time() + start_timeout
    started = time.time()
    while True:
        state = state_of(codespace)
        if state in RUNNING_STATES:
            return codespace
        if state in DEAD_STATES:
            raise RuntimeError(f"codespace is {state}")
        if time.time() >= deadline:
            raise TimeoutError(f"codespace stayed {state or 'unknown'} for "
                               f"{start_timeout:g}s")
        if int(time.time() - started) % 30 < 6:
            log(f"codespace is {state or 'unknown'}; waiting ...")
        time.sleep(6)
        codespace = get_codespace(token, name)


class QuotaBlocked(RuntimeError):
    pass


def ensure_container(token: str, name: str, timeout: float = 240.0) -> None:
    code, out, err = ssh(token, name, "docker info --format '{{.ServerVersion}}'",
                         timeout=60)
    if code != 0:
        raise RuntimeError(f"docker is not ready in the codespace: {err or out}")
    deadline = time.time() + timeout
    while time.time() < deadline:
        code, out, _err = ssh(
            token, name,
            f"docker inspect -f '{{{{.State.Running}}}}' {DEFAULT_CONTAINER} "
            f"2>/dev/null || echo missing", timeout=40)
        if out.strip().endswith("true"):
            return
        time.sleep(5)
    raise TimeoutError(f"container {DEFAULT_CONTAINER} did not start within {timeout:g}s")


def write_compose(token: str, name: str) -> None:
    encoded = base64.b64encode(COMPOSE_TEXT.encode("utf-8")).decode("ascii")
    ssh(token, name,
        f"echo {encoded} | base64 -d > docker-compose.yml && "
        f"wc -c < docker-compose.yml", check=True)
    log("docker-compose.yml written")


def docker_up(token: str, name: str) -> None:
    ssh(token, name, "docker compose down >/dev/null 2>&1 || true", timeout=120)
    code, out, err = ssh(token, name, "docker compose up -d", timeout=180)
    if code != 0:
        raise RuntimeError(f"docker compose up failed: {(err or out)[:600]}")
    log("docker compose up -d")
    ensure_container(token, name)
    code, out, _err = ssh(token, name,
                          f"docker ps --filter name={DEFAULT_CONTAINER} --format "
                          f"'{{{{.Status}}}}'", timeout=40)
    if out:
        log(f"container: {out.strip()}")


def container_exec(token: str, name: str, script: str, detach: bool = False,
                   timeout: float = 300.0, check: bool = False) -> tuple[int, str, str]:
    flags = "-d " if detach else ""
    remote = (f"docker exec {flags}-u root {DEFAULT_CONTAINER} "
              f"bash -lc {shlex.quote(script)}")
    return ssh(token, name, remote, timeout=timeout, check=check)


def clone_and_deploy(token: str, name: str, clone: str, deploy: str,
                     debug: bool = False) -> None:
    quoted = shlex.quote(clone)
    prep = (
        "set -e\n"
        "if ! command -v git >/dev/null 2>&1; then\n"
        "  export DEBIAN_FRONTEND=noninteractive\n"
        "  apt-get update -qq && apt-get install -y -qq --no-install-recommends "
        "git ca-certificates\n"
        "fi\n"
        f"if [ -d /root/psm2/.git ]; then cd /root/psm2 && git pull --ff-only || true; "
        f"else git clone --depth 1 {quoted} /root/psm2; fi\n"
        "command -v git >/dev/null && echo clone-ok"
    )
    code, out, err = container_exec(token, name, prep, timeout=600)
    if code != 0 or "clone-ok" not in out:
        raise RuntimeError(f"clone failed: {(err or out)[:600]}")
    log(f"cloned {clone} inside {DEFAULT_CONTAINER}")

    if not deploy:
        return
    command = (f"cd /root/psm2 && {deploy} > /root/deploy.log 2>&1")
    code, out, err = container_exec(token, name, command, detach=True, timeout=60)
    if code != 0:
        raise RuntimeError(f"could not start the deploy: {(err or out)[:600]}")
    time.sleep(3)
    code, out, _err = container_exec(
        token, name,
        "tail -n 15 /root/deploy.log 2>/dev/null; echo '---'; "
        "pgrep -af 'deploy-kryptex|xmrig|kryptex' || true", timeout=40)
    log(f"started: {deploy}")
    if out:
        for line in out.splitlines():
            log(f"  {line}")
    if debug:
        log(f"deploy log: /root/deploy.log inside {name}")


def run_pipeline(account: Account, args: argparse.Namespace,
                 start_timeout: float) -> PipelineResult:
    token = account.token
    codespace = find_codespace(token, args.codespace, args.repo)
    if codespace is None:
        if not args.create:
            raise RuntimeError(f"no codespace for {args.repo!r} and --no-create is set")
        codespace = create_codespace(token, args.repo, args.machine,
                                     args.idle_timeout or None, None)
    name = codespace["name"]
    log(f"codespace: {name} ({repo_of(codespace) or 'unknown repo'})")

    if args.idle_timeout and codespace.get("idle_timeout_minutes") != args.idle_timeout:
        try:
            set_idle_timeout(token, name, args.idle_timeout)
            codespace["idle_timeout_minutes"] = args.idle_timeout
        except ApiError as error:
            log(f"could not change the idle timeout: {error.message}")

    codespace = ensure_available(token, codespace, start_timeout)
    entered_at = time.time()
    log(f"codespace is {state_of(codespace)}; waiting for ssh ...")
    wait_ssh(token, name, timeout=min(300.0, start_timeout))

    if args.stop_after == "codespace":
        log("stopping after the codespace step.")
        return PipelineResult(True, entered_at, name)

    write_compose(token, name)
    docker_up(token, name)
    if args.stop_after == "terminal":
        log("stopping after the terminal step.")
        return PipelineResult(True, entered_at, name)

    log(f"looking for forwarded port {args.port} ...")
    url = ""
    try:
        item = wait_port(token, name, args.port,
                         timeout=args.port_timeout if args.require_port else args.port_wait)
    except TimeoutError:
        item = None
    if item is not None:
        url = port_url(codespace, args.port, item)
        log(f"port {args.port} is forwarded: {url}")
        if not wait_app(url, timeout=args.port_timeout):
            raise RuntimeError(f"the forwarded app did not answer: {url}")
        log(f"webtop is up: {url}")
    elif args.require_port:
        raise TimeoutError(f"port {args.port} was not forwarded within "
                           f"{args.port_timeout:g}s")
    else:
        status = local_probe(token, name, args.port)
        if status is None or not 200 <= status < 400:
            raise RuntimeError(
                f"webtop on port {args.port} does not answer inside the codespace "
                f"(HTTP {status})")
        log(f"webtop answers on 127.0.0.1:{args.port} inside the codespace "
            f"(HTTP {status}); GitHub is not forwarding the port without an editor "
            f"client - continuing with the deploy.")
        log(f"local access: gh codespace ports forward {args.port}:{args.port} -c {name}")
    if args.stop_after == "port":
        log("stopping after the port step.")
        return PipelineResult(True, entered_at, name, url)

    clone_and_deploy(token, name, args.clone, args.deploy, debug=args.debug)
    log(f"done - {url}")
    return PipelineResult(True, entered_at, name, url)


def _settle(account: "Account", name: str,
            timeout: float = 300.0) -> tuple[dict, str]:
    """The codespace as it is now, waiting out an asynchronous shutdown."""
    codespace = get_codespace(account.token, name)
    state = state_of(codespace)
    if state in SHUTTING_DOWN_STATES:
        log(f"{name} is {state}; waiting for the shutdown to finish ...")
        deadline = time.time() + timeout
        while state in SHUTTING_DOWN_STATES and time.time() < deadline:
            time.sleep(5)
            codespace = get_codespace(account.token, name)
            state = state_of(codespace)
    return codespace, state


def _round_stats(account: "Account", stats: dict[str, dict]) -> dict:
    """The per-account row of the round report."""
    key = account.key or account.login or "?"
    entry = stats.get(key)
    if entry is None:
        entry = stats[key] = {
            "key": key, "login": account.login or key,
            "codespace": "", "state": "", "url": "",
            "checks": 0, "deploys": 0, "failures": 0, "stops": 0,
            "skipped": 0, "read_errors": 0, "left": 0, "quota": "",
            "next": None, "error": "", "endless": True,
        }
    return entry


def _round_result(entry: dict) -> str:
    """The result column of one row: what happened to that codespace."""
    if entry["quota"]:
        return "quota used up, dropped"
    if entry["next"] is not None:
        return ("deployed, next "
                + time.strftime("%H:%M", time.localtime(entry["next"])))
    if entry["deploys"]:
        return "deployed, no new timer" if entry["endless"] else "deployed"
    if entry["left"]:
        return "still running, left alone"
    if entry["skipped"]:
        return f"dropped ({entry['state'] or 'dead'})"
    if entry["read_errors"]:
        return "could not read it"
    if entry["failures"]:
        return "FAILED"
    if entry["stops"]:
        return "stopped, not restarted"
    return "-"


def round_report(stats: dict[str, dict]) -> None:
    """One line per account: deployed ok, failed, stopped, dropped or quota."""
    if not stats:
        return
    log("round report:")
    log(f"  {'account':<16} {'codespace':<30} {'checks':>6} {'deploy':>6} "
        f"{'fail':>4} {'stop':>4}  result")
    for entry in stats.values():
        name = entry["codespace"] or "-"
        log(f"  {entry['login'][:16]:<16} {name[:30]:<30} "
            f"{entry['checks']:>6} {entry['deploys']:>6} "
            f"{entry['failures']:>4} {entry['stops']:>4}  "
            f"{_round_result(entry)}")


def recycle_round(args: argparse.Namespace,
                  entered: list[tuple[float, str, "Account"]]) -> bool:
    """Recycle every codespace until GitHub refuses to start it (quota).

    Each codespace is checked `--stop-delay` minutes after it was entered
    (default 60). GitHub's idle timeout normally stops a codespace about 30
    minutes after the setup, so most checks find it stopped: it is deployed
    again right away. A codespace that is still running has used its hour: it
    is stopped, left alone for `--stop-break` minutes (default 10) and only then
    started as a fresh session. Either way the new entry time is put back in the
    queue and the round keeps going, so the accounts mine until GitHub reports
    the monthly quota as used up (that account is then marked blocked and
    dropped from the round).

    When the round ends (queue empty, `--max-cycles`, Ctrl+C) a report with one
    line per account is printed: how many checks/deploys it got, whether the
    deploy worked and when its next check is due.

    Ctrl+C ends the round; `--max-cycles N` caps the number of checks.
    `--refresh` keeps the first half only: stopped ones are deployed again,
    running ones are left alone and the round ends after one pass.
    """
    if not entered:
        log("no codespace was entered; nothing to check.")
        return True
    pending = sorted(entered)
    log(f"recycling {len(pending)} codespace(s) every {args.stop_delay:g} min: "
        f"a session GitHub stopped early is deployed again, one that is still "
        f"running has its hour, is stopped, rests {args.stop_break:g} min and is "
        f"then started as a fresh session; the round runs until the quota is used "
        f"up (Ctrl+C cancels"
        + (f", --max-cycles {args.max_cycles}" if args.max_cycles else "") + ").")
    ok_all = True
    checks = redeployed = stopped = skipped = 0
    stats: dict[str, dict] = {}
    try:
        while pending:
            if args.max_cycles and checks >= args.max_cycles:
                log(f"--max-cycles {args.max_cycles} reached; {len(pending)} "
                    f"codespace(s) still queued.")
                break
            due, name, account = pending.pop(0)
            entry = _round_stats(account, stats)
            entry["codespace"] = name
            entry["checks"] += 1
            delay = due - time.time()
            if delay > 0:
                log(f"waiting {delay / 60:.1f} min before checking {name} ...")
                time.sleep(delay)
            checks += 1
            try:
                _codespace, state = _settle(account, name)
            except ApiError as error:
                log(f"could not read {name}: {error}")
                entry["read_errors"] += 1
                entry["error"] = str(error)
                ok_all = False
                continue
            entry["state"] = state or "stopped"
            if state in DEAD_STATES:
                log(f"{name} is {state}; nothing can be deployed in it, dropped from "
                    f"the round.")
                entry["skipped"] += 1
                skipped += 1
                continue
            if state in RUNNING_STATES or state in PENDING_STATES:
                log(f"{name} is still {state} after {args.stop_delay:g} min; stopping it.")
                try:
                    stop_codespace(account.token, name)
                    entry["stops"] += 1
                    stopped += 1
                except (ApiError, RuntimeError) as error:
                    log(f"could not stop {name}: {error}")
                    entry["error"] = str(error)
                    ok_all = False
                else:
                    if args.stop_break > 0:
                        log(f"resting {args.stop_break:g} min before deploying "
                            f"{name} again ...")
                        time.sleep(args.stop_break * 60.0)
                    log(f"deploying {name} again ...")
            else:
                log(f"{name} is {state or 'stopped'}: the idle timeout closed it "
                    f"early; deploying again ...")

            new_due = None
            attempt = 0
            while True:
                attempt += 1
                try:
                    result = run_pipeline(account, args, args.start_timeout)
                except QuotaBlocked as error:
                    mark_quota_blocked(account.key, str(error), account.login)
                    log(f"{name}: the monthly quota is used up; dropped from the "
                        f"round.")
                    entry["quota"] = "used up"
                    entry["error"] = str(error)
                    break
                except (ApiError, RuntimeError, TimeoutError) as error:
                    log(f"deploying {name} again failed: {error}")
                    entry["failures"] += 1
                    entry["error"] = str(error)
                    if attempt <= args.retries:
                        log(f"retry {attempt}/{args.retries} in "
                            f"{args.retry_delay:g}s ...")
                        time.sleep(args.retry_delay)
                        continue
                    ok_all = False
                    break
                if result.ok:
                    mark_quota_ok(account.key, account.login)
                    redeployed += 1
                    if result.codespace:
                        name = result.codespace
                    entry["codespace"] = name
                    entry["deploys"] += 1
                    entry["url"] = result.url or ""
                    if result.entered_at is not None:
                        new_due = result.entered_at + args.stop_delay * 60.0
                        log(f"deployed again: {name} (next check in "
                            f"{args.stop_delay:g} min)")
                    else:
                        log(f"deployed again: {name}; no entry time, dropped from the "
                            f"round.")
                else:
                    entry["failures"] += 1
                    ok_all = False
                break
            entry["next"] = new_due
            if new_due is not None:
                pending.append((new_due, name, account))
                pending.sort()
    finally:
        log(f"round: {checks} check(s), {redeployed} deployed again, {stopped} "
            f"stopped, {skipped} skipped.")
        round_report(stats)
    return ok_all


def refresh_round(args: argparse.Namespace,
                  entered: list[tuple[float, str, "Account"]]) -> bool:
    """Deploy the codespaces GitHub stopped early, leave the running ones."""
    if not entered:
        log("no codespace was entered; nothing to refresh.")
        return True
    ok_all = True
    stats: dict[str, dict] = {}
    try:
        for _due, name, account in sorted(entered):
            entry = _round_stats(account, stats)
            entry["codespace"] = name
            entry["checks"] += 1
            entry["endless"] = False
            try:
                _codespace, state = _settle(account, name)
            except ApiError as error:
                log(f"could not read {name}: {error}")
                entry["read_errors"] += 1
                entry["error"] = str(error)
                ok_all = False
                continue
            entry["state"] = state or "stopped"
            if state in RUNNING_STATES or state in PENDING_STATES:
                log(f"{name} is still {state}; leaving it running.")
                entry["left"] += 1
                continue
            log(f"{name} is {state or 'stopped'}; starting and deploying again ...")
            try:
                result = run_pipeline(account, args, args.start_timeout)
                if result.ok:
                    entry["deploys"] += 1
                    entry["url"] = result.url or ""
                    if result.codespace:
                        entry["codespace"] = result.codespace
                else:
                    entry["failures"] += 1
                    ok_all = False
            except QuotaBlocked as error:
                mark_quota_blocked(account.key, str(error), account.login)
                entry["quota"] = "used up"
                entry["error"] = str(error)
                ok_all = False
            except (ApiError, RuntimeError, TimeoutError) as error:
                log(f"refresh of {name} failed: {error}")
                entry["failures"] += 1
                entry["error"] = str(error)
                ok_all = False
    finally:
        round_report(stats)
    return ok_all


def keepalive_loop(args: argparse.Namespace,
                   entered: list[tuple[float, str, "Account"]]) -> None:
    """Touch each codespace every N minutes so GitHub does not idle it out.

    Background work (the miner) does not reset GitHub's idle timer, but SSH
    activity does. Each tick also makes sure the container and xmrig are still
    there and restarts the deploy when they are not.
    """
    interval = args.keepalive * 60.0
    targets = [(account, name) for _due, name, account in entered]
    log(f"keepalive: touching {len(targets)} codespace(s) every "
        f"{args.keepalive:g} min; Ctrl+C to stop.")
    while True:
        time.sleep(interval)
        for account, name in targets:
            try:
                codespace = get_codespace(account.token, name)
                state = state_of(codespace)
                if state not in RUNNING_STATES:
                    log(f"keepalive: {name} is {state or 'stopped'}; starting and "
                        f"deploying again ...")
                    result = run_pipeline(account, args, args.start_timeout)
                    if result.ok:
                        log(f"keepalive: {name} is running again")
                    else:
                        log(f"keepalive: could not restore {name}")
                    continue
                code, _out, _err = ssh(account.token, name, "echo alive", timeout=60)
                if code != 0:
                    log(f"keepalive: ssh to {name} failed; will retry next tick")
                    continue
                code, out, _err = ssh(
                    account.token, name,
                    f"docker inspect -f '{{{{.State.Running}}}}' {DEFAULT_CONTAINER} "
                    f"2>/dev/null || echo missing", timeout=60)
                if not out.strip().endswith("true"):
                    log(f"keepalive: container {args.container} is not running; "
                        f"restarting it ...")
                    docker_up(account.token, name)
                code, out, _err = container_exec(
                    account.token, name,
                    "pgrep -x xmrig >/dev/null && echo miner-ok || echo miner-missing",
                    timeout=60)
                if "miner-ok" not in out:
                    log("keepalive: the miner is not running; starting the deploy again")
                    clone_and_deploy(account.token, name, args.clone, args.deploy,
                                     debug=args.debug)
                log(f"keepalive: {name} touched")
            except QuotaBlocked as error:
                mark_quota_blocked(account.key, str(error), account.login)
                log(f"keepalive: quota-blocked: {error}")
            except (ApiError, RuntimeError, TimeoutError) as error:
                log(f"keepalive: {name}: {error}")


# --------------------------------------------------------------------------- #
# Read-only commands
# --------------------------------------------------------------------------- #

def print_list(account: Account) -> None:
    codespaces = list_codespaces(account.token)
    if not codespaces:
        log("no codespaces.")
        return
    for item in codespaces:
        idle = item.get("idle_timeout_minutes")
        log(f"  {item.get('name', '?'):<45} {state_of(item) or '?':<12} "
            f"{repo_of(item) or '?':<32} idle={idle} "
            f"used={item.get('last_used_at') or '-'}")


def quota_scan(accounts: list[Account]) -> None:
    for account in accounts:
        account.resolve()
        try:
            codespaces = list_codespaces(account.token)
        except ApiError as error:
            log(f"{account.key}: could not list codespaces: {error.message}")
            continue
        running = [item for item in codespaces if state_of(item) in RUNNING_STATES]
        entry = QUOTA_STATE.setdefault(account.key, {})
        entry["github_account"] = account.login
        entry["checked_at"] = internet_stamp()
        if quota_blocked_until(account.key):
            continue
        entry.setdefault("quota", "unknown")
        entry.setdefault("until", "")
        log(f"{account.key} ({account.login}): {len(codespaces)} codespace(s), "
            f"{len(running)} running; quota {entry.get('quota')}"
            + (f" (saved, until {entry['until']})" if entry.get("until") else ""))
    write_quota_csv()


# --------------------------------------------------------------------------- #
# Entry point
# --------------------------------------------------------------------------- #

def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="GitHub Codespaces + webtop automation without a browser.",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("--token", default=None,
                        help="GitHub PAT (codespace scope); overrides --token-file")
    parser.add_argument("--token-file", default=None,
                        help="codespaces-tokens.json with one {profile: {token}} per account")
    parser.add_argument("--profile", default=None,
                        help="only this entry of --token-file (key or profile name)")
    parser.add_argument("--gh", default=None, metavar="PATH",
                        help="gh CLI to use (default: GH_BIN, then PATH, then the "
                             "usual install folders)")
    parser.add_argument("--codespace", default=None,
                        help="codespace name to use instead of picking one by --repo")
    parser.add_argument("--repo", default=DEFAULT_REPO,
                        help="repository whose codespace is used/created")
    parser.add_argument("--machine", default=None,
                        help="machine type when creating a codespace (default: GitHub's)")
    parser.add_argument("--idle-timeout", type=int, default=None,
                        help="idle timeout in minutes for a created codespace "
                             "(0 leaves GitHub's default)")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT,
                        help="forwarded port of the webtop")
    parser.add_argument("--port-timeout", type=float, default=900.0,
                        help="seconds to wait for a forwarded port when --require-port is set")
    parser.add_argument("--port-wait", type=float, default=90.0,
                        help="seconds to look for a forwarded port before continuing "
                             "(GitHub only forwards ports when an editor client is "
                             "attached or devcontainer forwardPorts lists them)")
    parser.add_argument("--require-port", action="store_true",
                        help="fail when the port is not forwarded (waits --port-timeout)")
    parser.add_argument("--start-timeout", type=float, default=600.0,
                        help="seconds to wait for a started codespace to become available")
    parser.add_argument("--clone", default=DEFAULT_CLONE,
                        help="repository cloned inside the webtop (empty to skip)")
    parser.add_argument("--deploy", default=None,
                        help=f"command run inside the cloned repo (empty to skip; "
                             f"default: {DEPLOY_TEMPLATE!r})")
    parser.add_argument("--worker", default=DEFAULT_WORKER,
                        help="fixed worker name used by the default deploy command")
    parser.add_argument("--loops", type=int, default=1,
                        help="run the pipeline this many times (0 = endless)")
    parser.add_argument("--stop-after",
                        choices=["codespace", "terminal", "port", "deploy"],
                        help="stop early (useful while tuning; 'deploy' is the default)")
    parser.add_argument("--retries", type=int, default=1,
                        help="retry a failed account this many times")
    parser.add_argument("--retry-delay", type=float, default=20.0,
                        help="seconds before a retry starts")
    parser.add_argument("--stop-delay", type=float, default=60.0,
                        help="minutes after entry before the round checks the "
                             "codespace: stopped early -> deploy again, still "
                             "running -> stop (only the last pass has a round)")
    parser.add_argument("--stop-break", type=float, default=10.0,
                        help="minutes a still-running codespace rests after it is "
                             "stopped before the new session is started (default 10)")
    parser.add_argument("--no-stop", action="store_true",
                        help="leave the codespace running")
    parser.add_argument("--max-cycles", type=int, default=0,
                        help="stop the recycling round after N codespace checks "
                             "(0 = endless, until the monthly quota is used up)")
    parser.add_argument("--keepalive", type=float, default=0.0,
                        help="minutes between keepalive touches; keeps the webtop and "
                             "the miner alive past GitHub's idle timeout (0 = off, "
                             "requires --no-stop)")
    parser.add_argument("--refresh", action="store_true",
                        help="only deploy again the codespaces GitHub stopped early; "
                             "leave the ones that are still running alone")
    parser.add_argument("--stop-only", action="store_true",
                        help="stop the selected codespace(s) now")
    parser.add_argument("--quota-scan-only", action="store_true",
                        help="read the codespace state and saved quota and exit")
    parser.add_argument("--list", action="store_true",
                        help="list the account's codespaces and exit")
    parser.add_argument("--exec", dest="exec_command", default=None,
                        help="run one command inside the codespace and exit")
    parser.add_argument("--no-create", action="store_true",
                        help="fail instead of creating a codespace when none exists")
    parser.add_argument("--debug", action="store_true",
                        help="print remote command output")
    parser.add_argument("--quiet", action="store_true", help="no console output")
    return parser


def main(argv: list[str] | None = None) -> int:
    global QUIET, QUOTA_STATE, _GH
    parser = build_parser()
    args = parser.parse_args(argv)
    QUIET = args.quiet

    if args.deploy is None:
        args.deploy = DEPLOY_TEMPLATE.format(worker=args.worker)
    if not re.fullmatch(r"[A-Za-z0-9._-]+", args.worker or ""):
        parser.error("--worker must be letters, digits, dot, dash or underscore")
    if args.stop_delay < 0:
        parser.error("--stop-delay cannot be negative")
    if args.stop_break < 0:
        parser.error("--stop-break cannot be negative")
    if args.max_cycles < 0:
        parser.error("--max-cycles cannot be negative (0 = endless)")
    if args.refresh and args.no_stop:
        parser.error("--refresh and --no-stop contradict each other")
    if args.keepalive and not args.no_stop:
        parser.error("--keepalive needs --no-stop (nothing would keep running otherwise)")
    if args.keepalive < 0:
        parser.error("--keepalive cannot be negative")
    if args.refresh and args.stop_only:
        parser.error("--refresh cannot be combined with --stop-only")
    if args.retries < 0 or args.retry_delay < 0:
        parser.error("the retry values cannot be negative")
    if args.loops < 0:
        parser.error("--loops must be 0 (endless) or positive")
    if args.gh:
        explicit = Path(args.gh).expanduser()
        if explicit.is_dir():
            explicit = explicit / ("gh.exe" if os.name == "nt" else "gh")
        if not explicit.is_file():
            parser.error(f"--gh: {args.gh!r} is not a file")
        _GH = str(explicit)

    sync_internet_time()
    start_log()
    if LOG_FILE is not None:
        log(f"log file: {LOG_FILE.relative_to(Path.cwd()) if LOG_FILE.is_relative_to(Path.cwd()) else LOG_FILE}")
    QUOTA_STATE = load_quota_state()

    accounts = select_accounts(args)
    for account in accounts:
        try:
            account.resolve()
        except ApiError as error:
            raise SystemExit(f"token {mask(account.token)} rejected: {error.message}")
        if account.key == "default":
            account.key = account.login or "default"
        log(f"account {account.login or '?'} ({mask(account.token)})")

    if args.list:
        for account in accounts:
            print_list(account)
        return 0

    if args.quota_scan_only:
        quota_scan(accounts)
        return 0

    if args.stop_only:
        failures = 0
        for account in accounts:
            codespace = find_codespace(account.token, args.codespace, args.repo)
            if codespace is None:
                log(f"{account.login}: no codespace for {args.repo!r}")
                failures += 1
                continue
            try:
                stop_codespace(account.token, codespace["name"])
                log(f"{account.login}: stopped {codespace['name']}")
            except ApiError as error:
                log(f"{account.login}: could not stop {codespace['name']}: {error}")
                failures += 1
        return 0 if failures == 0 else 1

    if not _GH:
        raise SystemExit(GH_MISSING)

    if args.exec_command:
        account = accounts[0]
        codespace = find_codespace(account.token, args.codespace, args.repo)
        if codespace is None:
            raise SystemExit(f"no codespace for {args.repo!r}")
        codespace = ensure_available(account.token, codespace, args.start_timeout)
        wait_ssh(account.token, codespace["name"])
        code, out, err = ssh(account.token, codespace["name"], args.exec_command,
                             timeout=1800)
        if out:
            print(out)
        if err:
            print(err, file=sys.stderr)
        return code

    # Quota: skip accounts that GitHub already refused until next month.
    blocked = [a for a in accounts if quota_blocked_until(a.key)]
    for account in blocked:
        log(f"{account.key!r} ({account.login}) is quota-blocked until "
            f"{quota_blocked_until(account.key)}; skipped.")
    accounts = [a for a in accounts if a not in blocked]
    if not accounts:
        log("every account is quota-blocked; nothing to run until the 1st of next month.")
        return 0

    endless = args.loops == 0
    multi = endless or args.loops > 1
    loop_label = "endless" if endless else str(args.loops)
    if endless:
        log("running endlessly; Ctrl+C stops after the current pass.")
    elif multi:
        log(f"running the pipeline {args.loops} times, back to back.")

    results: list[tuple[str, int]] = []
    round_failures = 0
    loop_index = 0
    while True:
        loop_index += 1
        if multi:
            log(f"=== loop {loop_index}/{loop_label} ===")
        entered: list[tuple[float, str, Account]] = []
        loop_failures = 0

        for account in accounts:
            label = account.login or account.key
            if blocked := quota_blocked_until(account.key):
                log(f"{label}: quota-blocked until {blocked}; skipped.")
                continue
            attempt = 1
            while True:
                try:
                    result = run_pipeline(account, args, args.start_timeout)
                    break
                except QuotaBlocked as error:
                    mark_quota_blocked(account.key, str(error), account.login)
                    result = PipelineResult(False)
                    break
                except (ApiError, RuntimeError, TimeoutError) as error:
                    log(f"{label}: failed: {error}")
                    result = PipelineResult(False)
                    if attempt <= args.retries:
                        log(f"retry {attempt}/{args.retries} in "
                            f"{args.retry_delay:g}s ...")
                        attempt += 1
                        time.sleep(args.retry_delay)
                        continue
                    break
            if result.ok:
                mark_quota_ok(account.key, account.login)
                if result.entered_at is not None:
                    entered.append((result.entered_at, result.codespace, account))
                    due = result.entered_at + args.stop_delay * 60.0
                    log(f"codespace timer: check at "
                        f"{time.strftime('%H:%M', time.localtime(due))} "
                        f"({args.stop_delay:g} min from now)")
            else:
                loop_failures += 1
            results.append((label, 0 if result.ok else 1))
            log(f"{label}: {'ok' if result.ok else 'FAILED'}"
                + (f" - {result.url}" if result.url else ""))

        more_passes = endless or loop_index < args.loops
        if args.no_stop:
            log("--no-stop: the codespace is left running.")
        elif more_passes:
            log(f"skipping the round: loop {loop_index + 1}/{loop_label} "
                f"restarts what GitHub stopped in the meantime.")
        elif args.refresh:
            if not refresh_round(args, entered):
                round_failures += 1
        elif entered:
            if not recycle_round(args, entered):
                round_failures += 1
        else:
            log("no codespace was entered; nothing to check.")

        if not endless and loop_index >= args.loops:
            break
        if endless:
            results.clear()
            round_failures = 0
        log(f"starting loop {loop_index + 1}/{loop_label} ...")

    failed_total = sum(1 for _, code in results if code != 0)
    log(f"summary: {len(results) - failed_total} ok, {failed_total} failed"
        + (f", {round_failures} round failure(s)" if round_failures else ""))
    if args.keepalive and entered:
        keepalive_loop(args, entered)
    return 0 if failed_total == 0 and round_failures == 0 else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print("\n[codespaces-cli] interrupted.")
        sys.exit(130)
