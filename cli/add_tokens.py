#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
add_tokens.py
=============

Store GitHub personal access tokens by hand in `codespaces-tokens.json` - the
same file `gui/brave_pat_tokens.py` writes and `cli/codespaces_cli.py` reads.

Run it, tell it how many accounts you want to add, then paste one token per
account. Every token is checked against GitHub before it is saved:

    GET /user              -> the token is alive and names the account
    GET /user/codespaces   -> the `codespace` scope works

A rejected token is not written; the prompt repeats for that slot (press Enter
to skip it). A token for an account that already has an entry updates that
entry, so the file never grows a second record for the same login and
`--profile` keeps working.

Usage
-----
    python cli/add_tokens.py                  # interactive: count, then tokens
    python cli/add_tokens.py --token ghp_...  # one token, no prompt
    python cli/add_tokens.py --token ghp_a --token ghp_b
    python cli/add_tokens.py --out other.json
    python cli/add_tokens.py --note "vps rig2"

The token is echoed as it is pasted, so a wrong paste can be seen before it is
checked; only the first 12 characters are ever written to the log. The file is
in `.gitignore` - treat it like a password file.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import ssl
import sys
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

API = "https://api.github.com"
USER_AGENT = "codespaces-add-tokens/1.0"

# Bumped whenever the behaviour changes, so a stale copy (an old ZIP download)
# can be told apart from the current one: `--version` prints it.
VERSION = "2026-12-16.2"
MASK_CHARS = 12
MAX_ATTEMPTS = 5
TOKEN_START = re.compile(r"^(gh[pousr]_|github_pat_)")

# A VPS whose Python has no trust store fails every request with
# CERTIFICATE_VERIFY_FAILED. These are the usual distribution bundles;
# SSL_CERT_FILE and an installed certifi take precedence.
SSL_BUNDLES = (
    "/etc/ssl/certs/ca-certificates.crt",     # Debian, Ubuntu, Alpine
    "/etc/pki/tls/certs/ca-bundle.crt",       # Fedora, RHEL, CentOS
    "/etc/ssl/cert.pem",                      # macOS, Alpine
)
_SSL_CONTEXT: "ssl.SSLContext | None" = None
_SSL_INDEX = 0
_SSL_PATHS: "list[str | None] | None" = None
SSL_INSECURE = False


def pip_bundle() -> str:
    """The certifi copy pip vendors; pip can update it without the system store.

    pip verifies its own downloads with this bundle, so `python -m pip install
    certifi` also works on a machine whose Python cannot verify anything.
    """
    try:
        from pip._vendor import certifi as pip_certifi
        return pip_certifi.where()
    except (ImportError, OSError, AttributeError, ValueError):
        return ""


def ssl_paths() -> "list[str | None]":
    """Every trust source, best guess first; `None` is the system default.

    An existing file proves nothing (a year-old pip bundle verifies nothing on
    a trimmed Windows image), so the caller walks this list until a handshake
    works; see next_ssl_context().
    """
    global _SSL_PATHS
    if _SSL_PATHS is not None:
        return _SSL_PATHS
    candidates: list[str] = []
    env = os.environ.get("SSL_CERT_FILE")
    if env:
        candidates.append(env)
    try:
        paths = ssl.get_default_verify_paths()
        candidates.extend([p for p in (paths.openssl_cafile, paths.cafile) if p])
    except (AttributeError, OSError):
        pass
    try:
        import certifi                       # optional, only if installed
        candidates.append(certifi.where())
    except (ImportError, OSError):
        pass
    pip_path = pip_bundle()
    if pip_path:
        candidates.append(pip_path)
    candidates.extend(SSL_BUNDLES)
    resolved: list[str | None] = [p for p in candidates
                                  if p and Path(p).is_file()]
    resolved.append(None)                    # the store, tried last
    _SSL_PATHS = resolved
    return resolved


def ssl_source() -> str:
    """The trust source the current context was built from."""
    paths = ssl_paths()
    return (paths[min(_SSL_INDEX, len(paths) - 1)] or "the system store")


