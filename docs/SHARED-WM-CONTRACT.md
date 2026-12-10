# Shared window-manager contract

The window logic of OPad is kept in `Core/` as pure Swift (CoreGraphics + Foundation only) so another shell, for example
an Android/Kotlin desktop mode, can port it line for line. This file is the portable spec; the Swift files and
`Tests/*Tests.swift` are the reference implementation and the conformance vectors.

Upstream reference: `basecamp/omarchy` (default branch `quattro`), v4.6.0-rc1 (2026-11-27), stable v4.5.0.
Ports of `default/hypr/workspace-modes.lua`, `shell/plugins/dock/DockModel.js` and `config/omarchy/shell.json`.

All geometry is in points, y grows downward, `area` is the workspace rectangle (below the bar, inside the outer gap).

## 1. Layout modes (per workspace)

`WorkspaceLayoutMode`: `tiling` (upstream `dwindle`) | `floating` | `scrolling` (see section 9). The cycle order is tiling, floating, scrolling.
Cycle forward/back (upstream SUPER+L / SUPER+ALT+L). Default is set by `wm.workspaceLayout` (`"tiling"` | `"floating"`).
Tiled -> floating keeps the BSP tree untouched, so floating -> tiled restores it. Fullscreen and monocle are cleared on float.

## 2. Floating geometry (`Core/FloatingLayout.swift`)

| constant | value | meaning |
|---|---|---|
| titlebarHeight | 30 | every floating window has a titlebar drawn above its frame |
| cascadeStep | 36 | new windows step down and right from centre |
| cascadeSlots | 4 | step index wraps modulo 4 |
| inPlaceInset | 10 | a window floated out of tiling keeps its spot, drawn in by this |
| loneShare | 0.8 | a window filling more than 80% in both axes is re-centred instead |
| openSize | min(1100, 0.64 w) x min(760, 0.68 h) | floored to whole points |
| minSize | 160 x 100 | |
| resize keys | 100 (25 fine, 300 coarse) | grows right/bottom edges |

Rules:
- `openFrame(area, i)`: centred size, offset `(i mod 4) * 36` on both axes, then clamped.
- `floatedFrame(spot, area, i)`: if `area` wholly contains `spot` and it does not fill > 80% both ways, result is
  `spot` inset 10 on all sides and lowered by 30 (`x+10, y+10+30, w-20, h-20-30`); else `openFrame`.
- `clamped(frame, area)`: size within `[minSize, area]`, origin inside the area, `y >= area.minY + 30` so the titlebar stays reachable.
- `resized(frame, edge, delta, area)`: moves the named edge(s), the opposite edge stays put, `minSize` honoured, then clamped.
- `raised(id, order)`: moves id to the end (front). `order` is back-to-front.
- `cycled(current, order, backwards)`: next/previous id, wrapping; one window returns itself, none returns nil.

## 3. Floating state (`Core/FloatingWorkspace.swift`)

```json
{ "layoutMode": "floating",
  "floating": { "frames": {"<uuid>": {"x":0,"y":0,"w":0,"h":0}}, "order": ["<uuid>"], "minimized": ["<uuid>"], "opened": 2 } }
```
`opened` feeds the cascade index. Minimized windows stay in `order`/`frames` but are not drawn; only the dock restores them.
Operations: `setMode`, `floatingFrames`, `floatNewTile`, `raiseFloating`, `setFloatingFrame`, `setMinimized`, `pruneFloating`.

## 4. Dock (`Core/DockModel.swift`)

