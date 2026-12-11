#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
brave_codespaces_auto.py
========================

End-to-end automation for the daily Codespaces -> webtop workflow.

What it does
------------
1. Starts Brave in the requested profile with the DevTools protocol enabled
   (restarts Brave first if it is already running without it).
2. Opens https://github.com/codespaces and closes every other tab.
3. Opens the existing Jupyter codespace through its "..." menu ->
   "Open in browser". If there is no such codespace it clicks
   "Use this template" on the Jupyter Notebook template instead.
4. Waits for the editor and the terminal, then runs:

       docker compose down
       docker compose up -d
       docker logs -f debian_gui

   Before the docker commands it pastes docker-compose.yml with the heredoc
   (exactly as specified) as a single block and submits it once, then writes
   the same file again from one base64 line typed slowly: a paste that arrives
   while a resumed codespace is still attaching its terminal can be dropped or
   reordered, and docker only reports "empty compose file". The file is also
   read back through the editor, but only as a log line - the editor sometimes
   opens a file without painting it, so that check never fails a profile. The
   first visit also shows the "Trust Folder & Continue" prompt, which is
   accepted automatically.
5. Opens the Ports view, waits for the port to get its green dot (the row is
   read every 2s so the run moves on the moment the port is up, and the
   status is logged every 30s with the time left), polls the forwarded URL
   until GitHub's proxy routes it (right after a codespace resumes it answers
   an empty 404, which Brave shows as "HTTP ERROR 404"),
   opens it in a new tab and reloads it until the webtop inside the container
   answers (the port goes green before the container has finished booting,
   which otherwise leaves a 502 page on screen). A brand-new template
   downloads the webtop image first, so this wait can take several minutes
   and is allowed up to 15 for that first run.
6. Waits for the desktop behind the forwarded port to finish loading, then
   switches to it, opens a terminal with Ctrl+Alt+T and runs:

       git clone https://github.com/Kj-Anis/psm2.git
       cd psm2
       CPU_PERCENT=75 WORKER=codespaces bash deploy-kryptex.sh

   WORKER is fixed on purpose: without it the installer uses the container
   hostname, so every codespace would appear as a new, randomly named worker
   on the Kryptex dashboard. --worker NAME changes it for the default command.
   The wait matters: the forwarded URL answers (and even shows the Selkies
   shell) long before the GUI is up, and keys sent before the first frame
   reaches the desktop are dropped. The clone happens inside the webtop
   container, not in the codespace terminal - that container has its own
   filesystem and its own network.
7. With --profiles the same six steps run once per selected profile. Brave is
   closed and relaunched into the next profile in between, because one Brave
   instance cannot switch profile while it holds the DevTools port. A failure
   in one profile is reported and the batch continues with the next one.
   After the profile question the script asks "Loop count [Enter = 1, 0 =
   endless]" and repeats the whole program that many times (--loops N answers
   up front). Entering 0 repeats it forever, until Ctrl+C stops the program
   after the current pass. A pass is not just the six deploy steps: on the
   last pass it also checks each profile's codespace once that profile's hour
   is up (see step 8).
   Between two passes there is no pause and no check round: a full pass takes
   longer than the one-hour timer anyway (50 profiles x 4 minutes = 200
   minutes), so the first profile is already past its hour when the loop
   starts over from it, and open_existing_codespace() restarts whatever
   GitHub stopped in the meantime.

8. One hour after a profile's codespace was entered, the script switches back
   to that profile, opens a fresh https://github.com/codespaces and reads the
   row for this template:
     - GitHub's idle timeout normally stops a codespace about 30 minutes after
       the setup, so most rows are already stopped. That one is started again
       and the deploy runs in it, so the account keeps working instead of
       watching its quota go unused.
     - A codespace that is still running at the hour is stopped through its
       "..." menu ("Stop codespace") and a fresh session is started, so no
       session runs past its hour.
   The new session goes back into the queue with its own one-hour deadline, so
   the round recycles the profiles until GitHub reports the monthly quota as
   used up. Ctrl+C ends it, --max-cycles N caps the number of checks, and
   --no-stop skips the round entirely. --refresh keeps only the first half:
   stopped codespaces are deployed again, running ones are left alone and the
   round ends after one pass.
9. Brave is not left open while the timer runs: as soon as the last profile of
   a pass has finished its GitHub/docker/webtop work, Brave is closed. The
   check round starts it again for each profile (the codespace state lives in
   the dashboard) and closes it once the round is over, so a finished run
   leaves no window behind. --keep-brave keeps it open, and Ctrl+C leaves it
   open too so an interrupted state can be inspected.
10. A profile that fails is retried once (--retries N, --retry-delay SEC)
   before the summary reports FAILED, because most failures are timing: a
   codespace that is still booting while its menu has no "Open in Browser" yet,
   or an editor tab that closes while the script connects. The whole run is
   mirrored into logs/run-<date>-<time>.log, a failed step logs where it
   stopped and saves shots/<profile>/99-failed.png, and a codespace that was
   started but never entered is still stopped with the others.