def _ssl_build(path: "str | None") -> "ssl.SSLContext":
    context = (ssl.create_default_context() if path is None
               else ssl.create_default_context(cafile=path))
    if not context.get_ca_certs():
        raise ssl.SSLError(f"no certificates in {path or 'the system store'}")
    return context


def ssl_context() -> "ssl.SSLContext":
    """A TLS context that can verify GitHub even without a system CA store."""
    global _SSL_CONTEXT, _SSL_INDEX
    if _SSL_CONTEXT is not None:
        return _SSL_CONTEXT
    if SSL_INSECURE:
        context = ssl.create_default_context()
        context.check_hostname = False
        context.verify_mode = ssl.CERT_NONE
        _SSL_CONTEXT = context
        return context
    paths = ssl_paths()
    while _SSL_INDEX < len(paths):
        try:
            _SSL_CONTEXT = _ssl_build(paths[_SSL_INDEX])
            return _SSL_CONTEXT
        except (ssl.SSLError, OSError):
            _SSL_INDEX += 1
    _SSL_INDEX = max(0, len(paths) - 1)
    _SSL_CONTEXT = ssl.create_default_context()
    return _SSL_CONTEXT


def next_ssl_context() -> bool:
    """Move to the next trust source after a verification failure."""
    global _SSL_CONTEXT, _SSL_INDEX
    if _SSL_INDEX + 1 >= len(ssl_paths()):
        return False
    _SSL_INDEX += 1
    _SSL_CONTEXT = None
    ssl_context()
    return True


def reset_ssl() -> None:
    """Forget the cached context and start again at the first source."""
    global _SSL_CONTEXT, _SSL_INDEX, _SSL_PATHS
    _SSL_CONTEXT = None
    _SSL_INDEX = 0
    _SSL_PATHS = None


TLS_HINTS = (
    "CERTIFICATE_VERIFY_FAILED",
    "certificate verify failed",
    "unable to get local issuer",
    "unable to get issuer certificate",
    "self-signed certificate",
    "unable to verify the first certificate",
    "certificate has expired",
)


def ssl_help(reason: str) -> str:
    """Point at the CA fix when TLS verification itself failed."""
    if "certificate has expired" in reason or "certificate is not yet valid" in reason:
        return (reason + " (the device clock is wrong: sync the time, then "
                "retry)")
    if any(hint in reason for hint in TLS_HINTS):
        if os.name == "nt":
            return (reason + " (no usable CA store: install certifi "
                    "(python -m pip install certifi, it brings its own bundle), "
                    "or pass --ca-bundle with a PEM (pip's own bundle is the "
                    "'pip certifi' line of --check-tls); --insecure disables "
                    "verification)")
        return (reason + " (no CA store: install ca-certificates, download a "
                "ca-bundle and set SSL_CERT_FILE, or use --ca-bundle; "
                "--insecure disables verification)")
    return reason


def check_tls(host: str = "api.github.com", port: int = 443) -> int:
    """Print what this Python trusts, then try one real TLS handshake."""
    import platform
    import socket

    print(f"python        : {platform.python_version()} "
          f"({platform.architecture()[0]}, {platform.system()})")
    print(f"openssl       : {ssl.OPENSSL_VERSION}")
    print(f"SSL_CERT_FILE : {os.environ.get('SSL_CERT_FILE') or '-'}")
    paths = ssl.get_default_verify_paths()
    for name in ("openssl_cafile", "openssl_capath", "cafile", "capath"):
        value = getattr(paths, name, None)
        mark = ""
        if value:
            mark = " (missing)" if name.endswith("file") and not Path(value).is_file() else ""
        print(f"{name:<14}: {value or '-'}{mark}")
    try:
        import certifi
        print(f"certifi       : {certifi.where()}")
    except (ImportError, OSError):
        print("certifi       : not installed")
    print(f"pip certifi   : {pip_bundle() or '-'}")
    if os.name == "nt":
        try:
            roots = ssl.enum_certificates("ROOT") or []
            print(f"windows ROOT  : {len(roots)} certificates")
        except (AttributeError, OSError) as error:
            print(f"windows ROOT  : unavailable ({error})")
    context = ssl_context()
    print(f"trust source  : {ssl_source()}")
    print(f"trusted CAs   : {len(context.get_ca_certs())}")
    print(f"context       : verify={context.verify_mode.name} "
          f"hostname={context.check_hostname}")
    while True:
        try:
            with socket.create_connection((host, port), timeout=15) as sock:
                with context.wrap_socket(sock, server_hostname=host) as tls:
                    print(f"{host}:{port}: TLS ok - {tls.version()} "
                          f"{tls.cipher()[0]}")
            return 0
        except ssl.SSLCertVerificationError as error:
            message = getattr(error, "verify_message", None) or str(error)
            print(f"{host}:{port}: TLS failed with {ssl_source()} - {message}")
            if not next_ssl_context():
                print(f"hint: {ssl_help(message)}")
                return 1
            context = ssl_context()
            print(f"next trust source: {ssl_source()} "
                  f"({len(context.get_ca_certs())} CAs)")
        except (OSError, ssl.SSLError) as error:
            print(f"{host}:{port}: connection failed - {error}")
            return 1