```json
"dock": { "position": "bottom", "visibility": "first-app", "pinned": ["terminal","web","notes","pencil","settings"] }
```
- `position`: top | bottom | left | right (default bottom, invalid -> bottom).
- `visibility`: `always` | `first-app` (default; tucks once the workspace has a window) | `hidden` (only while the pointer/finger is at its edge) | `off`. Legacy `autohide: true` -> `hidden`.
- A fullscreen/maximized window tucks the dock regardless (`off` never shows). `isTucked(visibility, occupied, fullscreen, revealed)`.
- Icon 36 inset 6 -> slot 48; slots touch (no slab, no padding); gap 3 off the edge; reserved thickness 51 (gap + slot). `frame(position, count, bounds)` centres the slot strip (count apps + 1 leading apps slot) on its edge, `gap` inset. Starting apps pulse to opacity 0.7 (`pulseOpacity`).
- Slot 0 is always the **apps slot**: a drawn 3x3 grid of 7 pt squares, 3 pt apart, in `fg`. Click opens the launcher (Command palette); right-click / long-press opens dock settings (Position: Bottom / Left / Right, Visibility: Always / First App / Hidden / Off).
- App icons: a sharp 0 px 32 pt badge in a theme ANSI colour per app (`DockGlyph.badgeANSI`) with its Nerd Font glyph in `bg`, ink scaled to 22 pt from measured metrics (`DockGlyph.fontSize`). Pointer hover scales an icon 1.15x over 120 ms OutCubic, anchored on the dock's edge (`hoverScale`).
- Behind the icons is a theme-`bg` mist that fades toward the screen and dissolves past both ends; no outline, no running underline, minimized apps not dimmed. Right-click / long-press an app opens the stock 0 px popup menu (`New Window` and `Quit` only while running, `Keep in Dock` / `Remove from Dock`).
- `nearestEdge(x, y, w, h, excluded: top)`: drag snap, never the bar's edge.
- `items(pinned, windows)`: pinned launchers first (`running` = open windows of that kind), then running windows of unpinned kinds. Minimized windows always appear.
- Pin ids drop a `.desktop` suffix, are trimmed and de-duplicated.
- **The dock works on every workspace, tiled or floating.** `occupied(isFloating, tileCount, visibleFloating)`: tiled = any tile in the tree; floating = any non-minimized window (only-minimized counts as empty). `first-app` therefore shows on any empty workspace and tucks to the edge handle once a window opens; the dock toggle (⌥⌃D) or tapping the handle reveals it anywhere.
- **`always` reserves its edge** for windows of both layouts: `contentBounds(bounds, position, visibility, tucked)` shrinks the window area by `thickness` on the dock's edge. Other visibilities overlay and reserve nothing. Fullscreen/monocle/scratchpad tuck the dock and give the space back.
- Persistence: `setting(visibility:in:)` / `setting(position:in:)` change one key, keep `pinned`, and drop legacy `autohide`. Default layout for new workspaces is `wm.workspaceLayout` (`tiling` | `floating`).
- Menu (Setup): Layout (Tiling / Floating for this workspace, Default: Tiling / Floating) and Dock (Visibility, Position); System has a local "Lock OPad" next to the host-session Lock.

## 5. Keybind semantics (upstream -> OPad, to be mapped per platform)

SUPER+L cycle layout; SUPER+T toggle float; SUPER+O pop out (float + pin); SUPER+M minimize to dock;
ALT+TAB cycle windows; SUPER+arrows/drag move; SUPER+resize keys resize. OPad maps SUPER to its leader/⌥ chords; see `KeybindingsCatalog`.

## 6. Portability flags

`Core/` is UIKit/SwiftUI-free except **`KeybindingsCatalog.swift`** and **`VoiceDictationModel.swift`**, which import UIKit/SwiftUI
and are NOT part of the portable surface. Everything else compiles against Foundation + CoreGraphics only.
Theme tokens are the Omarchy `colors.toml` keys (see `Core/Theme*.swift`).

## 7. Lock screen (`Core/LockScreenModel.swift`)

Upstream 4.6 `shell/plugins/lock`: blurred wallpaper, one centred 381x67 field, 3 pt border (`border-active`, `border-error` on failure),
placeholder, masked dots, Escape / Ctrl+U clears, wrong answer shakes 250 ms (x: -14, 12, -8, 4, 0 for 45/65/55/45/40 ms).

```json
"lock": { "afterMinutes": 10, "biometric": true, "lockOnScreensaverWake": false, "pinHash": "<hex>", "pinSalt": "<uuid>" }
```
- Phases: `unlocked -> locked -> checking -> (unlocked | failed -> locked)`. `blocksInput` is true in every phase but `unlocked`: the host must drop
  hotkeys, gestures, control/IPC commands and keystrokes aimed at windows underneath.
- `methods(config, biometricAvailable)`: `[biometric]` when requested and the device can; `[pin]` when a PIN hash is set; else `[quick]` (tap / any key).
  Nothing is gated unless the owner configured it.
- Effects the host performs: `requestBiometric` (platform prompt with device-credential fallback), `verifyPIN(pin)`; it answers with
  `biometricResult(success, cancelled)` / `pinResult(success)`. Cancel is not a failure.
