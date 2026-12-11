"""Create GitHub classic personal access tokens (no expiration) per Brave profile.

Every account still needs one token for `gh`/REST work, even when the Codespaces
steps are driven over the API instead of the browser. This script creates that
token through the Brave profile that is already signed in - no password, no
device flow, no copy/paste:

    python brave_pat_tokens.py --profile 3          # one profile
    python brave_pat_tokens.py --profiles 1-50      # the whole set
    python brave_pat_tokens.py --test               # verify what is saved
    python brave_pat_tokens.py --token ghp_xxx      # verify one token

Per profile it opens https://github.com/settings/tokens/new?scopes=codespace,
fills the note, clicks "No expiration", leaves exactly the requested scopes
checked, clicks "Generate token" and reads the token back from the page.

GitHub asks for sudo mode ("Confirm access") on that page when the session is a
few hours old. The script clicks "Verify via email", then takes the six-digit
code from --sudo-code, from a watched file (--sudo-code-file, drop the next code
in whenever the script asks) or from the console prompt, types it, and continues
on the token form.

Tokens go to codespaces-tokens.json (git-ignored) in the repository root, so the
browser-free CLI (cli/codespaces_cli.py) reads the same file. Only the first 12
characters are ever logged. Every new token is verified immediately
against GET /user (which also yields the account name) and GET /user/codespaces
(which proves the `codespace` scope), so a token that GitHub already rejects is
reported before the file is trusted.

Usage
-----
    python brave_pat_tokens.py --profile 3
    python brave_pat_tokens.py --profiles 1-50 --note codespaces-auto
    python brave_pat_tokens.py --profiles 1-50 --force     # new token even if saved
    python brave_pat_tokens.py --test                      # read-only check
    python brave_pat_tokens.py --profiles 4 --debug        # screenshots per step
    python brave_pat_tokens.py --profiles 1-50 --sudo-code-file code.txt

Exit code 0 when every requested profile ends up with a token that GitHub
accepts.
"""

import argparse
import json
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

import brave_codespaces_auto as a
import brave_profile_switch as bp

# Shared with cli/codespaces_cli.py: the token file sits in the repository root
# (one level above this folder) instead of next to this script.
TOKEN_FILE = Path(__file__).resolve().parent.parent / "codespaces-tokens.json"
TOKEN_URL = "https://github.com/settings/tokens/new?scopes={scopes}"
API = "https://api.github.com"
MASK_CHARS = 12
TOKEN_PATTERN = r"gh[pousr]_[A-Za-z0-9]{36,}"


# --------------------------------------------------------------------------- #
# Token file
# --------------------------------------------------------------------------- #

def tokens_path(args: argparse.Namespace) -> Path:
    return Path(args.out).expanduser() if args.out else TOKEN_FILE


def load_tokens(path: Path) -> dict:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}
    except (OSError, ValueError) as error:
        a.log(f"could not read {path.name}: {error}; starting empty.")
        return {}
    return data if isinstance(data, dict) else {}


def save_tokens(path: Path, data: dict) -> None:
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    tmp.replace(path)


def mask(token: str) -> str:
    return f"{token[:MASK_CHARS]}...({len(token)} chars)" if token else "-"


# --------------------------------------------------------------------------- #
# REST verification
# --------------------------------------------------------------------------- #

def api(token: str, path: str) -> tuple[int, dict, str]:
    """(status, lower-case headers, body) for one authenticated API call."""
    request = urllib.request.Request(
        API + path,
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "brave-pat-tokens",
        },
    )
    try:
        with urllib.request.urlopen(request, timeout=25) as response:
            return (response.status,
                    {k.lower(): v for k, v in response.headers.items()},
                    response.read().decode("utf-8", "replace"))
    except urllib.error.HTTPError as error:
        return (error.code,
                {k.lower(): v for k, v in (error.headers or {}).items()},
                error.read().decode("utf-8", "replace"))