def stamp() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def log(message: str) -> None:
    print(f"[add-tokens] {message}", flush=True)


def mask(token: str) -> str:
    return f"{token[:MASK_CHARS]}...({len(token)} chars)" if token else "-"


# --------------------------------------------------------------------------- #
# Token file
# --------------------------------------------------------------------------- #

def default_token_file() -> Path:
    local = Path("codespaces-tokens.json")
    if local.exists():
        return local
    return Path(__file__).resolve().parent.parent / "codespaces-tokens.json"


def load_file(path: Path) -> dict:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}
    except (OSError, ValueError) as error:
        raise SystemExit(f"could not read {path}: {error}") from None
    if not isinstance(data, dict):
        raise SystemExit(f"{path} does not contain a JSON object; not overwriting it")
    return data


def save_file(path: Path, data: dict) -> None:
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(path.suffix + ".tmp")
        tmp.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n",
                       encoding="utf-8")
        tmp.replace(path)
    except OSError as error:
        raise SystemExit(f"could not write {path}: {error}") from None


# --------------------------------------------------------------------------- #
# REST verification
# --------------------------------------------------------------------------- #

def api(token: str, path: str, timeout: float = 25.0) -> tuple[int, dict, str]:
    """(status, lower-case headers, body); status 0 means a network failure."""
    request = urllib.request.Request(
        API + path,
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": USER_AGENT,
        })
    try:
        while True:
            try:
                with urllib.request.urlopen(request, timeout=timeout,
                                            context=ssl_context()) as response:
                    return (response.status,
                            {k.lower(): v for k, v in response.headers.items()},
                            response.read().decode("utf-8", "replace"))
            except urllib.error.URLError as error:
                # A bundle can be present and still lack the root (an old pip
                # copy on a trimmed Windows image): try the next source once.
                if (isinstance(error.reason, ssl.SSLCertVerificationError)
                        and next_ssl_context()):
                    continue
                raise
    except urllib.error.HTTPError as error:
        return (error.code,
                {k.lower(): v for k, v in (error.headers or {}).items()},
                error.read().decode("utf-8", "replace"))
    except (urllib.error.URLError, OSError) as error:
        return 0, {}, ssl_help(str(getattr(error, "reason", error)))


def message_of(body: str) -> str:
    try:
        return str((json.loads(body) or {}).get("message") or "")
    except (ValueError, AttributeError):
        return body.strip()[:120]