- PIN: digits only, max 12, stored as `hex(SHA256(salt + ":" + pin))`. 5 consecutive failures start a 30 s cooldown.
- `LockIdle.shouldLock(lastActivity, now, afterMinutes, alreadyLocked)`: 0/nil = never.
- Android mapping: BiometricPrompt for `requestBiometric`; same JSON, same state machine.

## 8. Planned sections

Mode-state persistence.

## 9. Scrolling layout (`Core/ScrollingLayout.swift`)

Stateless horizontal strip. Every tile is a column `0.49` of the area width (upstream `column_width = 0.49`) at full area height, except a lone tile, which fills the whole area (no stuck half-width window); columns keep tree order.
The focused column is centred; the strip offset is clamped so no gutter shows at either end (a deliberate OPad deviation: Hyprland leaves a gutter).
Columns outside the area are `hidden` (kept alive, not drawn). `move(left/right)` swaps the focused column with its neighbour; up/down do nothing.
Entering scrolling clears pop-outs, monocle and fullscreen; the BSP tree is untouched, so scrolling -> tiling restores it. Max 8 columns (same cap as tiling).
No manual drag-scroll yet: focus navigation moves the strip.

## 10. Pop-out (single-window float on a tiled workspace) (`Core/WindowPopout.swift`)

Upstream `SUPER+T` float toggle and `SUPER+O` pop out (float + pin). A popped-out tile stays in the BSP tree, but `tiledRoot` skips it, so the remaining tiles reflow without a hole and tucking it restores its old slot.
`Workspace.popouts: PopoutState?` holds `frames`, `order` (back to front) and `pinned`. Pop-out only works in `tiling` mode; entering floating absorbs the frames, entering scrolling drops them.
Pinned pop-outs follow the user across workspaces (`PopoutLayer.placements`): other workspaces' pinned ones draw first, then the active workspace's own. Fullscreen hides all; monocle keeps pinned only.
Chrome: the same 30 pt titlebar as floating windows, with pin and tuck buttons instead of minimize.

**Keybind conflict resolution.** OPad's plain `⌥T` is Themes and `⌥O` is Notes, so Notes keeps `⌥O` and the pop-out chords carry Control:
`⌥⌃T` float / tuck the focused window, `⌥⌃O` pin / unpin it (pin = float + follow across workspaces). The Android port should keep the same chords where its modifier is free.

## 11. Pointer drag (`Core/WindowPointerDrag.swift`)

Hold the WM modifier (Option) and drag anywhere on a floating or popped-out window to move it. Add Shift (or a secondary-button drag, where the platform reports it) to resize from the nearest corner.
Without the modifier the action is `nil` so taps and drags reach window content. Hit testing is top-most first and includes the titlebar. Geometry reuses `FloatingLayout.moved/resized`.
iPad limits: SwiftUI `DragGesture` does not expose the secondary button, so only Option+Shift resizes; the gesture is simultaneous, so a terminal under the drag also sees the touch.

## 12. Window opacity (`Core/WindowOpacity.swift`)

`WindowOpacityMode`: `opaque` (1 / 1), `stock` (0.985 active / 0.96 inactive, terminals only, as in upstream's window rules) and `glassy` (0.9 / 0.8, every window except remote display).
Glassy is OPad's own choice: no blur, 0 px corners, and the numbers are estimates, not upstream values. Config: `wm.windowOpacity`; menu: Appearance, Style, Glassy.

## 13. OSD (`Core/OSDModel.swift`, `App/OSDView.swift`)

swayosd-style pill: 0 px radius, 2 px `borderActive` border, `surface` fill, bottom-centre (margin max(32 pt, 6% of height)), 52 pt high, 72 / 240 / 300 pt wide (icon only / with label / with bar).
Events: volume, mute, brightness, caps lock, terminal zoom, dictation, message. Pills auto-dismiss after 1.0 s with an opacity fade only; a generation counter stops an older timer dismissing a newer pill. Listening / transcribing dictation pills persist until the phase changes.
Wired on iPad today: terminal zoom, dictation, layout changes, pop-out / pin, opacity mode. Volume, mute, brightness and caps lock have no iPad source yet; the events exist for platforms that do. Metrics are OPad estimates of swayosd defaults.
