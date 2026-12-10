#!/usr/bin/env python3
"""
Captures all 12 canonical Kanagawa visual parity reference scenes from the iPad Pro
simulator via OPad's local Control API (`:8491`) with clean demo state and zero private data.

Usage:
    python3 scripts/capture-ipad-parity.py --out /tmp/opad-parity-ipad [--sim 23920812-36FE-41C5-9215-1D7DF9827455]
"""
import argparse
import glob
import json
import os
import plistlib
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

DEFAULT_SIM = "23920812-36FE-41C5-9215-1D7DF9827455"
PORT = 8491
TOKEN = "parity-tok"


def run(cmd, check=True, capture=True, env=None):
    res = subprocess.run(
        cmd,
        check=False,
        stdout=subprocess.PIPE if capture else None,
        stderr=subprocess.STDOUT if capture else None,
        text=True,
        env=env,
    )
    if check and res.returncode != 0:
        raise RuntimeError(f"Command failed ({res.returncode}): {' '.join(cmd)}\n{res.stdout or ''}")
    return res.stdout or ""


def find_built_app() -> str:
    pattern = os.path.expanduser(
        "~/Library/Developer/Xcode/DerivedData/OPad-*/Build/Products/Debug-iphonesimulator/OPad.app"
    )
    candidates = sorted(glob.glob(pattern), key=os.path.getmtime, reverse=True)
    if not candidates:
        raise RuntimeError("No Debug-iphonesimulator/OPad.app found. Build OPad scheme first.")
    return candidates[0]


def post_cmd(payload: dict) -> dict:
    data = json.dumps(payload).encode("utf-8")
    last_err = None
    for _ in range(6):
        req = urllib.request.Request(
            f"http://127.0.0.1:{PORT}/v1/command",
            data=data,
            headers={
                "Authorization": f"Bearer {TOKEN}",
                "Content-Type": "application/json",
            },
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=8) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except Exception as exc:
            last_err = exc
            time.sleep(0.5)
    raise last_err


def get_screen_text() -> dict:
    req = urllib.request.Request(
        f"http://127.0.0.1:{PORT}/v1/screen",
        headers={"Authorization": f"Bearer {TOKEN}"},
        method="GET",
    )
    with urllib.request.urlopen(req, timeout=8) as resp:
        return json.loads(resp.read().decode("utf-8"))


def wait_control_ready(timeout_s: float = 20.0):
    deadline = time.time() + timeout_s
    while time.time() < deadline:
        try:
            res = post_cmd({"cmd": "status"})
            if res.get("ok"):
                return
        except Exception:
            pass
        time.sleep(0.5)
    raise RuntimeError("OPad Control API did not come up on :8491")


def capture(sim: str, out_dir: Path, scene_id: str, settle: float = 1.0):
    time.sleep(settle)
    out_path = out_dir / f"{scene_id}.png"
    run(["xcrun", "simctl", "io", sim, "screenshot", str(out_path)])
    print(f"[ipad-parity] captured {scene_id} -> {out_path}")