def verify(token: str, timeout: float = 25.0) -> dict:
    """Check a token the way the Codespaces work uses it."""
    result = {"ok": False, "login": "", "scopes": "", "codespaces": "",
              "error": "", "network": False, "checked_at": stamp()}
    status, headers, body = api(token, "/user", timeout)
    if status == 0:
        result["error"] = f"could not reach api.github.com: {message_of(body)}"
        result["network"] = True
        return result
    if status != 200:
        result["error"] = (f"GET /user -> HTTP {status}: "
                           f"{message_of(body) or 'no message'}")
        return result
    try:
        result["login"] = str((json.loads(body) or {}).get("login") or "")
    except ValueError:
        pass
    result["scopes"] = headers.get("x-oauth-scopes", "")

    status, _headers, body = api(token, "/user/codespaces?per_page=100", timeout)
    if status == 0:
        result["error"] = f"could not reach api.github.com: {message_of(body)}"
        result["network"] = True
        return result
    if status != 200:
        if status == 403:
            result["error"] = ("GET /user/codespaces -> HTTP 403: the token lacks "
                               "the `codespace` scope")
        else:
            result["error"] = (f"GET /user/codespaces -> HTTP {status}: "
                               f"{message_of(body) or 'no message'}")
        return result
    try:
        data = json.loads(body) or {}
        chunk = data.get("codespaces") or []
        states: dict[str, int] = {}
        for item in chunk:
            state = str(item.get("state") or "?")
            states[state] = states.get(state, 0) + 1
        total = data.get("total_count", len(chunk))
        result["codespaces"] = f"{total}" + (
            " (" + ", ".join(f"{k}={v}" for k, v in sorted(states.items())) + ")"
            if states else "")
    except (ValueError, AttributeError):
        result["codespaces"] = ""
    result["ok"] = bool(result["login"])
    if not result["ok"]:
        result["error"] = "GET /user returned no login"
    return result


# --------------------------------------------------------------------------- #
# Recording a token
# --------------------------------------------------------------------------- #

def find_login(data: dict, login: str) -> str | None:
    if not login:
        return None
    for key, record in data.items():
        if str(record.get("login") or "").lower() == login.lower():
            return key
    return None


def unique_key(data: dict, base: str) -> str:
    if base not in data:
        return base
    suffix = 2
    while f"{base}-{suffix}" in data:
        suffix += 1
    return f"{base}-{suffix}"


def store(data: dict, token: str, check: dict, note: str) -> tuple[str, str]:
    """Insert or update the record; returns (action, key)."""
    login = check["login"]
    key = find_login(data, login)
    if key is None:
        key = unique_key(data, login)
        data[key] = {}
    record = data[key]
    previous = str(record.get("token") or "")
    if previous == token:
        action = "duplicate"
    elif previous:
        action = "updated"
    else:
        action = "added"

    record.setdefault("profile", "")
    record.setdefault("note", note)
    record.setdefault("created_at", stamp())
    record["token"] = token
    record["login"] = login
    if check["scopes"]:
        record["scopes"] = check["scopes"]
    record.setdefault("scopes", "")
    record["codespaces"] = check["codespaces"]
    record["checked_at"] = check["checked_at"]
    record["state"] = "ok"
    record.pop("error", None)
    if action != "added":
        record["updated_at"] = stamp()
    return action, key


# --------------------------------------------------------------------------- #
# Interactive input
# --------------------------------------------------------------------------- #

def ask_count() -> int:
    """How many tokens this run should ask for (0 stops)."""
    while True:
        try:
            answer = input("How many accounts do you want to add? [1]: ").strip()
        except EOFError:
            return 0
        if not answer:
            return 1
        if answer.lower() in ("q", "quit", "exit"):
            return 0
        try:
            count = int(answer)
        except ValueError:
            log("enter a number, or press Enter for 1.")
            continue
        if count < 0 or count > 100:
            log("choose between 0 and 100 (0 stops).")
            continue
        return count


def read_token(prompt: str) -> str:
    """One token from the console; it is echoed so the paste can be checked."""
    try:
        return input(prompt).strip()
    except EOFError:
        return ""


# --------------------------------------------------------------------------- #
# CLI
# --------------------------------------------------------------------------- #

def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Store GitHub PATs in codespaces-tokens.json, verified over "
                    "the REST API (no browser).",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter)
    parser.add_argument("--out", default=None,
                        help="token file (default: codespaces-tokens.json in the "
                             "current directory, else in the repository root)")
    parser.add_argument("--version", action="version",
                        version=f"%(prog)s {VERSION}",
                        help="print this build and exit")
    parser.add_argument("--token", dest="tokens", action="append", default=None,
                        help="store this token without the interactive prompts "
                             "(can be repeated)")
    parser.add_argument("--note", default="manual",
                        help="note for new entries")
    parser.add_argument("--timeout", type=float, default=25.0,
                        help="seconds per API request")
    parser.add_argument("--ca-bundle", default=None, metavar="PATH",
                        help="PEM bundle for HTTPS when the VPS has no CA store "
                             "(sets SSL_CERT_FILE for this run)")
    parser.add_argument("--insecure", action="store_true",
                        help="do not verify TLS certificates (last resort: the "
                             "token can be intercepted)")
    parser.add_argument("--check-tls", action="store_true",
                        help="print what this Python trusts and try one TLS "
                             "handshake, then exit (no token needed)")
    return parser


