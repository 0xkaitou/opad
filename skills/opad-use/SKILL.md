---
name: opad-use
description: Drive an iPad running OPad hands-free over Control API v3 (:8491) using the standalone MIT `opad-ctl` CLI — 1-frame atomic batching, compact tabular output & persistent keep-alive `pipe`, semantic DOM refs (`--ref`/`--name`/`--clear`/`--enter`), deterministic `web wait` & `term send --wait-idle`, native CoreGraphics `--som`/`--grid` & `ETag 304` screenshots, and multi-session zero-interference hidden background workspaces (`opad-ctl bg [--session NAME]`) with `fingerprint` verification.
---

# OPad Use (`opad-ctl`)

Standalone, zero-dependency MIT CLI (`tools/opad-ctl`) for driving OPad over its opt-in Control API (`:8491`) over LAN, WireGuard/VPN, or loopback (`127.0.0.1:8491`) from an on-device Linux companion.

## Golden Rule — Zero Live Interference

- **Background work stays in `opad-ctl bg`:** Never steal the user's live workspace, keyboard focus, pasteboard, or screensaver — and never pop preview or QA windows over their active screen — unless they explicitly ask you to act on their visible workspace.
- **Always clean up:** Call `opad-ctl bg --session NAME clean` when finished so offscreen WebViews, isolated `WKWebsiteDataStore` cookies/storage, and the ambient Waybar `bg` indicator clear cleanly.
- **Prove zero interference:** Compare `opad-ctl --compact fingerprint` before and after a `bg` workflow to confirm `activeWorkspace`, `focusedTileID`, `panel`, `screensaverActive`, `pasteboardChangeCount`, and `firstResponderClass` are unchanged.

## Fast Stack — Fastest Tier First

1. **1-Call Compact Orientation (zero pixels):**
   ```bash
   opad-ctl --compact what --tiles     # workspace, focus, theme, counts, active tiles, bg sessions
   opad-ctl --compact fingerprint      # live seat state (workspace, focus, panel, saver, pasteboard)
   opad-ctl capabilities               # machine-readable routes, settings, actions, and keys
   ```
   Pass `--compact` (or set `OPAD_COMPACT=1`) for 50–70% fewer tokens; pass `--json` for full JSON.

2. **Hidden Multi-Session Background Spaces (`opad-ctl bg [--session NAME]`):**
   Up to 4 parallel isolated sessions (`[a-z0-9_-]{1,24}`, default `"default"`). Each session runs offscreen at `1280x800` with its own `WKWebsiteDataStore(forIdentifier:)` and in-memory clipboard (`/v1/bg/clip`) — zero impact on the user's visible workspaces, cookies, or `UIPasteboard`. While active, an auto-hiding Waybar `bg` pill lets the user tap to peek or clean at any time.
   ```bash
   opad-ctl bg --session qa1 open browser --url https://example.com --wait-ready 4000
   opad-ctl --compact bg --session qa1 web elements
   opad-ctl bg --session qa1 web fill --name "Search" --clear --enter --value "rust" --return-read
   opad-ctl bg --session qa1 web click --ref 4 --wait-ms 200 --return-elements
   opad-ctl bg --session qa1 web wait --selector "#results" --return-read
   opad-ctl bg --session qa1 web wait --idle --settle-ms 300
   opad-ctl bg --session qa1 screenshot -o bg-som.png --som --grid
   opad-ctl bg --session qa1 clip "staging note"
   opad-ctl bg --session qa1 clip
   opad-ctl --compact bg sessions
   opad-ctl bg --session qa1 clean
   ```