11. Each profile is checked when it is entered: the dashboard is opened anyway,
   so the script reads GitHub's Codespaces quota banner right there. When the
   free usage/budget is used up ("You are out of monthly free usage or have
   exceeded your budget for Codespaces") the account is written to
   codespaces-quota.csv/json as blocked until the 1st of the next month and
   that profile is skipped - no retry, no editor wait - while the other profiles
   keep running. An account with quota simply continues through the normal
   pipeline. Later passes and later runs read the saved status and skip the
   blocked profiles without opening Brave for them. --quota-scan-only only
   collects the status of every profile and exits. The current time is read
   from the internet (the HTTP Date header, UTC), not from the device clock, so
   a wrong VPS clock cannot postpone the reset by a month.

Usage
-----
    python brave_codespaces_auto.py                # asks for the profile count
    python brave_codespaces_auto.py --profile 2 --port 6080   # one profile only
    python brave_codespaces_auto.py --profiles 6     # profiles 1..6, no question
    python brave_codespaces_auto.py --profiles 1-4   # a range
    python brave_codespaces_auto.py --profiles 1,3   # only those two
    python brave_codespaces_auto.py --profiles 1-4 --debug
    python brave_codespaces_auto.py --profiles 6 --loops 3   # three full passes
    python brave_codespaces_auto.py --loops 0               # endless passes
    python brave_codespaces_auto.py --stop-delay 30  # check 30 min after entry
    python brave_codespaces_auto.py --max-cycles 4   # four checks, then exit
    python brave_codespaces_auto.py --no-stop        # leave the codespaces running
    python brave_codespaces_auto.py --refresh        # only redeploy the ones GitHub stopped
    python brave_codespaces_auto.py --stop-only      # stop them now, no deploy
    python brave_codespaces_auto.py --quota-scan-only  # quota CSV only, no deploy
    python brave_codespaces_auto.py --worker rig2    # another Kryptex worker name
    python brave_codespaces_auto.py --keep-brave     # leave Brave open at the end
    python brave_codespaces_auto.py --retries 2      # retry a failed profile twice
    python brave_codespaces_auto.py --stop-after port
    python brave_codespaces_auto.py --clone "" --deploy ""   # skip the repo step

Started without --profile or --profiles, the script prints the profile list and
asks "Profile count [Enter = N]". N is the number of numbered daily profiles
Brave currently has, so after creating profile 7 the default becomes 7 with no
code change; typing another count, a range or a list overrides it.

With --profiles (or with no flag at all) the whole pipeline
(dashboard -> codespace -> docker -> port -> webtop clone + deploy) runs once
per profile, sequentially. Brave is restarted into each profile in turn, so
every profile uses its own GitHub session and its own codespace. Screenshots go
to shots/profile-<name>/ so runs do not overwrite each other.

Windows only, no third-party packages (Win32 API + the DevTools protocol over
a hand-rolled WebSocket client).
"""

from __future__ import annotations

import argparse
import base64
import csv
import email.utils
import http.client
import json
import os
import re
import socket
import struct
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import date, datetime, timezone
from pathlib import Path
from urllib.parse import urlparse

sys.path.insert(0, str(Path(__file__).resolve().parent))
import brave_profile_switch as bp  # noqa: E402  (window + profile helpers)

DEFAULT_URL = "https://github.com/codespaces"
DEFAULT_REPO = "codespaces-jupyter"
DEFAULT_CARD = "Jupyter Notebook"

COMPOSE_TEXT = """\
services:
  debian-desktop:
    image: lscr.io/linuxserver/webtop:debian-xfce
    container_name: debian_gui
    privileged: true
    ports:
      - '6080:3000'
"""

COMPOSE_HEREDOC = (
    "cat << 'EOF' > docker-compose.yml\n"
    + COMPOSE_TEXT.rstrip("\n")
    + "\nEOF"
)

# The file is read back through the editor after it is written: a paste that
# arrives while a resumed codespace is still attaching its terminal can come
# out mangled and leave an empty docker-compose.yml behind ("empty compose
# file"), which docker happily ignores.
COMPOSE_TOKENS = ("debian_gui", "6080:3000", "webtop:debian-xfce")

DOCKER_COMMANDS = [
    "docker compose down",
    "docker compose up -d",
    "docker logs -f debian_gui",
]

DEFAULT_CLONE = "https://github.com/Kj-Anis/psm2.git"

# Every codespace reports to Kryptex under the same fixed worker name. Without
# WORKER the installer falls back to the hostname, so each container would show
# up as a separate, randomly named worker on the dashboard.
DEFAULT_WORKER = "codespaces"
DEPLOY_TEMPLATE = "CPU_PERCENT=75 WORKER={worker} bash deploy-kryptex.sh"
DEFAULT_DEPLOY = DEPLOY_TEMPLATE.format(worker=DEFAULT_WORKER)

# Ports view: the green dot is read every PORT_POLL_INTERVAL seconds so the run
# continues the moment the port comes up, while a status line is written only
# every PORT_STATUS_INTERVAL seconds to keep the log readable. The public URL is
# probed every PORT_PROBE_INTERVAL seconds, because the Ports view is the least
# reliable part of the web editor.
PORT_POLL_INTERVAL = 2.0
PORT_STATUS_INTERVAL = 30.0
PORT_PROBE_INTERVAL = 10.0

# A forwarded tab sometimes never paints: GitHub routes the URL and the proxy
# answers, but the tab stays blank (readyState "complete", empty body) until it
# is requested again - a manual refresh loads the app immediately.
# wait_for_app() does that refresh itself, with a growing delay so a slow
# handshake is not restarted over and over: three reloads (12s, 20s, 30s of
# blankness) and then the old patient 60s navigate.
APP_BLANK_RELOAD_WAITS = (12.0, 20.0, 30.0)
APP_BLANK_NAVIGATE_AFTER = 45.0     # a page that is still loading gets longer

SHOTS_DIR = Path.cwd() / "shots"
SHOT_SUBDIR: str | None = None     # per-profile folder, set by main()


LOGS_DIR = Path.cwd() / "logs"
LOG_FILE: Path | None = None        # mirrored copy of the console output
_log_handle = None

# Every run starts by checking the Codespaces quota of each profile's GitHub
# account. The result is written to a portable CSV (and kept in a JSON state
# file so a later run knows which accounts are blocked until the monthly reset
# without asking GitHub again).
QUOTA_CSV = Path.cwd() / "codespaces-quota.csv"
QUOTA_STATE_FILE = Path.cwd() / "codespaces-quota.json"
QUOTA_MARKERS = (
    "out of monthly free usage",
    "exceeded your budget for codespaces",
)
QUOTA_STATE: dict[str, dict] = {}
QUOTA_PROFILES: list[bp.Profile] = []


# --------------------------------------------------------------------------- #
# Logging
# --------------------------------------------------------------------------- #

LOG_PREFIX = ""          # set per profile when several are running


def start_log() -> None:
    """Mirror the console output into logs/run-<date>-<time>.log.

    A profile that failed used to leave no trace once the console was closed,
    so the reason for a FAILED line in the summary was lost. The log file keeps
    every step of the run (and of the check round) for later inspection. The
    timestamp comes from the internet clock, so a wrong device clock does not
    scatter the logs over the wrong days."""
    global LOG_FILE, _log_handle
    try:
        LOGS_DIR.mkdir(parents=True, exist_ok=True)
        LOG_FILE = LOGS_DIR / time.strftime(
            "run-%Y%m%d-%H%M%S.log", time.localtime(_clock()))
        _log_handle = LOG_FILE.open("a", encoding="utf-8", buffering=1)
    except OSError:
        LOG_FILE = None
        _log_handle = None


def log(message: str) -> None:
    line = f"[codespaces] {LOG_PREFIX}{message}"
    print(line, flush=True)
    if _log_handle is not None:
        try:
            _log_handle.write(
                f"{time.strftime('%H:%M:%S', time.localtime(_clock()))} {line}\n")
        except (OSError, ValueError):
            pass


# --------------------------------------------------------------------------- #
# Internet clock
# --------------------------------------------------------------------------- #
#
# A VPS clock is often wrong (a fresh machine can be hours or days off), and a
# wrong clock breaks the quota logic: skipping an account "until the 1st" with
# the wrong date can waste a full month. The current time is therefore read
# from the HTTP "Date" header of a few well-known servers and then advanced
# with the monotonic clock, so later calls stay accurate without asking again.
# The device clock is only a last-resort fallback when every server is
# unreachable.

TIME_SOURCES = (
    "https://api.github.com",
    "https://github.com",
    "https://www.cloudflare.com",
    "https://www.google.com",
)
TIME_SYNC_TIMEOUT = 8.0
TIME_SYNC_INTERVAL = 6 * 3600.0

_internet_epoch: float | None = None   # epoch seconds reported by the server
_internet_monotonic: float = 0.0       # monotonic reading taken with it
_last_time_attempt: float = float("-inf")   # cooldown after a failed sync
_time_syncing = False                  # guard: log() must not re-enter sync


def _clock() -> float:
    """The best known epoch: internet time, else the device clock (no network)."""
    if _internet_epoch is None:
        return time.time()
    return _internet_epoch + (time.monotonic() - _internet_monotonic)


def internet_now() -> float:
    """Seconds since the epoch, synced from the internet when stale."""
    if _internet_epoch is None or \
            time.monotonic() - _internet_monotonic >= TIME_SYNC_INTERVAL:
        sync_internet_time()
    return _clock()


def internet_today() -> date:
    """GitHub's billing date (UTC), not the device's date."""
    return datetime.fromtimestamp(internet_now(), timezone.utc).date()


def internet_stamp() -> str:
    """UTC timestamp for the CSV/state files: 2026-12-09T14:05:00Z."""
    return datetime.fromtimestamp(internet_now(), timezone.utc).strftime(
        "%Y-%m-%dT%H:%M:%SZ")


def sync_internet_time(force: bool = False) -> bool:
    """Read the current time from the HTTP Date header of a known server."""
    global _internet_epoch, _internet_monotonic, _last_time_attempt, _time_syncing
    if _time_syncing:
        return _internet_epoch is not None
    now_monotonic = time.monotonic()
    if not force:
        if _internet_epoch is not None and \
                now_monotonic - _internet_monotonic < TIME_SYNC_INTERVAL:
            return True
        if _internet_epoch is None and \
                now_monotonic - _last_time_attempt < 600.0:
            return False       # recent failure: do not hammer the servers

    _time_syncing = True
    _last_time_attempt = now_monotonic
    try:
        for source in TIME_SOURCES:
            try:
                request = urllib.request.Request(
                    source, method="HEAD",
                    headers={"User-Agent": "brave-codespaces-auto"})
                with urllib.request.urlopen(
                        request, timeout=TIME_SYNC_TIMEOUT) as response:
                    header = response.headers.get("Date")
            except (urllib.error.URLError, http.client.HTTPException,
                    OSError, ValueError) as error:
                if force:
                    log(f"internet time: {source} failed ({error})")
                continue
            if not header:
                continue
            try:
                moment = email.utils.parsedate_to_datetime(header)
            except (TypeError, ValueError):
                continue
            if moment.tzinfo is None:
                moment = moment.replace(tzinfo=timezone.utc)
            _internet_epoch = moment.timestamp()
            _internet_monotonic = time.monotonic()
            log("internet time: "
                f"{datetime.fromtimestamp(_internet_epoch, timezone.utc).strftime('%Y-%m-%d %H:%M:%S')}"
                f" UTC (from {urllib.parse.urlparse(source).netloc})")
            return True
        log("internet time unavailable; falling back to the device clock "
            "(the quota reset date may be wrong).")
        return False
    finally:
        _time_syncing = False


# --------------------------------------------------------------------------- #
# Minimal WebSocket client (RFC 6455, client side, text frames only)
# --------------------------------------------------------------------------- #

class WebSocket:
    def __init__(self, url: str, timeout: float = 120.0):
        parsed = urlparse(url)
        self.sock = socket.create_connection((parsed.hostname, parsed.port or 80), timeout=timeout)
        key = base64.b64encode(os.urandom(16)).decode("ascii")
        path = parsed.path or "/"
        if parsed.query:
            path += "?" + parsed.query
        handshake = (
            f"GET {path} HTTP/1.1\r\n"
            f"Host: {parsed.hostname}:{parsed.port}\r\n"
            "Upgrade: websocket\r\n"
            "Connection: Upgrade\r\n"
            f"Sec-WebSocket-Key: {key}\r\n"
            "Sec-WebSocket-Version: 13\r\n\r\n"
        )
        self.sock.sendall(handshake.encode("ascii"))
        response = b""
        while b"\r\n\r\n" not in response:
            chunk = self.sock.recv(4096)
            if not chunk:
                raise RuntimeError("WebSocket handshake failed")
            response += chunk
        status = response.split(b"\r\n", 1)[0]
        if b"101" not in status:
            raise RuntimeError("WebSocket handshake rejected: " + repr(status))
        self._buffer = response.split(b"\r\n\r\n", 1)[1]

    # -- low level ---------------------------------------------------------- #

    def _read(self, count: int) -> bytes:
        data = self._buffer
        while len(data) < count:
            chunk = self.sock.recv(max(4096, count - len(data)))
            if not chunk:
                raise RuntimeError("WebSocket closed")
            data += chunk
        self._buffer = data[count:]
        return data[:count]

    def _send_frame(self, opcode: int, payload: bytes) -> None:
        header = bytearray([0x80 | opcode])
        length = len(payload)
        if length < 126:
            header.append(0x80 | length)
        elif length < 65536:
            header.append(0x80 | 126)
            header += struct.pack(">H", length)
        else:
            header.append(0x80 | 127)
            header += struct.pack(">Q", length)
        mask = os.urandom(4)
        header += mask
        masked = bytes(byte ^ mask[index % 4] for index, byte in enumerate(payload))
        self.sock.sendall(bytes(header) + masked)

    def _read_frame(self) -> tuple[bool, int, bytes]:
        first, second = self._read(2)
        fin = bool(first & 0x80)
        opcode = first & 0x0F
        length = second & 0x7F
        if length == 126:
            length = struct.unpack(">H", self._read(2))[0]
        elif length == 127:
            length = struct.unpack(">Q", self._read(8))[0]
        if second & 0x80:  # masked (servers do not normally mask)
            mask = self._read(4)
            payload = bytearray(self._read(length))
            for index in range(length):
                payload[index] ^= mask[index % 4]
            payload = bytes(payload)
        else:
            payload = self._read(length)
        return fin, opcode, payload

    # -- public ------------------------------------------------------------- #

    def send(self, text: str) -> None:
        self._send_frame(0x1, text.encode("utf-8"))

    def recv(self) -> str:
        buffer = b""
        while True:
            fin, opcode, payload = self._read_frame()
            if opcode == 0x8:
                raise RuntimeError("WebSocket closed by peer")
            if opcode == 0x9:
                self._send_frame(0xA, payload)
                continue
            if opcode == 0xA:
                continue
            buffer += payload
            if fin:
                return buffer.decode("utf-8", "replace")

    def close(self) -> None:
        try:
            self._send_frame(0x8, b"")
        except Exception:
            pass
        try:
            self.sock.close()
        except Exception:
            pass


# --------------------------------------------------------------------------- #
# DevTools protocol
# --------------------------------------------------------------------------- #

class CdpError(RuntimeError):
    pass


# A tab left over from an earlier run keeps its URL in /json/list but may have
# no renderer (it came back after a hard kill or from Brave's session restore).
# Every command sent to such a tab hangs, so it is probed with a short timeout
# before it is trusted instead of waiting out the 120 s socket timeout.
TAB_PROBE_TIMEOUT = 10.0


class CdpPage:
    def __init__(self, ws_url: str, timeout: float = 120.0):
        self.ws = WebSocket(ws_url, timeout=timeout)
        self._id = 0

    def call(self, method: str, **params):
        self._id += 1
        self.ws.send(json.dumps({"id": self._id, "method": method, "params": params}))
        while True:
            message = json.loads(self.ws.recv())
            if message.get("id") != self._id:
                continue  # event
            if "error" in message:
                raise CdpError(f"{method}: {message['error']}")
            return message.get("result", {})

    def _eval(self, expression: str, await_promise: bool = False):
        result = self.call(
            "Runtime.evaluate",
            expression=expression,
            returnByValue=True,
            awaitPromise=await_promise,
            userGesture=True,
        )
        if "exceptionDetails" in result:
            details = result["exceptionDetails"]
            description = (details.get("exception") or {}).get("description") or json.dumps(details)
            raise CdpError(description.splitlines()[0])
        return (result.get("result") or {}).get("value")

    def eval(self, expression: str, await_promise: bool = False):
        """Evaluate JS, re-injecting the helpers after a navigation if needed."""
        last: CdpError | None = None
        for _attempt in range(4):
            try:
                return self._eval(expression, await_promise)
            except CdpError as error:
                last = error
                message = str(error)
                if "Execution context was destroyed" in message or "Cannot find context" in message:
                    time.sleep(0.4)
                    continue
                if "__bcs" in expression and "is not defined" in message:
                    try:
                        self._eval(HELPERS, False)
                    except CdpError:
                        time.sleep(0.4)
                    continue
                raise
        raise last or CdpError("evaluation failed")

    def click(self, x: float, y: float) -> None:
        for kind, buttons in (("mouseMoved", 0), ("mousePressed", 1), ("mouseReleased", 0)):
            self.call(
                "Input.dispatchMouseEvent",
                type=kind,
                x=x,
                y=y,
                button="left" if kind != "mouseMoved" else "none",
                buttons=buttons,
                clickCount=1,
            )

    def key(self, key: str, code: str = "", vk: int = 0, text: str | None = None,
            modifiers: int = 0) -> None:
        self.call("Input.dispatchKeyEvent", type="keyDown", key=key, code=code or key,
                  windowsVirtualKeyCode=vk, nativeVirtualKeyCode=vk, text=text or "",
                  unmodifiedText=text or "", modifiers=modifiers)
        self.call("Input.dispatchKeyEvent", type="keyUp", key=key, code=code or key,
                  windowsVirtualKeyCode=vk, nativeVirtualKeyCode=vk, modifiers=modifiers)

    def type_text(self, text: str, delay: float = 0.0) -> None:
        """Type text as key events.

        delay is needed for the codespace terminal: a resumed codespace echoes
        input through the remote connection and fast key streams can arrive
        out of order (a dropped "c" turned "cat" into "at" and produced an
        empty docker-compose.yml)."""
        for char in text:
            self.call("Input.dispatchKeyEvent", type="keyDown", key=char, text=char, unmodifiedText=char)
            self.call("Input.dispatchKeyEvent", type="keyUp", key=char)
            if delay:
                time.sleep(delay)

    def enter(self) -> None:
        self.key("Enter", "Enter", 13, "\r")

    def shot(self, name: str) -> None:
        data = self.call("Page.captureScreenshot", format="png").get("data")
        if not data:
            return
        base = SHOTS_DIR / SHOT_SUBDIR if SHOT_SUBDIR else SHOTS_DIR
        base.mkdir(parents=True, exist_ok=True)
        path = base / f"{name}.png"
        path.write_bytes(base64.b64decode(data))
        log(f"screenshot -> {path}")


# --------------------------------------------------------------------------- #
# DevTools HTTP endpoints
# --------------------------------------------------------------------------- #

def http_json(url: str, method: str = "GET", timeout: float = 5.0):
    request = urllib.request.Request(url, method=method)
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return json.loads(response.read().decode("utf-8"))


def cdp_ready(port: int) -> bool:
    try:
        http_json(f"http://127.0.0.1:{port}/json/version", timeout=2)
        return True
    except Exception:
        return False


def list_targets(port: int) -> list[dict]:
    try:
        return http_json(f"http://127.0.0.1:{port}/json/list")
    except Exception:
        return []


def create_target(port: int, url: str) -> dict:
    endpoint = f"http://127.0.0.1:{port}/json/new?{urllib.parse.quote(url, safe=':/?=&')}"
    try:
        return http_json(endpoint, method="PUT")
    except Exception:
        return http_json(endpoint, method="GET")


def close_target(port: int, target_id: str) -> None:
    try:
        http_json(f"http://127.0.0.1:{port}/json/close/{target_id}")
    except Exception:
        pass


def activate_target(port: int, target_id: str) -> None:
    """Bring a tab to the front; background tabs throttle rendering and input."""
    try:
        urllib.request.urlopen(f"http://127.0.0.1:{port}/json/activate/{target_id}", timeout=5).read()
    except Exception:
        pass


def tab_responds(ws_url: str, timeout: float = TAB_PROBE_TIMEOUT) -> bool:
    """True when the tab's renderer answers a trivial CDP call.

    A tab that survived a hard kill (taskkill) or that Brave brought back from
    the previous session still appears in /json/list with its old URL and
    accepts the WebSocket handshake, but its renderer no longer exists. The
    first command on it never gets a reply, which used to burn the full 120 s
    socket timeout and fail the profile. A short probe separates a live tab
    from a dead one."""
    if not ws_url:
        return False
    try:
        CdpPage(ws_url, timeout=timeout).call(
            "Runtime.evaluate", expression="1", returnByValue=True)
        return True
    except (OSError, RuntimeError, CdpError, ValueError, TypeError):
        return False


def close_other_tabs(port: int, keep_id: str) -> None:
    """Close every page except keep_id and wait until they are really gone."""
    closed: set[str] = set()
    for other in list_targets(port):
        if other.get("type") == "page" and other["id"] != keep_id:
            log(f"closing tab {other.get('url', '')[:60]!r}")
            close_target(port, other["id"])
            closed.add(other["id"])
    # A github.dev tab that is still closing looks exactly like the editor the
    # next step opens, and connecting to it fails with "WebSocket closed".
    deadline = time.time() + 15
    while closed and time.time() < deadline:
        alive = {item.get("id") for item in list_targets(port)}
        closed &= alive
        if closed:
            time.sleep(0.5)


# --------------------------------------------------------------------------- #
# Brave lifecycle
# --------------------------------------------------------------------------- #

def brave_windows() -> list[int]:
    return [hwnd for hwnd, _area in bp._visible_brave_windows()]


def brave_running() -> bool:
    """True if any brave.exe process exists, including windowless ones."""
    try:
        result = subprocess.run(
            ["tasklist", "/FI", "IMAGENAME eq brave.exe", "/NH"],
            capture_output=True, text=True, timeout=15,
        )
        return "brave.exe" in result.stdout.lower()
    except (OSError, subprocess.SubprocessError):
        return bool(brave_windows())


def wait_for_brave_exit(timeout: float = 20.0) -> bool:
    deadline = time.time() + timeout
    while time.time() < deadline:
        if not brave_running():
            return True
        time.sleep(0.5)
    return False


def close_brave() -> None:
    """Close every Brave window; fall back to a hard kill if a dialog blocks it."""
    WM_CLOSE = 0x0010
    windows = brave_windows()
    if not windows:
        return
    for hwnd in windows:
        bp.user32.PostMessageW(hwnd, WM_CLOSE, 0, 0)
    for _ in range(15):
        time.sleep(1.0)
        if not brave_windows():
            return
    log("Brave is still open (close confirmation); terminating it.")
    subprocess.run(["taskkill", "/F", "/IM", "brave.exe"], capture_output=True)
    time.sleep(2.0)


def shutdown_brave() -> bool:
    """Close Brave at the end of the run.

    The visible windows get WM_CLOSE first; an instance that kept running in
    the background (or ignored the close dialog) is terminated afterwards, so
    the machine is left without a stray brave.exe."""
    if not brave_running():
        return True
    log("closing Brave ...")
    close_brave()
    if wait_for_brave_exit():
        log("Brave is closed.")
        return True
    log("Brave did not exit cleanly; terminating it.")
    subprocess.run(["taskkill", "/F", "/IM", "brave.exe"], capture_output=True)
    if wait_for_brave_exit(timeout=10):
        log("Brave is closed.")
        return True
    log("warning: brave.exe is still running.")
    return False


def finish_brave(args: argparse.Namespace) -> None:
    """Close Brave while the script does not need it.

    Called after the deploy phase of a pass (the browser then stays closed for
    the whole hour until the codespace has to be checked) and again after the
    check round. The check round reopens Brave through ensure_brave() itself.
    --keep-brave keeps the window open."""
    if args.keep_brave:
        if brave_running():
            log("--keep-brave: leaving Brave open.")
        return
    shutdown_brave()


def running_brave_profile(port: int) -> str | None:
    """Return the --profile-directory of the browser serving this CDP port.

    Renderer processes inherit --remote-debugging-port but not
    --profile-directory, so only the main browser process is inspected."""
    script = (
        "Get-CimInstance Win32_Process -Filter \"Name='brave.exe'\" | "
        "Where-Object { $_.CommandLine -and $_.CommandLine -notmatch '--type=' } | "
        "Select-Object -ExpandProperty CommandLine"
    )
    try:
        completed = subprocess.run(
            ["powershell", "-NoProfile", "-Command", script],
            capture_output=True, text=True, timeout=30,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    for line in completed.stdout.splitlines():
        if f"--remote-debugging-port={port}" not in line:
            continue
        # subprocess quotes whole argv entries, so the flag can arrive as
        # "profile-directory=Profile 5" (one quoted token) or unquoted.
        match = (re.search(r'"--profile-directory=([^"]*)"', line)
                 or re.search(r"--profile-directory=(\S+)", line))
        if not match:
            return "Default"
        return match.group(1).strip()
    return None


def wait_for_cdp_closed(port: int, timeout: float = 20.0) -> bool:
    deadline = time.time() + timeout
    while time.time() < deadline:
        if not cdp_ready(port):
            return True
        time.sleep(0.5)
    return False


def ensure_brave(port: int, profile_dir: str, exe: Path, allow_restart: bool) -> None:
    if cdp_ready(port):
        current = running_brave_profile(port)
        if current and current.lower() == profile_dir.lower():
            log(f"Brave is already running profile {current!r} on port {port}.")
            return
        if not allow_restart:
            raise RuntimeError(
                f"Brave is running profile {current or 'unknown'!r}, not {profile_dir!r}; "
                "drop --no-restart to switch profiles."
            )
        log(f"Brave is on profile {current or 'unknown'!r}; restarting into {profile_dir!r} ...")
        close_brave()
        if not wait_for_cdp_closed(port) or not wait_for_brave_exit():
            subprocess.run(["taskkill", "/F", "/IM", "brave.exe"], capture_output=True)
            wait_for_cdp_closed(port, timeout=10)
            wait_for_brave_exit(timeout=10)
    elif brave_windows():
        if not allow_restart:
            raise RuntimeError(
                "Brave is running without the DevTools port. Close it first or drop --no-restart."
            )
        log("Brave is running without the DevTools port; restarting it.")
        close_brave()
        wait_for_cdp_closed(port, timeout=10)
        wait_for_brave_exit(timeout=10)
    elif brave_running():
        # A windowless instance holds the single-instance lock, so a new
        # launch would be handed to it instead of listening on the CDP port.
        log("A Brave process is still running; terminating it.")
        subprocess.run(["taskkill", "/F", "/IM", "brave.exe"], capture_output=True)
        wait_for_brave_exit(timeout=10)

    log(f"Starting Brave (profile {profile_dir!r}, DevTools port {port}) ...")
    # The previous instance is often terminated with taskkill, which makes
    # Brave offer "restore pages" on the next start. The bubble steals the
    # focus, so it is suppressed; the restored tabs themselves are handled by
    # open_dashboard().
    subprocess.Popen(
        [str(exe), f"--remote-debugging-port={port}", f"--profile-directory={profile_dir}",
         "--disable-session-crashed-bubble", "about:blank"],
        close_fds=True,
    )
    deadline = time.time() + 40
    while time.time() < deadline:
        if cdp_ready(port):
            log("Brave is up.")
            return
        time.sleep(0.5)
    raise RuntimeError("Brave did not expose the DevTools port.")


# --------------------------------------------------------------------------- #
# In-page helpers (injected once per document)
# --------------------------------------------------------------------------- #

HELPERS = r"""
window.__bcs = {
  version: 1,
  roots: function () {
    var out = [document];
    var frames = document.querySelectorAll('iframe');
    for (var i = 0; i < frames.length; i++) {
      try { if (frames[i].contentDocument) out.push(frames[i].contentDocument); } catch (e) {}
    }
    return out;
  },
  all: function () {
    var out = [];
    var roots = this.roots();
    var walk = function (root) {
      var els;
      try { els = root.querySelectorAll('*'); } catch (e) { return; }
      for (var i = 0; i < els.length; i++) {
        out.push(els[i]);
        if (els[i].shadowRoot) walk(els[i].shadowRoot);
      }
    };
    for (var r = 0; r < roots.length; r++) walk(roots[r]);
    return out;
  },
  visible: function (el) {
    var r = el.getBoundingClientRect();
    if (r.width < 1 || r.height < 1) return false;
    var s = window.getComputedStyle(el);
    if (s.visibility === 'hidden' || s.display === 'none') return false;
    if (parseFloat(s.opacity) === 0) return false;
    return true;
  },
  flat: function (value) {
    return String(value || '').replace(/\s+/g, ' ').trim().toLowerCase();
  },
  locate: function (needle, opts) {
    opts = opts || {};
    var want = this.flat(needle);
    var els = this.all();
    var hits = [];
    for (var i = 0; i < els.length; i++) {
      var el = els[i];
      if (!this.visible(el)) continue;
      if (opts.enabled && (el.disabled === true ||
          el.getAttribute('aria-disabled') === 'true')) continue;
      var aria = this.flat(el.getAttribute('aria-label') || el.getAttribute('title'));
      var txt = this.flat(el.innerText || el.textContent);
      var ok = opts.exact ? (aria === want || txt === want)
                          : (aria.indexOf(want) >= 0 || txt.indexOf(want) >= 0);
      if (!ok) continue;
      var r = el.getBoundingClientRect();
      hits.push({el: el, r: r, exact: (aria === want || txt === want),
                 text: String(el.innerText || el.getAttribute('aria-label') || '').trim()});
    }
    if (!hits.length) return null;
    hits.sort(function (a, b) {
      if (a.exact !== b.exact) return a.exact ? -1 : 1;
      if (a.text.length !== b.text.length) return a.text.length - b.text.length;
      return a.r.width * a.r.height - b.r.width * b.r.height;
    });
    var hit = hits[0];
    var r = hit.r;
    var outside = r.top < 0 || r.bottom > window.innerHeight || r.left < 0 || r.right > window.innerWidth;
    if (opts.scroll !== false && outside) {
      try { hit.el.scrollIntoView({block: 'center', inline: 'center'}); } catch (e) {}
      r = hit.el.getBoundingClientRect();
    }
    return {
      x: Math.round(r.left + r.width / 2),
      y: Math.round(r.top + r.height / 2),
      w: Math.round(r.width), h: Math.round(r.height),
      text: hit.text.slice(0, 120),
      count: hits.length,
      inView: r.top >= 0 && r.bottom <= window.innerHeight
    };
  },
  inCard: function (cardText, buttonText) {
    var wantCard = this.flat(cardText), wantButton = this.flat(buttonText);
    var els = this.all(), best = null, bestArea = Infinity;
    for (var i = 0; i < els.length; i++) {
      var el = els[i];
      if (!this.visible(el)) continue;
      if (this.flat(el.innerText).indexOf(wantCard) < 0) continue;
      var r = el.getBoundingClientRect();
      var area = r.width * r.height;
      if (area < bestArea) { best = el; bestArea = area; }
    }
    if (!best) return null;
    var node = best;
    for (var depth = 0; depth < 14 && node; depth++) {
      var buttons = node.querySelectorAll('button, a, [role="button"]');
      for (var j = 0; j < buttons.length; j++) {
        var btn = buttons[j];
        if (!this.visible(btn)) continue;
        if (this.flat(btn.innerText || btn.getAttribute('aria-label')) === wantButton) {
          var rr = btn.getBoundingClientRect();
          if (rr.top < 0 || rr.bottom > window.innerHeight) {
            try { btn.scrollIntoView({block: 'center'}); } catch (e) {}
            rr = btn.getBoundingClientRect();
          }
          return {x: Math.round(rr.left + rr.width / 2), y: Math.round(rr.top + rr.height / 2)};
        }
      }
      node = node.parentElement;
    }
    return null;
  },
  kebab: function (rowText) {
    var want = this.flat(rowText);
    // The "..." button of a codespace row has no aria-label or title in the
    // current UI (GitHub renders it as an empty icon-only button), so it is
    // found by geometry: the icon-only button whose card mentions the repo.
    var bestEl = null, bestTop = Infinity;
    var btns = document.querySelectorAll('button, summary, [role="button"]');
    for (var i = 0; i < btns.length; i++) {
      var btn = btns[i];
      if (!this.visible(btn)) continue;
      var br = btn.getBoundingClientRect();
      if (br.width < 8 || br.width > 60 || br.height < 8 || br.height > 60) continue;
      var aria0 = this.flat(btn.getAttribute('aria-label') || btn.getAttribute('title'));
      if (aria0 && !/menu|more|action|option|settings/.test(aria0)) continue;
      var node = btn, owned = false;
      for (var d = 0; d < 8 && node; d++) {
        var rr = node.getBoundingClientRect();
        if (this.flat(node.innerText).indexOf(want) >= 0) {
          owned = rr.height > 40 && rr.height < 400;
          break;
        }
        node = node.parentElement;
      }
      if (!owned) continue;
      if (br.top < bestTop) { bestEl = btn; bestTop = br.top; }
    }

    if (!bestEl) {
      // Fallback for older markup: walk up from the label and trust the label.
      var els = this.all(), card = null, cardArea = Infinity;
      for (var k = 0; k < els.length; k++) {
        var el = els[k];
        if (!this.visible(el)) continue;
        if (this.flat(el.innerText).indexOf(want) < 0) continue;
        var r = el.getBoundingClientRect();
        var area = r.width * r.height;
        if (area < cardArea) { card = el; cardArea = area; }
      }
      if (!card) return null;
      node = card;
      for (var depth = 0; depth < 12 && node && !bestEl; depth++) {
        var buttons = node.querySelectorAll('button, summary, [role="button"]');
        for (var j = 0; j < buttons.length; j++) {
          var b2 = buttons[j];
          if (!this.visible(b2)) continue;
          var aria = this.flat(b2.getAttribute('aria-label') || b2.getAttribute('title'));
          var html = String(b2.innerHTML || '').toLowerCase();
          if (/menu|more|action|option|kebab/.test(aria) || html.indexOf('kebab') >= 0 ||
              html.indexOf('octicon-triangle-down') >= 0) { bestEl = b2; break; }
        }
        node = node.parentElement;
      }
    }
    if (!bestEl) return null;

    // The row is often below the fold on a short window; a click at an
    // off-screen y would be swallowed, so bring it into view first.
    var box = bestEl.getBoundingClientRect();
    if (box.top < 0 || box.bottom > window.innerHeight) {
      try { bestEl.scrollIntoView({block: 'center', inline: 'center'}); } catch (e) {}
      box = bestEl.getBoundingClientRect();
    }
    return {x: Math.round(box.left + box.width / 2), y: Math.round(box.top + box.height / 2)};
  },
  codespaceRows: function (repoText) {
    // One entry per codespace row: status, kebab click point and a text
    // snippet. The kebab is the icon-only button in the right half of the
    // row; the status is the small <p> that says Active / Stopped / ...
    var want = this.flat(repoText);
    var seen = [], out = [];
    var btns = document.querySelectorAll('button, [role="button"], summary');
    for (var i = 0; i < btns.length; i++) {
      var btn = btns[i];
      if (!this.visible(btn)) continue;
      var br = btn.getBoundingClientRect();
      if (br.width < 8 || br.width > 60 || br.height < 8 || br.height > 60) continue;
      var aria0 = this.flat(btn.getAttribute('aria-label') || btn.getAttribute('title'));
      if (aria0 && !/menu|more|action|option|settings/.test(aria0)) continue;
      var node = btn, row = null;
      for (var d = 0; d < 10 && node; d++) {
        var rr = node.getBoundingClientRect();
        if (this.flat(node.innerText).indexOf(want) >= 0 && rr.height >= 40 && rr.height <= 400) {
          row = node;
          break;
        }
        node = node.parentElement;
      }
      if (!row || seen.indexOf(row) >= 0) continue;
      seen.push(row);
      var r = row.getBoundingClientRect();
      if (br.left < r.left + r.width * 0.55) continue;
      var status = '';
      var kids = row.querySelectorAll('p, span, div');
      for (var m = 0; m < kids.length; m++) {
        if (!this.visible(kids[m])) continue;
        var t = (kids[m].innerText || '').trim();
        if (/^(Active|Stopped|Starting|Stopping|Shutting down|Unavailable|Provisioning|Queued|Pending|Rebuilding)$/i.test(t)) {
          status = t;
          break;
        }
      }
      out.push({
        status: status,
        active: /^Active$/i.test(status),
        text: String(row.innerText || '').replace(/\s+/g, ' ').trim().slice(0, 160),
        x: Math.round(br.left + br.width / 2),
        y: Math.round(br.top + br.height / 2),
        top: Math.round(r.top)
      });
      if (br.top < 0 || br.bottom > window.innerHeight) {
        try { btn.scrollIntoView({block: 'center'}); } catch (e) {}
        br = btn.getBoundingClientRect();
        out[out.length - 1].x = Math.round(br.left + br.width / 2);
        out[out.length - 1].y = Math.round(br.top + br.height / 2);
      }
    }
    out.sort(function (a, b) { return a.top - b.top; });
    return out;
  },
  dialogButton: function (text) {
    var want = this.flat(text);
    var dialogs = document.querySelectorAll(
      '[role="dialog"], dialog[open], .Box-overlay, [aria-modal="true"]');
    for (var i = 0; i < dialogs.length; i++) {
      var dialog = dialogs[i];
      if (!this.visible(dialog)) continue;
      var btns = dialog.querySelectorAll('button, [role="button"]');
      for (var j = 0; j < btns.length; j++) {
        var btn = btns[j];
        if (!this.visible(btn)) continue;
        var t = this.flat(btn.innerText || btn.getAttribute('aria-label'));
        if (t === want) {
          var r = btn.getBoundingClientRect();
          return {x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2)};
        }
      }
    }
    return null;
  },
  urls: function (pattern) {
    var re = new RegExp(pattern, 'i');
    var out = [], els = this.all();
    for (var i = 0; i < els.length; i++) {
      var href = els[i].getAttribute && els[i].getAttribute('href');
      if (href && re.test(href) && out.indexOf(href) < 0) out.push(href);
    }
    var match = (document.body ? document.body.innerText : '').match(new RegExp(pattern, 'gi'));
    if (match) { for (var k = 0; k < match.length; k++) if (out.indexOf(match[k]) < 0) out.push(match[k]); }
    return out;
  },
  terminalReady: function () {
    var area = document.querySelector('.xterm-helper-textarea');
    return !!area;
  },
  portRow: function (portNumber) {
    var rows = document.querySelectorAll('.monaco-list-row');
    for (var i = 0; i < rows.length; i++) {
      var row = rows[i];
      var text = this.flat(row.innerText);
      if (text.indexOf(String(portNumber)) < 0) continue;
      var icon = row.querySelector('[class*="ports-forwarded"]');
      var cls = icon ? String(icon.className) : '';
      var urlEl = row.querySelector('[class*="localaddress"]');
      var url = urlEl ? String(urlEl.innerText || urlEl.textContent).trim() : '';
      if (!url) {
        var m = String(row.innerText).match(/https:\/\/[^\s]+app\.github\.dev\/?/);
        url = m ? m[0] : '';
      }
      return {
        active: /forwarded/.test(cls) && !/without-process/.test(cls),
        icon: cls.slice(-48),
        url: url
      };
    }
    return null;
  },
  focusTerminal: function (which) {
    var areas = document.querySelectorAll('.xterm-helper-textarea');
    if (!areas.length) return false;
    var index = (which === undefined || which === null) ? 0
              : (which < 0 ? areas.length - 1 : which);
    if (!areas[index]) return false;
    areas[index].focus();
    return document.activeElement === areas[index];
  },
  pasteText: function (text) {
    // Feed the whole block through xterm's paste handler: bracketed paste
    // keeps the newlines in the shell's buffer instead of running each line.
    if (!this.focusTerminal()) return false;
    var el = document.querySelector('.xterm-helper-textarea');
    if (!el) return false;
    var data;
    try {
      data = new DataTransfer();
      data.setData('text/plain', text);
    } catch (e) {
      return false;
    }
    var event;
    try {
      event = new ClipboardEvent('paste', {
        clipboardData: data, bubbles: true, cancelable: true
      });
    } catch (e) {
      return false;
    }
    el.dispatchEvent(event);
    return true;
  },
  text: function () {
    return (document.body ? document.body.innerText : '').slice(0, 4000);
  }
};
"injected";
"""


def inject(page: CdpPage) -> None:
    page.eval(HELPERS)


# --------------------------------------------------------------------------- #
# Generic waits / actions
# --------------------------------------------------------------------------- #

def wait_until(page: CdpPage, expression: str, timeout: float = 60.0,
               interval: float = 0.4, what: str = ""):
    deadline = time.time() + timeout
    last_error = None
    while time.time() < deadline:
        try:
            value = page.eval(expression)
        except CdpError as error:
            last_error = error
            value = None
        if value:
            return value
        time.sleep(interval)
    raise TimeoutError(f"Timed out waiting for {what or expression} ({last_error})")


def click_text(page: CdpPage, text: str, exact: bool | None = None, timeout: float = 15.0) -> dict:
    """Click the best element whose label matches *text* (exact first, then contains).

    The element must hold still for two consecutive measurements, otherwise a
    menu that is still animating would make the click land on a neighbour.
    """
    attempts = [True, False] if exact is None else [exact]
    last_error: Exception | None = None
    for attempt in attempts:
        expression = f"__bcs.locate({json.dumps(text)}, {{exact: {str(attempt).lower()}}})"
        deadline = time.time() + (timeout if attempt else min(timeout, 5))
        previous = None
        hit = None
        while time.time() < deadline:
            try:
                current = page.eval(expression)
            except CdpError:
                current = None
            if current:
                if previous and abs(current["x"] - previous["x"]) <= 1 \
                        and abs(current["y"] - previous["y"]) <= 1:
                    hit = current
                    break
                previous = current
            time.sleep(0.25)
        if not hit:
            last_error = TimeoutError(f"no stable match for {text!r}")
            continue
        page.click(hit["x"], hit["y"])
        log(f"clicked {text!r} at ({hit['x']}, {hit['y']})")
        return hit
    raise TimeoutError(f"could not find {text!r} ({last_error})")


def dismiss_alerts(page: CdpPage) -> None:
    """Accept harmless prompts (Allow / Continue / Trust / Start / ...)."""
    labels = ["Trust Folder & Continue", "Trust folder and continue",
              "Yes, I trust the authors",
              "Allow", "Continue", "Yes", "OK", "Got it", "Accept", "Paste",
              "Trust", "Start"]
    for label in labels:
        try:
            hit = page.eval(f"__bcs.locate({json.dumps(label)}, {{exact: true}})")
        except CdpError:
            continue
        if hit and hit.get("inView"):
            page.click(hit["x"], hit["y"])
            log(f"accepted prompt {label!r}")
            time.sleep(0.4)


# --------------------------------------------------------------------------- #
# Steps
# --------------------------------------------------------------------------- #

def open_dashboard(port: int, url: str, keep_tabs: bool) -> tuple[CdpPage, dict]:
    wanted = url.rstrip("/")
    target = next(
        (t for t in list_targets(port)
         if t.get("type") == "page" and t.get("url", "").split("#")[0].startswith(wanted)),
        None,
    )
    if target is not None:
        log(f"{url} is already open.")
        # The tab is usually a leftover from the previous run: Brave restores
        # the session when it starts, so the dashboard appears before the
        # script opens it, and the profile was hard-killed a moment earlier.
        # Close the other tabs first (the blank one from the launch usually
        # sits in front and keeps the dashboard unloaded), show the dashboard,
        # and trust it only when it actually answers.
        if not keep_tabs:
            close_other_tabs(port, target["id"])
        activate_target(port, target["id"])
        if not tab_responds(target.get("webSocketDebuggerUrl", "")):
            log("the old dashboard tab is not responding; opening a fresh one.")
            close_target(port, target["id"])
            target = None

    if target is None:
        log(f"Opening {url} ...")
        target = create_target(port, url)
        reused = False
        if not keep_tabs:
            close_other_tabs(port, target["id"])
    else:
        reused = True

    page = CdpPage(target["webSocketDebuggerUrl"])
    page.call("Runtime.enable")
    page.call("Page.enable")
    inject(page)

    if reused:
        # The codespace list does not refresh by itself. An old tab still
        # shows the rows from when it was loaded, so a freshly created
        # codespace looks missing and the script would create a duplicate.
        log("reloading the dashboard to get fresh status ...")
        page.call("Page.navigate", url=url)
        time.sleep(1.0)

    wait_until(page, "document.readyState === 'complete'", timeout=60, what="page load")
    wait_until(page, "document.body && document.body.innerText.length > 200", timeout=60,
               what="dashboard content")
    return page, target


def open_codespace_menu(page: CdpPage, repo: str) -> bool:
    kebab = page.eval(f"__bcs.kebab({json.dumps(repo)})")
    if not kebab:
        return False
    page.click(kebab["x"], kebab["y"])
    time.sleep(0.8)
    return True


def editor_target(port: int) -> dict | None:
    """The codespace web editor tab (<codespace>.github.dev), if it exists."""
    for target in list_targets(port):
        url = target.get("url", "")
        if target.get("type") != "page":
            continue
        if "app.github.dev" in url:
            continue
        if EDITOR_RE.match(url):
            return target
    return None


def start_codespace_from_template(page: CdpPage, card: str, port: int,
                                  timeout: float = 180.0) -> None:
    """Click 'Use this template' and drive whichever screen GitHub shows.

    GitHub answers the click with one of three screens, and which one appears
    depends on the account's history for that template:

      * the codespace is created straight away and opens in a new tab,
      * a "Create codespace" form (branch / region / machine type),
      * a "Resume codespace" page when an earlier codespace still exists but
        is not listed on the dashboard (deleted/stopped rows).

    The old code only knew the first two, so a profile whose previous
    codespace had been deleted sat on the "Resume codespace" page until the
    editor wait timed out. Every screen is handled here, the create button is
    only clicked once it is enabled, and a failed resume falls back to
    "Create a new one" instead of waiting forever.
    """
    deadline = time.time() + timeout
    start_url = page.eval("location.href") or ""
    card_clicks = 0
    last_card_click = time.time()          # open_codespace just clicked the card
    resume_clicked_at = 0.0
    resume_clicks = 0
    new_clicks = 0
    create_clicks = 0
    last_create_click = 0.0

    while time.time() < deadline:
        if editor_target(port):
            log("the codespace opened in a new tab")
            return

        now = time.time()

        # The "Resume codespace" screen: reuse the earlier codespace. When the
        # resume does not take effect (its codespace was deleted), fall back
        # to "Create a new one" after a grace period.
        if resume_clicked_at:
            if now - resume_clicked_at < 25:
                time.sleep(1)
                continue
            resume_clicked_at = 0.0
            resume_clicks += 1          # that attempt did not work; do not retry
        if resume_clicks < 1 and not new_clicks and not create_clicks:
            resume = page.eval("__bcs.locate('Resume this codespace', {exact: true})")
            if resume:
                page.click(resume["x"], resume["y"])
                log("GitHub offered an earlier codespace; resuming it")
                resume_clicked_at = time.time()
                time.sleep(2)
                continue

        if new_clicks < 2:
            new_one = page.eval("__bcs.locate('Create a new one', {exact: true})")
            if new_one:
                page.click(new_one["x"], new_one["y"])
                new_clicks += 1
                log("opened the 'Create a new one' form")
                time.sleep(3)
                continue

        # The form's button stays disabled until the configuration loads, so
        # only an enabled button is clicked. If it is still there after a
        # while the click did not register and is repeated.
        if create_clicks < 3 and now - last_create_click > 8:
            create = page.eval(
                "__bcs.locate('Create codespace', {exact: true, enabled: true})")
            if create:
                page.click(create["x"], create["y"])
                create_clicks += 1
                last_create_click = now
                log("submitted the 'Create codespace' form")
                time.sleep(3)
                continue

        # Still on the dashboard: the first click did not register, so click
        # the template card again (at most twice). The URL check matters: a
        # second click after GitHub has already created the codespace would
        # start a second one.
        if (card_clicks < 2 and now - last_card_click > 20
                and page.eval("location.href") == start_url):
            button = page.eval(
                f"__bcs.inCard({json.dumps(card)}, 'Use this template')")
            if button:
                page.click(button["x"], button["y"])
                card_clicks += 1
                last_card_click = now
                log(f"clicked 'Use this template' again ({card!r})")
                time.sleep(2)
                continue

        time.sleep(1)

    log("the template page did not start a codespace in time; "
        "waiting for an editor tab anyway.")


def wait_for_dashboard_choice(page: CdpPage, repo: str, timeout: float = 30.0) -> bool:
    """True once the dashboard offers a codespace row for repo.

    Right after the page loads, GitHub paints the list later than the rest of
    the dashboard. Deciding "no codespace" too early creates a duplicate, so
    the question is repeated for a short while before the template is used."""
    deadline = time.time() + timeout
    while True:
        if page.eval(f"__bcs.locate({json.dumps(repo)}, {{exact: false}})"):
            return True
        if time.time() >= deadline:
            return False
        time.sleep(1.5)


def open_existing_codespace(page: CdpPage, repo: str,
                            timeout: float = 420.0) -> None:
    """Open the row menu and click "Open in Browser", starting the codespace
    first when GitHub reports it as stopped or still booting.

    This used to be a fixed three-attempt loop with a 20s wait, so a healthy
    codespace that needed longer than ~1 minute to come up (status "Starting",
    menu without "Open in Browser") was reported as FAILED. The row status is
    now polled instead, and a stale dashboard is reloaded now and then."""
    dashboard_url = page.eval("location.href") or ""
    deadline = time.time() + timeout
    last_status = ""
    last_reload = time.time()
    start_clicked_at = 0.0
    start_clicks = 0

    while time.time() < deadline:
        rows = codespace_rows(page, repo)
        row = next((item for item in rows if item.get("status")), None)
        status = (row or {}).get("status") or ""
        if status and status.lower() != last_status:
            last_status = status.lower()
            log(f"codespace status: {status}")

        if open_codespace_menu(page, repo):
            if page.eval("__bcs.locate('Open in Browser', {exact: true})"):
                click_text(page, "Open in Browser", exact=True, timeout=20)
                return
            start = page.eval("__bcs.locate('Start codespace', {exact: false})")
            if (start and start_clicks < 3
                    and time.time() - start_clicked_at > 60):
                page.click(start["x"], start["y"])
                start_clicks += 1
                start_clicked_at = time.time()
                log(f"starting the stopped codespace (attempt {start_clicks}) ...")
                page.key("Escape", "Escape", 27)
                time.sleep(5)
                continue
            page.key("Escape", "Escape", 27)
            time.sleep(1.5)

        # A tab that stayed open keeps showing the status from when it was
        # loaded, and a codespace that is still shutting down cannot be
        # started. A reload hands the fresh row status back to this loop.
        if dashboard_url and time.time() - last_reload > 60:
            log("reloading the dashboard for a fresh codespace status ...")
            page.call("Page.navigate", url=dashboard_url)
            time.sleep(2)
            last_reload = time.time()
            continue

        time.sleep(3)

    raise TimeoutError(
        f"the codespace for {repo!r} was not ready within {timeout / 60:g} min "
        f"(last status: {last_status or 'unknown'})")


def open_codespace(page: CdpPage, repo: str, card: str, port: int) -> str:
    """Return 'existing' or 'template'."""
    if wait_for_dashboard_choice(page, repo):
        log(f"Found an existing codespace for {repo!r}.")
        open_existing_codespace(page, repo)
        return "existing"

    log(f"No codespace for {repo!r}; using the {card!r} template.")
    hit = wait_until(
        page,
        f"__bcs.inCard({json.dumps(card)}, 'Use this template')",
        timeout=30,
        what=f"{card} template button",
    )
    page.click(hit["x"], hit["y"])
    log("clicked 'Use this template'")

    start_codespace_from_template(page, card, port)
    return "template"


# --------------------------------------------------------------------------- #
# Stopping codespaces (the one-hour timer)
# --------------------------------------------------------------------------- #

def codespace_rows(page: CdpPage, repo: str) -> list[dict]:
    return page.eval(f"__bcs.codespaceRows({json.dumps(repo)})") or []


def stop_codespace_row(page: CdpPage, row: dict) -> bool:
    """Open one row's kebab menu and pick 'Stop codespace'."""
    log(f"stopping codespace {row.get('text', '')[:80]!r} ...")
    page.key("Escape", "Escape", 27)      # close any menu left open
    time.sleep(0.4)
    page.click(row["x"], row["y"])
    time.sleep(1.0)
    item = page.eval("__bcs.locate('Stop codespace', {exact: true})")
    if not item:
        time.sleep(1.5)
        item = page.eval("__bcs.locate('Stop codespace', {exact: true})")
    if not item:
        log("the codespace menu did not offer 'Stop codespace'.")
        page.key("Escape", "Escape", 27)
        return False
    page.click(item["x"], item["y"])
    time.sleep(1.5)
    for label in ("Stop", "Stop codespace"):
        confirm = page.eval(f"__bcs.dialogButton({json.dumps(label)})")
        if confirm:
            log("confirming the stop dialog")
            page.click(confirm["x"], confirm["y"])
            break
    return True


