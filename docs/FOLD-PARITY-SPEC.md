# OPad Fold 1:1 Parity Spec (Swift -> Android Jetpack Compose)

Authoritative audit generated verbatim from the iPad Swift sources (`App/`, `Core/`, `Resources/`). Zero guesswork — every asset, interaction, and motion curve below cites its exact Swift `file:line`.

---

## Table 1 — Exact Assets & Vectors

| Element | Swift Source (`file:line`) | Exact Geometry / Codepoint / Asset |
|---|---|---|
| Waybar Omarchy Mark | `App/ShellView.swift:660`, `App/StockAppearance.swift:5`, `Resources/Stock.xcassets/OmarchyMark.imageset/mark.svg` | Template SVG `viewBox="0 -1024 1024 1024"`, `transform="scale(1,-1)"`, 5 closed subpaths (`NonZero` fill): outer frame with bottom notch `M70 70 H549 V0 H0 V1024 H1024 V0 H626 V70 H954 V954 H70 Z`, inner frame with top notch `M884 140 H140 V884 H551 V814 H210 V210 H814 V814 H736 V884 H884 Z`, bottom latch `M471 140 H549 V70 H471 Z`, top latch `M473 954 H551 V884 H473 Z`, left bar `M0 551 H210 V473 H0 Z`. Rendered `12 × 12 pt` inside a `27 × 26 pt` Waybar slot. |
| Waybar Layout Glyphs | `Core/BarGlyph.swift:68-70`, `App/ShellView.swift:757-774` | Active workspace shows layout glyph (or underlined number past a gap): Tiling `U+F14FB`, Scrolling `U+F0765`, Floating `U+F0536`. `12 pt` optical ink inside `24 × 26 pt` cell. |
| Waybar Right Icons | `Core/BarGlyph.swift:12-20, 81-88`, `App/ShellView.swift:685-720` | Wi-Fi (`U+F0928` / `U+F0929` / `U+F092E`), Volume (`U+F028`/`U+F027`/`U+F026`/`U+EEE8`), Battery 10-step (`0xF007A..0xF0079` / charging `0xF089C..0xF0085`). `27 × 26 pt` slots. |
| Waybar Top Mist (`none`) | `App/ShellView.swift:728-733` | Vertical top-to-bottom linear gradient over `waybarHeight * BarMist.heightFactor` (`~44 pt`), dark scrim fading to transparent so text stays legible on light wallpapers. |
| Dock 3×3 AppsGrid | `App/DockView.swift:594-619`, `Core/BarGlyph.swift:131-133` | 3×3 rounded squares in `theme.fg` centred in `36 × 36 pt` box: `square = round(36 * 0.185 * scale)/scale` (~`6.5 pt`), `gap = round(36 * 0.09)` (`3 pt`), `corner = max(1, round(square * 0.2))` (`1 pt`). |
| Dock App Badges | `App/DockView.swift:563-582`, `Core/BarGlyph.swift:101-148` | `32 × 32 pt` sharp `0 px` ANSI-colored square inside `36 × 36 pt` icon (`48 pt` slot with `6 pt` inset), Nerd glyph in `theme.bg` optically centered at `22 pt` ink: Terminal `U+F018D` (ANSI 2), Web `U+F059F` (ANSI 4), Notes `U+F082E` (ANSI 3), Files `U+F0256` (ANSI 14), Sketch `U+F0F49` (ANSI 5), Settings `U+F0493` (ANSI 7), Calculator `U+F00EC` (ANSI 11), Viewer `U+F02E9` (ANSI 13). |
| Dock Running / Minimized Dot | `App/DockView.swift:527-545` | `4 pt` circular dot on the dock edge: `theme.fg` when running visible, `theme.fgMuted` when all windows of that app are minimized. |
| Dock Terminal Arrow | `App/DockTerminalArrow.swift:10, 54-115`, `Core/TerminalOnboarding.swift:7-12` | `300 × 92 pt` callout (`theme.bg @ 0.92`, `1 pt` `theme.accent` border, `12 × 8` padding) with `"Get Started"` (`14 pt semibold accent`) + `"Click here or press ⌥ + Return"` (`11 pt fg`) + `18 × 28 pt` straight mitered arrow (`2.5 pt` stroke, `7 pt` head) pointing at Terminal Dock slot. |
| AppGrid Overlay | `App/Pickers.swift:80-223`, `Core/PickerModels.swift:4-50` | Full-screen `theme.bg @ 0.5` scrim; centered `theme.bg` card with `2 pt` `theme.fg` sharp border, `18 pt` padding, `36 pt` search header (`theme.fg @ 0.06`, `"Search apps…"`), `6 pt` gap, `LazyVGrid` of `123 × 123 pt` cells (`<= 7` cols, `<= 4` visible rows), `56 pt` app icon + 2-line centered `12 pt` label. |
| Theme Switcher Carousel | `App/Pickers.swift:545-752`, `Core/PickerModels.swift:79-156` | Full-screen `theme.bg @ 0.5` scrim; `SkewedCard` parallelogram (`skew = 28 * scale`): centered expanded card (`768 × 475 * scale`, `3 pt` `theme.accent` border) flanked by overlapping side slices (`108 × 432 * scale`, `sliceSpacing = -30 * scale`, `dimAlpha = 0.42`, `1 pt` `fg @ 0.4` border), search row above, `24 pt semibold` theme name below. |
| Notification Card | `App/NotificationStackView.swift:267-360` | Top-right deck (`maxWidth = 380 pt`, sharp `0 px` corners, `2 pt` `theme.accent` / `err` border, `theme.surface` fill, `14 pt bold` sans headline, `12 pt` body, optional Nerd glyph, dismiss on tap or close). Welcome toasts (`Core/SplashModel.swift:113-121`): `"Try a different theme"` (`U+F0E0C`, `"Change it any time with Super (⌥) + Ctrl + T"`, action `Themes`) + `"Learn Keybindings"` (`U+F030C`, `"Super (⌥) + K for cheatsheet.\nSuper (⌥) + Space for Omarchy Menu."`, action `Keybindings`). |
| Lock Screen | `App/LockScreenView.swift:1-125`, `Core/LockScreenModel.swift:1-45` | Full-screen `48 pt`-blurred wallpaper (`scale 1.12`) + `theme.bg @ 0.35` dim; top large bold monospaced clock + `fg @ 0.8` date; centered `381 × 67 pt` input box (`theme.bg`, `3 pt` `borderActive`/`err` border, `"Enter password"` or `"Tap to unlock"`, masked `●` dots); optional 3×4 `72 pt` sharp square PIN keypad. |

