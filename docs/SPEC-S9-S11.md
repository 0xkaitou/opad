# OPad spec addendum: S9, S10, S11 (Sections 15–17)

Companion to `DESIGN.md` (kept separate so parallel lanes do not conflict; merge into `DESIGN.md` after the lanes land). All rules in `DESIGN.md` still bind: stock geometry (1.2), stock fade-only motion (1.4), headerless tiles, Option leader matched by HID code (section 4), no iOS Form/List/Sheet/Popover chrome, 0 private references.

## 0. Chord reconciliation (read first)

The requested chords collide with existing ones. Resolutions, binding for S9/S10:

| Requested | Collision | Final chord |
|---|---|---|
| Option+Shift+4 capture | Option+Shift+1…9 moves a tile to workspace N | **Option+Shift+C** |
| Option+J split toggle | Option+J = focus down | **Option+\\** (HID backslash) |
| Option+M notes | Option+M / Option+Shift+M move to the other display (11.6) | **Option+O** |
| Option+Ctrl+H/J/K/L resize | free | as requested |
| Option+Ctrl+Space wallpaper | free | as requested |
| Option+Shift+V / D / N / X / F | free | as requested |

Add all to the cheat sheet (Option+Shift+/) and palette with their chord shown. Chords are HID-code based and follow `wm.leader`.

## 15. S9: Signature delight

### 15.1 Capture and annotate (Option+Shift+C)
1. Renders the focused tile (or the whole layout area with Shift held in the prompt) to PNG at device scale, with a fade-in 2pt-bordered preview tile in the focused workspace slot using stock windowsIn.
2. The preview is a Pencil tile preloaded with the image as an underlay; PencilKit strokes sit above it. Toolbar is the existing Pencil toolbar plus `Copy` and `Send`.
3. `Copy` puts PNG on the system pasteboard. `Send` uploads over SFTP exactly as 11.3 (`/tmp/opad-<ts>.png`, mode 0600, types the path). Esc discards.
4. Capture never includes the keyboard or the system status area, and never captures a tile marked secure (password prompt).

### 15.2 Wallpaper cycling (Option+Ctrl+Space)
Cycles the active theme's bundled wallpapers in upstream order (`0-…`, `1-…`, …), wrapping. The change is an instant swap under a stock fade (`layersIn` curve, 143 ms fade); no slide. The choice persists per theme (`wallpaperIndex`). Themes with one wallpaper do nothing and show the toast `Only one background`.

### 15.3 Idle screensaver
After `screensaver.idleSeconds` (default 300, 0 = off) with no key, pointer or Pencil input, OPad shows a full-screen black layer with the Omarchy ASCII logo in the theme's `accent` over `bg`, mono type, centered, drifting one cell every 5 s (discrete steps, no easing motion). Any input dismisses it with stock layersOut. It never starts while a Guided Access prompt or a modal is open, and it dims nothing else (the app never changes system brightness). Disabled by Reduce Motion fallback: shows the static logo with no drift.

### 15.4 Clipboard history (Option+Shift+V)
- Keeps the last **50** text items from: OSC 52 writes from terminals, Cmd+C inside OPad, and system pasteboard reads the user triggers with paste. Stored in memory only by default; `clipboard.persist: true` stores them in the Keychain-wrapped app container. Items over 64 KiB are skipped. Passwords entered at SSH prompts never enter history.
- UI: palette-style modal, newest first, type to filter, Return pastes into the focused terminal, Shift+Return copies only, Backspace deletes one, `Clear all` row last. 2pt border, 0 radius, fade-only.
- OSC 52 writes are shown in history even when the app is backgrounded; reads (OSC 52 `?`) remain denied (security rule 8).

### 15.5 Notifications (toast stack)
- Top-right stack under the bar: each toast is a 2pt-border, 0-radius, mono box (`surface` fill, `borderActive` for the newest, `borderInactive` older), max 3 visible, 5 s life, fade in/out (`layersIn`/`layersOut`), never slide. Newer toasts push older down by discrete 5 pt gaps.
- Sources: terminal OSC 9/777 notifications, SSH disconnect/reconnect, widget `err` transitions (13.1), copy/send confirmations. Never iOS alerts or banners while OPad is foreground.
- **Option+Shift+D** toggles Do Not Disturb (toasts stop; a bar indicator `󰂛` shows, using the stock indicator style). **Option+Shift+N** replays the last 10 toasts as a stack, each shown 5 s. DND state persists.

