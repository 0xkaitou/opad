#!/usr/bin/env python3
"""Check Fold Android Compose views for motion outside the stock Omarchy motion contract.

Mirrors iPad scripts/check-motion.py:
- Forbids bouncy/elastic springs and Material sheets/dialogs outside stock Omarchy leaves.
- Forbids ad-hoc hardcoded `tween(...)` / `CubicBezierEasing(...)` outside `StockMotionCompose.kt`.
- Requires `StockMotionCompose.kt` to source curves and durations from Rust `uiMotionSpec(...)`.
- Requires key animated surfaces (MainActivity, Overlays, DockView, WallpaperBackdrop, Waybar,
  WindowStage, AppGridOverlay, LockScreenOverlay, DockTerminalArrow) to consume `StockMotionCompose`
  (or `uiMotionSpec`) rather than un-animated pops.
"""
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1]
src_root = root / "android/app/src/main/java/org/omarchypad/shell"

if not src_root.is_dir():
    sys.exit(f"missing Android source directory: {src_root}")

forbidden_global = re.compile(
    r"\bspring\s*\("
    r"|\bModalBottomSheet\b"
    r"|\bBottomSheetScaffold\b"
    r"|\bAlertDialog\s*\("
)

ad_hoc_motion = re.compile(
    r"\btween\s*[<(]"
    r"|\bCubicBezierEasing\s*\("
    r"|\bkeyframes\s*[<(]"
)

errors = []

for kt in sorted(src_root.glob("*.kt")):
    text = kt.read_text()
    rel = kt.relative_to(root)
    for m in forbidden_global.finditer(text):
        line = text.count("\n", 0, m.start()) + 1
        errors.append(f"{rel}:{line}: forbidden Android motion or Material sheet: {m[0]}")
    if kt.name != "StockMotionCompose.kt":
        for m in ad_hoc_motion.finditer(text):
            line = text.count("\n", 0, m.start()) + 1
            errors.append(
                f"{rel}:{line}: ad-hoc animation spec outside StockMotionCompose.kt: {m[0]}"
            )

stock_kt = src_root / "StockMotionCompose.kt"
if not stock_kt.is_file():
    errors.append("missing android/app/src/main/java/org/omarchypad/shell/StockMotionCompose.kt")
else:
    s = stock_kt.read_text()
    if "uiMotionSpec(" not in s:
        errors.append("StockMotionCompose.kt must call Rust uiMotionSpec(reduceMotion)")
    for leaf in (
        "layersIn",
        "layersOut",
        "fadeLayersIn",
        "fadeLayersOut",
        "notificationIn",
        "notificationOut",
        "dockTuckOut",
        "dockTuckIn",
        "dockHover",
        "barPress",
        "barPanelIn",
        "barPanelOut",
        "wallpaperCut",
        "workspaceSlide",
        "arrowIn",
        "onboardingBob",
        "windows",
        "lockShake",
    ):
        if leaf not in s:
            errors.append(f"StockMotionCompose.kt missing StockMotion leaf: {leaf}")

required_consumers = [
    ("MainActivity.kt", "StockMotionCompose"),
    ("Overlays.kt", "StockMotionCompose"),
    ("DockView.kt", "StockMotionCompose"),
    ("WallpaperBackdrop.kt", "StockMotionCompose"),
    ("Waybar.kt", "StockMotionCompose"),
    ("WindowStage.kt", "StockMotionCompose"),
    ("AppGridOverlay.kt", "StockMotionCompose"),
    ("LockScreenOverlay.kt", "StockMotionCompose"),
    ("DockTerminalArrow.kt", "StockMotionCompose"),
    ("ScreensaverOverlay.kt", "StockMotionCompose"),
    ("CalendarPopup.kt", "StockMotionCompose"),
    ("BarPanels.kt", "StockMotionCompose"),
    ("OSDView.kt", "StockMotionCompose"),
    ("ClipboardModal.kt", "StockMotionCompose"),
    ("QuickKeysBar.kt", "StockMotionCompose"),
    ("EmojiPickerModal.kt", "StockMotionCompose"),
]

for filename, token in required_consumers:
    path = src_root / filename
    if not path.is_file():
        errors.append(f"missing required animated Fold surface: {filename}")
        continue
    if token not in path.read_text():
        errors.append(f"{path.relative_to(root)} must consume {token} for stock Omarchy motion")

if errors:
    sys.exit("\n".join(errors))

count = len(list(src_root.glob("*.kt")))
print(f"check-android-motion: OK ({count} Kotlin files verified)")