def verify_token(token: str) -> dict:
    """Check a token the way the Codespaces work uses it.

    /user proves the token is alive and names the account; /user/codespaces
    proves the `codespace` scope, which is the only one the automation needs."""
    result = {"ok": False, "login": "", "scopes": "", "codespaces": None,
              "error": "", "checked_at": a.internet_stamp()}
    status, headers, body = api(token, "/user")
    if status != 200:
        message = ""
        try:
            message = (json.loads(body) or {}).get("message", "")
        except ValueError:
            message = body.strip()[:120]
        result["error"] = f"GET /user -> HTTP {status}: {message or 'no message'}"
        return result
    try:
        result["login"] = (json.loads(body) or {}).get("login", "")
    except ValueError:
        pass
    result["scopes"] = headers.get("x-oauth-scopes", "")

    status, _headers, body = api(token, "/user/codespaces?per_page=100")
    if status == 200:
        try:
            data = json.loads(body) or {}
            states = {}
            for item in data.get("codespaces", []):
                state = item.get("state", "?")
                states[state] = states.get(state, 0) + 1
            result["codespaces"] = f"{data.get('total_count', 0)}" + (
                " (" + ", ".join(f"{k}={v}" for k, v in sorted(states.items())) + ")"
                if states else "")
            result["ok"] = True
        except ValueError:
            result["error"] = "GET /user/codespaces -> unreadable JSON"
    elif status == 403:
        result["error"] = ("GET /user/codespaces -> HTTP 403; the token lacks the "
                           "`codespace` scope")
    else:
        result["error"] = f"GET /user/codespaces -> HTTP {status}"
    return result


def apply_verification(record: dict, check: dict) -> None:
    record["login"] = check["login"]
    record["scopes"] = check["scopes"] or record.get("scopes", "")
    record["codespaces"] = check["codespaces"]
    record["checked_at"] = check["checked_at"]
    record["state"] = "ok" if check["ok"] else "error"
    if check["error"]:
        record["error"] = check["error"]
    else:
        record.pop("error", None)


# --------------------------------------------------------------------------- #
# Page helpers
# --------------------------------------------------------------------------- #

def open_page(port: int, url: str) -> tuple[a.CdpPage, dict]:
    """Open url in a new tab and attach to it.

    The tab is created before the leftovers are closed: a Brave that loses its
    last tab exits, and the DevTools port goes with it."""
    target = a.create_target(port, url)
    time.sleep(1.0)
    for other in a.list_targets(port):
        if other.get("type") == "page" and other.get("id") != target["id"]:
            a.close_target(port, other["id"])
    a.activate_target(port, target["id"])
    page = a.CdpPage(target["webSocketDebuggerUrl"], timeout=45)
    page.call("Page.bringToFront")
    return page, target


def page_kind(page: a.CdpPage) -> dict:
    """What is on screen: the token form, the sudo prompt, or something else."""
    return page.eval(r"""
    (function () {
      var body = (document.body ? document.body.innerText : '') || '';
      var note = document.querySelector('#oauth_access_description')
              || document.querySelector('input[name="oauth_access[description]"]');
      if (note) return {kind: 'form', url: location.href};
      if (/confirm access/i.test(body) || document.querySelector('#sudo_email_otp'))
        return {kind: 'sudo', url: location.href,
                account: ((body.match(/signed in as @([A-Za-z0-9-]+)/i) || [])[1] || '')};
      return {kind: 'other', url: location.href,
              text: body.replace(/\s+/g, ' ').slice(0, 200)};
    })()
    """) or {"kind": "other"}


def prepare_form(page: a.CdpPage, note: str, scopes: list[str]) -> dict:
    """Fill the note, click "No expiration" and leave only the wanted scopes."""
    return page.eval(r"""
    (function (noteText, wantScopes) {
      function fire(el) {
        el.dispatchEvent(new Event('input', {bubbles: true}));
        el.dispatchEvent(new Event('change', {bubbles: true}));
      }
      var note = document.querySelector('#oauth_access_description')
              || document.querySelector('input[name="oauth_access[description]"]');
      if (!note) return {ok: false, why: 'note field missing'};
      note.focus();
      note.value = noteText;
      fire(note);

      var noExpiration = false;
      var buttons = document.querySelectorAll('button');
      for (var i = 0; i < buttons.length; i++) {
        if (/^no expiration$/i.test((buttons[i].innerText || '').trim())) {
          buttons[i].click();
          noExpiration = true;
          break;
        }
      }

      var checked = [];
      var boxes = document.querySelectorAll('input[type="checkbox"][name="oauth_access[scopes][]"]');
      for (var j = 0; j < boxes.length; j++) {
        var box = boxes[j];
        var want = wantScopes.indexOf(box.value) >= 0;
        if (box.checked !== want) box.click();
        if (want) checked.push(box.value);
      }
      return {ok: true, note: note.value, noExpiration: noExpiration,
              checked: checked, total: boxes.length,
              missing: wantScopes.filter(function (s) { return checked.indexOf(s) < 0; })};
    })(%s, %s)
    """ % (json.dumps(note), json.dumps(scopes)))