### 15.6 Voice dictation (Option+Shift+X)
Press once to start, again (or Esc) to stop. Uses `SFSpeechRecognizer` with `requiresOnDeviceRecognition = true`; if on-device recognition is unavailable for the locale, the feature shows `Dictation needs on-device speech` and does nothing: it never falls back to server recognition. Partial results appear as a muted inline line in the terminal footer; final text is typed into the focused terminal **without** a trailing newline. A bar indicator with the `ScreenRecording` indicator style shows while the microphone is live. Requires the microphone and speech permissions; the system prompts appear on first use and are explained by the single copy line in Settings.

### 15.7 Acceptance (S9)
- [ ] Option+Shift+C produces an annotatable preview, Copy and Send work, and Option+Shift+4 still moves a tile to workspace 4.
- [ ] Wallpaper cycles through a theme's backgrounds and persists; no slide.
- [ ] Idle for the configured time shows the ASCII logo; any key dismisses; never shows over a modal.
- [ ] History holds 50, filters, pastes; an OSC 52 write appears without focus.
- [ ] Toasts stack top-right, DND hides them, replay shows the last 10.
- [ ] Dictation types on-device text; with on-device recognition missing it refuses rather than using the network.

## 16. S10: Power-user and universal

### 16.1 Resize and split (Option+Ctrl+H/J/K/L, Option+\\)
Resize moves the nearest split edge of the focused tile by 5% per press (Shift held: 1%), clamped 10–90%, applying stock `windows` tile-frame animation (303 ms easeOutQuint). `Option+\\` toggles the focused tile's parent split between horizontal and vertical (Hyprland `togglesplit`) with the same animation.

### 16.2 True fullscreen (Option+Shift+F)
Distinct from monocle (Option+F, which keeps the bar). Hides the bar and all gaps, tile fills the full screen area including the bottom safe inset where the system allows. Option+Shift+F or Esc exits. Layout is restored exactly.

### 16.3 SSH config, ProxyJump, tmux, predictive echo
- **Import:** Settings / Hosts offers `Import ~/.ssh/config`: the user picks a file through the Files document picker. Supported keys: `Host` (exact patterns only), `HostName`, `User`, `Port`, `IdentityFile` (resolved only if the key was also imported), `ProxyJump`, `ProxyCommand` is **not** supported and reported as skipped. Imported hosts show an `imported` tag.
- **ProxyJump:** one or more hops are opened as SSH direct-tcpip channels through Citadel; every hop's host key is pinned and requires Trust. A failed hop reports which hop.
- **Auto-tmux:** per host `autoTmux: true` sets `attachCommand` to `tmux new-session -A -s opad` when none is set. Non-tmux hosts (command missing) fall back to the plain shell with a muted footer note.
- **Predictive echo:** toggle `predictiveEcho` per host (default off). When on, printable keystrokes are drawn locally in a dimmed attribute until the server echo arrives, then reconciled; it is disabled automatically in alternate-screen applications and when no echo arrives within 1 s.

### 16.4 Notes tile (Option+O)
Offline Markdown tile: files in the app's `Documents/notes/*.md`, exposed in Files. Plain monospace editor (SwiftTerm-style text surface, not UITextView chrome), live heading/list/code highlighting using theme tokens, `Cmd+S` implicit autosave every 2 s. Option+O opens the last note; the palette lists notes and `New note`. A note can be sent to the terminal (`Send to terminal` types the file's contents, no newline). Search is local substring. No cloud, no account.

### 16.5 Compact iPhone mode
Runs when the horizontal size class is compact or the screen width is under 600 pt.
- **Layout:** monocle-first: one tile fills the area, others reachable via Option+Tab-style cycling (`Option+]` / `Option+[`) and a tile counter in the bar center. BSP engine still exists; it simply keeps one visible.
- **Bar:** same stock bar but compact: launcher glyph, workspace dots for non-empty workspaces only, active tile name; right pills collapse into Wi-Fi and clock. Respects the Dynamic Island and top safe inset (bar sits below it, never under it). 28 pt height is unchanged.
- **Thumb quick-keys:** a 2pt-border strip above the software keyboard with `Esc Tab Ctrl Alt ↑ ↓ ← → | ~ /` and a leader key; keys use stock surface/border tokens, 0 radius, and send HID-equivalent sequences. Hidden whenever a hardware keyboard is connected.
- Everything else (themes, palette, menu, onboarding) reuses the same components; onboarding step 6 (Guided Access) and the power-button arrow are skipped on iPhone (not applicable).

