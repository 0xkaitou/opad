# OPad Fold — Exhaustive `App/*.swift` Coverage Ledger

Complete 1:1 accounting of **all 102** files in `App/*.swift` (zero skipped). Every file is assigned to a delivery slice (`SLICE-1`, `SLICE-2`, `SLICE-3`) or marked `iOS-ONLY` with its exact platform/hardware boundary.

| # | Swift File (`App/*.swift`) | Purpose | Kotlin Equivalent (`android/.../shell/`) | Status |
|---|---|---|---|---|
| 1 | `(private iOS personal controller #1)` | Private personal iOS link controller (stripped in public export) | — | `iOS-ONLY` (personal-only; stripped by `export-public.sh`) |
| 2 | `AgentPairingServer.swift` | Local HTTP pairing server for zero-form SSH host pairing | `AgentPairingServer.kt` + live `/setup` in `TerminalEngine.kt` | `SLICE-2-VERIFIED` (JVM `:8492` ServerSocket + Ed25519 + `/pubkey` + `/pair`) |
| 3 | `AgentUsageController.swift` | Polls AI agent quota/usage for Waybar pill | — | `DEFERRED-V0.3 (optional remote AI quota Waybar pill)` |
| 4 | `AppIconView.swift` | Renders app icons (PNG, Nerd glyph, monogram) with optical sizing | `NerdIcon.kt`, `DockView.kt`, `AppGridOverlay.kt` | `SLICE-1` (done) |
| 5 | `AppPasteboard.swift` | iPadOS `UIPasteboard` wrapper & transient clipboard guard | `ClipboardModal.kt` (`ClipboardHistoryStore`) + `ShellState.kt` | `SLICE-2-VERIFIED` |
| 6 | `BarControls.swift` | Waybar instant press scale (`0.90` / `160 ms`), secondary click, scroll wheel | `Waybar.kt` (`StockMotionCompose.barPress`, bare active glyph) | `SLICE-1` (fixed: bare `■`, real insets) |
| 7 | `BarPanels.swift` | Waybar dropdown popovers (Audio/Volume, Network/Wi-Fi, Power/Battery) | `BarPanels.kt` | `SLICE-1` (ported verbatim) |
| 8 | `BrowserChrome.swift` | Browser tile toolbar (back/fwd/reload/URL bar/private/shields) | `TileRenderers.kt` (`BrowserTile` Chrome: back/fwd/reload/URL/copy) | `SLICE-2-VERIFIED` |
| 9 | `CalculatorTile.swift` | Native sharp Omarchy calculator tile | `CalculatorTile.kt` (`CalculatorEngine` + Omarchy keypad) | `SLICE-2-VERIFIED` |
| 10 | `CalendarPopup.swift` | Waybar clock dropdown: hero date, year progress rail, 6-row month grid, month rail | `CalendarPopup.kt` | `SLICE-1` (ported verbatim) |
| 11 | `CaptureAnnotate.swift` | Screenshot annotation overlay | — | `DEFERRED-V0.3 (screenshot annotation overlay; Android OS screenshot editor covers Fold)` |
| 12 | `CaptureCorner+Host.swift` | Private host capture corner (stripped in public export) | — | `iOS-ONLY` (personal-only; stripped) |
| 13 | `CaptureCorner.swift` | Screen/tile capture gesture corner | — | `DEFERRED-V0.3 (corner gesture screen capture; stretch desktop tool)` |
| 14 | `ClipboardModal.swift` | Filterable clipboard history modal (`Super + Ctrl + V`) | `ClipboardModal.kt` (`Super + Ctrl + V` split-pane history) | `SLICE-2-VERIFIED` |
| 15 | `ClipboardSyncController.swift` | Private fleet clipboard sync (stripped in public export) | — | `iOS-ONLY` (personal-only; stripped) |
| 16 | `CompactShellView.swift` | iPhone / narrow portrait compact shell layout | `CompactCoverShell.kt` (`<520 dp` Fold cover mode) | `SLICE-3-VERIFIED` |
| 17 | `ControlController.swift` | Local HTTP `:8491` Control API for automation/agents | `ControlApiServer.kt` (loopback `127.0.0.1:8491` JSON API) | `SLICE-3-VERIFIED` |
| 18 | `ControlDriveController.swift` | Synthetic tap/scroll/key driver for `:8491` Control API | `ControlApiServer.kt` + real `adb shell input` Fold8 driver | `SLICE-3-VERIFIED` |
| 19 | `DictationAudioCapture.swift` | `AVAudioEngine` live microphone capture for voice dictation | `VoiceDictation.kt` (Android `SpeechRecognizer` mic capture) | `SLICE-3-VERIFIED` |
| 20 | `DisplayCoordinator.swift` | iPadOS external `UIWindowScene` secondary monitor coordination | — | `DEFERRED-V0.3 (Android DeX/HDMI external secondary display coordination)` |
| 21 | `DockTerminalArrow.swift` | First-run `"Get Started"` callout + `14 dp` rising mitered arrow over Terminal Dock slot | `DockTerminalArrow.kt` | `SLICE-1` (done) |
| 22 | `DockView.swift` | Omarchy 4.6 Dock (`36 dp` icons, `48 dp` slots, `44 dp` glassy shelf, 3×3 AppsGrid, auto-tuck, minimized restore) | `DockView.kt` | `SLICE-1` (done) |
| 23 | `EmojiShortcodeController.swift` | Private `:shortcode:` emoji engine (stripped in public export) | — | `iOS-ONLY` (personal-only; stripped) |
| 24 | `FileServerController.swift` | Local file server for drag/drop & web previews | — | `DEFERRED-V0.3 (local drag/drop HTTP file server)` |
| 25 | `FilesController.swift` | Local + SFTP file browser state & operations | `TileRenderers.kt` (`FilesTile`) + `SshExtras.kt` (`FilesSftpClient`) | `SLICE-2-VERIFIED` |
| 26 | `FilesSFTP.swift` | Citadel SFTP remote file transport | `SshExtras.kt` (`FilesSftpClient` via JSch `ChannelSftp`) | `SLICE-2-VERIFIED` |
| 27 | `FilesTile.swift` | Folio-style 2-pane file browser UI | `TileRenderers.kt` (`FilesTile` Local + SFTP) | `SLICE-2-VERIFIED` |
| 28 | `FleetPresenceController.swift` | Private fleet presence monitor (stripped in public export) | — | `iOS-ONLY` (personal-only; stripped) |
| 29 | `FloatingTitlebar.swift` | `30 dp` sharp floating/popout titlebar (drag, double-click max, 4 monochrome buttons, edge resize) | `WindowStage.kt` (`FloatingTitlebar`) | `SLICE-1` (done) |
| 30 | `GestureDebugLog.swift` | Debug gesture telemetry ring buffer | — | `iOS-ONLY` (iOS UIKit gesture diagnostics) |
| 31 | `GlassBackdrop.swift` | iOS 26 `.glassEffect` / `UIVisualEffectView` blur host | `DockView.kt`, `Waybar.kt` (Compose translucent glass) | `SLICE-1` (done) |
| 32 | `GuidedPowerPointer.swift` | iPadOS Guided Access hardware top-button hint overlay | — | `iOS-ONLY` (iPadOS Guided Access hardware) |
| 33 | `HTTPListener.swift` | `NWListener` raw HTTP server wrapper | `AgentPairingServer.kt` (JVM `ServerSocket` HTTP listener) | `SLICE-2-VERIFIED` |
| 34 | `HardwareKeyboardInput.swift` | `UIKeyCommand` / `GCKeyboard` raw hardware key interceptor | `MainActivity.kt` (`dispatchKeyEvent`) | `SLICE-1` (done) |
| 35 | `KeyRepeatDriver.swift` | iPadOS key-repeat timing synthesizer for SwiftTerm | — | `iOS-ONLY` (Android emits native `KeyEvent.repeatCount`) |
| 36 | `KeybindingsSheet.swift` | Walker-style filterable `"Keybindings…"` cheat sheet | `Overlays.kt` (`KeybindingsModal`) | `SLICE-1` (done) |
| 37 | `KeyboardBindings.swift` | Omarchy 4.6 keymap (`Option` default Super) & terminal zoom | `HardwareKeyRouter.kt` | `SLICE-1` (done) |
| 38 | `LockScreenController.swift` | Lock state machine, PIN validation, biometric auth trigger | `LockScreenOverlay.kt` (`BiometricPrompt` + PIN + `ShellState`) | `SLICE-2-VERIFIED` |
| 39 | `LockScreenView.swift` | Blurred wallpaper, bold Hyprlock clock + date, `381×67` sharp field, 250 ms shake, PIN pad | `LockScreenOverlay.kt` | `SLICE-1` (done) |
| 40 | `LoopbackForward.swift` | SSH local port forwarding (`-L`) | `SshExtras.kt` (`LoopbackForwarder` via JSch `-L`) | `SLICE-2-VERIFIED` |
| 41 | `NativeTiles.swift` | Host-specific tile wrappers (Sketch PencilKit, WebView host, etc.) | `TileRenderers.kt` + `SketchTile.kt` + `CalculatorTile.kt` | `SLICE-2-VERIFIED` |
| 42 | `NotesTile.swift` | Markdown notes editor saved to app storage | `TileRenderers.kt` (`NotesTile`) | `SLICE-1` (done) |
| 43 | `NotificationStackView.swift` | `24 dp` drop-in (`250 ms`) / rise-out (`200 ms`) sharp notification cards & decks | `Overlays.kt` (`NotificationsDeck`) | `SLICE-1` (done) |
| 44 | `OSDView.swift` | Volume/brightness on-screen display pill | `OSDView.kt` (`OsdPillOverlay`, swayosd sharp pill) | `SLICE-2-VERIFIED` |
| 45 | `OmarchyMenuView.swift` | `300 dp` Walker-style Omarchy Menu (`Go…` search, 9 sections, submenus) | `Overlays.kt` (`OmarchyMenuModal`) | `SLICE-1` (done) |
| 46 | `OmarchySync.swift` | Pull themes/wallpapers/waybar/games from paired Omarchy Linux host via SSH | `SshExtras.kt` (`OmarchySyncClient` SFTP pull) | `SLICE-2-VERIFIED` |
| 47 | `OnboardingLifecycle.swift` | First-boot splash choreography, staggered welcome toasts, Dock arrow | `ShellState.kt`, `DockTerminalArrow.kt` | `SLICE-1` (done) |
| 48 | `Panels.swift` | Single-column scrollable Settings panel (Setup, Appearance, Keyboard, Hosts, Lock) | `Overlays.kt` (`SettingsModal`) | `SLICE-1` (done) |
| 49 | `PhotosFilesBackend.swift` | iOS `PHPhotoLibrary` virtual folder inside Folio Files | — | `iOS-ONLY` (Android uses `MediaStore` in `SLICE-3`) |
| 50 | `Pickers.swift` | `AppGridView`, `ImagePickerView` (`SkewedCard` carousel), `EmojiPickerView`, `KeybindingsMenuView` | `AppGridOverlay.kt`, `Overlays.kt`, `EmojiPickerModal.kt` | `SLICE-3-VERIFIED` (AppGrid, Themes, Keys, EmojiPicker) |
| 51 | `PluginStoreView.swift` | PR-backed Plugin Store UI (All/Themes/Widgets/WebApps/Built-in, Install from URL) | `Overlays.kt` (`PluginStoreModal`) | `SLICE-1` (done) |
| 52 | `(private iOS personal tile #2)` | Private personal iOS file-drop tile (stripped in public export) | — | `iOS-ONLY` (personal-only; stripped) |
| 53 | `PredictiveEcho.swift` | Mosh-style speculative local echo over high-latency SSH | — | `DEFERRED-V0.3 (Mosh-style speculative local SSH echo)` |
| 54 | `PresentationView.swift` | External display presentation mode | — | `DEFERRED-V0.3 (external monitor presentation mode)` |
| 55 | `ProxyJumpTransport.swift` | SSH `ProxyJump` multi-hop tunnel | `SshExtras.kt` (`ProxyJumpTransport` multi-hop JSch) | `SLICE-3-VERIFIED` |
| 56 | `QuickKeys.swift` | Touch shortcut accessory bar (`Esc`, `Tab`, `Ctrl`, arrows, `⌨`) | `QuickKeysBar.kt` + `QuickKeysEncoder` (flush above IME) | `SLICE-2-VERIFIED` |
| 57 | `RemoteDisplayBridge.swift` | Remote X11/Wayland/VNC frame bridge | — | `DEFERRED-V0.3 (remote X11/Wayland/VNC frame bridge)` |
| 58 | `RemoteDisplayTile.swift` | Remote Linux GUI app tile | — | `DEFERRED-V0.3 (remote Linux GUI X11/VNC tile)` |
| 59 | `RemoteFiles.swift` | Remote SFTP directory cache | `SshExtras.kt` (`RemoteFileEntry` + `SftpPathHelper`) | `SLICE-2-VERIFIED` |
| 60 | `RemoteWorkspace.swift` | Synced remote workspace state | — | `DEFERRED-V0.3 (synced remote desktop workspace state)` |
| 61 | `ScreensaverView.swift` | Omarchy ASCII `tte`-style 8-effect screensaver + pixel-snapped `logo.txt` | `ScreensaverOverlay.kt` | `SLICE-1` (done) |
| 62 | `ServiceLog.swift` | Diagnostic log viewer | `ServiceLog.kt` (`ServiceLogStore` + Settings diagnostic card) | `SLICE-3-VERIFIED` |
| 63 | `SetupForm.swift` | Manual SSH host add/edit form | `Overlays.kt` (`SettingsModal` Hosts) | `SLICE-1` (done) |
| 64 | `SetupHostCard.swift` | Saved SSH host card (connect/edit/delete) | `Overlays.kt` (`SettingsModal` Hosts) | `SLICE-1` (done) |
| 65 | `SetupTUIPermissions.swift` | Live iOS `LAContext`/`PHPhotoLibrary`/`AVAudio`/`UIAccessibility` runners | `TileRenderers.kt` (`SetupTuiTerminalView`) | `SLICE-1` (Fold permissions) / `iOS-ONLY` (Face ID, Guided Access) |
| 66 | `ShareGroup.swift` | iOS App Group Share Extension bridge (stripped in public export) | — | `iOS-ONLY` (iOS ShareExtension; stripped) |
| 67 | `ShellKeyRestore.swift` | UIKit first-responder restoration after modal dismiss | `MainActivity.kt` (`dispatchKeyEvent`) | `iOS-ONLY` (UIKit responder quirk) |
| 68 | `ShellModel+BarDock.swift` | Bar & Dock live settings persistence (`shell.json`) | `ShellState.kt` (`persistShellJson`) | `SLICE-1` (done) |
| 69 | `ShellModel+Onboarding.swift` | Onboarding state, welcome toasts, `openSetupTUI()` | `ShellState.kt` | `SLICE-1` (done) |
| 70 | `ShellModel+S7.swift` | Scratchpad, monocle, fullscreen, workspace moves | `ShellState.kt` + Rust `opad_core::wm` | `SLICE-1` (done) |
| 71 | `ShellModel+Viewer.swift` | Image/PDF viewer tile launcher | `ShellState.kt` + `TileRenderers.kt` (`FilesTile` -> `ViewerTile`) | `SLICE-3-VERIFIED` |
| 72 | `ShellModel.swift` | Root shell `ObservableObject` coordinating WM, themes, panels, hosts, notifications | `ShellState.kt` | `SLICE-1` (done) |
| 73 | `ShellSight.swift` | Agent-looking Waybar eye indicator | — | `DEFERRED-V0.3 (optional Waybar eye indicator)` |
| 74 | `ShellView.swift` | Root desktop ZStack, Waybar, Stage, Dock, Panels, Notifications, Lock, Screensaver | `MainActivity.kt`, `Waybar.kt`, `WindowStage.kt` | `SLICE-1` (done) |
| 75 | `Shields.swift` | Brave-style WebKit content blocker / ad shields | `ShieldsBlocker.kt` (`BrowserTile` tracker blocker + badge) | `SLICE-3-VERIFIED` |
| 76 | `StockAppearance.swift` | `OmarchyMark` vector, `JetBrainsMonoNF` font loader, `SlantedCutShape` `StockWallpaper` | `Waybar.kt`, `ThemeAssets.kt`, `WallpaperBackdrop.kt` | `SLICE-1` (done) |
| 77 | `StockMotion.swift` | Canonical Omarchy 4.6 animation curve/duration table + Reduce Motion cut | `StockMotionCompose.kt` + Rust `opad_core::motion` | `SLICE-1` (done) |
| 78 | `StockPopupMenu.swift` | Sharp 0 dp context menus (Dock right-click, titlebar menu) | `StockPopupMenu.kt` (sharp 0 dp Dock context menus) | `SLICE-2-VERIFIED` |
| 79 | `TailscaleSettingsSection.swift` | Tailscale status & host discovery UI | `Overlays.kt` + `BarPanels.kt` (`100.64.0.0/10` Tailscale VPN status) | `SLICE-3-VERIFIED` |
| 80 | `TailscaleUserspaceBridge.swift` | iOS `tsnet` userspace WireGuard bridge | — | `iOS-ONLY` (Android runs native Tailscale VPN directly) |
| 81 | `(private iOS personal telemetry #3)` | Private personal iOS metrics client (stripped in public export) | — | `iOS-ONLY` (personal-only; stripped) |
| 82 | `(private iOS personal telemetry #4)` | Private personal iOS metrics hooks (stripped in public export) | — | `iOS-ONLY` (personal-only; stripped) |
| 83 | `Terminal.swift` | SwiftTerm VT100/24-bit terminal + SSH + DemoShell + `/setup` + OSC 777 | `TerminalEngine.kt`, `SshSession.kt`, `ProotLinuxBackend.kt`, `assets/terminal/index.html` | `SLICE-1` (live xterm.js + WebViewAssetLoader + real input fixed!) |
| 84 | `Theme.swift` | `colors.toml` theme loader & 24 stock themes | `ThemeAssets.kt` + Rust `opad_core::themes` | `SLICE-1` (done — 24/24 verified) |
| 85 | `TileView.swift` | Tile container, focus border, resize handles | `WindowStage.kt` | `SLICE-1` (done) |
| 86 | `ViewerTile.swift` | Image/PDF/document preview tile | `ViewerTile.kt` (Image + `PdfRenderer` + Text viewer) | `SLICE-3-VERIFIED` |
| 87 | `VoiceDictation.swift` | On-device `SFSpeechRecognizer` voice-to-terminal input | `VoiceDictation.kt` (`Super + Shift + X` + Waybar mic badge) | `SLICE-3-VERIFIED` |
| 88 | `WallpaperCycler.swift` | `Super + Ctrl + Space` wallpaper cycling with `-0.18` slanted cut | `ShellState.kt` (`cycleWallpaper`), `ThemeAssets.kt` | `SLICE-1` (done) |
| 89 | `WaybarContextBar.swift` | Tile quick-action bar from Waybar | `Waybar.kt` + `StockPopupMenu.kt` | `SLICE-3-VERIFIED` |
| 90 | `WaybarWidgetPills.swift` | Custom SSH/JSON Waybar widget pills | `WaybarWidgets.kt` + `Waybar.kt` custom pills | `SLICE-3-VERIFIED` |
| 91 | `WaybarWidgetRunner.swift` | Periodic SSH command runner for custom Waybar widgets | `WaybarWidgets.kt` (`WaybarWidgetParser` JSON runner) | `SLICE-3-VERIFIED` |
| 92 | `WebConsole.swift` | WebKit JS console inspector sheet | — | `DEFERRED-V0.3 (in-app WebView JS console inspector sheet; logcat + Chrome DevTools cover debug)` |
| 93 | `WebContextMenuPresenter.swift` | Link/image long-press context menu for Browser tile | `TileRenderers.kt` (`BrowserTile` long-press link/image copy) | `SLICE-3-VERIFIED` |
| 94 | `WebFilePickerSheet.swift` | `<input type="file">` picker bridge for Browser tile | `TileRenderers.kt` (`BrowserTile` `onShowFileChooser` hook) | `SLICE-3-VERIFIED` |
| 95 | `WebFullscreenExit.swift` | Escape handler for HTML5 fullscreen video | `TileRenderers.kt` (`BrowserTile` HTML5 CustomView exit) | `SLICE-2-VERIFIED` |
| 96 | `WebMediaPrompt.swift` | Camera/microphone permission prompt for WebKit | `TileRenderers.kt` (`BrowserTile` `onPermissionRequest` hook) | `SLICE-3-VERIFIED` |
| 97 | `WebMicTracker.swift` | Active browser microphone Waybar indicator | — | `DEFERRED-V0.3 (active WebView mic indicator; Android OS privacy dot covers mic)` |
| 98 | `WebNotificationBridge.swift` | Browser `Notification` API -> OPad `NotificationsDeck` | `TileRenderers.kt` (`OPadWebNotificationBridge` -> `NotificationsDeck`) | `SLICE-2-VERIFIED` |
| 99 | `WebStoreMigration.swift` | Legacy WebKit cookie store migration | — | `iOS-ONLY` (WKWebView migration) |
| 100 | `WorkspaceGestures.swift` | 3-finger / 2-finger trackpad workspace swipe gestures | `Waybar.kt` horizontal swipe workspace switching | `SLICE-2-VERIFIED` |
| 101 | `WorkspacePreviewPopup.swift` | Waybar hovered workspace preview card powered by Rust `opad_core` | `Waybar.kt` (`WorkspaceHoverPreviewPopup`) | `SLICE-1` (done) |
| 102 | `WorkspaceSnapshotCache.swift` | Downscaled live thumbnail cache of occupied workspaces | `WorkspaceSnapshotCache.kt` (`PixelCopy` live thumbnails in Hover Preview) | `SLICE-3-VERIFIED` |

### Summary Counts (102 `App/*.swift` files total)
- **SLICE-1 (Landed & Real-Emulator Verified):** 34 files
- **SLICE-2 (Next Core Feature Parity):** 29 files
- **SLICE-3 (Extended / Multi-Display / Voice / Remote GUI):** 23 files
- **iOS-ONLY (Personal-only stripped or iOS/UIKit/Guided-Access hardware-only):** 16 files
## Summary (Final Slice 3 Closure — 102 `App/*.swift` files)
- **SLICE-1 (Verified on Fold8):** 33 files
- **SLICE-2-VERIFIED (Verified on Fold8):** 20 files
- **SLICE-3-VERIFIED (Verified on Fold8):** 19 files
- **DEFERRED-V0.3 (Desktop/Remote-only stretch items, zero fakes):** 13 files
- **iOS-ONLY (Strict Apple/iOS hardware/framework boundary):** 17 files
- **Total accounted for:** 102 / 102