def submit_form(page: a.CdpPage) -> bool:
    return bool(page.eval(r"""
    (function () {
      var buttons = document.querySelectorAll('button');
      for (var i = 0; i < buttons.length; i++) {
        if (/^\s*generate token\s*$/i.test((buttons[i].innerText || '').trim())) {
          buttons[i].click();
          return true;
        }
      }
      return false;
    })()
    """))


def read_token(page: a.CdpPage) -> str:
    return (page.eval(r"""
    (function () {
      var el = document.querySelector('#new-oauth-token')
            || document.querySelector('input[readonly][value^="gh"]');
      var text = (el && (el.value || el.innerText)) || '';
      if (!text) text = (document.body ? document.body.innerText : '') || '';
      var m = text.match(/%s/);
      return m ? m[0] : '';
    })()
    """ % TOKEN_PATTERN) or "").strip()


# --------------------------------------------------------------------------- #
# Sudo ("Confirm access")
# --------------------------------------------------------------------------- #

def request_sudo_mail(page: a.CdpPage) -> dict:
    """Click "Verify via email" and report what the page offers."""
    return page.eval(r"""
    (function () {
      var body = (document.body ? document.body.innerText : '') || '';
      var account = ((body.match(/signed in as @([A-Za-z0-9-]+)/i) || [])[1] || '');
      var buttons = document.querySelectorAll('button');
      var clicked = false;
      for (var i = 0; i < buttons.length; i++) {
        if (/verify via email/i.test(buttons[i].innerText || '')) {
          buttons[i].click();
          clicked = true;
          break;
        }
      }
      return {account: account, clicked: clicked,
              hasInput: !!document.querySelector('#sudo_email_otp')};
    })()
    """) or {}


def read_sudo_code(args: argparse.Namespace, account: str) -> str:
    """--sudo-code, a watched file (next code when the script asks), or a prompt."""
    if args.sudo_code:
        code, args.sudo_code = args.sudo_code, None
        return code.strip()
    if args.sudo_code_file:
        path = Path(args.sudo_code_file)
        a.log(f"waiting up to {args.sudo_wait:g}s for the next code in {path.name} ...")
        deadline = time.time() + args.sudo_wait
        while time.time() < deadline:
            try:
                code = path.read_text(encoding="utf-8").strip()
            except OSError:
                code = ""
            if code:
                path.write_text("", encoding="utf-8")     # consume it
                return code
            time.sleep(3)
        return ""
    if sys.stdin is not None and sys.stdin.isatty():
        print(f"code mailed to {account or 'this account'}; enter the 6-digit code "
              f"(Enter = skip): ", end="", flush=True)
        try:
            return input().strip()
        except (EOFError, OSError):
            print()
            return ""
    return ""


def submit_sudo_code(page: a.CdpPage, code: str) -> bool:
    return bool(page.eval(r"""
    (function (code) {
      var field = document.querySelector('#sudo_email_otp')
               || document.querySelector('input[name="sudo_email_otp"]');
      if (!field) return false;
      field.focus();
      field.value = code;
      field.dispatchEvent(new Event('input', {bubbles: true}));
      field.dispatchEvent(new Event('change', {bubbles: true}));
      var buttons = document.querySelectorAll('button');
      for (var i = 0; i < buttons.length; i++) {
        if (/^\s*verify\s*$/i.test((buttons[i].innerText || '').trim())) {
          buttons[i].click();
          return true;
        }
      }
      var form = field.closest('form');
      if (form) { form.submit(); return true; }
      return false;
    })(%s)
    """ % json.dumps(code)))


def pass_sudo(page: a.CdpPage, args: argparse.Namespace) -> bool:
    """Answer the "Confirm access" page; True once the token form is reachable."""
    info = request_sudo_mail(page)
    account = info.get("account") or ""
    a.log(f"GitHub wants sudo mode (identity confirmation) for "
          f"{account or 'this account'}.")
    if not info.get("clicked") and not info.get("hasInput"):
        a.log("the 'Verify via email' option was not found; confirm access by hand "
              "in the open window and run the script again.")
        return False
    a.log("verification mail requested" if info.get("clicked") else "code field is open")
    code = read_sudo_code(args, account)
    if not code:
        a.log("no code given; re-run with --sudo-code CODE, --sudo-code-file PATH, "
              "or from an interactive console.")
        return False
    if not submit_sudo_code(page, code):
        a.log("the verification code field disappeared; the page changed.")
        return False
    deadline = time.time() + args.sudo_timeout
    while True:
        if page_kind(page).get("kind") == "form":
            a.log("identity confirmed; the token form is open.")
            return True
        if time.time() >= deadline:
            break
        time.sleep(2)
    a.log("the code was not accepted (wrong, expired, or too many attempts).")
    return False