### 16.6 Acceptance (S10)
- [ ] Option+Ctrl+H/J/K/L resizes nearest edge 5% (1% with Shift), clamped; Option+\\ toggles split; Option+J still focuses down.
- [ ] Option+Shift+F hides the bar and restores the layout exactly; Option+F still keeps the bar.
- [ ] Imported config with a ProxyJump host connects through the hop; ProxyCommand hosts are reported as skipped.
- [ ] Auto-tmux attaches; missing tmux falls back with a note; predictive echo is off in vim.
- [ ] Option+O opens a note; Files shows `notes/`; Option+M still moves to the other display.
- [ ] On iPhone, one tile is visible, the bar sits below the Dynamic Island, quick-keys appear only with no hardware keyboard.

## 17. S11: Embedded userspace Tailscale (tsnet), optional

Goal: reach a host on the user's tailnet from OPad with no separate VPN app, no NetworkExtension and no system VPN profile. Everything is optional: with the feature off, no Go code is linked into the connection path.

### 17.1 Architecture
- **Component:** an optional XCFramework built from `tailscale/libtailscale` (C archive around Go `tsnet`), vendored as a SwiftPM binary target pinned by version and checksum, documented in `THIRD_PARTY.md` (BSD-3 license text included). It is built reproducibly by `scripts/build-tsnet.sh`; the default app build links nothing unless `OPAD_TSNET=YES` is set in `Local.xcconfig` (mirrors `OPAD_MANAGED_WIFI`).
- **Mode:** `tsnet` runs in **userspace networking mode**, entirely inside OPad's process. It makes OPad's own connections to tailnet addresses work; it does not route other apps and installs no VPN. State (node key) lives in the app container, `Documents`-excluded, protected by the Keychain-wrapped key, never in iCloud backup.
- **Bridge to SSH:** Citadel/NIO-SSH connects to a loopback TCP port; a tiny in-process forwarder (`127.0.0.1:<ephemeral>`, one per connected host) dials the tailnet host with `tsnet.Server.Dial` and pipes bytes both ways. SSH host-key pinning, auth and forwarding are unchanged and still end-to-end. Only OPad's own process can reach that port (loopback, random port, per-connection token via connect order).
- **Names:** MagicDNS names resolve inside tsnet; a host entry `tailnet: true` resolves its `hostname` through tsnet rather than system DNS.
- **Lifecycle:** starts on first use or app launch if a tailnet host is configured; stops after 60 s with no tailnet connection while backgrounded; reconnects on foreground. If iPadOS suspends the app, SSH sessions on it drop and rejoin through the existing reconnect path (11.2).

### 17.2 Sign-in UX (no trip out of the app, no Guided Access exit)
1. Settings / Hosts: toggle `Use embedded Tailscale` on a host (or `Connect to tailnet…` in the menu Setup group). Onboarding step 4 (First SSH host) gains a third choice, `Add tailnet host`, when the feature is compiled in.
2. **Auth key path (zero UI):** an auth key may be seeded in `omarchy-pad.json` (`tailnet.authKeyFile` pointing at a file imported like `ssh-key.import`, then deleted on import) or pasted into one Settings field. Preferred for agent-driven setup and works fully inside Guided Access.
3. **Interactive path:** tsnet returns a login URL. OPad opens it in a **Web tile inside OPad** (chromeless, persistent data store), never Safari, never an external app switch, so Guided Access is not exited. When the browser flow completes, the tile closes by itself with the stock windowsOut animation and the connection proceeds. A muted footer line shows `Waiting for sign-in`.
4. States are shown with the stock status pills (`ok` connected, `warn` connecting or needs sign-in, `err` failed); no alerts, sheets or popovers.

### 17.3 Constraints and honesty
- Userspace-only means other apps (Safari, ssh clients) do not see the tailnet; only OPad does. Say so in Settings in one line.
- Direct peer paths over the LAN may trigger the iPadOS Local Network prompt once; relay paths do not. The Local Network checklist in the setup skill (Settings → Privacy & Security → Local Network → OPad ON) still applies.
- Battery and background: no keep-alive tricks; it follows normal iPadOS suspension.
- No telemetry: OPad adds none; tsnet's own control-plane traffic is the only added network use. Users can point `tailnet.controlURL` at a self-hosted coordination server (Headscale-compatible).
- Licenses: record the pinned commit, license and build recipe in `THIRD_PARTY.md`; the binary is rebuilt from source in CI or locally, never an unverified download.

### 17.4 Acceptance (S11)
- [ ] With `OPAD_TSNET` unset, the app contains no tsnet code and behaves as before.
- [ ] With it set and an auth key seeded, a tailnet host connects with no UI and works inside Guided Access.
- [ ] Without a key, the login URL opens in an in-app Web tile, completes, and the tile closes itself; Guided Access is never exited.
- [ ] The loopback forwarder listens only on 127.0.0.1 and closes with the connection.
- [ ] Killing network drops the session and it reconnects through the 11.2 path on foreground.
