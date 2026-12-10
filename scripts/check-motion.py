#!/usr/bin/env python3
"""Check OPad views for transitions outside the stock Omarchy motion table.

One owner-approved exception exists: the classic horizontal workspace slide. It is an x-offset animation
(StockMotion.workspaceSlide, 240 ms quint ease-out) over a persistent tile strip, not a `.slide` transition, so
the patterns below still forbid every other slide, spring, sheet or popover.

A second approved leaf: StockMotion.barPress, the upstream WidgetButton press feedback (glyph scale 0.9,
160 ms, bezier 0.23/1/0.32/1). It is a `.timingCurve` scale on the glyph only, so no pattern above matches it.

A third approved leaf: StockMotion.dockHover, the upstream dock icon hover grow (scale 1.15, 120 ms OutCubic,
anchored on the dock's edge; DockWindow.qml). Also a `.timingCurve` scale on the icon only.

A fourth approved leaf: StockMotion.barPanelIn/barPanelOut, the upstream bar panel PopupCard morph (opacity plus
scale 0.97 -> 1 anchored on the bar icon, 180 ms in / 120 ms out, Style.easeOut). A `.timingCurve` on the card only.

A fifth approved leaf: StockMotion.dockTuckOut/dockTuckIn/dockShift, the upstream dock auto-hide slide (51 pt offset
past the edge, 156 ms out / 180 ms in, OutCubic) and the 150 ms neighbour shift while an icon is dragged. All are
`.timingCurve` offsets on the dock body, so no pattern above matches them.

A sixth approved leaf: StockMotion.coverOut, the upstream startup cover fade (`startup-cover.qml`, 420 ms OutCubic).

A seventh approved leaf: StockMotion.powerBarFill, the upstream power panel battery bar fill (Behavior on width, 320 ms
Easing.OutCubic; plugins/panels/power/Panel.qml barFill). A `.timingCurve` on the fill width only.

An eighth approved leaf: StockMotion.splashSweep, the startup cover's progress bar filling across the boot dwell
(SplashModel.sweep: 0.15 -> 0.72 -> 0.94 -> 1, ease in-out). A `.timingCurve` on the bar fill width only.

A ninth approved leaf: StockMotion.splashReveal, the splash-to-desktop lens-focus reveal (1100 ms, timingCurve 0.22, 1,
0.36, 1, no bounce): the cover fades, blurs to 20 and lifts to 1.04 while the desktop racks from a soft blur and 0.98
scale into focus. Reduce Motion cuts. On first boot the welcome toasts follow 1.5 s after it settles and the Dock
Terminal arrow rises in (StockMotion.arrowIn, below) at 1.75 s. The cinematic reveal is the first boot's alone:
later launches lift the cover with StockMotion.splashQuickFade (220 ms, the coverOut curve, opacity only).

A tenth approved leaf: StockMotion.notificationIn/notificationOut, Omarchy 4.6 notification cards
(notifications/Service.qml:469-474): a card drops 24 pt into place while fading in over 250 ms (arriveDuration,
Style.easeOut 0.22, 1, 0.36, 1) and rises 24 pt away while fading out over 200 ms (leaveDuration). A `.modifier`
transition (offset and opacity) on each card and deck, NotificationArrival. The first-boot welcome toasts post 140 ms
apart. Reduce Motion: no travel, a cut.

An eleventh approved leaf: StockMotion.arrowIn, the first-boot Dock Terminal arrow's entrance: it rises 14 pt out of the
Dock's edge while fading in, 420 ms on the same curve (DockTerminalArrow.entrance, a `.modifier` transition); it
leaves with a plain fade. Reduce Motion: no travel, a cut.

A twelfth approved leaf: StockMotion.wallpaperCut, the Omarchy 4.6 slanted diagonal wallpaper curtain-cut
(`Background.qml:595-612`, `BackgroundIntro.qml:248-255`): the incoming wallpaper opens symmetrically outward from a
`-0.18` slanted centre line over 840 ms (`Easing.OutCubic`, bezier `0.33, 1, 0.68, 1`). A `.timingCurve` on
`SlantedCutShape.progress` only. Reduce Motion: instant swap, no outgoing retention.
"""
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1]
unsupported = re.compile(
    r"\.(?:spring|interactiveSpring|interpolatingSpring|bouncy|snappy|slide|sheet|popover)\b"
    r"|\.move\s*\(\s*edge\s*:|\bNavigationStack\s*[({]"
)
errors = []
for source in sorted((root / "App").rglob("*.swift")):
    contents = source.read_text()
    for match in unsupported.finditer(contents):
        line = contents.count("\n", 0, match.start()) + 1
        errors.append(f"{source.relative_to(root)}:{line}: unsupported panel or window motion: {match[0]}")
if errors:
    sys.exit("\n".join(errors))

motion = (root / "App" / "StockMotion.swift").read_text()
if "workspaceSlide" not in motion:
    sys.exit("App/StockMotion.swift: the approved workspaceSlide animation is missing")
if "dockHover" not in motion:
    sys.exit("App/StockMotion.swift: the approved dockHover animation is missing")
if "barPanelIn" not in motion or "barPanelOut" not in motion:
    sys.exit("App/StockMotion.swift: the approved barPanelIn/barPanelOut animations are missing")
if "dockTuckOut" not in motion or "dockTuckIn" not in motion or "dockShift" not in motion:
    sys.exit("App/StockMotion.swift: the approved dockTuckOut/dockTuckIn/dockShift animations are missing")
if "splashReveal" not in motion or "splashQuickFade" not in motion:
    sys.exit("App/StockMotion.swift: the approved splashReveal/splashQuickFade animations are missing")
if "notificationIn" not in motion or "notificationOut" not in motion or "arrowIn" not in motion:
    sys.exit("App/StockMotion.swift: the approved notificationIn/notificationOut/arrowIn animations are missing")
if "powerBarFill" not in motion:
    sys.exit("App/StockMotion.swift: the approved powerBarFill animation is missing")
if "barPress" not in motion:
    sys.exit("App/StockMotion.swift: the approved barPress animation is missing")
if "wallpaperCut" not in motion:
    sys.exit("App/StockMotion.swift: the approved wallpaperCut animation is missing")