# --------------------------------------------------------------------------- #
# One profile
# --------------------------------------------------------------------------- #

def create_token_for_profile(args: argparse.Namespace, profile: bp.Profile,
                             exe: Path, note: str) -> dict | None:
    """Run the token form in this profile and return the new record."""
    url = TOKEN_URL.format(scopes="%2C".join(args.scopes))
    a.ensure_brave(args.port, profile.directory, exe,
                   allow_restart=not args.no_restart)
    page, target = open_page(args.port, url)
    try:
        deadline = time.time() + args.page_timeout
        kind = page_kind(page)
        while time.time() < deadline and kind.get("kind") == "other":
            time.sleep(2)
            kind = page_kind(page)
        a.log(f"token page: {kind.get('kind')} ({kind.get('url', url)})")
        if kind.get("kind") == "other":
            a.log(f"unexpected page: {kind.get('text', '')[:160]}")
            if args.debug:
                page.shot("01-unexpected")
            return None
        if kind.get("kind") == "sudo":
            if args.debug:
                page.shot("00-sudo")
            if not pass_sudo(page, args):
                if args.debug:
                    page.shot("00-sudo-failed")
                return None

        prepared = prepare_form(page, note, args.scopes)
        if args.debug:
            page.shot("01-form")
        if not prepared.get("ok"):
            a.log(f"could not fill the form: {prepared.get('why')}")
            return None
        if not prepared.get("noExpiration"):
            a.log("the 'No expiration' option was not found; no token was created "
                  "(a token with an expiry would break the automation later).")
            return None
        if prepared.get("missing"):
            a.log(f"scope(s) could not be checked: {', '.join(prepared['missing'])}")
            return None
        a.log(f"form ready: note {prepared['note']!r}, no expiration, "
              f"scopes {', '.join(prepared['checked']) or '-'}")

        if not submit_form(page):
            a.log("the 'Generate token' button was not found.")
            return None
        deadline = time.time() + 75
        token = ""
        while time.time() < deadline and not token:
            time.sleep(2)
            token = read_token(page)
        if not token:
            a.log("the token never appeared on the page.")
            if args.debug:
                page.shot("02-no-token")
            return None
        if args.debug:
            page.shot("02-token")
        a.log(f"token created: {mask(token)}")
        return {
            "profile": profile.name,
            "note": prepared["note"],
            "token": token,
            "scopes": ",".join(prepared["checked"]),
            "created_at": a.internet_stamp(),
        }
    finally:
        a.close_target(args.port, target["id"])


# --------------------------------------------------------------------------- #
# CLI
# --------------------------------------------------------------------------- #

def report(profile: str, record: dict) -> str:
    state = record.get("state", "new")
    line = (f"{profile:<14} {record.get('login') or '-':<18} "
            f"scopes={record.get('scopes') or '-':<12} "
            f"codespaces={record.get('codespaces') or '-':<12} {state}")
    if record.get("error"):
        line += f"  ({record['error']})"
    return line