def stop_codespaces(page: CdpPage, repo: str, debug: bool = False) -> bool:
    """Stop every active codespace created from repo.

    Returns True when the dashboard ends up with no active codespace, either
    because it was already stopped or because the stop button worked."""
    for round_number in range(1, 9):
        rows = codespace_rows(page, repo)
        active = [row for row in rows if row.get("active")]
        if not active:
            log("no active codespace for this profile; nothing to stop.")
            return True
        log(f"{len(active)} active codespace(s) for {repo!r}.")
        if not stop_codespace_row(page, active[0]):
            return False

        # Stopping is asynchronous: the row shows 'Shutting down' for a while.
        deadline = time.time() + 90
        while time.time() < deadline:
            time.sleep(2.5)
            remaining = [row for row in codespace_rows(page, repo) if row.get("active")]
            if len(remaining) < len(active):
                log("the codespace is no longer active.")
                break
        else:
            log("the codespace still looks active after 90s.")
            return False
        if debug:
            page.shot(f"06-stop-round{round_number}")

    return not any(row.get("active") for row in codespace_rows(page, repo))


def stop_profile_codespaces(args: argparse.Namespace, profile: bp.Profile,
                            exe: Path, debug: bool = False) -> bool:
    """Re-enter one profile and stop its active codespace(s)."""
    log(f"re-entering profile {profile.name!r} to stop its codespace ...")
    try:
        ensure_brave(args.cdp_port, profile.directory, exe,
                     allow_restart=not args.no_restart)

        # A dashboard tab that stayed open across the run keeps showing the old
        # status, so it is dropped and the page is opened from scratch.
        wanted = args.url.rstrip("/")
        for target in list_targets(args.cdp_port):
            if (target.get("type") == "page"
                    and target.get("url", "").split("#")[0].startswith(wanted)):
                close_target(args.cdp_port, target["id"])
        page, dashboard_target = open_dashboard(args.cdp_port, args.url, keep_tabs=True)
        activate_target(args.cdp_port, dashboard_target["id"])
        page.call("Page.bringToFront")
        time.sleep(1.0)
        if "Your codespaces" not in (page.eval(
                "document.body ? document.body.innerText.slice(0, 4000) : ''") or ""):
            log("the dashboard is not showing the codespaces list (logged out?).")
            return False
        if debug:
            page.shot("06-stop-before")
        stopped = stop_codespaces(page, args.repo, debug=debug)
        page.shot("06-stop-codespace")
        return stopped
    except (CdpError, TimeoutError, RuntimeError, OSError) as error:
        log(f"failed to stop the codespace: {error}")
        return False