---

## Table 2 — Complete Interactive Click / Tap / Long-Press / Key Behavior Matrix

| Surface / Control | Swift Source (`file:line`) | Trigger | Exact Resulting Action |
|---|---|---|---|
| Waybar Omarchy Mark | `App/ShellView.swift:659-663` | Primary tap | Opens **Omarchy Menu** (`wm.run("Omarchy Menu")`). |
| Waybar Omarchy Mark | `App/ShellView.swift:662` | Secondary / Long-press | Opens a **Terminal** (`wm.run("terminal")`). |
| Waybar Active Workspace Pill | `App/ShellView.swift:760-763` | Primary tap | Cycles workspace layout **Tiling -> Floating -> Scrolling** (`wm.run("layout")`). |
| Waybar Inactive Workspace Pill `1..9` | `App/ShellView.swift:760-763` | Primary tap | Switches to workspace `N` immediately and dismisses hover preview. |
| Waybar Occupied Workspace Pill | `App/ShellView.swift:776-782` | Pointer hover / Long-press | Shows **Workspace Hover Preview** card anchored below pill (180 ms hover-intent delay; 0 ms switch across occupied pills). Clicking a tile inside switches workspace + focuses that tile. |
| Waybar Empty Space | `App/ShellView.swift:617-619` | Double-tap | Cycles bar background **Clear (`none`) -> Glassy -> Opaque**. |
| Waybar Clock | `App/ShellView.swift:810-812` | Tap / Secondary click | Opens Calendar / quick status; secondary click cycles clock format. |
| Waybar Right Status (Wi-Fi / Power / Audio) | `App/ShellView.swift:685-720` | Tap | Opens Quick Controls / Settings panel. |
| Dock 3×3 AppsGrid Slot | `App/DockView.swift:350-366` | Primary tap | **Opens `AppGrid` overlay** (`wm.run("AppGrid")`), NEVER Omarchy Menu! |
| Dock 3×3 AppsGrid Slot | `App/DockView.swift:358-362` | Long-press / Secondary | Opens Dock Settings menu (Position, Layout, Visibility, Background). |
| Dock App Icon (Pinned / Running) | `App/DockView.swift:491-510` | Primary tap | If a window of that kind exists on current workspace (minimized -> unminimize + focus; unfocused -> focus); otherwise launches new tile of that kind. Keeps dock revealed if other minimized windows remain. |
| Dock App Icon | `App/DockView.swift:275-279, 412-423` | Long-press / Secondary | Opens item context menu: `New Window` (if running), `Keep in Dock` / `Remove from Dock`, `Quit` (if running). |
| Dock Edge Strip (when tucked) | `App/DockView.swift:165-192` | Tap or inward swipe (> 12 pt) | Reveals tucked Dock (`dockRevealed = true`). |
| Floating Titlebar Buttons | `App/FloatingTitlebar.swift:215-221` | Tap | 4 monochrome buttons: Minimize (`minimize`), Maximize/Restore (`toggleMaximized`), Tile Back (`tileBack`), Close (`close`). Double-tap bar maximizes/restores; drag moves; edge/corner drag resizes. |
| AppGrid Cell | `App/Pickers.swift:117-120` | Tap / Return | Dismisses AppGrid and launches selected App, WebApp, or Game (`AppGridRunner.run`). |
| Theme Switcher Card | `App/Pickers.swift:686-720` | Left/Right arrows or tap side slice | Live-previews that theme with `-0.18` slanted-cut wallpaper reveal. Tap center card or Return commits; Esc clears filter or cancels and restores original theme. |
| Omarchy Menu Row | `App/OmarchyMenuView.swift` | Tap / Return / Right arrow | Enters submenu or executes leaf action (`Apps -> AppGrid`, `Appearance -> Themes/Bar/Dock`, `Setup -> Settings / Setup TUI / Hosts`, `Install -> Plugin Store`, `Learn -> Keybindings`, `System -> Lock`). |
| Notification Toast | `App/NotificationStackView.swift:324-326` | Tap | Executes toast action (e.g. `Themes` / `Keybindings` for welcome toasts) and dismisses toast. |
| Lock Screen | `App/LockScreenView.swift:40, 74` | Tap (quick unlock) / PIN / Hardware Enter | Unlocks shell; wrong PIN shakes field `[-14, 12, -8, 4, 0]` over 250 ms. |
| Hardware Keyboard (`Super = ⌥ Option` default) | `App/KeyboardBindings.swift:38-108` | Chords | `⌥+Space` Omarchy Menu · `⌥+A` AppGrid · `⌥+Return` Terminal · `⌥+Shift+B` Browser · `⌥+Shift+F` Files · `⌥+Shift+W` Notes · `⌥+P` Sketch · `⌥+,` Settings · `⌥+Ctrl+T` Themes · `⌥+K` / `⌥+Shift+/` Keybindings · `⌥+Ctrl+L` Lock · `⌥+T` Float/Popout · `⌥+L` Layout cycle · `⌥+O` Pin · `⌥+J`/`⌥+\` Toggle split · `⌥+M` Minimize · `⌥+Shift+M` Unminimize · `⌥+W`/`⌥+Q` Close · `⌥+1..9` Workspace · `⌥+Arrows` Focus · `⌥+Shift+Arrows` Swap · `⌥+Ctrl+Arrows` Resize. `Meta+Space` untouched in `ALT` mode. |

---

## Table 3 — Complete `StockMotion.swift` Spec (All Leaves Verbatim)

All curves below are exported from `shared/opad-core/src/motion.rs` via `ui_motion_spec(reduce_motion: bool)`. When `reduce_motion == true` (or `animations.enabled == false`), every `duration_ms` and `travel_dp` becomes `0` (instant cut, zero animation).

| Leaf | Swift Source (`file:line`) | Curve (Cubic-Bezier `x1, y1, x2, y2`) | Duration (ms) | Travel / Scale / Extra |
|---|---|---|---:|---|
| `windowsIn` | `App/StockMotion.swift:23` | `0.23, 1.0, 0.32, 1.0` (quint) | 328 | scale `0.87 -> 1.0` |
| `windowsOut` | `App/StockMotion.swift:24` | `0.0, 0.0, 1.0, 1.0` (linear) | 119 | scale `1.0 -> 0.87` |
| `fadeIn` | `App/StockMotion.swift:25` | `0.5, 0.5, 0.75, 1.0` (almostLinear) | 138 | opacity `0 -> 1` |
| `fadeOut` | `App/StockMotion.swift:26` | `0.5, 0.5, 0.75, 1.0` (almostLinear) | 117 | opacity `1 -> 0` |
| `workspaceSlide` | `App/StockMotion.swift:28` | `0.23, 1.0, 0.32, 1.0` (quint) | 240 | horizontal x-offset |
| `barPress` | `App/StockMotion.swift:30` | `0.23, 1.0, 0.32, 1.0` (quint) | 160 | scale `0.90` on press |
| `dockHover` | `App/StockMotion.swift:32` | `0.33, 1.0, 0.68, 1.0` (outCubic) | 120 | scale `1.15` anchored on edge |
| `coverOut` | `App/StockMotion.swift:34`, `Core/SplashModel.swift:10` | `0.33, 1.0, 0.68, 1.0` (outCubic) | 420 | cover opacity `1 -> 0` |
| `dockTuckOut` | `App/StockMotion.swift:37` | `0.33, 1.0, 0.68, 1.0` (outCubic) | 156 | slide `51 dp` (+ halo) off edge |
| `dockTuckIn` | `App/StockMotion.swift:38` | `0.33, 1.0, 0.68, 1.0` (outCubic) | 180 | slide back to `0 dp` |
| `dockShift` | `App/StockMotion.swift:39` | `0.23, 1.0, 0.32, 1.0` (quint) | 150 | neighbor reorder shift |
| `notificationIn` | `App/StockMotion.swift:42-44`, `Core/NotificationDelivery.swift:100` | `0.22, 1.0, 0.36, 1.0` (easeOut) | 250 | drop `24 dp` + opacity `0 -> 1` (stagger `140 ms`) |
| `notificationOut` | `App/StockMotion.swift:45-47`, `Core/NotificationDelivery.swift:101` | `0.22, 1.0, 0.36, 1.0` (easeOut) | 200 | rise `24 dp` + opacity `1 -> 0` |
| `arrowIn` | `App/StockMotion.swift:49-51`, `Core/TerminalOnboarding.swift:10-11` | `0.22, 1.0, 0.36, 1.0` (easeOut) | 420 | rise `14 dp` from dock edge + opacity `0 -> 1` |
| `onboardingBob` | `App/StockMotion.swift:66` | `0.42, 0.0, 0.58, 1.0` (easeInOut) | 900 | `4 dp` autoreversing bob |
| `splashReveal` | `App/StockMotion.swift:59-61`, `Core/SplashModel.swift:30` | `0.22, 1.0, 0.36, 1.0` (easeOut) | 1100 | cover blur `20` / scale `1.04`; desktop blur `22` / scale `0.98` |
| `splashQuickFade` | `App/StockMotion.swift:63-65`, `Core/SplashModel.swift:22` | `0.33, 1.0, 0.68, 1.0` (outCubic) | 220 | opacity `1 -> 0` |
| `barPanelIn` | `App/StockMotion.swift:68`, `Core/BarModel.swift:167-168` | `0.23, 1.0, 0.32, 1.0` (quint) | 180 | scale `0.97 -> 1.0` + opacity |
| `barPanelOut` | `App/StockMotion.swift:69`, `Core/BarModel.swift:167,169` | `0.23, 1.0, 0.32, 1.0` (quint) | 120 | scale `1.0 -> 0.97` + opacity |
| `powerBarFill` | `App/StockMotion.swift:71-73`, `Core/BarModel.swift:328` | `0.33, 1.0, 0.68, 1.0` (outCubic) | 320 | battery fill width |
| `wallpaperCut` | `App/StockMotion.swift:76-78`, `Core/WallpaperTransition.swift:9` | `0.33, 1.0, 0.68, 1.0` (outCubic) | 840 | `-0.18` diagonal curtain-cut |
| `windows` | `App/StockMotion.swift:79` | `0.23, 1.0, 0.32, 1.0` (quint) | 303 | tile layout morph |
| `border` | `App/StockMotion.swift:80` | `0.23, 1.0, 0.32, 1.0` (quint) | 431 | active border transition |
| `layersIn` | `App/StockMotion.swift:81` | `0.23, 1.0, 0.32, 1.0` (quint) | 320 | modal layer enter |
| `layersOut` | `App/StockMotion.swift:82` | `0.0, 0.0, 1.0, 1.0` (linear) | 120 | modal layer exit |
| `fadeLayersIn` | `App/StockMotion.swift:83` | `0.5, 0.5, 0.75, 1.0` (almostLinear) | 143 | modal opacity enter |
| `fadeLayersOut` | `App/StockMotion.swift:84` | `0.5, 0.5, 0.75, 1.0` (almostLinear) | 111 | modal opacity exit |
| `lockShake` | `App/LockScreenView.swift:26-31`, `Core/LockScreenModel.swift:36` | linear keyframes | 250 | `(-14,45), (12,65), (-8,55), (4,45), (0,40)` |

---

## Table 4 — Exact Gap Checklist vs Current `android/` Code (`2a355d3`)

| # | Area | Current `android/` Gap (`2a355d3`) | Required 1:1 Fix |
|---|---|---|---|
| 1 | Waybar Brand Mark | `Waybar.kt:65` draws a generic concentric rounded square instead of `mark.svg`. | Render exact 5-subpath `OmarchyMark` vector (`viewBox 0 -1024 1024 1024`, Y-flipped) at `12 × 12 dp` in a `27 × 26 dp` slot; long-press/secondary launches Terminal. |
| 2 | Dock 3×3 AppsGrid | `MainActivity.kt` wires `onAppsClick` to `shell.showOmarchyMenu = true`! | Create real `AppGridOverlay.kt` (ported 1:1 from `App/Pickers.swift:80-223`) listing Apps + WebApps + Games; Dock 3×3 tap AND `Option+A` open `AppGridOverlay`, NEVER `OmarchyMenu`. |
| 3 | Motion Contract | Only `WallpaperBackdrop.kt` animates (hardcoded `840 ms`); all overlays, notifications, dock tuck, bar press, workspace switch, hover preview pop with 0 ms. | Add `shared/opad-core/src/motion.rs` exporting `ui_motion_spec(reduce_motion: bool)` with every `StockMotion.swift` leaf + `scripts/check-android-motion.py`, and wire `StockMotionCompose.kt` everywhere in `android/`. |
| 4 | Theme Switcher Carousel | `Overlays.kt` renders a flat horizontal card without `SkewedCard` (`skew = 28`) or overlapping side slices (`sliceSpacing = -30`, `dimAlpha = 0.42`). | Implement true skewed parallelogram `SkewedCardShape` carousel matching `ImagePickerModel` + live `-0.18` slanted-cut preview behind scrim. |
| 5 | Notifications & Welcome Toasts | `Overlays.kt` pops notifications without `24 dp` drop-in (`250 ms`) / rise-out (`200 ms`), lacks first-run staggered welcome toasts (`140 ms`) and `14 dp` rising `DockTerminalArrow`. | Implement `NotificationStack.kt` with `24 dp` drop-in/rise-out + click action + staggered `FirstRunToasts` + `DockTerminalArrow.kt` (`14 dp` rise `420 ms` + `4 dp` `900 ms` bob). |
| 6 | Lock Screen | `Option+Ctrl+L` had no full Lock Screen overlay (`LockScreenView.swift`). | Implement `LockScreenOverlay.kt`: `48 dp` blurred wallpaper + `bg @ 0.35`, top bold clock + date, `381 × 67 dp` sharp input field with `3 dp` border, 250 ms shake on wrong PIN, touch PIN keypad, `Option+Ctrl+L` & `System -> Lock`. |
| 7 | Setup TUI & Workspace Switch | No interactive Setup TUI screen inside Terminal for Scene 14; workspace switches lack `workspaceSlide` (`240 ms` quint). | Wire open Charm-style Setup TUI view inside Terminal (triggered via `/setup` or Menu -> Setup) + `workspaceSlide` (`240 ms` quint) on workspace change. |
| 8 | Dock Minimized Restore & Auto-Tuck | Dock lacked animated `dockTuckOut` (`156 ms`) / `dockTuckIn` (`180 ms`), `51 dp` slide offset, edge reveal strip, and dim minimized dot indicator. | Wire `dockTuckOut`/`dockTuckIn` offset animation, `dockHover` (`120 ms` 1.15x), running/minimized dots, and tap-to-restore minimized tile. |
| 9 | Behavior Parity & 18-Scene Harness | No automated click-behavior test; parity harness covers 12 scenes only. | Add `FoldBehaviorParityTest.kt` clicking every control + asserting state & motion spec, and expand `PARITY-SCENES.json` / `capture-ipad-parity.py` / `FoldParityCaptureTest.kt` / `build-parity-sheets.py` to 18 scenes. |


---

## Table 5 — Feature Completeness Matrix (iPad vs Fold v0.2.0)

| Feature | iPad (`App/` + `Core/`) | Fold (`android/`) | Notes / Hardware Boundary |
|---|---|---|---|
| 5-Zone Waybar + `mark.svg` Brand Vector | 1:1 | 1:1 | Exact 5-subpath `mark.svg`, workspace layout glyphs, EdgeMist scrim, double-tap background cycle |
| Workspace Hover Preview | 1:1 | 1:1 | Powered by shared Rust `opad_core::workspace_preview`, `barPanelIn/Out` morph |
| BSP Dwindle / Floating / Scrolling WM | 1:1 | 1:1 | Powered by shared Rust `opad_core::wm`, 9 workspaces, 4 dp gaps, `workspaceSlide` & `windows` motion |
| Floating Titlebars + Drag/Resize/Minimize | 1:1 | 1:1 | 4 monochrome controls (minimize, tile, pin, close), drag/resize, Dock restore via `restoreMinimized` |
| Dock + 3×3 AppsGrid + Auto-Tuck | 1:1 | 1:1 | `dockTuckOut` (156 ms) / `dockTuckIn` (180 ms), edge reveal strip, `4 dp` circular running/minimized dots |
| AppGrid Overlay (`Option + A` & Dock 3×3) | 1:1 | 1:1 | Apps + installed WebApps + stock WebApps + Game Vibes, search filter, hardware keyboard nav |
| Omarchy Menu (`Option + Space`) | 1:1 | 1:1 | 300 dp Walker-style menu, 9 canonical sections from Rust `ui_omarchy_menu_tree` |
| 24 Stock Themes + Bundled Wallpapers | 1:1 | 1:1 | Verified by automated test: all 24 themes parse via Rust & decode real bundled wallpaper bitmaps |
| Theme Switcher (`Option + Ctrl + T`) | 1:1 | 1:1 | `SkewedCardShape` parallelogram carousel, dimmed overlapping side slices, `-0.18` slanted-cut preview |
| Wallpaper Cycling (`Option + Ctrl + Space`) | 1:1 | 1:1 | Cycles theme wallpapers with symmetrical center-outward `-0.18` diagonal curtain-cut (`840 ms` OutCubic) |
| PR-Backed Plugin Store | 1:1 | 1:1 | Powered by shared Rust `opad_core::plugins` (Themes / Widgets / WebApps / Built-in / Install from URL) |
| Omarchy ASCII Screensaver | 1:1 | 1:1 | All 8 `tte`-inspired effects (`beams`..`print`), verbatim `asciiLogo`, idle timeout (`Off..15 min`), tap/key wake, Reduce Motion |
| Lock Screen (`Option + Ctrl + L`) | 1:1 | 1:1 | 48 dp blurred wallpaper, bold Hyprlock clock + date, 381×67 sharp input field, 250 ms 5-keyframe shake |
| Notifications + Welcome Toasts + Dock Arrow | 1:1 | 1:1 | `24 dp` drop-in (`250 ms`) / rise-out (`200 ms`), 140 ms stagger, `14 dp` rising `DockTerminalArrow` |
| Real Terminal (`xterm.js` + SSH + Local Linux) | SSH + DemoShell | `xterm.js` + SSH + `proot` Arch ARM64 | Fold adds real local `proot` Arch Linux ARM alongside live SSH & DemoShell |
| Interactive Setup TUI (`/setup`) | 1:1 | 1:1 | Open Charm-style flow inside translucent Terminal |
| Native Tiles (Browser, Notes, Files, Game Vibes) | 1:1 | 1:1 | Shared offline `Resources/Games/vibes/`, local Notes markdown, Folio Files, WebView Browser/WebApps |
| Hardware Keyboard (`Option / Alt` Default Super) | 1:1 | 1:1 | `ALT` default avoids Android/Fold `Meta+Space` global search; `Right Alt` & `Meta` selectable |
| `StockMotion.swift` Curves & Reduce Motion | 1:1 | 1:1 | Shared Rust `ui_motion_spec(reduce_motion)` enforced by `scripts/check-android-motion.py` |
| Guided Access Kiosk Lock | iPadOS API | N/A (iOS-only) | Android equivalent is Screen Pinning (system-level); no iOS Guided Access API on Android |
| Apple Pencil Sketch / Face ID | iPadOS API | Touch Sketch / Android Lock | Fold uses touch canvas Sketch & Omarchy Lock Screen (BiometricPrompt planned for v0.3) |
| Clipboard History (`Option + Ctrl + V`) | `ClipboardModal.swift` | Planned (v0.3) | Documented gap: Android 13+ restricts background clipboard reads; in-app history modal scheduled next |
