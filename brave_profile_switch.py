#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
brave_profile_switch.py
=======================

Opens Brave, opens the profile section (the profile menu in the toolbar) and
switches into "profile 1".

Windows only. No third-party packages: everything goes through the Win32 API
via ctypes.

Usage
-----
    python brave_profile_switch.py                 # -> profile named "1"
    python brave_profile_switch.py --profile "2"   # -> profile named "2"
    python brave_profile_switch.py --list          # show what Brave has
    python brave_profile_switch.py --dry-run       # print click points only
    python brave_profile_switch.py --direct        # no UI clicking at all
    python brave_profile_switch.py --calibrate     # tune the pixel offsets

If Brave is already running the script uses that window instead of opening a
new one (use --new-window to force a fresh window).

If the profile menu cannot be opened (a Brave update changed the toolbar
layout), the script falls back to launching Brave with --profile-directory,
which always lands in the requested profile.

Ctrl+C aborts at any point; nothing is clicked unless Brave is in the
foreground.
"""

from __future__ import annotations

import argparse
import ctypes
import json
import os
import subprocess
import sys
import time
from ctypes import wintypes
from dataclasses import dataclass
from pathlib import Path

# --------------------------------------------------------------------------- #
# Win32 plumbing
# --------------------------------------------------------------------------- #

user32 = ctypes.WinDLL("user32", use_last_error=True)
gdi32 = ctypes.WinDLL("gdi32", use_last_error=True)
kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)

EnumWindowsProc = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)

user32.EnumWindows.argtypes = (EnumWindowsProc, wintypes.LPARAM)
user32.EnumWindows.restype = wintypes.BOOL
user32.IsWindowVisible.argtypes = (wintypes.HWND,)
user32.IsWindowVisible.restype = wintypes.BOOL
user32.GetWindowTextLengthW.argtypes = (wintypes.HWND,)
user32.GetWindowTextLengthW.restype = ctypes.c_int
user32.GetWindowTextW.argtypes = (wintypes.HWND, wintypes.LPWSTR, ctypes.c_int)
user32.GetWindowTextW.restype = ctypes.c_int
user32.GetWindowRect.argtypes = (wintypes.HWND, ctypes.POINTER(wintypes.RECT))
user32.GetWindowRect.restype = wintypes.BOOL
user32.GetWindowThreadProcessId.argtypes = (wintypes.HWND, ctypes.POINTER(wintypes.DWORD))
user32.GetWindowThreadProcessId.restype = wintypes.DWORD
user32.GetForegroundWindow.restype = wintypes.HWND
user32.SetForegroundWindow.argtypes = (wintypes.HWND,)
user32.SetForegroundWindow.restype = wintypes.BOOL
user32.ShowWindow.argtypes = (wintypes.HWND, ctypes.c_int)
user32.ShowWindow.restype = wintypes.BOOL
user32.IsIconic.argtypes = (wintypes.HWND,)
user32.IsIconic.restype = wintypes.BOOL
user32.AttachThreadInput.argtypes = (wintypes.DWORD, wintypes.DWORD, wintypes.BOOL)
user32.AttachThreadInput.restype = wintypes.BOOL
user32.BringWindowToTop.argtypes = (wintypes.HWND,)
user32.BringWindowToTop.restype = wintypes.BOOL
user32.SetFocus.argtypes = (wintypes.HWND,)
user32.SetFocus.restype = wintypes.HWND
kernel32.GetCurrentThreadId.restype = wintypes.DWORD
user32.SetCursorPos.argtypes = (ctypes.c_int, ctypes.c_int)
user32.SetCursorPos.restype = wintypes.BOOL
user32.GetCursorPos.argtypes = (ctypes.POINTER(wintypes.POINT),)
user32.GetCursorPos.restype = wintypes.BOOL
user32.mouse_event.argtypes = (
    wintypes.DWORD,
    wintypes.DWORD,
    wintypes.DWORD,
    wintypes.DWORD,
    ctypes.c_size_t,
)
user32.mouse_event.restype = None
user32.keybd_event.argtypes = (wintypes.BYTE, wintypes.BYTE, wintypes.DWORD, ctypes.c_size_t)
user32.keybd_event.restype = None
user32.GetDC.argtypes = (wintypes.HWND,)
user32.GetDC.restype = wintypes.HDC
user32.ReleaseDC.argtypes = (wintypes.HWND, wintypes.HDC)
user32.ReleaseDC.restype = ctypes.c_int
gdi32.GetPixel.argtypes = (wintypes.HDC, ctypes.c_int, ctypes.c_int)
gdi32.GetPixel.restype = wintypes.DWORD

kernel32.OpenProcess.argtypes = (wintypes.DWORD, wintypes.BOOL, wintypes.DWORD)
kernel32.OpenProcess.restype = wintypes.HANDLE
kernel32.QueryFullProcessImageNameW.argtypes = (
    wintypes.HANDLE,
    wintypes.DWORD,
    wintypes.LPWSTR,
    ctypes.POINTER(wintypes.DWORD),
)
kernel32.QueryFullProcessImageNameW.restype = wintypes.BOOL
kernel32.CloseHandle.argtypes = (wintypes.HANDLE,)
kernel32.CloseHandle.restype = wintypes.BOOL

SW_RESTORE = 9
MOUSEEVENTF_LEFTDOWN = 0x0002
MOUSEEVENTF_LEFTUP = 0x0004
KEYEVENTF_KEYUP = 0x0002
VK_ESCAPE = 0x1B
PROCESS_QUERY_LIMITED_INFORMATION = 0x1000


def enable_dpi_awareness() -> None:
    """Make Win32 report physical pixels so coordinates match the screen."""
    try:
        if user32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4)):  # PER_MONITOR_AWARE_V2
            return
    except Exception:
        pass
    try:
        ctypes.WinDLL("shcore").SetProcessDpiAwareness(2)
        return
    except Exception:
        pass
    try:
        user32.SetProcessDPIAware()
    except Exception:
        pass


# --------------------------------------------------------------------------- #
# Window discovery
# --------------------------------------------------------------------------- #

def _exe_for_pid(pid: int) -> str:
    handle = kernel32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, pid)
    if not handle:
        return ""
    try:
        buf = ctypes.create_unicode_buffer(32768)
        size = wintypes.DWORD(len(buf))
        if kernel32.QueryFullProcessImageNameW(handle, 0, buf, ctypes.byref(size)):
            return buf.value
        return ""
    finally:
        kernel32.CloseHandle(handle)


def _visible_brave_windows() -> list[tuple[int, int]]:
    """Return (hwnd, area) for every visible top-level Brave window."""
    found: list[tuple[int, int]] = []

    def callback(hwnd, _lparam):
        if not user32.IsWindowVisible(hwnd):
            return True
        if user32.GetWindowTextLengthW(hwnd) == 0:
            return True
        pid = wintypes.DWORD()
        user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        if not _exe_for_pid(pid.value).lower().endswith("brave.exe"):
            return True
        rect = wintypes.RECT()
        user32.GetWindowRect(hwnd, ctypes.byref(rect))
        found.append((hwnd, max(0, rect.right - rect.left) * max(0, rect.bottom - rect.top)))
        return True

    user32.EnumWindows(EnumWindowsProc(callback), 0)
    return found


def wait_for_window(timeout: float) -> int | None:
    deadline = time.time() + timeout
    while time.time() < deadline:
        windows = _visible_brave_windows()
        if windows:
            foreground = user32.GetForegroundWindow()
            for hwnd, _area in windows:
                if hwnd == foreground:
                    return hwnd
            return max(windows, key=lambda item: item[1])[0]
        time.sleep(0.25)
    return None


def window_rect(hwnd: int) -> tuple[int, int, int, int]:
    rect = wintypes.RECT()
    user32.GetWindowRect(hwnd, ctypes.byref(rect))
    return rect.left, rect.top, rect.right, rect.bottom


def focus_window(hwnd: int) -> bool:
    """Bring the window to the foreground; return True when it really is."""
    if user32.IsIconic(hwnd):
        user32.ShowWindow(hwnd, SW_RESTORE)
        time.sleep(0.4)
    for _ in range(3):
        user32.SetForegroundWindow(hwnd)
        if user32.GetForegroundWindow() == hwnd:
            time.sleep(0.3)
            return True
        # Windows blocks SetForegroundWindow from background processes; borrowing
        # the foreground thread's input queue lifts that restriction.
        foreground = user32.GetForegroundWindow()
        foreground_tid = user32.GetWindowThreadProcessId(foreground, None)
        own_tid = kernel32.GetCurrentThreadId()
        user32.AttachThreadInput(foreground_tid, own_tid, True)
        try:
            user32.BringWindowToTop(hwnd)
            user32.SetForegroundWindow(hwnd)
            user32.SetFocus(hwnd)
        finally:
            user32.AttachThreadInput(foreground_tid, own_tid, False)
        time.sleep(0.35)
    return user32.GetForegroundWindow() == hwnd


# --------------------------------------------------------------------------- #
# Screen sampling (used to check whether the profile menu really opened)
# --------------------------------------------------------------------------- #

def screen_pixels(points: list[tuple[int, int]]) -> list[int]:
    hdc = user32.GetDC(None)
    try:
        return [gdi32.GetPixel(hdc, int(x), int(y)) for x, y in points]
    finally:
        user32.ReleaseDC(None, hdc)


def colors_differ(a: int, b: int, tolerance: int = 20) -> bool:
    if a == 0xFFFFFFFF or b == 0xFFFFFFFF:  # CLR_INVALID
        return False
    return any(abs(((a >> shift) & 0xFF) - ((b >> shift) & 0xFF)) > tolerance for shift in (0, 8, 16))


# --------------------------------------------------------------------------- #
# Input
# --------------------------------------------------------------------------- #

def click(x: int, y: int, dry_run: bool = False) -> None:
    if dry_run:
        log(f"[dry-run] would click at ({x}, {y})")
        return
    user32.SetCursorPos(int(x), int(y))
    time.sleep(0.08)
    user32.mouse_event(MOUSEEVENTF_LEFTDOWN, 0, 0, 0, 0)
    time.sleep(0.06)
    user32.mouse_event(MOUSEEVENTF_LEFTUP, 0, 0, 0, 0)


def press_escape() -> None:
    user32.keybd_event(VK_ESCAPE, 0, 0, 0)
    time.sleep(0.03)
    user32.keybd_event(VK_ESCAPE, 0, KEYEVENTF_KEYUP, 0)


# --------------------------------------------------------------------------- #
# Brave profiles
# --------------------------------------------------------------------------- #

USER_DATA_DIR = (
    Path(os.environ.get("LOCALAPPDATA", "")) / "BraveSoftware" / "Brave-Browser" / "User Data"
)


@dataclass
class Profile:
    directory: str          # on-disk folder, e.g. "Default", "Profile 4"
    name: str               # display name, e.g. "Personal", "1"

    def __str__(self) -> str:
        return f"{self.name!r} [{self.directory}]"


def read_local_state() -> dict:
    try:
        return json.loads((USER_DATA_DIR / "Local State").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def load_profiles() -> list[Profile]:
    state = read_local_state()
    cache = (state.get("profile") or {}).get("info_cache") or {}
    profiles = [Profile(directory, (info.get("name") or directory).strip())
                for directory, info in cache.items()]
    profiles.sort(key=lambda p: p.directory != "Default")  # stable: Default stays first
    return profiles


def last_used_profile() -> str | None:
    return (read_local_state().get("profile") or {}).get("last_used")


def resolve_profile(profiles: list[Profile], target: str) -> Profile | None:
    needle = target.strip().lower()
    for profile in profiles:                       # exact display name
        if profile.name.lower() == needle:
            return profile
    for profile in profiles:                       # exact folder name
        if profile.directory.lower() == needle:
            return profile
    for profile in profiles:                       # partial display name
        if needle and needle in profile.name.lower():
            return profile
    if needle.isdigit():                           # 1-based position
        index = int(needle) - 1
        if 0 <= index < len(profiles):
            return profiles[index]
    return None


def find_brave_exe() -> Path | None:
    override = os.environ.get("BRAVE_EXE")
    if override:
        path = Path(override).expanduser()
        if path.is_file():
            return path
    candidates = [
        Path(os.environ.get("PROGRAMFILES", r"C:\Program Files"))
        / "BraveSoftware/Brave-Browser/Application/brave.exe",
        Path(os.environ.get("PROGRAMFILES(X86)", r"C:\Program Files (x86)"))
        / "BraveSoftware/Brave-Browser/Application/brave.exe",
        Path(os.environ.get("LOCALAPPDATA", ""))
        / "BraveSoftware/Brave-Browser/Application/brave.exe",
    ]
    for candidate in candidates:
        if candidate.is_file():
            return candidate
    try:
        import winreg

        with winreg.OpenKey(
            winreg.HKEY_CURRENT_USER,
            r"SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\brave.exe",
        ) as key:
            path = Path(winreg.QueryValue(key, None).strip('"'))
            if path.is_file():
                return path
    except OSError:
        pass
    return None


def launch_brave(exe: Path, args: tuple[str, ...] = ()) -> None:
    subprocess.Popen([str(exe), *args], close_fds=True)


# --------------------------------------------------------------------------- #
# Helpers
# --------------------------------------------------------------------------- #

def log(message: str) -> None:
    print(f"[brave-profile] {message}", flush=True)


def menu_probe_points(avatar_x: int, avatar_y: int, args: argparse.Namespace) -> list[tuple[int, int]]:
    """A few pixels inside where the profile menu should appear."""
    top = avatar_y + args.menu_top
    return [
        (avatar_x - 60, top + 40),
        (avatar_x - 160, top + 60),
        (avatar_x - 120, top + args.header_h),
        (avatar_x - 200, top + args.header_h + args.row_h * 2),
    ]


def scan_profile_rows(avatar_x: int, avatar_y: int, window_bottom: int,
                      args: argparse.Namespace) -> list[int]:
    """Return the y centre of every profile row in the open profile menu.

    The rows are found by their small coloured avatar circles, which sit at a
    fixed distance from the menu's left edge. This is what makes the click
    independent of how tall the menu header happens to be (Brave adds a
    "Close this profile" line when the profile has more than one window).
    """
    strip_left = avatar_x - args.row_strip_dx
    strip_right = strip_left + 28
    top = avatar_y + args.menu_top
    bottom = min(window_bottom - 4, avatar_y + 600)
    if bottom <= top:
        return []

    hdc = user32.GetDC(None)
    centres: list[int] = []
    band_start: int | None = None
    try:
        for y in range(top, bottom):
            colourful = False
            for x in range(strip_left, strip_right, 3):
                colour = gdi32.GetPixel(hdc, x, y)
                if colour == 0xFFFFFFFF:  # CLR_INVALID
                    continue
                r, g, b = colour & 0xFF, (colour >> 8) & 0xFF, (colour >> 16) & 0xFF
                if max(r, g, b) - min(r, g, b) >= 40:   # saturated pixel
                    colourful = True
                    break
            if colourful:
                if band_start is None:
                    band_start = y
            elif band_start is not None:
                if y - band_start >= 12:               # avatars are ~16px tall
                    centres.append((band_start + y - 1) // 2)
                band_start = None
        if band_start is not None and bottom - band_start >= 12:
            centres.append((band_start + bottom - 1) // 2)
    finally:
        user32.ReleaseDC(None, hdc)
    return centres


# --------------------------------------------------------------------------- #
# Modes
# --------------------------------------------------------------------------- #

def show_profiles() -> int:
    profiles = load_profiles()
    if not profiles:
        log(f"No profiles found in {USER_DATA_DIR / 'Local State'}")
        return 1
    current = last_used_profile()
    log(f"{len(profiles)} profile(s) in {USER_DATA_DIR}:")
    for index, profile in enumerate(profiles, start=1):
        marker = "  <- last used" if profile.directory == current else ""
        print(f"  {index}. {profile.name:<20} directory={profile.directory}{marker}")
    return 0


def calibrate(exe: Path) -> int:
    hwnd = wait_for_window(1.0)
    if hwnd is None:
        log("Opening Brave ...")
        launch_brave(exe)
        hwnd = wait_for_window(25.0)
    if hwnd is None:
        log("Brave window not found.")
        return 1
    if not focus_window(hwnd):
        log("Warning: Brave is not in the foreground; measurements still work.")
    left, top, right, bottom = window_rect(hwnd)
    print(f"Window rect: left={left} top={top} right={right} bottom={bottom}"
          f"  size={right - left}x{bottom - top}")
    print("Hover the profile button, then a row inside the menu. Ctrl+C to stop.\n")
    print("    cursor (x, y)      dx_from_right   dy_from_top")
    try:
        while True:
            point = wintypes.POINT()
            user32.GetCursorPos(ctypes.byref(point))
            print(f"    ({point.x:5d}, {point.y:5d})      {right - point.x:6d}       {point.y - top:6d}")
            time.sleep(0.7)
    except KeyboardInterrupt:
        print("\nStopped.")
    return 0


def run(args: argparse.Namespace) -> int:
    exe = find_brave_exe()
    if exe is None:
        log("brave.exe not found. Pass the path via BRAVE_EXE or install Brave.")
        return 2

    profiles = load_profiles()
    target = resolve_profile(profiles, args.profile)
    if target is None:
        log(f"No profile matches {args.profile!r}. Available:")
        for profile in profiles:
            print(f"  - {profile.name!r} [{profile.directory}]")
        return 2
    log(f"Target profile: {target}")

    if args.direct:
        launch_brave(exe, (f"--profile-directory={target.directory}",))
        log("Brave launched straight into the target profile (no UI clicking).")
        return 0

    # 1. Open the browser (or reuse the window that is already there).
    hwnd = None if args.new_window else wait_for_window(0.5)
    if hwnd is None:
        log("Opening Brave ...")
        launch_brave(exe)
        hwnd = wait_for_window(args.timeout)
    else:
        log("Brave is already running; using its current window.")
    if hwnd is None:
        log("Brave window did not appear in time; using --profile-directory instead.")
        launch_brave(exe, (f"--profile-directory={target.directory}",))
        return 1
    if not focus_window(hwnd):
        log("Could not bring the Brave window to the foreground; not clicking blindly.")
        return 1
    left, top, right, bottom = window_rect(hwnd)
    log(f"Brave window: ({left}, {top}) - ({right}, {bottom})")

    # 2. Open the profile section.
    avatar_x = right - args.avatar_dx
    avatar_y = top + args.avatar_dy
    log(f"Clicking the profile button at ({avatar_x}, {avatar_y})")
    probe = menu_probe_points(avatar_x, avatar_y, args)
    before = screen_pixels(probe)
    click(avatar_x, avatar_y, args.dry_run)
    time.sleep(0.0 if args.dry_run else 1.0)
    after = screen_pixels(probe)
    menu_open = any(colors_differ(a, b) for a, b in zip(before, after))
    if not args.dry_run:
        log("Profile menu opened." if menu_open else "Profile menu did not open (heuristic).")

    if not menu_open and not args.dry_run:
        log("Falling back to --profile-directory. Run --calibrate if this keeps happening.")
        press_escape()
        launch_brave(exe, (f"--profile-directory={target.directory}",))
        return 1

    # 3. Enter the target profile.
    current = last_used_profile()
    # Brave lists the other profiles alphabetically by display name.
    others = sorted((profile for profile in profiles if profile.directory != current),
                    key=lambda profile: profile.name.lower())
    if args.row is not None:
        row = args.row - 1
    else:
        row = next((i for i, p in enumerate(others) if p.directory == target.directory), -1)

    if row < 0:
        log(f"{target.name!r} is already the active profile of this window; nothing to switch.")
        press_escape()
        return 0
    if row >= len(others):
        log(f"--row {args.row} is out of range; the menu has {len(others)} row(s).")
        press_escape()
        return 2

    log("Rows in the profile menu: " + ", ".join(
        f"{i + 1}) {p.name}" for i, p in enumerate(others)))
    row_x = avatar_x - args.row_click_dx

    if args.dry_run:
        row_y = avatar_y + args.menu_top + args.header_h + row * args.row_h
        log(f"[dry-run] would click {target.name!r} (row {row + 1}) at ({row_x}, {row_y})")
        return 0

    centres = scan_profile_rows(avatar_x, avatar_y, bottom, args)
    if len(centres) != len(others):
        log(f"Found {len(centres)} profile row(s) in the menu, expected {len(others)}.")
        log("Falling back to --profile-directory.")
        press_escape()
        launch_brave(exe, (f"--profile-directory={target.directory}",))
        return 1

    row_y = centres[row]
    log(f"Selecting {target.name!r} (row {row + 1}) at ({row_x}, {row_y})")
    click(row_x, row_y)
    time.sleep(2.5)

    if not args.dry_run:
        now = screen_pixels(probe)
        distance_to_closed = sum(colors_differ(a, b) for a, b in zip(before, now))
        distance_to_open = sum(colors_differ(a, b) for a, b in zip(after, now))
        if distance_to_open < distance_to_closed:
            log("The menu still looks open - the click may have missed. Try --calibrate / --row.")
            return 1
    log(f"Done: switched to profile {target.name!r}.")
    return 0


# --------------------------------------------------------------------------- #
# Entry point
# --------------------------------------------------------------------------- #

def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Open Brave, open the profile section and switch into a profile.",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("--profile", default="1",
                        help="profile name, folder name, or 1-based index")
    parser.add_argument("--list", action="store_true", help="list profiles and exit")
    parser.add_argument("--calibrate", action="store_true",
                        help="print live cursor offsets so the pixel values can be tuned")
    parser.add_argument("--direct", action="store_true",
                        help="skip the UI and launch with --profile-directory")
    parser.add_argument("--dry-run", action="store_true",
                        help="compute and print click points without clicking")
    parser.add_argument("--row", type=int, help="1-based row in the 'Other profiles' list")
    parser.add_argument("--new-window", action="store_true",
                        help="open a fresh Brave window instead of reusing the running one")
    parser.add_argument("--timeout", type=float, default=25.0,
                        help="seconds to wait for the Brave window")
    # Pixel offsets, relative to the Brave window rectangle and profile button.
    parser.add_argument("--avatar-dx", type=int, default=155,
                        help="profile button: pixels from the right window edge")
    parser.add_argument("--avatar-dy", type=int, default=65,
                        help="profile button: pixels from the top window edge")
    parser.add_argument("--menu-top", type=int, default=23,
                        help="menu top: pixels below the profile button")
    parser.add_argument("--header-h", type=int, default=247,
                        help="distance from the menu top to the first profile row")
    parser.add_argument("--row-h", type=int, default=30,
                        help="row height used by --dry-run")
    parser.add_argument("--row-click-dx", type=int, default=140,
                        help="row click x: pixels left of the profile button")
    parser.add_argument("--row-strip-dx", type=int, default=291,
                        help="x of the profile-row avatars, left of the profile button")
    args = parser.parse_args(argv)

    enable_dpi_awareness()

    if args.list:
        return show_profiles()

    exe = find_brave_exe()
    if exe is None:
        log("brave.exe not found.")
        return 2

    if args.calibrate:
        return calibrate(exe)

    return run(args)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print("\nInterrupted.")
        sys.exit(130)