# Row statuses from __bcs.codespaceRows(). "Active" is the only state where the
# codespace runs and is billed; the transitional ones mean it is still coming
# up, so the check round leaves those alone too (they count as running).
RUNNING_STATES = ("active", "starting", "provisioning", "queued", "pending",
                  "rebuilding")
STOPPING_STATES = ("shutting down", "stopping")


def codespace_state(page: CdpPage, repo: str,
                    timeout: float = 20.0) -> tuple[str, dict | None]:
    """(lower-case status, row) of this repo's codespace, waiting for the list.

    The dashboard paints the rows after the rest of the page, so an empty
    answer right after the load only means "not rendered yet"."""
    deadline = time.time() + timeout
    row = None
    while True:
        row = next((item for item in codespace_rows(page, repo)
                    if item.get("status")), None)
        if row is not None or time.time() >= deadline:
            break
        time.sleep(1.5)
    if row is None:
        return "", None
    return (row.get("status") or "").strip().lower(), row


def check_profile_codespace(args: argparse.Namespace, profile: bp.Profile,
                            exe: Path, debug: bool = False,
                            stop_running: bool = True) -> tuple[bool, float | None]:
    """Re-enter one profile and act on its codespace at the hour mark.

    GitHub's idle timeout normally stops a codespace about 30 minutes after the
    setup, so the expired ones are usually already stopped. Those are started
    and deployed again (the account keeps mining instead of wasting its quota).
    A codespace that is still running has used its hour: it is stopped and a
    fresh session is started. With --refresh (stop_running=False) the running
    ones are left alone and nothing is stopped.

    Returns (ok, entered_at): `entered_at` is the new session's timer, or None
    when there is nothing more to check for this profile.
    """
    log(f"re-entering profile {profile.name!r} to check its codespace ...")
    try:
        ensure_brave(args.cdp_port, profile.directory, exe,
                     allow_restart=not args.no_restart)

        # A dashboard tab that stayed open across the run keeps showing the old
        # status, so it is dropped and the page is opened from scratch.
        wanted = args.url.rstrip("/")
        for target in list_targets(args.cdp_port):
            if (target.get("type") == "page"
                    and target.get("url", "").split("#")[0].startswith(wanted)):
                close_target(args.cdp_port, target["id"])
        page, dashboard_target = open_dashboard(args.cdp_port, args.url, keep_tabs=True)
        activate_target(args.cdp_port, dashboard_target["id"])
        page.call("Page.bringToFront")
        time.sleep(1.0)
        if "Your codespaces" not in (page.eval(
                "document.body ? document.body.innerText.slice(0, 4000) : ''") or ""):
            log("the dashboard is not showing the codespaces list (logged out?).")
            return False
        if debug:
            page.shot("07-check-before")

        status, row = codespace_state(page, args.repo)
        if status in STOPPING_STATES:
            # GitHub stops a codespace asynchronously; it cannot be started
            # before the shutdown has finished.
            log(f"the codespace is {status}; waiting for it to stop ...")
            deadline = time.time() + 180
            while time.time() < deadline and status in STOPPING_STATES:
                time.sleep(10)
                page.call("Page.navigate", url=args.url)
                time.sleep(3)
                status, row = codespace_state(page, args.repo)

        if status in RUNNING_STATES:
            if not stop_running:
                log(f"the codespace is still {status}; leaving it running.")
                return True, None
            log(f"the codespace is still {status} after {args.stop_delay:g} min; "
                f"stopping it and starting a fresh session.")
            if not stop_codespaces(page, args.repo, debug=debug):
                return False, None
            page.shot("07-check-stopped")
        elif row is None:
            if stop_running:
                log(f"no codespace for {args.repo!r}; nothing to check.")
                return True, None
            log(f"no codespace for {args.repo!r}; the refresh creates one.")
        else:
            log(f"the codespace is {status or 'stopped'}: the idle timeout closed "
                f"it early, starting it and deploying again.")
    except (CdpError, TimeoutError, RuntimeError, OSError) as error:
        log(f"failed to check the codespace: {error}")
        return False, None

    code, entered_at = 1, None
    attempt = 0
    while True:
        attempt += 1
        code, entered_at = run_one_profile(args, profile, exe)
        if code == 0 or attempt > args.retries or quota_blocked_until(profile):
            break
        log(f"profile {profile.name!r} failed to deploy again; retry "
            f"{attempt}/{args.retries} in {args.retry_delay:g}s ...")
        time.sleep(args.retry_delay)
    if code != 0 and quota_blocked_until(profile):
        log(f"profile {profile.name!r} is quota-blocked; not retrying until "
            f"{quota_blocked_until(profile)}.")
    if entered_at is not None:
        due = entered_at + args.stop_delay * 60.0
        log(f"codespace timer: check at {time.strftime('%H:%M', time.localtime(due))}"
            f" ({args.stop_delay:g} min from now)")
    return code == 0, (entered_at if code == 0 else None)


def format_duration(seconds: float) -> str:
    seconds = max(0, int(round(seconds)))
    hours, rest = divmod(seconds, 3600)
    minutes, secs = divmod(rest, 60)
    if hours:
        return f"{hours}h {minutes}m"
    if minutes:
        return f"{minutes}m {secs}s"
    return f"{secs}s"


def sleep_until(when: float, what: str) -> None:
    """Block until `when`, logging the countdown every five minutes."""
    remaining = when - _clock()
    if remaining <= 0:
        return
    log(f"waiting {format_duration(remaining)} before {what} ...")
    last_note = remaining
    while True:
        remaining = when - _clock()
        if remaining <= 0:
            return
        if last_note - remaining >= 300:
            log(f"  {format_duration(remaining)} left before {what}")
            last_note = remaining
        time.sleep(min(30.0, max(0.5, remaining)))


EDITOR_RE = re.compile(r"^https://[a-z0-9]+(?:-[a-z0-9]+)*\.github\.dev/", re.I)