3. **T1 — Direct Typed Live Calls (only when driving the user's visible desktop):**
   ```bash
   # Live settings (atomic patch — never open Settings UI manually!)
   opad-ctl settings                                     # read all settings
   opad-ctl settings screensaverIdleSeconds=0            # turn screensaver off
   opad-ctl settings theme=kanagawa doNotDisturb=true

   # Semantic web driving + deterministic waits (no blind sleep!)
   opad-ctl --compact web elements                       # stamps data-opad-ref 1..60
   opad-ctl web click --ref 3 --wait-ms 200 --return-elements
   opad-ctl web fill --name "Query" --role textbox --clear --enter --value "opad" --return-read
   opad-ctl web wait --load --return-elements
   opad-ctl web wait --selector ".done" --timeout 5000 --return-read

   # Terminal send with inline quiet-idle diff (1 turn instead of send + sleep + read!)
   opad-ctl --compact term send "git status -sb" --wait-idle 200 --wait-timeout 4000
   opad-ctl term key ctrl-c

   # Clickable notifications (tapping jumps straight to workspace N or focuses tile UUID)
   opad-ctl notify "Build finished" "All tests green" --app Codex --workspace 2

   # Vision fallback: Set-of-Marks (--som), pixel ruler (--grid), ETag 304 caching
   opad-ctl screenshot -o shot.png --som --grid 200
   opad-ctl --json screenshot -o shot.png --etag '"<previous-etag>"'
   ```

4. **T2 — 1-Frame Atomic Chains (`batch` / `bg batch`) & Persistent Keep-Alive (`pipe`):**
   Pure WM/settings batches execute inside ONE animation-free frame and automatically restore `(workspace, focus)` unless `--no-restore-focus` is passed.
   ```bash
   opad-ctl --compact batch '[
     {"route":"/v1/workspace","body":{"workspace":5}},
     {"route":"/v1/settings","body":{"screensaverIdleSeconds":0,"doNotDisturb":true}},
     {"route":"/v1/tile/open","body":{"kind":"gameStream","app":"steam","host":"gaming-pc"}}
   ]'

   # Stream multiple commands over ONE TCP_NODELAY HTTP/1.1 Keep-Alive socket:
   opad-ctl --compact pipe <<'EOF'
   what --tiles
   bg --session qa1 open browser --url https://example.com --wait-ready 3000
   bg --session qa1 web elements
   bg --session qa1 clean
   EOF
   ```

5. **T3 — Saved Route Book (`~/.config/opad-ctl/routes.json`):**
   ```bash
   opad-ctl route save gaming '[{"route":"/v1/workspace","body":{"workspace":5}},{"route":"/v1/tile/open","body":{"kind":"gameStream","app":"steam"}}]'
   opad-ctl go gaming
   opad-ctl route list
   ```

6. **Programmatic Apple PencilKit Sketchpad (`pencil draw`) & Silent Background Workspaces:**
   Open tiles silently on another workspace (`--workspace N`, never switching the user's active workspace or stealing focus!), inspect that workspace's tile IDs & frames via `what --tiles --workspace N`, and draw real PencilKit vector strokes onto a single Sketchpad (`--id`) or **spanning seamlessly across every Sketchpad on a workspace** (`--workspace N --normalized`, Liang-Barsky clipped cleanly across tile borders):
   ```bash
   # NEVER call `opad-ctl workspace N` just to clear, open, or draw on a background workspace!
   # CLI form (clear silently, open silently on Workspace 2, inspect frames, draw, notify with jump):
   opad-ctl close --workspace 2
   opad-ctl open pencil --workspace 2
   opad-ctl what --tiles --workspace 2
   opad-ctl pencil draw --workspace 2 --normalized --clear \
     --json '{"strokes":[{"color":"#7aa2f7","width":8,"tool":"pen","points":[[0.2,0.2],[0.8,0.8]]}]}'
   opad-ctl notify "Done" "Ready on Workspace 2" --app Codex --workspace 2

   # Direct loopback HTTP form (works immediately on any installed image, zero redownload):
   curl -sS -X POST "${OPAD_URL:-http://10.0.2.2:8491}/v1/tile/close" \
     -H 'Content-Type: application/json' -d '{"workspace":2}'
   curl -sS -X POST "${OPAD_URL:-http://10.0.2.2:8491}/v1/open" \
     -H 'Content-Type: application/json' -d '{"kind":"pencil","workspace":2}'
   curl -sS "${OPAD_URL:-http://10.0.2.2:8491}/v1/what?tiles=1&workspace=2"
   curl -sS -X POST "${OPAD_URL:-http://10.0.2.2:8491}/v1/pencil/draw" \
     -H 'Content-Type: application/json' \
     -d '{"workspace":2,"clear":true,"normalized":true,"strokes":[{"color":"#7aa2f7","width":8,"tool":"pen","points":[[0.2,0.2],[0.8,0.8]]}]}'
   curl -sS -X POST "${OPAD_URL:-http://10.0.2.2:8491}/v1/notify" \
     -H 'Content-Type: application/json' \
     -d '{"summary":"Done","body":"Ready on Workspace 2","app":"Codex","workspace":2}'
   # Inspect rendered Workspace 2 snapshot (including Sketchpad strokes) without switching workspaces:
   curl -sS "${OPAD_URL:-http://10.0.2.2:8491}/v1/screen?workspace=2" -o /tmp/ws2.png
   ```
   **Sketchpad Art Tips:**
   - **Preserve aspect ratio:** The workspace is landscape (~`1.48:1`, e.g. `1369×924` — read exact bounds from `/v1/what?tiles=1&workspace=N`). Map SVG `(x, y)` with ONE uniform scale (`scale = min(W*0.86/svgW, H*0.80/svgH)`) centered on `(cx, cy)` so wide wordmarks never stretch vertically!
   - **Crisp vector widths:** Use `width: 4..10` for outlines/lettering and `12..18` max for bold accents (`pen` / `monoline` crisp uniform ink — never 40–64 pt blobs). Trace clean outer contours or centerlines rather than thick overlapping scanlines.
   - **Verify visually offscreen:** Use `GET /v1/screen?workspace=N` (or `opad-ctl screenshot --workspace N -o ws.png`) to inspect the full tiled Sketchpad composite without ever disturbing the user's active workspace.


## Local Web / Landing Page Preview (`/sites/`)
- Write HTML/CSS/JS prototypes into `~/ipad/Sites/<name>/index.html` (OPad `Documents/Sites/<name>/index.html`).
- Open live preview in a tiled OPad Browser: `opad-ctl open web --url http://127.0.0.1:8491/sites/<name>/` (or `POST /v1/open {"kind":"web","address":"http://127.0.0.1:8491/sites/<name>/"}`).
- Visually inspect with `opad-ctl screenshot` and reload after edits with `opad-ctl web reload` (served loopback-only with `Cache-Control: no-store`).
## Endpoint Setup

```bash
opad-ctl config set --host http://<ipad-ip>:8491 --token <bearer-token>
opad-ctl config show
```
Or pass `--host` / `$OPAD_URL` and `--token` / `$OPAD_TOKEN`. Without any setting, `opad-ctl` defaults to `http://127.0.0.1:8491`.

## Safety Boundaries (Enforced Server-Side)
- Control API never reads or writes lock PINs, SSH private keys, passwords, cookies, clipboard contents (`fingerprint` reads only `pasteboardChangeCount`), or private/incognito window contents.
- Private and incognito tiles are refused (`403`) on `web elements` / `returnElements` and strictly excluded from `--som` overlays and `X-OPad-Refs`.
- `web elements` never reads `input[type=password]` values.
- All `/v1/bg/*` and read endpoints are strictly passive: they never wake the screensaver or disturb the user's live seat.