def run_tests(args: argparse.Namespace, data: dict, path: Path) -> int:
    """Verify saved tokens (and/or --token) without touching the browser."""
    failures = 0
    if args.token:
        check = verify_token(args.token)
        a.log(f"adhoc token {mask(args.token)}: {report('(adhoc)', check)}")
        if not check["ok"]:
            failures += 1
    for profile, record in sorted(data.items()):
        token = record.get("token", "")
        if not token:
            a.log(f"{profile:<14} has no token in {path.name}; run without --test.")
            failures += 1
            continue
        check = verify_token(token)
        apply_verification(record, check)
        a.log(report(profile, record))
        if not check["ok"]:
            failures += 1
    save_tokens(path, data)
    a.log(f"tested {len(data)} token(s) + {1 if args.token else 0} ad hoc; "
          f"{failures} problem(s).")
    return 0 if failures == 0 else 1


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Create GitHub classic PATs (no expiration) in Brave profiles.",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("--profile", default=None,
                        help="run only this Brave profile (name, folder or 1-based index)")
    parser.add_argument("--profiles", default=None,
                        help="'N' = profiles 1-N, '1-4' = range, '1,3' = list, 'all'")
    parser.add_argument("--port", type=int, default=9222, help="Brave DevTools port")
    parser.add_argument("--note", default="codespaces-auto",
                        help="token note (shown in GitHub settings)")
    parser.add_argument("--scopes", default="codespace",
                        help="comma-separated scopes to leave checked; every other "
                             "scope is unchecked")
    parser.add_argument("--out", default=None,
                        help=f"token file (default: {TOKEN_FILE.name})")
    parser.add_argument("--force", action="store_true",
                        help="create a new token even when this profile already has one")
    parser.add_argument("--retest", action="store_true",
                        help="verify the saved token of every profile that is skipped")
    parser.add_argument("--test", action="store_true",
                        help="verify the saved tokens and exit (no browser, no token)")
    parser.add_argument("--token", default=None,
                        help="verify this token instead of reading the file")
    parser.add_argument("--no-restart", action="store_true",
                        help="fail instead of restarting a Brave that runs another profile")
    parser.add_argument("--keep-brave", action="store_true",
                        help="leave Brave open at the end")
    parser.add_argument("--sudo-code", default=None,
                        help="verification code for the first profile that needs sudo")
    parser.add_argument("--sudo-code-file", default=None,
                        help="file the script watches for the next verification code")
    parser.add_argument("--sudo-wait", type=float, default=600.0,
                        help="seconds to wait for a code in --sudo-code-file")
    parser.add_argument("--sudo-timeout", type=float, default=90.0,
                        help="seconds to wait for the sudo page to accept the code")
    parser.add_argument("--page-timeout", type=float, default=60.0,
                        help="seconds to wait for the token form to render")
    parser.add_argument("--debug", action="store_true",
                        help="save a screenshot of every step")
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    args.scopes = [s.strip() for s in args.scopes.split(",") if s.strip()]
    if not args.scopes:
        parser.error("--scopes cannot be empty")
    if args.sudo_wait < 0 or args.sudo_timeout < 0 or args.page_timeout < 0:
        parser.error("the timeouts cannot be negative")

    a.SHOT_SUBDIR = "pat"
    a.sync_internet_time()
    a.start_log()
    path = tokens_path(args)
    data = load_tokens(path)

    if args.test or args.token:
        return run_tests(args, data, path)

    profiles = bp.load_profiles()
    if not profiles:
        a.log("no Brave profiles found.")
        return 2
    if args.profiles:
        chosen = a.choose_profiles(args.profiles, profiles)
        spec = args.profiles
    elif args.profile:
        # --profile is one profile by name/index; --profiles is the count/range
        # syntax ("3" there means profiles 1-3).
        single = bp.resolve_profile(profiles, args.profile)
        chosen = [single] if single else []
        spec = args.profile
    else:
        spec = a.ask_profile_spec(profiles) if (sys.stdin is not None
                                                and sys.stdin.isatty()) else None
        if spec is None:
            parser.error("nothing selected: use --profile, --profiles or run interactively")
        chosen = a.choose_profiles(spec, profiles)
    if not chosen:
        a.log(f"no profile matches {spec!r}.")
        return 2

    exe = bp.find_brave_exe()
    if exe is None:
        a.log("Brave executable not found (set BRAVE_EXE).")
        return 2
    a.log(f"creating tokens for {len(chosen)} profile(s); file: {path}")

    failures = 0
    for position, profile in enumerate(chosen, 1):
        a.LOG_PREFIX = f"[{position}/{len(chosen)} {profile.name!r}] "
        existing = data.get(profile.directory) or {}
        if existing.get("token") and not args.force:
            a.log(f"already has a token ({mask(existing['token'])}); --force replaces it")
            if args.retest:
                check = verify_token(existing["token"])
                apply_verification(existing, check)
                data[profile.directory] = existing
                save_tokens(path, data)
                a.log(report(profile.name, existing))
                if not check["ok"]:
                    failures += 1
            continue

        record = create_token_for_profile(args, profile, exe,
                                          f"{args.note} {profile.name}")
        if record is None:
            a.log("FAILED: no token for this profile.")
            failures += 1
            continue
        check = verify_token(record["token"])
        apply_verification(record, check)
        data[profile.directory] = record
        save_tokens(path, data)
        a.log(report(profile.name, record))
        if not check["ok"]:
            failures += 1

    a.LOG_PREFIX = ""
    a.log(f"summary: {len(chosen) - failures} ok, {failures} problem(s); "
          f"tokens in {path}")
    if not args.keep_brave:
        a.finish_brave(args)
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print("\n[codespaces] interrupted.")
        sys.exit(130)