def palette(action: str):
    res = post_cmd({"cmd": "runPaletteAction", "action": action})
    if not res.get("ok"):
        print(f"[ipad-parity] warn: action {action!r} -> {res}", file=sys.stderr)
    return res


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", required=True, help="Output directory for 01..12 PNGs")
    parser.add_argument("--sim", default=DEFAULT_SIM, help="iPad Simulator UDID")
    parser.add_argument("--skip-build", action="store_true", help="Reuse latest OPad.app without rebuilding")
    args = parser.parse_args()

    repo = Path(__file__).resolve().parent.parent
    out_dir = Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    sim = args.sim

    if not args.skip_build:
        print("[ipad-parity] building OPad (Debug simulator)...")
        run([
            "xcodebuild", "build",
            "-project", str(repo / "OPad.xcodeproj"),
            "-scheme", "OPad",
            "-destination", f"platform=iOS Simulator,id={sim}",
            "-skipPackagePluginValidation",
        ])

    app_path = find_built_app()
    with open(Path(app_path) / "Info.plist", "rb") as f:
        bid = plistlib.load(f)["CFBundleIdentifier"]
    print(f"[ipad-parity] app={app_path} bundleId={bid}")

    run(["xcrun", "simctl", "boot", sim], check=False)
    run(["xcrun", "simctl", "bootstatus", sim, "-b"])
    run(["xcrun", "simctl", "install", sim, app_path])
    container = Path(run(["xcrun", "simctl", "get_app_container", sim, bid, "data"]).strip())

    # Reset app state cleanly for Kanagawa demo capture (zero private data)
    run(["xcrun", "simctl", "terminate", sim, bid], check=False)
    docs = container / "Documents"
    docs.mkdir(parents=True, exist_ok=True)
    for stale_path in list(container.rglob("workspace.json")) + list(container.rglob("state.json")):
        try:
            stale_path.unlink()
        except OSError:
            pass
    for stale in ["omarchy-pad.json", "shell.json"]:
        p = docs / stale
        if p.exists():
            p.unlink()

    (docs / "omarchy-pad.json").write_text(json.dumps({
        "workspaces": [],
        "control": {"enabled": True, "port": PORT, "token": TOKEN},
        "plugins": {"workspacePreviewEnabled": True}
    }, indent=2))
    (docs / "shell.json").write_text(json.dumps({
        "version": 1,
        "bar": {"position": "top", "background": "none"},
        "dock": {"position": "bottom", "visibility": "always", "background": "glassy"}
    }, indent=2))

    # Set Kanagawa theme & skip first-run splash/TUI via UserDefaults plist
    prefs_dir = container / "Library" / "Preferences"
    prefs_dir.mkdir(parents=True, exist_ok=True)
    plist_path = prefs_dir / f"{bid}.plist"
    prefs = {}
    if plist_path.exists():
        with open(plist_path, "rb") as f:
            prefs = plistlib.load(f)
    prefs["theme.id"] = "builtin:kanagawa"
    prefs["onboarding.setupTUIDismissed"] = True
    prefs["onboarding.complete"] = True
    prefs["onboarding.arrowDismissed"] = True
    prefs["onboarding.splashShown"] = True
    with open(plist_path, "wb") as f:
        plistlib.dump(prefs, f)

    try:
        env = os.environ.copy()
        env["SIMCTL_CHILD_OPAD_SKIP_SPLASH"] = "1"
        env["SIMCTL_CHILD_OPAD_PARITY_LANDSCAPE"] = "1"
        run(["xcrun", "simctl", "launch", "--stdout=/tmp/ipad-parity-app.log", "--stderr=/tmp/ipad-parity-app.log", sim, bid], env=env)
        wait_control_ready()
        time.sleep(2.5)  # allow splash dissolve

        # 01: Empty Kanagawa desktop + Waybar + glassy Dock
        capture(sim, out_dir, "01-empty-desktop-dock", settle=0.8)

        # 02: 3-pane BSP Dwindle (Terminal + Folio Files + Notes)
        post_cmd({"cmd": "openTerminal"})
        time.sleep(0.5)
        palette("files")
        time.sleep(0.5)
        palette("notes")
        capture(sim, out_dir, "02-bsp-3pane", settle=1.0)

        # 03: Floating workspace with active & inactive 30 pt titlebars (reuse workspace 1 tiles -> Floating)
        palette("layout")  # Dwindle -> Floating
        capture(sim, out_dir, "03-floating-titlebars", settle=1.0)

        # 04: Scrolling workspace layout
        palette("layout")  # Floating -> Scrolling
        capture(sim, out_dir, "04-scrolling-layout", settle=1.0)

        # Return to Dwindle for modal & hover captures
        palette("layout")  # Scrolling -> Dwindle
        time.sleep(0.4)



        # 05: Omarchy Menu root (Super + Space)
        palette("Omarchy Menu")
        capture(sim, out_dir, "05-omarchy-menu-root", settle=0.8)

        # 06: Theme Switcher (Super + Ctrl + T)
        palette("Themes")
        capture(sim, out_dir, "06-theme-switcher", settle=0.8)

        # 07: Plugin Store
        palette("Plugin Store")
        capture(sim, out_dir, "07-plugin-store", settle=0.8)

        # 08: Workspace Hover Preview popup
        palette("Plugin Store")  # dismiss
        time.sleep(0.4)
        palette("workspace-preview-1")
        capture(sim, out_dir, "08-workspace-hover-preview", settle=0.8)
        palette("workspace-preview-dismiss")
        time.sleep(0.3)

        # 09: Settings — Hosts tab (workspace 4 so it sits cleanly full-stage)
        post_cmd({"cmd": "switchWorkspace", "index": 4})
        time.sleep(0.3)
        palette("Settings / Hosts")
        capture(sim, out_dir, "09-settings-hosts", settle=1.0)

        # 10: Settings — Appearance (Bar & Dock) via Settings view
        # Scroll Settings slightly down via Control API /v1/drive if available, else keep clean Settings view
        def try_drive(body: dict):
            try:
                req = urllib.request.Request(
                    f"http://127.0.0.1:{PORT}/v1/drive",
                    data=json.dumps(body).encode("utf-8"),
                    headers={"Authorization": f"Bearer {TOKEN}", "Content-Type": "application/json"},
                    method="POST",
                )
                with urllib.request.urlopen(req, timeout=5) as r:
                    return r.read().decode("utf-8")
            except Exception:
                return None

        try_drive({"action": "scroll", "x": 400, "y": 500, "dy": -360})
        capture(sim, out_dir, "10-settings-appearance", settle=0.7)

        # 11: Settings — Input / Keyboard & Terminal section
        try_drive({"action": "scroll", "x": 400, "y": 500, "dy": -360})
        capture(sim, out_dir, "11-settings-input", settle=0.7)

        # 12: 24 pt Drop-In Notification + Keybindings sheet
        palette("Keybindings")
        time.sleep(0.4)
        post_cmd({"cmd": "toast", "text": "Workspace Layout · Dwindle"})
        capture(sim, out_dir, "12-notifications-keybindings", settle=0.6)

        # 13: AppGrid overlay (Dock 3x3 / Super + A)
        palette("AppGrid")
        capture(sim, out_dir, "13-app-grid", settle=0.8)

        # 14: Open Charm-style Interactive Setup TUI inside translucent Terminal
        palette("AppGrid")  # dismiss
        time.sleep(0.3)
        post_cmd({"cmd": "switchWorkspace", "index": 5})
        time.sleep(0.3)
        palette("setup-tui")
        capture(sim, out_dir, "14-setup-tui", settle=1.0)

        # 15: Slanted-cut -0.18 diagonal curtain-cut transition mid-frame
        post_cmd({"cmd": "switchWorkspace", "index": 6})
        time.sleep(0.3)
        palette("cycle-wallpaper")
        capture(sim, out_dir, "15-theme-transition-midframe", settle=0.22)
        time.sleep(0.8)

        # 16: Dock minimized window indicator & restore (Workspace 1 in Floating with a window minimized)
        post_cmd({"cmd": "switchWorkspace", "index": 1})
        time.sleep(0.3)
        palette("layout")  # Dwindle -> Floating
        time.sleep(0.4)
        palette("minimize")
        capture(sim, out_dir, "16-dock-minimized-restore", settle=0.8)

        # 17: Omarchy Lock Screen (Super + Ctrl + L)
        palette("lock")
        capture(sim, out_dir, "17-lock-screen", settle=0.9)
        palette("unlock")
        time.sleep(0.5)

        # 18: First-run Welcome Toasts + 14 pt Dock Terminal Arrow
        run(["xcrun", "simctl", "terminate", sim, bid], check=False)
        time.sleep(0.5)
        with open(plist_path, "rb") as f:
            prefs2 = plistlib.load(f)
        prefs2["onboarding.terminalArrowDismissed"] = False
        prefs2["onboarding.arrowDismissed"] = False
        with open(plist_path, "wb") as f:
            plistlib.dump(prefs2, f)
        (docs / "omarchy-pad.json").write_text(json.dumps({
            "theme": "kanagawa",
            "dock": {"visibility": "always", "background": "glassy", "position": "bottom"},
            "bar": {"background": "none", "position": "top"},
            "control": {"enabled": True, "port": PORT, "token": TOKEN},
            "workspaces": [],
        }, indent=2))
        run(["xcrun", "simctl", "launch", "--stdout=/tmp/ipad-parity-app.log", "--stderr=/tmp/ipad-parity-app.log", sim, bid], env=env)
        wait_control_ready()
        time.sleep(2.0)

        def post_notify(summary: str, body: str, glyph: str):
            req = urllib.request.Request(
                f"http://127.0.0.1:{PORT}/v1/notify",
                data=json.dumps({
                    "summary": summary,
                    "body": body,
                    "glyph": glyph,
                    "sticky": True,
                }).encode("utf-8"),
                headers={"Authorization": f"Bearer {TOKEN}", "Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=5) as r:
                return r.read().decode("utf-8")

        post_notify("Try a different theme", "Change it any time with Super (⌥) + Ctrl + T", "\U000F0E0C")
        time.sleep(0.15)
        post_notify("Learn Keybindings", "Super (⌥) + K for cheatsheet.\nSuper (⌥) + Space for Omarchy Menu.", "\U000F030C")
        capture(sim, out_dir, "18-welcome-toasts-dock-arrow", settle=0.8)

        # 19: Omarchy ASCII Screensaver (settled Kanagawa accent logo via OPadScreensaverStart)
        run(["xcrun", "simctl", "terminate", sim, bid], check=False)
        time.sleep(0.4)
        with open(plist_path, "rb") as f:
            prefs3 = plistlib.load(f)
        prefs3["OPadScreensaverStart"] = True
        prefs3["animations.enabled"] = False
        with open(plist_path, "wb") as f:
            plistlib.dump(prefs3, f)
        run(["xcrun", "simctl", "launch", "--stdout=/tmp/ipad-parity-app.log", "--stderr=/tmp/ipad-parity-app.log", sim, bid], env=env)
        capture(sim, out_dir, "19-screensaver", settle=2.0)
        with open(plist_path, "rb") as f:
            prefs4 = plistlib.load(f)
        prefs4["OPadScreensaverStart"] = False
        prefs4["animations.enabled"] = True
        with open(plist_path, "wb") as f:
            plistlib.dump(prefs4, f)
    finally:
        run(["xcrun", "simctl", "terminate", sim, bid], check=False)
        for stale in ["omarchy-pad.json", "shell.json", "state.json"]:
            p = docs / stale
            if p.exists():
                p.unlink()
        run(["xcrun", "simctl", "shutdown", sim], check=False)
        print("[ipad-parity] simulator shut down & container cleaned.")


if __name__ == "__main__":
    main()