def main(argv: list[str] | None = None) -> int:
    global SSL_INSECURE
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.timeout <= 0:
        parser.error("--timeout must be positive")
    if args.ca_bundle:
        bundle = Path(args.ca_bundle).expanduser()
        if not bundle.is_file():
            parser.error(f"--ca-bundle: {bundle} is not a file")
        try:
            text = bundle.read_text(encoding="utf-8", errors="replace")
        except OSError as error:
            parser.error(f"--ca-bundle: cannot read {bundle}: {error}")
        if "-----BEGIN CERTIFICATE-----" not in text:
            parser.error(f"--ca-bundle: {bundle} is not a PEM bundle "
                         "(no '-----BEGIN CERTIFICATE-----')")
        os.environ["SSL_CERT_FILE"] = str(bundle)
    if args.check_tls:
        return check_tls()
    if args.insecure:
        SSL_INSECURE = True

    path = Path(args.out).expanduser() if args.out else default_token_file()
    data = load_file(path)
    log(f"add-tokens {VERSION}")
    log(f"token file: {path} ({len(data)} entries)")
    log("tokens are checked against api.github.com; nothing is saved unless "
        "GitHub accepts it.")
    if args.insecure:
        log("TLS verification is off (--insecure); the token can be "
            "intercepted - install ca-certificates or use --ca-bundle instead.")

    if args.tokens:
        sources: list[str | None] = list(args.tokens)
        log(f"checking {len(sources)} token(s) from the command line.")
    else:
        count = ask_count()
        if count <= 0:
            log("nothing to do.")
            return 0
        sources = [None] * count

    added = updated = duplicate = skipped = 0
    total = len(sources)
    for index, token in enumerate(sources, 1):
        attempts = 0
        while True:
            if token is None:
                token = read_token(
                    f"Token {index}/{total} (paste and press Enter; "
                    f"empty = skip): ")
            if not token:
                log(f"{index}/{total}: skipped.")
                skipped += 1
                break

            if not TOKEN_START.match(token):
                log(f"{index}/{total}: {mask(token)} does not look like a GitHub "
                    f"token (ghp_... / github_pat_...); still checking it.")
            log(f"{index}/{total}: checking {mask(token)} ...")
            check = verify(token, args.timeout)
            if check["ok"]:
                action, key = store(data, token, check, args.note)
                save_file(path, data)
                log(f"{index}/{total}: ok - {check['login']}"
                    + (f", scopes={check['scopes']}" if check["scopes"] else "")
                    + (f", codespaces={check['codespaces']}"
                       if check["codespaces"] else ""))
                if action == "added":
                    added += 1
                    log(f"saved as {key!r}")
                elif action == "updated":
                    updated += 1
                    log(f"updated the existing entry {key!r}")
                else:
                    duplicate += 1
                    log(f"this token is already stored as {key!r}")
                break

            if check.get("network"):
                log(f"{index}/{total}: could not check the token - {check['error']}")
                log("the token was not saved and is not known to be bad; fix the "
                    "connection/TLS (see --ca-bundle) and run again. Entries saved "
                    "before this point are kept.")
                return 1

            log(f"{index}/{total}: rejected - {check['error']}")
            if args.tokens:
                skipped += 1
                break
            attempts += 1
            if attempts >= MAX_ATTEMPTS:
                log(f"{index}/{total}: giving up after {attempts} tries.")
                skipped += 1
                break
            token = None        # ask again for this slot

    log(f"summary: {added} added, {updated} updated, {duplicate} already stored, "
        f"{skipped} skipped; {len(data)} entries in {path}")
    return 0 if skipped == 0 else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print("\n[add-tokens] interrupted.")
        sys.exit(130)