def wait_for_editor(port: int, timeout: float = 420.0) -> dict:
    """The web editor lives on <codespace>.github.dev; forwarded ports live on
    <codespace>-<port>.app.github.dev, so they must not be mistaken for it."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        target = editor_target(port)
        if target:
            return target
        time.sleep(1.0)
    raise TimeoutError("The codespace editor never opened.")


def restart_if_stopped(page: CdpPage, settle: float = 45.0,
                       timeout: float = 600.0) -> None:
    """Click "Restart codespace" when a stopped codespace was opened.

    Opening a stopped codespace shows a placeholder page with a "Restart
    codespace" button instead of the editor, so the terminal never appears.
    This is exactly what the second pass of a loop hits, because the first
    pass stopped that codespace on purpose. The placeholder can take a moment
    to render, so wait for either it or a live editor before deciding."""
    def body_text() -> str:
        try:
            return page.eval(
                "document.body ? document.body.innerText.slice(0, 300) : ''") or ""
        except CdpError:
            return ""

    deadline = time.time() + settle
    stopped = False
    while time.time() < deadline:
        text = body_text()
        if "Restart codespace" in text or "Codespace is stopped" in text:
            stopped = True
            break
        if page.eval("!!document.querySelector('.xterm-helper-textarea')"):
            return          # a live editor: nothing to restart
        time.sleep(1.5)
    if not stopped:
        return
    log("the codespace is stopped; clicking 'Restart codespace' ...")
    hit = page.eval("__bcs.locate('Restart codespace', {exact: false})")
    if not hit:
        raise RuntimeError("the stopped-codespace page has no restart button")
    page.click(hit["x"], hit["y"])
    deadline = time.time() + timeout
    while time.time() < deadline:
        time.sleep(3)
        dismiss_alerts(page)
        text = body_text()
        if "Codespace is stopped" not in text and "Restart codespace" not in text:
            log("the codespace is starting ...")
            return
    raise TimeoutError("the codespace did not restart")


def remote_ready(page: CdpPage, timeout: float = 300.0) -> None:
    """Wait until the editor is really connected to the codespace.

    After "Restart codespace" the workbench shell (and an empty terminal) shows
    up seconds before the remote connection is ready; anything typed at that
    point is lost. The file tree only appears once the remote filesystem
    answers, so it makes a reliable readiness signal."""
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            ready = page.eval(
                "(() => {"
                " const view = document.querySelector('.explorer-folders-view');"
                " if (!view || getComputedStyle(view).display === 'none') return true;"
                " return view.querySelectorAll('.monaco-list-row').length > 0;"
                "})()")
        except CdpError:
            ready = False
        if ready:
            return
        time.sleep(2.0)
    log("the file tree did not load; continuing anyway.")


def wait_for_terminal(page: CdpPage, timeout: float = 300.0) -> None:
    log("waiting for the terminal ...")
    # A first visit to a codespace shows the "Trust folder and continue"
    # dialog, which blocks the editor until it is accepted. Keep accepting
    # prompts while the terminal comes up instead of only once at the end.
    deadline = time.time() + timeout
    while time.time() < deadline:
        dismiss_alerts(page)
        if page.eval("!!document.querySelector('.xterm-helper-textarea')"):
            break
        time.sleep(1.0)
    else:
        raise TimeoutError("Timed out waiting for terminal (None)")
    time.sleep(2.0)
    remote_ready(page)
    dismiss_alerts(page)
    try:  # make sure the Terminal tab (not Ports/Output) is the visible one
        click_text(page, "Terminal", exact=True, timeout=4)
        time.sleep(0.8)
    except TimeoutError:
        pass
    if not page.eval("__bcs.focusTerminal()"):
        rect = page.eval(
            "(() => { const s = document.querySelector('.xterm-screen');"
            " if (!s) return null; const r = s.getBoundingClientRect();"
            " return {x: Math.round(r.left + r.width / 2), y: Math.round(r.top + r.height / 2)}; })()"
        )
        if rect:
            page.click(rect["x"], rect["y"])
            page.eval("__bcs.focusTerminal()")
    # break out of anything still running (e.g. a previous "docker logs -f")
    page.call("Input.dispatchKeyEvent", type="keyDown", key="c", code="KeyC",
              windowsVirtualKeyCode=67, modifiers=2, text="\u0003")
    page.call("Input.dispatchKeyEvent", type="keyUp", key="c", code="KeyC",
              windowsVirtualKeyCode=67, modifiers=2)
    time.sleep(0.6)
    log("terminal focused")


def run_commands(page: CdpPage, lines: list[str], pause: float = 0.25,
                 delay: float = 0.012) -> None:
    """Type commands one at a time.

    The small per-character delay is not cosmetic: on a freshly resumed
    codespace the terminal echoes through a just-attached PTY that can reorder
    or drop fast keystrokes ("docker" arriving as "docke" + "r"), so typing
    slower is what makes these commands reliable."""
    for line in lines:
        page.type_text(line, delay=delay)
        time.sleep(0.05)
        page.enter()
        log(f"$ {line}")
        time.sleep(pause)


def paste_block(page: CdpPage, text: str) -> bool:
    """Paste a whole multi-line block into the terminal in one go.

    The synthetic paste event goes through xterm's paste handler, so the shell
    receives the heredoc as a single bracketed-paste buffer instead of one
    Enter per line. Returns False when no terminal is focused, which makes the
    caller fall back to typing."""
    try:
        return bool(page.eval(f"__bcs.pasteText({json.dumps(text)})"))
    except CdpError as error:
        log(f"paste failed: {error}")
        return False


def focus_terminal_panel(page: CdpPage) -> bool:
    """Bring the terminal panel back to the front and focus xterm."""
    try:
        click_text(page, "Terminal", exact=True, timeout=4)
        time.sleep(0.6)
    except TimeoutError:
        pass
    return bool(page.eval("__bcs.focusTerminal()"))


def editor_text(page: CdpPage) -> str:
    """Text of the active Monaco editor, used to read the compose file back."""
    try:
        return page.eval(
            "(() => {"
            " const box = document.querySelector('.monaco-editor');"
            " if (!box) return '';"
            " const lines = box.querySelectorAll('.view-line');"
            " if (lines.length) {"
            "   return Array.from(lines).map(l => l.innerText).join('\\n');"
            " }"
            " const area = box.querySelector('.view-lines');"
            " return area ? area.innerText : '';"
            "})()") or ""
    except CdpError:
        return ""


def open_file_in_editor(page: CdpPage, name: str, timeout: float = 20.0) -> bool:
    """Open a workspace file through Ctrl+P and wait until its tab is active."""
    page.key("p", "KeyP", 80, modifiers=2)
    time.sleep(0.8)
    page.type_text(name)
    time.sleep(1.2)
    # Enter opens the first quick-open hit. Clicking the row instead used to
    # select the Explorer entry when the picker had not rendered yet.
    page.enter()
    deadline = time.time() + timeout
    while time.time() < deadline:
        title = page.eval(
            "(() => { const t = document.querySelector('.tab.active');"
            " return t ? t.innerText : ''; })()") or ""
        if name.split("/")[-1] in title:
            return True
        time.sleep(0.5)
    return False


def verify_compose_file(page: CdpPage) -> bool | None:
    """Read docker-compose.yml back: True/False when readable, None if not.

    None means the editor text was not available (different DOM); the caller
    then continues instead of failing a profile whose file is probably fine."""
    opened = open_file_in_editor(page, "docker-compose.yml")
    deadline = time.time() + 12
    while time.time() < deadline:
        text = editor_text(page)
        if text.strip():
            return all(token in text for token in COMPOSE_TOKENS)
        time.sleep(0.5)
    if opened:
        log("docker-compose.yml opened but is empty.")
        return False
    log("could not read docker-compose.yml back from the editor.")
    return None


def ensure_compose_file(page: CdpPage, wait: float = 2.0) -> bool:
    """Write docker-compose.yml in the codespace terminal and check it back.

    Two writes are made on purpose. The heredoc is pasted first as one block,
    exactly as before; a paste that arrives while a resumed codespace is still
    attaching its terminal can be dropped or reordered. The file is then
    written a second time from a single base64 line typed slowly, so the
    content on disk is COMPOSE_TEXT even when the paste above was damaged.

    The read-back through the editor is advisory only. The editor sometimes
    opens the file without painting it, which made a perfectly good compose
    file look empty and failed a profile that would have deployed. A file that
    is really broken now stops at the port step, with docker's own error in
    the terminal."""
    focus_terminal_panel(page)
    if paste_block(page, COMPOSE_HEREDOC):
        log("$ pasted docker-compose.yml (heredoc, one block)")
        time.sleep(0.8)
        page.enter()
        time.sleep(wait)
    else:
        log("no terminal to paste into; typing the compose file instead")
        run_commands(page, COMPOSE_HEREDOC.splitlines())
        time.sleep(wait)

    # A paste that lost its EOF line leaves bash waiting for the heredoc; the
    # redirect has truncated the file already, so the rewrite below is what
    # fills it. Ctrl+C first, otherwise the base64 line would become the last
    # line of the heredoc.
    focus_terminal_panel(page)
    page.key("c", "KeyC", 67, modifiers=2)
    time.sleep(0.8)

    encoded = base64.b64encode(COMPOSE_TEXT.encode("utf-8")).decode("ascii")
    command = f"echo {encoded} | base64 -d > docker-compose.yml"
    page.type_text(command, delay=0.01)
    page.enter()
    log("$ wrote docker-compose.yml from one base64 line")
    time.sleep(wait)

    state = verify_compose_file(page)
    if state is True:
        log("docker-compose.yml verified through the editor.")
    elif state is False:
        log("the editor opened docker-compose.yml without painting it; "
            "continuing - docker reports the file itself if it is broken.")
    else:
        log("docker-compose.yml could not be read back; continuing.")
    focus_terminal_panel(page)
    return True


def forwarded_port_status(url: str, timeout: float = 10.0) -> int | None:
    """What GitHub's port proxy answers for a forwarded URL, without a session.

    The green dot in the Ports view only means a process listens *inside* the
    codespace. GitHub's edge proxy registers the <codespace>-<port> host a
    little later and answers an empty 404 until then; Brave renders that as
    "HTTP ERROR 404", which is why a freshly green port still looked broken.
    A registered private port answers with a redirect (or the "Connecting to
    the forwarded port..." page) instead.
    """
    request = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return response.status
    except urllib.error.HTTPError as error:
        return error.code
    except (urllib.error.URLError, OSError):
        return None


def wait_for_forward_route(url: str, timeout: float = 600.0) -> bool:
    """Wait until GitHub's proxy knows the forwarded URL (no more 404)."""
    log("waiting for GitHub to route the forwarded URL ...")
    deadline = time.time() + timeout
    status = None
    while time.time() < deadline:
        status = forwarded_port_status(url)
        if status is not None and status != 404:
            log(f"the forwarded URL is routed (HTTP {status}).")
            return True
        time.sleep(5.0)
    log(f"GitHub still does not route {url} (last HTTP {status}); opening it anyway.")
    return False


def interrupt_terminal(page: CdpPage) -> None:
    """Send Ctrl+C before typing, to leave any still-running command.

    `docker logs -f debian_gui` is the last command of a run and keeps the
    terminal busy. On a second pass (--loops, or just running the script again)
    everything typed would go to that logger instead of the shell, so the
    compose commands would silently not run."""
    try:
        if page.eval("__bcs.focusTerminal()"):
            page.key("c", "KeyC", 67, modifiers=2)   # modifiers=2 -> Ctrl
            time.sleep(0.6)
            log("sent Ctrl+C to the terminal")
    except CdpError as error:
        log(f"could not interrupt the terminal: {error}")


def forwarded_url_for(port: int, port_number: int) -> str | None:
    """Build the public URL of a forwarded port from the codespace name.

    The Ports view shows the same address, but the host is fully determined by
    the codespace and the port number (<codespace>-<port>.app.github.dev), so
    it can be built when the row is missing or its address cell is empty."""
    target = editor_target(port)
    host = urlparse((target or {}).get("url", "")).hostname or ""
    if not host.endswith(".github.dev"):
        return None
    name = host[: -len(".github.dev")]
    if not name or not re.fullmatch(r"[a-z0-9][a-z0-9-]*", name):
        return None
    return f"https://{name}-{port_number}.app.github.dev/"


def open_forwarded_port(page: CdpPage, port_number: int, port: int,
                        timeout: float = 300.0) -> str | None:
    log("opening the Ports view ...")
    try:
        click_text(page, "Ports", exact=True, timeout=5)
    except TimeoutError:
        log("Ports tab not visible; using the command palette.")
        page.call("Input.dispatchKeyEvent", type="keyDown", key="P", code="KeyP",
                  windowsVirtualKeyCode=80, modifiers=2 | 8)
        page.call("Input.dispatchKeyEvent", type="keyUp", key="P", code="KeyP", windowsVirtualKeyCode=80,
                  modifiers=2 | 8)
        time.sleep(0.8)
        page.type_text("Focus on Ports View")
        time.sleep(0.6)
        page.enter()
        time.sleep(1.5)

    # The row in the Ports view is only a hint: on a resumed codespace it can
    # show up late, or keep its grey dot while the port is already served. The
    # public URL is therefore also probed directly, which is what decides
    # whether the run moves on.
    fallback = forwarded_url_for(port, port_number)
    if fallback:
        log(f"the forwarded URL is {fallback}")

    log(f"waiting up to {int(round(timeout / 60))} min for port {port_number} "
        f"to become active (green dot); status check every "
        f"{int(PORT_STATUS_INTERVAL)}s ...")
    deadline = time.time() + timeout
    started = time.time()
    row = None
    url = ""
    last_status = 0.0
    last_probe = 0.0
    while time.time() < deadline:
        try:
            row = page.eval(f"__bcs.portRow({port_number})")
        except CdpError:
            row = None
        url = (row or {}).get("url") or ""
        active = bool(row and row.get("active") and url)

        now = time.time()
        if not active and fallback and now - last_probe >= PORT_PROBE_INTERVAL:
            last_probe = now
            status = forwarded_port_status(fallback)
            if status is not None and status != 404:
                log(f"port {port_number} answers HTTP {status} at {fallback}")
                active, url = True, fallback

        if active:
            log(f"port {port_number} is active after "
                f"{format_duration(time.time() - started)}: {url}")
            # The green dot is local. GitHub's proxy can still answer 404 for
            # a couple of minutes after a codespace resumes, so make sure the
            # URL is routed before the tab is opened.
            wait_for_forward_route(url, timeout=max(60.0, deadline - time.time()))
            try:
                create_target(port, url)
                log(f"opened {url} in a new tab")
            except Exception as error:      # noqa: BLE001 - report, not crash
                log(f"could not open {url} in a new tab: {error}")
            return url

        # The dot is read on every poll, so a port that turns green between two
        # status checks is used straight away instead of after the next one.
        if now - last_status >= PORT_STATUS_INTERVAL:
            last_status = now
            dismiss_alerts(page)
            left = max(0, int(round(deadline - now)))
            state = (row or {}).get("icon") or "not listed yet"
            log(f"port {port_number} still not active ({state}), "
                f"{left // 60}m {left % 60:02d}s left")
        time.sleep(PORT_POLL_INTERVAL)

    if url:
        log(f"port {port_number} never turned green ({row.get('icon')}); opening it anyway.")
        create_target(port, url)
        return url
    if fallback:
        log(f"port {port_number} never answered at {fallback}; opening it anyway.")
        create_target(port, fallback)
        return fallback
    log(f"port {port_number} never appeared in the Ports view.")
    return None


def wait_for_app(url: str, port: int, timeout: float = 600.0) -> bool:
    """The forwarded port turns green as soon as the container listens, but the
    app inside it (webtop) needs a while longer and answers 502 meanwhile.
    Reload the tab until it serves real content.

    GitHub's proxy also answers an empty 404 for a while after a codespace is
    resumed; Brave shows that as "HTTP ERROR 404" on a chrome-error page. Such
    a page is navigated again rather than reloaded, and the wait is long
    enough for the proxy to catch up.

    A tab that stays blank is refreshed the way a manual refresh would be:
    the proxy sometimes hands out a page that never paints until it is asked
    again. The reload is deliberately limited to a blank body, because
    navigating during the "Connecting to the forwarded port..." handshake
    restarts it; that page has text, so it is left alone."""
    log("waiting for the forwarded app to come up ...")
    host = urlparse(url).hostname or ""
    marker = host.split(".")[0]  # e.g. "name-6080"
    deadline = time.time() + timeout
    target = None
    while time.time() < deadline:
        target = next(
            (t for t in list_targets(port)
             if t.get("type") == "page" and marker in t.get("url", "")),
            None,
        )
        if target:
            break
        time.sleep(1.0)
    if target is None:
        log("the forwarded tab disappeared.")
        return False

    page = CdpPage(target["webSocketDebuggerUrl"])
    page.call("Runtime.enable")
    page.call("Page.enable")
    last = ""
    attempt = 0
    reloads = 0
    blank_since = 0.0
    last_navigate = time.time()
    while time.time() < deadline:
        attempt += 1
        try:
            state = page.eval(
                "({host: location.host, "
                " title: document.title || '', "
                " ready: document.readyState || '', "
                " text: (document.body ? document.body.innerText.slice(0, 400) : '')})"
            ) or {}
        except CdpError:
            state = {}
        text = (state.get("text") or "").strip()
        last = text
        same_host = marker in (state.get("host") or "")
        broken = ("HTTP ERROR" in text or "isn't working" in text or "isn\u2019t working" in text
                  or "Error forwarding port" in text
                  or "502" in text[:80] or "503" in text[:80])
        if same_host and text and not broken:
            log("the forwarded app is up.")
            return True

        now = time.time()
        ready = state.get("ready") or ""
        if broken:
            # Error page: a real navigation is needed, a reload keeps the error.
            blank_since = 0.0
            try:
                page.call("Page.navigate", url=url)
            except CdpError:
                pass
            last_navigate = now
        elif not text:
            # Nothing painted. A page that says it finished loading but has an
            # empty body is the stuck case a manual refresh fixes, so reload it
            # instead of waiting for the 60s navigate timer. Each reload gets a
            # longer grace period, so a slow port handshake is not restarted
            # endlessly; after three attempts the old 60s navigate takes over.
            if not blank_since:
                blank_since = now
            blank_for = now - blank_since
            if not same_host:
                # The tab is not even on the forwarded host (about:blank, a
                # crash, or an eval that keeps failing). Reloading it would
                # reload the wrong page, so point it at the URL again.
                if blank_for >= APP_BLANK_RELOAD_WAITS[0]:
                    try:
                        page.call("Page.navigate", url=url)
                        log(f"the forwarded tab is blank on the wrong page; "
                            f"navigated to it again")
                    except CdpError as error:
                        log(f"could not navigate the blank tab: {error}")
                    blank_since = now
                    last_navigate = now
            elif ready == "complete":
                if reloads < len(APP_BLANK_RELOAD_WAITS):
                    if blank_for >= APP_BLANK_RELOAD_WAITS[reloads]:
                        try:
                            page.call("Page.reload", ignoreCache=True)
                            log(f"the forwarded tab was blank for {blank_for:.0f}s; "
                                f"reloaded it (like a manual refresh)")
                        except CdpError as error:
                            log(f"could not reload the blank tab: {error}")
                        reloads += 1
                        blank_since = now
                        last_navigate = now
                elif blank_for >= 60:
                    try:
                        page.call("Page.navigate", url=url)
                        log(f"the forwarded tab was still blank after "
                            f"{reloads} reloads; navigated to it again")
                    except CdpError as error:
                        log(f"could not navigate the blank tab: {error}")
                    blank_since = now
                    last_navigate = now
            elif blank_for >= APP_BLANK_NAVIGATE_AFTER and now - last_navigate > 60:
                # Still loading: reloading would interrupt it, so only a fresh
                # navigation is used, and rarely.
                try:
                    page.call("Page.navigate", url=url)
                except CdpError:
                    pass
                blank_since = now
                last_navigate = now
        else:
            # Real content on the wrong host (interstitial) or a slow host swap:
            # keep the old 60s navigate as a last resort.
            blank_since = 0.0
            if now - last_navigate > 60:
                try:
                    page.call("Page.navigate", url=url)
                except CdpError:
                    pass
                last_navigate = now
        if attempt == 1 or attempt % 10 == 0:
            if text:
                first = text.splitlines()[0][:70]
            else:
                title = (state.get("title") or "").strip()[:30]
                first = f"no content yet ({ready or 'loading'}" + (
                    f", title {title!r})" if title else ")")
            log(f"not up yet: {first!r}")
        time.sleep(3.0)
    log(f"the forwarded app did not come up in time (last: {last[:80]!r}).")
    return False


# --------------------------------------------------------------------------- #
# webtop: open a terminal on the forwarded Linux desktop and run the commands
# --------------------------------------------------------------------------- #
#
# The forwarded port is a noVNC client for the XFCE desktop that runs inside
# the container. It has no usable DOM: mouse and key events are forwarded to
# the remote X server, so the desktop is driven the way a user would drive it -
# open a terminal with Ctrl+Alt+T and type into it.

def webtop_target(port: int, url: str) -> dict | None:
    marker = (urlparse(url).hostname or "").split(".")[0]
    return next(
        (t for t in list_targets(port)
         if t.get("type") == "page" and marker and marker in t.get("url", "")),
        None,
    )


WEBTOP_STATE_JS = r"""(() => {
  var v = document.querySelector('video');
  var c = window.stream_client || {};
  var body = document.body ? document.body.innerText : '';
  return {
    app: !!document.getElementById('videoCanvas'),
    conn: String(c.connection || ''),
    vw: v ? v.videoWidth : 0,
    rs: v ? v.readyState : 0,
    paused: v ? v.paused : true,
    t: v ? v.currentTime : 0,
    text: body.replace(/\s+/g, ' ').slice(0, 200)
  };
})()"""


def wait_for_webtop(page: CdpPage, timeout: float = 300.0) -> bool:
    """Wait until the remote desktop is on screen and the video is running.

    The forwarded URL answers long before the container has finished booting:
    first a GitHub interstitial, then the Selkies shell with a blank video.
    Keys sent during that window are dropped, which is why the terminal is
    opened only after the video element is really playing frames.
    """
    log("waiting for the webtop desktop to stream ...")
    deadline = time.time() + timeout
    last_reload = time.time()
    first = None
    while time.time() < deadline:
        try:
            state = page.eval(WEBTOP_STATE_JS) or {}
        except CdpError:
            state = {}
        text = state.get("text") or ""
        playing = (state.get("conn") == "ok" and state.get("vw")
                   and state.get("rs", 0) >= 2 and not state.get("paused")
                   and state.get("t", 0) > 0)
        if state.get("conn") == "ok" and state.get("paused"):
            # Autoplay can be held back until the page has seen interaction.
            page.eval("(() => { var v = document.querySelector('video');"
                      " if (v && v.paused) { v.muted = true; var p = v.play();"
                      " if (p && p.catch) p.catch(function () {}); } return true; })()")
        if playing:
            if first is None:
                first = time.time()
            elif time.time() - first >= 1.5:
                log("the webtop desktop is up.")
                return True
        else:
            first = None
            stale = time.time() - last_reload
            if "Error forwarding port" in text or stale > 25:
                log("the desktop is not streaming yet; reloading the tab ...")
                try:
                    page.call("Page.reload", ignoreCache=False)
                except CdpError:
                    pass
                last_reload = time.time()
                time.sleep(4.0)
                continue
        time.sleep(1.0)
    log("the webtop desktop did not start streaming in time.")
    return False


def webtop_frame(page: CdpPage) -> str:
    """Small JPEG fingerprint of what is on screen, used to detect reactions."""
    try:
        return page.call("Page.captureScreenshot", format="jpeg", quality=40).get("data") or ""
    except CdpError:
        return ""


def open_webtop_terminal(page: CdpPage) -> bool:
    """Open a terminal window and verify that something actually appeared."""
    before = webtop_frame(page)
    for _attempt in range(3):
        vnc_ctrl_alt_t(page)
        time.sleep(3.0)
        after = webtop_frame(page)
        if after and after != before:
            return True
        log("no terminal window yet; repeating Ctrl+Alt+T ...")
    return False


def focus_webtop(page: CdpPage) -> None:
    """Activate the tab and give the keyboard to the VNC overlay input.

    A background tab is throttled and its hidden input never receives the
    synthetic keys, so typing would silently disappear."""
    page.call("Page.bringToFront")
    deadline = time.time() + 10
    while time.time() < deadline:
        if page.eval("document.visibilityState") == "visible":
            break
        time.sleep(0.25)
    page.eval(
        "(() => { var el = document.getElementById('overlayInput');"
        " if (el) { el.value = ''; el.focus(); }"
        " return document.activeElement ? document.activeElement.id : null; })()"
    )
    time.sleep(0.3)


def vnc_type(page: CdpPage, text: str, delay: float = 0.03) -> None:
    """Type one character at a time.

    noVNC turns the event's text into an X keysym, so shifted characters
    ("/", ":", "_", uppercase letters) need no explicit modifier."""
    for char in text:
        vk = ord(char.upper()) if char.isalpha() else 0
        page.call("Input.dispatchKeyEvent", type="keyDown", key=char, code="",
                  windowsVirtualKeyCode=vk, text=char, unmodifiedText=char)
        page.call("Input.dispatchKeyEvent", type="keyUp", key=char, code="",
                  windowsVirtualKeyCode=vk)
        time.sleep(delay)


def vnc_enter(page: CdpPage) -> None:
    page.call("Input.dispatchKeyEvent", type="keyDown", key="Enter", code="Enter",
              windowsVirtualKeyCode=13, text="\r")
    page.call("Input.dispatchKeyEvent", type="keyUp", key="Enter", code="Enter",
              windowsVirtualKeyCode=13)


def vnc_ctrl_alt_t(page: CdpPage) -> None:
    """Ctrl+Alt+T is the XFCE shortcut for a new terminal window.

    The window manager gives the new window the keyboard, so no click follows:
    clicking is worse here, because the window geometry depends on the session
    (a fresh desktop puts it top left, later ones cascade) and a click that
    misses it moves the focus to the desktop."""
    page.call("Input.dispatchKeyEvent", type="keyDown", key="Control", code="ControlLeft",
              windowsVirtualKeyCode=17, modifiers=2)
    page.call("Input.dispatchKeyEvent", type="keyDown", key="Alt", code="AltLeft",
              windowsVirtualKeyCode=18, modifiers=1 | 2)
    page.call("Input.dispatchKeyEvent", type="keyDown", key="t", code="KeyT",
              windowsVirtualKeyCode=84, modifiers=1 | 2, text="t")
    page.call("Input.dispatchKeyEvent", type="keyUp", key="t", code="KeyT",
              windowsVirtualKeyCode=84, modifiers=1 | 2)
    page.call("Input.dispatchKeyEvent", type="keyUp", key="Alt", code="AltLeft",
              windowsVirtualKeyCode=18, modifiers=2)
    page.call("Input.dispatchKeyEvent", type="keyUp", key="Control", code="ControlLeft",
              windowsVirtualKeyCode=17)


def webtop_run(page: CdpPage, lines: list[str], pause: float = 0.4) -> bool:
    """Type the lines; False as soon as one of them visibly did nothing."""
    for line in lines:
        before = webtop_frame(page)
        log(f"webtop $ {line}")
        vnc_type(page, line)
        time.sleep(0.2)
        vnc_enter(page)
        time.sleep(pause)
        after = webtop_frame(page)
        if after and after == before:
            log(f"the terminal did not react to {line!r}")
            return False
    return True


def webtop_clone_and_deploy(port: int, url: str, clone_url: str, deploy_cmd: str,
                            debug: bool = False) -> bool:
    """Clone the repository inside the webtop container and start the deploy.

    This runs on the Linux desktop that the forwarded port serves, not in the
    codespace terminal: the container has its own filesystem and its own
    docker/network view."""
    folder = clone_url.rstrip("/").rsplit("/", 1)[-1]
    if folder.endswith(".git"):
        folder = folder[:-4]

    target = webtop_target(port, url)
    if target is None:
        log("the webtop tab disappeared.")
        return False

    activate_target(port, target["id"])
    time.sleep(1.0)
    page = CdpPage(target["webSocketDebuggerUrl"])
    page.call("Runtime.enable")
    page.call("Page.enable")

    # The GUI has to be up before a key can reach it; wait_for_app only knows
    # that the proxy stopped failing, which happens much earlier.
    if not wait_for_webtop(page):
        return False

    for attempt in (1, 2):
        focus_webtop(page)
        log("opening a terminal on the webtop desktop (Ctrl+Alt+T) ...")
        if not open_webtop_terminal(page):
            log("the desktop did not react to Ctrl+Alt+T; waiting again ...")
            if attempt == 1 and wait_for_webtop(page, timeout=120):
                continue
            log("no terminal window could be opened on the desktop.")
            return False
        if debug and attempt == 1:
            page.shot("05-webtop-terminal")

        ok = webtop_run(page, [f"git clone {clone_url}"], pause=3.0)
        if ok:
            time.sleep(2.0)            # let the clone finish before typing on
            if debug and attempt == 1:
                page.shot("05-webtop-clone")
            ok = webtop_run(page, [f"cd {folder}"], pause=0.6)
        if ok and deploy_cmd:
            ok = webtop_run(page, [deploy_cmd], pause=2.0)
            if ok:
                time.sleep(10.0)       # miner banner + first log lines
        if ok:
            page.shot("05-webtop-deploy")
            return True
        log("the terminal did not take the commands; retrying once ...")
        time.sleep(2.0)
    return False


# --------------------------------------------------------------------------- #
# Profile selection
# --------------------------------------------------------------------------- #

def numbered_profiles(profiles: list[bp.Profile]) -> dict[int, bp.Profile]:
    """Map the numbered daily profiles: name "1" -> 1, "2" -> 2, ..."""
    return {int(p.name.strip()): p for p in profiles if p.name.strip().isdigit()}


def resolve_profile_number(profiles: list[bp.Profile], number: int) -> bp.Profile | None:
    """Map a profile number to a profile.

    The daily profiles are literally named "1", "2", ...; when such names
    exist they are authoritative, so a count of 7 means the profile named "7"
    and never silently the seventh entry of Brave's profile list. Only when no
    numbered profile exists does the number mean the 1-based position."""
    numbered = numbered_profiles(profiles)
    if numbered:
        return numbered.get(number)
    index = number - 1
    if 0 <= index < len(profiles):
        return profiles[index]
    return None


def unique_profiles(profiles: list[bp.Profile]) -> list[bp.Profile]:
    seen: set[str] = set()
    result: list[bp.Profile] = []
    for profile in profiles:
        if profile.directory in seen:
            continue
        seen.add(profile.directory)
        result.append(profile)
    return result


def choose_profiles(spec: str, profiles: list[bp.Profile]) -> list[bp.Profile]:
    """Expand --profiles into the list of profiles to run, in order.

    Accepted forms:
        "3"        the first three profiles (names "1", "2", "3")
        "1-4"      profiles 1 through 4
        "1,2,4"    an explicit list; each item is a name, folder or index
        "all"      every profile Brave knows about
    """
    spec = spec.strip()
    if not spec:
        return []
    if spec.lower() == "all":
        return unique_profiles(list(profiles))

    range_match = re.fullmatch(r"(\d+)\s*-\s*(\d+)", spec)
    if range_match:
        start, end = sorted((int(range_match.group(1)), int(range_match.group(2))))
        numbers = range(start, end + 1)
    elif re.fullmatch(r"\d+", spec):
        numbers = range(1, int(spec) + 1)
    else:
        numbers = None

    if numbers is not None:
        chosen: list[bp.Profile] = []
        for number in numbers:
            profile = resolve_profile_number(profiles, number)
            if profile is None:
                available = sorted(numbered_profiles(profiles))
                have = ", ".join(str(n) for n in available) or "none"
                raise ValueError(
                    f"profile {number} does not exist "
                    f"(numbered profiles: {have})"
                )
            chosen.append(profile)
        return unique_profiles(chosen)

    chosen = []
    for token in spec.split(","):
        token = token.strip()
        if not token:
            continue
        if token.isdigit():
            profile = resolve_profile_number(profiles, int(token))
        else:
            profile = bp.resolve_profile(profiles, token)
        if profile is None:
            raise ValueError(f"no Brave profile matches {token!r}")
        chosen.append(profile)
    return unique_profiles(chosen)


def daily_profile_count(profiles: list[bp.Profile]) -> int:
    """How many numbered daily profiles Brave has ("1", "2", ...).

    The daily profiles are the ones whose display name is a bare number, so
    adding a profile named "7" raises the default count to 7 without touching
    this file. Falls back to every profile when no numbered one exists."""
    numbered = [p for p in profiles if p.name.strip().isdigit()]
    return len(numbered) or len(profiles)


# --------------------------------------------------------------------------- #
# Codespaces quota per profile
# --------------------------------------------------------------------------- #
#
# A personal GitHub account gets 120 core-hours and 15 GB-month of storage per
# billing cycle. When that is used up (or a spending budget is reached), GitHub
# disables "Start" on the codespace and shows "You are out of monthly free usage
# or have exceeded your budget for Codespaces." - the account then cannot start
# a codespace again until the next monthly reset. Retrying is useless and the
# editor wait would burn 7+ minutes per attempt, so the quota is checked before
# the run and whenever the dashboard is opened.

def next_quota_reset(today: date | None = None) -> str:
    """The first day of the next month, when GitHub refills the free quota.

    The date is GitHub's billing date (UTC, from the internet clock), so a
    device clock that is a day off cannot skip an account for a whole month."""
    today = today or internet_today()
    year, month = (today.year + 1, 1) if today.month == 12 else (today.year, today.month + 1)
    return date(year, month, 1).isoformat()


def quota_blocked_reason(text: str) -> str:
    """Return the quota banner line found in the page text, or ''."""
    lowered = text.lower()
    for marker in QUOTA_MARKERS:
        position = lowered.find(marker)
        if position < 0:
            continue
        start = text.rfind("\n", 0, position) + 1
        end = text.find("\n", position)
        line = text[start:] if end < 0 else text[start:end]
        return " ".join(line.split())[:200]
    return ""


def quota_blocked_until(profile: bp.Profile) -> str:
    """The reset date while this profile is blocked, or '' when it may run."""
    entry = QUOTA_STATE.get(profile.directory) or {}
    if not entry.get("blocked"):
        return ""
    until = str(entry.get("until") or "")
    if until and internet_today().isoformat() >= until:
        return ""     # the monthly reset has passed; give this account a try
    return until or "the next billing reset"


def page_text(page: CdpPage, limit: int = 12000) -> str:
    try:
        return (page.eval(
            f"document.body ? document.body.innerText.slice(0, {int(limit)}) : ''"
        ) or "").strip()
    except CdpError:
        return ""


class QuotaBlocked(RuntimeError):
    """GitHub refuses to start a codespace for this account (quota/budget)."""


def state_from_csv() -> dict:
    """Rebuild the quota state from the portable CSV.

    The CSV is the file the script can be moved with, so it is also read when
    codespaces-quota.json is missing (for example after copying only the CSV to
    another VPS). Blocked rows keep their skip-until date."""
    try:
        with QUOTA_CSV.open("r", newline="", encoding="utf-8") as handle:
            rows = list(csv.DictReader(handle))
    except (OSError, csv.Error):
        return {}
    state: dict[str, dict] = {}
    for row in rows:
        directory = (row.get("brave_profile") or "").strip()
        if not directory:
            continue
        quota = (row.get("codespace_quota") or "").strip().lower() or "unknown"
        until = (row.get("skip_until") or "").strip()
        blocked = quota == "blocked" and bool(until)
        state[directory] = {
            "github_account": (row.get("github_account") or "").strip(),
            "checked": (row.get("checked_at") or "").strip(),
            "quota": quota,
            "blocked": blocked,
            "until": until if blocked else "",
            "note": (row.get("note") or "").strip(),
        }
    return state


def load_quota_state() -> dict:
    """Quota status per profile, from the JSON and the portable CSV.

    The JSON is authoritative, but the CSV is read too: it is the file that is
    copied to another machine, and it may be the only one that exists there."""
    state = state_from_csv()
    try:
        data = json.loads(QUOTA_STATE_FILE.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        data = None
    if isinstance(data, dict):
        state.update(data)      # a profile present in the JSON wins
    return state


def save_quota_state() -> None:
    try:
        temporary = QUOTA_STATE_FILE.with_suffix(".json.tmp")
        temporary.write_text(json.dumps(QUOTA_STATE, indent=2, ensure_ascii=False),
                             encoding="utf-8")
        temporary.replace(QUOTA_STATE_FILE)
    except OSError as error:
        log(f"could not save {QUOTA_STATE_FILE.name}: {error}")


def write_quota_csv(quiet: bool = False) -> None:
    """Write one portable row per profile: account, quota, skip-until, note."""
    if not QUOTA_PROFILES:
        return
    today = internet_today().isoformat()
    rows = []
    for profile in QUOTA_PROFILES:
        entry = QUOTA_STATE.get(profile.directory) or {}
        blocked = bool(entry.get("blocked"))
        if blocked and entry.get("until") and today >= str(entry["until"]):
            blocked = False
        quota = "blocked" if blocked else (entry.get("quota") or "unknown")
        if not blocked and quota == "blocked":
            quota = "unknown"      # the monthly reset passed; not checked yet
        rows.append([
            profile.name,
            profile.directory,
            entry.get("github_account") or "",
            quota,
            entry.get("checked") or "",
            entry.get("until") if blocked else "",
            entry.get("note") or "",
        ])
    try:
        temporary = QUOTA_CSV.with_suffix(".csv.tmp")
        with temporary.open("w", newline="", encoding="utf-8") as handle:
            writer = csv.writer(handle)
            writer.writerow(["profile", "brave_profile", "github_account",
                             "codespace_quota", "checked_at", "skip_until", "note"])
            writer.writerows(rows)
        temporary.replace(QUOTA_CSV)
        if not quiet:
            log(f"quota status for {len(rows)} profile(s) written to {QUOTA_CSV}")
    except OSError as error:
        log(f"could not write {QUOTA_CSV.name}: {error}")


def mark_quota_blocked(profile: bp.Profile, reason: str, account: str = "") -> None:
    """Record that this account is out of quota and skip it until the reset."""
    entry = QUOTA_STATE.setdefault(profile.directory, {})
    if account and not entry.get("github_account"):
        entry["github_account"] = account
    now = internet_stamp()
    entry.update({
        "blocked": True,
        "quota": "blocked",
        "since": entry.get("since") or now,
        "until": next_quota_reset(),
        "checked": now,
        "note": reason[:300],
    })
    save_quota_state()
    write_quota_csv()
    log(f"quota-blocked until {entry['until']}: profile {profile.name!r} "
        f"({entry.get('github_account') or 'unknown account'}) will be skipped.")


def dashboard_account(page: CdpPage, text: str | None = None) -> str:
    """The GitHub login signed in to this profile, from the dashboard page."""
    account = (page.eval(
        "(() => { var m = document.querySelector('meta[name=\"octolytics-actor-login\"]');"
        " return m ? m.content : ''; })()"
    ) or "").strip()
    if account:
        return account
    text = text if text is not None else page_text(page)
    match = re.search(r"Owned by ([A-Za-z0-9-]+)", text)
    return match.group(1) if match else ""


def check_dashboard_quota(page: CdpPage, profile: bp.Profile) -> None:
    """Classify one profile from its already-open dashboard.

    Called right after open_dashboard(), so no extra navigation is needed. A
    quota banner marks the account as blocked until the next monthly reset and
    raises QuotaBlocked; otherwise the account and an "ok" status are stored in
    the CSV/JSON so later passes can skip without visiting the profile again."""
    text = page_text(page)
    account = dashboard_account(page, text)
    reason = quota_blocked_reason(text)
    if reason:
        mark_quota_blocked(profile, reason, account)
        raise QuotaBlocked(reason)

    entry = QUOTA_STATE.setdefault(profile.directory, {})
    entry.update({
        "github_account": account or entry.get("github_account") or "",
        "checked": internet_stamp(),
        "until": "",
        "blocked": False,
    })
    if not account and "sign in to github" in text.lower():
        entry["quota"] = "unknown"
        entry["note"] = "not signed in to GitHub"
        log(f"profile {profile.name!r}: no GitHub login in this profile.")
    else:
        entry["quota"] = "ok"
        entry["note"] = ""
        log(f"profile {profile.name!r} ({account or 'unknown account'}): "
            f"Codespaces quota available.")
    save_quota_state()
    write_quota_csv(quiet=True)


def check_profile_quota(args: argparse.Namespace, profile: bp.Profile,
                        exe: Path) -> dict:
    """Open the dashboard in one profile and read its quota banner."""
    ensure_brave(args.cdp_port, profile.directory, exe,
                 allow_restart=not args.no_restart)
    page, _target = open_dashboard(args.cdp_port, args.url, args.keep_tabs)
    try:
        check_dashboard_quota(page, profile)
    except QuotaBlocked:
        pass          # check_dashboard_quota already marked the profile
    return QUOTA_STATE.get(profile.directory) or {}


def scan_quotas(args: argparse.Namespace, profiles: list[bp.Profile],
                exe: Path) -> None:
    """Enter every profile, read its quota and refresh the CSV (--quota-scan-only)."""
    global LOG_PREFIX
    log(f"checking the Codespaces quota of {len(profiles)} profile(s) ...")
    for position, profile in enumerate(profiles, 1):
        begin_profile(profile, position, len(profiles))
        try:
            entry = check_profile_quota(args, profile, exe)
        except (CdpError, TimeoutError, RuntimeError, OSError) as error:
            entry = {
                "github_account": "",
                "checked": internet_stamp(),
                "quota": "unknown",
                "blocked": False,
                "until": "",
                "note": f"check failed: {error}"[:300],
            }
            log(f"could not check the quota of profile {profile.name!r}: {error}")
        QUOTA_STATE[profile.directory] = entry
        save_quota_state()
        write_quota_csv(quiet=True)
    LOG_PREFIX = ""
    write_quota_csv()
    blocked = sum(1 for profile in profiles if quota_blocked_until(profile))
    if blocked:
        log(f"{blocked}/{len(profiles)} profile(s) are quota-blocked and will be "
            f"skipped until the 1st of next month.")
    else:
        log("every checked profile still has Codespaces quota.")


def daily_profiles(profiles: list[bp.Profile]) -> list[bp.Profile]:
    """Every numbered daily profile, in number order (fallback: all profiles)."""
    numbered = numbered_profiles(profiles)
    if numbered:
        return [numbered[number] for number in sorted(numbered)]
    return unique_profiles(list(profiles))


def ask_profile_spec(profiles: list[bp.Profile]) -> str | None:
    """Ask how many profiles to run, with Enter meaning 'all daily profiles'.

    Accepts everything choose_profiles() understands: a count ("6"), a range
    ("1-4"), a list ("2,5") or "all". Returns the answer, or None when the
    question could not be asked (no console)."""
    default = daily_profile_count(profiles)
    if default <= 0:
        return None
    default_spec = str(default)

    print()
    print("Brave profiles:")
    for index, profile in enumerate(profiles, 1):
        print(f"  {index}. {profile.name!r} -> {profile.directory}")
    print()
    print(f"How many profiles should run?  Type a count ({default_spec}), a range "
          f"(1-4), a list (2,5) or 'all'.")
    while True:
        try:
            answer = input(f"Profile count [Enter = {default_spec}]: ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            return default_spec
        if not answer:
            return default_spec
        try:
            chosen = choose_profiles(answer, profiles)
        except ValueError as error:
            print(f"  {error}; try again.")
            continue
        if not chosen:
            print("  no profiles selected; try again.")
            continue
        return answer


def ask_loop_count(default: int = 1) -> int:
    """Ask how many times the whole pipeline should run.

    Enter keeps the old behaviour (one pass). A plain positive integer is the
    number of passes; 0 means endless, so the program keeps repeating until it
    is stopped with Ctrl+C."""
    while True:
        try:
            answer = input(f"Loop count [Enter = {default}, 0 = endless]: ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            return default
        if not answer:
            return default
        try:
            count = int(answer)
        except ValueError:
            print("  enter a whole number, e.g. 3 (0 = endless).")
            continue
        if count < 0:
            print("  the loop count must be 0 (endless) or a positive number.")
            continue
        if count == 0:
            print("  endless mode: only Ctrl+C stops the program.")
        return count


# --------------------------------------------------------------------------- #
# One full run per profile
# --------------------------------------------------------------------------- #

def diagnose_page(page: CdpPage | None, name: str = "99-failed") -> None:
    """Log where the browser is and save a screenshot of the failure.

    Without this a FAILED profile left nothing but a one-line reason on the
    console, which is gone as soon as the window is closed."""
    if page is None:
        return
    try:
        log(f"page: {str(page.eval('location.href') or '')[:160]}")
    except (CdpError, OSError, RuntimeError):
        pass
    try:
        page.shot(name)
    except (CdpError, OSError, RuntimeError):
        pass


def run_one_profile(args: argparse.Namespace, profile: bp.Profile,
                    exe: Path) -> tuple[int, float | None]:
    """Run dashboard -> codespace -> docker -> port -> webtop for one profile.

    Returns (exit code, time the codespace was entered). The timestamp is used
    later to stop that codespace one hour after the deploy. --stop-after
    truncates every profile at that step. A failure is logged together with the
    step it happened in and a screenshot of the page, and the batch moves on."""
    entered_at: float | None = None
    page: CdpPage | None = None
    stage = "launching Brave"
    try:
        ensure_brave(args.cdp_port, profile.directory, exe,
                     allow_restart=not args.no_restart)

        stage = "opening the dashboard"
        page, dashboard_target = open_dashboard(args.cdp_port, args.url, args.keep_tabs)
        if args.debug:
            page.shot("01-dashboard")
        if args.stop_after == "dashboard":
            log("stopping after the dashboard step.")
            return 0, entered_at

        # The profile is entered first, then its quota is read from the
        # dashboard that is already open. No quota left: record it in the CSV
        # and skip this profile (the others keep running); quota available:
        # continue with the normal pipeline.
        stage = "checking the Codespaces quota"
        check_dashboard_quota(page, profile)

        stage = "opening the codespace"
        mode = open_codespace(page, args.repo, args.card, args.cdp_port)
        entered_at = _clock()          # the one-hour timer starts here
        if args.debug:
            page.shot("02-codespace")
        if args.stop_after == "codespace":
            log(f"stopping after the codespace step ({mode}).")
            return 0, entered_at

        stage = "finding the editor tab"
        editor = wait_for_editor(args.cdp_port)
        log(f"editor: {editor['url'][:100]}")
        page = None
        for attempt in range(1, 4):
            try:
                activate_target(args.cdp_port, editor["id"])
                page = CdpPage(editor["webSocketDebuggerUrl"])
                page.call("Runtime.enable")
                page.call("Page.enable")
                inject(page)
                restart_if_stopped(page)
                stage = "waiting for the terminal"
                wait_for_terminal(page)
                stage = "typing in the terminal"
                break
            except CdpError as error:
                # The tab navigated away or was closed while connecting; look
                # for the editor tab again instead of failing the profile.
                log(f"the editor tab closed ({error}); looking for it again ...")
                page = None
                stage = "finding the editor tab again"
                time.sleep(2)
                editor = wait_for_editor(args.cdp_port, timeout=120)
                log(f"editor: {editor['url'][:100]}")
        if page is None:
            raise RuntimeError("the codespace editor kept closing")
        interrupt_terminal(page)
        if args.debug:
            page.shot("03-terminal")

        # The compose file is written on every run, so a codespace whose first
        # run was interrupted still gets the file before "docker compose down"
        # reads it. The write is verified through the editor: a paste that is
        # damaged on the way to a freshly resumed terminal otherwise leaves an
        # empty file behind and docker only says "empty compose file".
        if not ensure_compose_file(page):
            diagnose_page(page, "90-compose-failed")
            return 1, entered_at
        run_commands(page, DOCKER_COMMANDS)
        if args.stop_after == "terminal":
            log("stopping after the terminal step.")
            return 0, entered_at

        # A brand-new template has to download the webtop image (~900 MB)
        # before the container exists, so its forwarded port can take many
        # minutes to appear. A resumed codespace is quicker, but GitHub's port
        # proxy still needs a minute or two after the dot turns green.
        if mode == "template":
            log("first run: docker is downloading the webtop image (~900 MB); "
                "waiting for the container to come up ...")
            port_timeout = 900.0
        else:
            port_timeout = 600.0
        time.sleep(3)
        stage = f"waiting for forwarded port {args.port}"
        url = open_forwarded_port(page, args.port, args.cdp_port, timeout=port_timeout)
        if args.debug:
            page.shot("04-ports")
        if not url:
            log("done, but the forwarded port was not found.")
            return 1, entered_at
        stage = "waiting for the webtop to answer"
        ready = wait_for_app(url, args.cdp_port, timeout=port_timeout)
        if not ready:
            log("the forwarded app did not answer.")
            return 1, entered_at
        if args.stop_after == "port":
            log("stopping after the port step.")
            return 0, entered_at

        stage = "cloning and deploying inside the webtop"
        if args.clone:
            if not webtop_clone_and_deploy(args.cdp_port, url, args.clone, args.deploy,
                                           debug=args.debug):
                log("the webtop terminal step failed.")
                return 1, entered_at
            log(f"cloned {args.clone} inside the webtop")
            if args.deploy:
                log(f"started: {args.deploy}")

        log(f"done - {url}")
        return 0, entered_at
    except QuotaBlocked as error:
        # check_dashboard_quota already stored this in the CSV/JSON and logged
        # the reset date; there is nothing to stop, because this profile never
        # started a codespace.
        log(f"this account is quota-blocked: {error}")
        diagnose_page(page)
        return 1, None
    except (CdpError, TimeoutError, RuntimeError, OSError) as error:
        log(f"failed while {stage}: {error}")
        diagnose_page(page)
        return 1, entered_at


# --------------------------------------------------------------------------- #
# Entry point
# --------------------------------------------------------------------------- #

def begin_profile(profile: bp.Profile, position: int, total: int,
                  loop_index: int | None = None, loop_total: int = 1) -> None:
    """Set the log/screenshot prefixes for one profile in a batch.

    loop_total 0 means the endless mode, shown as "loop 7/endless"."""
    global LOG_PREFIX, SHOT_SUBDIR
    shot = "profile-" + re.sub(
        r"[^A-Za-z0-9._-]+", "-", profile.name).strip("-")
    in_loop = loop_index is not None and (loop_total == 0 or loop_total > 1)
    if in_loop:
        # Keep every loop's screenshots instead of overwriting the last run.
        shot = f"loop-{loop_index}/{shot}"
    if total > 1 or in_loop:
        prefix = ""
        if in_loop:
            label = "endless" if loop_total == 0 else str(loop_total)
            prefix += f"[loop {loop_index}/{label}] "
        if total > 1:
            prefix += f"[{position}/{total}] "
        LOG_PREFIX = prefix
        SHOT_SUBDIR = shot
        log(f"profile {profile.name!r} -> {profile.directory} "
            f"(screenshots: shots/{SHOT_SUBDIR}/)")
    else:
        LOG_PREFIX = ""
        SHOT_SUBDIR = None
        log(f"profile {profile.name!r} -> {profile.directory}")


def main(argv: list[str] | None = None) -> int:
    global LOG_PREFIX, SHOT_SUBDIR, QUOTA_STATE, QUOTA_PROFILES

    parser = argparse.ArgumentParser(
        description="Brave + GitHub Codespaces + webtop automation.",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("--profile", default=None,
                        help="run only this Brave profile (name, folder or 1-based index)")
    parser.add_argument("--profiles", default=None,
                        help="run several profiles: 'N' = profiles 1-N, '1-4' = range, "
                             "'1,3' = list, 'all' = every profile "
                             "(without --profile/--profiles the script asks for a count)")
    parser.add_argument("--loops", type=int, default=None,
                        help="run the whole pipeline this many times in a row; "
                             "0 = endless (without it the script asks; Enter = 1)")
    parser.add_argument("--url", default=DEFAULT_URL, help="dashboard URL")
    parser.add_argument("--repo", default=DEFAULT_REPO, help="repository of the codespace to open")
    parser.add_argument("--card", default=DEFAULT_CARD, help="template card to use when none exists")
    parser.add_argument("--port", type=int, default=6080, help="forwarded port to open")
    parser.add_argument("--cdp-port", type=int, default=9222, help="DevTools port")
    parser.add_argument("--keep-tabs", action="store_true", help="do not close the other tabs")
    parser.add_argument("--no-restart", action="store_true", help="never restart a running Brave")
    parser.add_argument("--keep-brave", action="store_true",
                        help="leave Brave open when the run finishes")
    parser.add_argument("--debug", action="store_true", help="save a screenshot after every step")
    parser.add_argument("--clone", default=DEFAULT_CLONE,
                        help="repository to clone inside the webtop (empty to skip)")
    parser.add_argument("--deploy", default=None,
                        help=f"command to run inside the cloned repo (empty to skip; "
                             f"default: {DEFAULT_DEPLOY!r})")
    parser.add_argument("--worker", default=DEFAULT_WORKER,
                        help=f"fixed Kryptex worker name used in the default deploy "
                             f"command (default: {DEFAULT_WORKER!r})")
    parser.add_argument("--stop-after", choices=["dashboard", "codespace", "terminal", "port", "deploy"],
                        help="stop early (useful while tuning)")
    parser.add_argument("--retries", type=int, default=1,
                        help="retry a failed profile this many times before it is "
                             "reported as FAILED")
    parser.add_argument("--retry-delay", type=float, default=20.0,
                        help="seconds to wait before a retry starts")
    parser.add_argument("--stop-delay", type=float, default=60.0,
                        help="minutes after entering a codespace before the round "
                             "checks it: stopped early -> deploy again, still "
                             "running -> stop (the timer only matters on the last "
                             "pass; the next pass re-enters every profile anyway)")
    parser.add_argument("--no-stop", action="store_true",
                        help="leave the codespaces running (skip the one-hour check)")
    parser.add_argument("--max-cycles", type=int, default=0,
                        help="stop the recycling check round after N checks "
                             "(0 = endless, until the monthly quota is used up)")
    parser.add_argument("--refresh", action="store_true",
                        help="only deploy again the codespaces GitHub stopped early; "
                             "running ones are left alone (nothing is stopped)")
    parser.add_argument("--stop-only", action="store_true",
                        help="skip the deploy pipeline and stop the selected codespaces now")
    parser.add_argument("--quota-scan-only", action="store_true",
                        help="check the Codespaces quota of every profile, write "
                             "codespaces-quota.csv and exit")
    args = parser.parse_args(argv)
    if args.deploy is None:
        # --worker only shapes the default command; an explicit --deploy wins.
        args.deploy = DEPLOY_TEMPLATE.format(worker=args.worker)
    if not re.fullmatch(r"[A-Za-z0-9._-]+", args.worker or ""):
        parser.error("--worker must be letters, digits, dot, dash or underscore")
    if args.stop_delay < 0:
        parser.error("--stop-delay cannot be negative")
    if args.max_cycles < 0:
        parser.error("--max-cycles cannot be negative (0 = endless)")
    if args.refresh and args.no_stop:
        parser.error("--refresh and --no-stop contradict each other: one restarts "
                     "the expired codespaces, the other ignores them")
    if args.refresh and args.stop_only:
        parser.error("--refresh needs the deploy pipeline; it cannot be combined "
                     "with --stop-only")
    if args.retries < 0:
        parser.error("--retries cannot be negative")
    if args.retry_delay < 0:
        parser.error("--retry-delay cannot be negative")

    # The device clock is not trusted: get the real time first, then name the
    # log file and evaluate the quota dates with it.
    sync_internet_time()
    start_log()
    if LOG_FILE is not None:
        log(f"log file: {LOG_FILE}")
    log(f"clock: {internet_stamp()}"
        + ("" if _internet_epoch is not None
           else " (device clock, internet time unavailable)"))

    bp.enable_dpi_awareness()

    exe = bp.find_brave_exe()
    if exe is None:
        log("brave.exe not found.")
        return 2

    all_profiles = bp.load_profiles()
    if args.quota_scan_only:
        # Standalone status snapshot for another machine: no deployment, only
        # one dashboard visit per profile and the CSV.
        QUOTA_STATE = load_quota_state()
        QUOTA_PROFILES = daily_profiles(all_profiles)
        scan_quotas(args, QUOTA_PROFILES, exe)
        return 0
    spec = args.profiles
    if spec is None and args.profile is None:
        # No flag given: ask how many profiles to run. Enter picks every
        # numbered daily profile, so a new profile needs no code change.
        if sys.stdin is not None and sys.stdin.isatty():
            spec = ask_profile_spec(all_profiles)
        if spec is None:
            spec = str(daily_profile_count(all_profiles))
            log(f"no console to ask; running {spec} profile(s).")
    if spec is not None:
        try:
            chosen = choose_profiles(spec, all_profiles)
        except ValueError as error:
            log(str(error))
            return 2
        if not chosen:
            log("no profiles selected.")
            return 2
        if len(chosen) > 1 and args.no_restart:
            log("--no-restart only works with one profile; use --profile X or drop --no-restart.")
            return 2
    else:
        profile = bp.resolve_profile(all_profiles, args.profile)
        if profile is None:
            log(f"No Brave profile matches {args.profile!r}.")
            return 2
        chosen = [profile]

    total = len(chosen)

    if args.stop_only:
        stop_results: list[tuple[bp.Profile, bool]] = []
        for position, profile in enumerate(chosen, 1):
            begin_profile(profile, position, total)
            stop_results.append((profile, stop_profile_codespaces(
                args, profile, exe, debug=args.debug)))
        LOG_PREFIX = ""
        if total > 1:
            log("summary:")
            for profile, ok in stop_results:
                log(f"  {profile.name!r:<16} [{'stopped' if ok else 'FAILED'}]")
        return 0 if all(ok for _, ok in stop_results) else 1

    loops = args.loops
    if loops is not None and loops < 0:
        log("--loops must be 0 (endless) or a positive number.")
        return 2

    # Load the quota status saved by an earlier run: accounts that are blocked
    # are skipped until the monthly reset without opening Brave at all. Every
    # other profile is checked when it is entered (the dashboard is open
    # anyway), so there is no separate scan pass before the pipeline.
    QUOTA_STATE = load_quota_state()
    QUOTA_PROFILES = daily_profiles(all_profiles)
    if QUOTA_STATE:
        save_quota_state()      # rebuild the JSON when it came from the CSV
    write_quota_csv()
    blocked_before = [p for p in chosen if quota_blocked_until(p)]
    if blocked_before:
        log(f"{len(blocked_before)} selected profile(s) are still quota-blocked "
            f"from an earlier run and are skipped until the 1st of next month: "
            + ", ".join(repr(p.name) for p in blocked_before))
    else:
        log("no selected profile is quota-blocked; each one is checked when entered.")

    if loops is None:
        if sys.stdin is not None and sys.stdin.isatty():
            print()
            loops = ask_loop_count()
        else:
            loops = 1
    endless = loops == 0             # 0 at the loop question = run forever
    multi = endless or loops > 1
    loop_label = "endless" if endless else str(loops)
    if endless:
        log("running the whole pipeline endlessly (loop count 0); "
            "the next pass starts as soon as this one is done; "
            "Ctrl+C stops it after the current pass.")
    elif loops > 1:
        log(f"running the whole pipeline {loops} times, back to back.")

    results: list[tuple[bp.Profile, int]] = []
    round_failures = 0
    loop_index = 0
    while True:
        loop_index += 1
        if multi:
            log(f"=== loop {loop_index}/{loop_label} ===")

        # A profile can be blocked by the scan or by the previous pass (GitHub
        # reported the quota banner). The others keep running.
        active = [profile for profile in chosen if not quota_blocked_until(profile)]
        skipped = [profile for profile in chosen if quota_blocked_until(profile)]
        if skipped:
            labels = []
            for profile in skipped:
                account = (QUOTA_STATE.get(profile.directory) or {}).get("github_account")
                labels.append(f"{profile.name!r}" + (f" ({account})" if account else ""))
            log("skipping quota-blocked profile(s) until the monthly reset: "
                + ", ".join(labels))
        if not active:
            log("every selected profile is quota-blocked; nothing to run until "
                "the 1st of next month.")
            return 0
        pass_total = len(active)

        entered: dict[str, float] = {}
        failed_before_entry: list[bp.Profile] = []
        loop_results: list[tuple[bp.Profile, int]] = []
        for position, profile in enumerate(active, 1):
            begin_profile(profile, position, pass_total,
                          loop_index if multi else None, loops)
            code, entered_at = run_one_profile(args, profile, exe)

            # A failed profile is retried before the summary says FAILED. Most
            # failures are timing (a codespace that was still booting, a tab
            # that closed while connecting), and a retry starts from a fresh
            # page in the same profile. A quota block is not retried: GitHub
            # will refuse every attempt until the monthly reset.
            attempt = 1
            while (code != 0 and attempt <= args.retries
                   and not quota_blocked_until(profile)):
                attempt += 1
                log(f"profile {profile.name!r} failed; retry "
                    f"{attempt - 1}/{args.retries} in {args.retry_delay:g}s ...")
                time.sleep(args.retry_delay)
                begin_profile(profile, position, pass_total,
                              loop_index if multi else None, loops)
                retry_code, retry_entered = run_one_profile(args, profile, exe)
                if entered_at is None and retry_entered is not None:
                    entered_at = retry_entered
                code = retry_code
            if attempt > 1:
                log(f"profile {profile.name!r}: {'ok' if code == 0 else 'still failing'} "
                    f"after {attempt} attempts")
            if code != 0 and quota_blocked_until(profile):
                log(f"profile {profile.name!r} is quota-blocked; not retrying until "
                    f"{quota_blocked_until(profile)}.")

            loop_results.append((profile, code))
            results.append((profile, code))
            if entered_at is not None:
                entered[profile.directory] = entered_at
                due = entered_at + args.stop_delay * 60.0
                log(f"codespace timer: check at {time.strftime('%H:%M', time.localtime(due))}"
                    f" ({args.stop_delay:g} min from now)")
            elif code != 0 and not quota_blocked_until(profile):
                # A quota-blocked account never started a codespace, so there
                # is nothing to check for it; the others are still checked.
                failed_before_entry.append(profile)

        LOG_PREFIX = ""
        if multi:
            log(f"loop {loop_index}/{loop_label} summary:")
            for profile, code in loop_results:
                log(f"  {profile.name!r:<16} [{'ok' if code == 0 else 'FAILED'}]")

        # The last profile of this pass has finished its GitHub/docker/webtop
        # work, so Brave is closed now and stays closed while the hour runs
        # down. check_profile_codespace() starts it again for the check round.
        LOG_PREFIX = ""
        finish_brave(args)

        # Only the last pass ends with the check/refresh round. While another
        # pass follows, that pass re-enters every profile anyway (and restarts
        # a codespace GitHub stopped), so a round here would just add another
        # pass over all 50 profiles for nothing.
        more_passes = endless or loop_index < loops
        if args.no_stop:
            log("--no-stop: the codespaces are left running.")
        elif more_passes:
            # The next pass walks over the same profiles and open_existing_
            # codespace() starts any codespace GitHub stopped in the meantime.
            # A round here would only stop them 60 minutes before the next
            # pass starts them again, which costs an extra pass over every
            # profile for nothing.
            log(f"skipping the check round: loop {loop_index + 1}/{loop_label} "
                f"re-enters every profile and restarts the codespaces that "
                f"GitHub stopped in the meantime.")
        elif args.refresh:
            # Instead of stopping, every profile whose hour is up is entered
            # again. A codespace GitHub already stopped is started and deployed
            # in; one that is still running is left alone, so the accounts keep
            # working instead of waiting for the next pass.
            pending = [
                (entered[profile.directory] + args.stop_delay * 60.0, profile)
                for profile in chosen if profile.directory in entered
            ]
            if failed_before_entry:
                log(f"failed profile(s) {', '.join(repr(p.name) for p in failed_before_entry)} "
                    f"never entered a codespace; the refresh checks them too.")
                pending += [(_clock(), profile) for profile in failed_before_entry]
            pending.sort(key=lambda item: item[0])
            log(f"refreshing {len(pending)} codespace(s) that reached their timer; "
                f"Ctrl+C to cancel.")
            for due, profile in pending:
                LOG_PREFIX = f"[refresh {profile.name!r}] "
                if total > 1 or multi:
                    sub = "profile-" + re.sub(
                        r"[^A-Za-z0-9._-]+", "-", profile.name).strip("-")
                    SHOT_SUBDIR = f"loop-{loop_index}/{sub}" if multi else sub
                else:
                    SHOT_SUBDIR = None
                sleep_until(due, f"re-checking the codespace of profile {profile.name!r}")
                ok_refresh, _entered = check_profile_codespace(
                    args, profile, exe, debug=args.debug, stop_running=False)
                results.append((profile, 0 if ok_refresh else 1))
                if not ok_refresh:
                    round_failures += 1
            LOG_PREFIX = ""
            finish_brave(args)
        elif entered or failed_before_entry:
            # Each profile has its own one-hour deadline (the timer starts when
            # its codespace was entered). They are handled in deadline order.
            pending = [
                (entered[profile.directory] + args.stop_delay * 60.0, profile)
                for profile in chosen if profile.directory in entered
            ]
            if failed_before_entry:
                # A profile that failed before its codespace could be opened
                # may still have started one; the round handles that one with
                # the rest, so a half-started codespace does not run all day.
                log(f"failed profile(s) {', '.join(repr(p.name) for p in failed_before_entry)} "
                    f"never entered a codespace; their codespaces are checked too.")
                pending += [(_clock(), profile) for profile in failed_before_entry]
            pending.sort(key=lambda item: item[0])
            log(f"{len(pending)} codespace(s) reached their timer: a session "
                f"GitHub stopped early is deployed again, one that is still "
                f"running has used its hour and is stopped and restarted; the "
                f"round recycles until the quota is used up (Ctrl+C cancels"
                + (f", --max-cycles {args.max_cycles}" if args.max_cycles else "")
                + ").")

            if args.keep_brave:
                log(f"keeping this window open to check {len(pending)} codespace(s); "
                    f"Ctrl+C to cancel.")
            else:
                log(f"Brave is closed; keeping the console open to check "
                    f"{len(pending)} codespace(s); Ctrl+C to cancel.")
            checks = 0
            while pending:
                if args.max_cycles and checks >= args.max_cycles:
                    log(f"--max-cycles {args.max_cycles} reached; {len(pending)} "
                        f"codespace(s) still queued.")
                    break
                due, profile = pending.pop(0)
                LOG_PREFIX = f"[check {profile.name!r}] "
                if total > 1 or multi:
                    sub = "profile-" + re.sub(
                        r"[^A-Za-z0-9._-]+", "-", profile.name).strip("-")
                    SHOT_SUBDIR = f"loop-{loop_index}/{sub}" if multi else sub
                else:
                    SHOT_SUBDIR = None
                sleep_until(due, f"checking the codespace of profile {profile.name!r}")
                ok_check, entered_at = check_profile_codespace(
                    args, profile, exe, debug=args.debug)
                checks += 1
                if not ok_check:
                    round_failures += 1
                elif entered_at is not None:
                    # The fresh session gets its own one-hour check; the profile
                    # stays in the round until its quota is used up.
                    pending.append((entered_at + args.stop_delay * 60.0, profile))
                    pending.sort(key=lambda item: item[0])
            LOG_PREFIX = ""
            # Nothing needs the browser once the check round is over.
            finish_brave(args)
        else:
            log("no codespace was entered; nothing to check.")

        if not endless and loop_index >= loops:
            break
        if endless:
            # Endless mode runs for days; keep the per-pass results only.
            results.clear()
            round_failures = 0
        LOG_PREFIX = ""
        # No pause between two passes: a pass over 50 profiles takes ~200
        # minutes, so the first profile is already past its hour when the loop
        # starts over from it. The next pass begins immediately.
        log(f"starting loop {loop_index + 1}/{loop_label} ...")

    LOG_PREFIX = ""
    if total > 1 or multi:
        log("summary:")
        for profile in chosen:
            codes = [code for item, code in results if item is profile]
            failed = sum(1 for code in codes if code != 0)
            blocked_until = quota_blocked_until(profile)
            if not codes:
                state = (f"skipped, quota blocked until {blocked_until}"
                         if blocked_until else "not run")
            elif blocked_until and failed:
                state = f"quota blocked until {blocked_until}"
            else:
                state = "ok" if failed == 0 else f"FAILED {failed}/{len(codes)}"
            log(f"  {profile.name!r:<16} [{state}]")

    ok = all(code == 0 for _, code in results) and round_failures == 0
    return 0 if ok else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print("\nInterrupted.")
        sys.exit(130)
