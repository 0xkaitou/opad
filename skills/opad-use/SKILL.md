---
name: opad-use
description: Drive an iPad running OPad hands-free over Control API v2 (:8491) using the standalone MIT `opad-ctl` CLI — live settings, themes, wallpapers, workspaces, tiling/fullscreen/move/resize, app & 120Hz GameStream launching, terminal input, compact web element inspection & clicking, T2 batched action chains, and T3 saved routes. Use whenever the user asks an agent to change an OPad setting, switch workspaces/themes, open or arrange apps, control a browser/terminal tile, or run multi-step OPad workflows.
---

# OPad Use (`opad-ctl`)

Standalone, zero-dependency MIT CLI (`tools/opad-ctl`) for driving OPad over its opt-in Control API v2 (`:8491`). Works over LAN, Tailscale, or loopback (`127.0.0.1:8491`) from an on-device Linux companion.

## Fast Stack — Fastest Tier First

1. **Orient cheaply first (zero pixels):**
   ```bash
   opad-ctl what          # compact workspace, focus, panel, theme, screensaver, lock
   opad-ctl state         # full workspaces, windows, hosts, apps, bar & dock JSON
   opad-ctl capabilities  # discover all routes, 29 settings, 32 actions, and keys
   ```
   Only take a `screenshot` when visual inspection is genuinely needed.

2. **T1 — Direct Typed Calls (1 round-trip, <50 ms):**
   ```bash
   # Live settings (atomic patch — never open the Settings UI manually!)
   opad-ctl settings                                     # read all 29 settings
   opad-ctl settings screensaverIdleSeconds=0            # turn screensaver off
   opad-ctl settings theme=kanagawa doNotDisturb=true    # patch multiple at once
   opad-ctl settings gameStreamBitrateMbps=80 gameStreamResolution=1200p

   # Themes & wallpapers
   opad-ctl themes
   opad-ctl theme ristretto
   opad-ctl wallpaper next
   opad-ctl wallpaper 0

   # Workspaces, apps & window management
   opad-ctl workspace 3
   opad-ctl open browser --url https://example.com --workspace 3
   opad-ctl open webapp --name Spotify --workspace 2
   opad-ctl open terminal --host-name my-linux-box --workspace 1
   opad-ctl open gameStream --app steam --host-name gaming-pc --workspace 5
   opad-ctl open localLinux
   opad-ctl open files
   opad-ctl open notes
   opad-ctl open sketch
   opad-ctl open gameVibes --slug snake
   opad-ctl open settings
   opad-ctl move <tile-id> --workspace 4
   opad-ctl fullscreen --on
   opad-ctl float <tile-id> --on
   opad-ctl resize 0.1
   opad-ctl action toggle-split
   opad-ctl action dismiss

   # Drive terminals without touching the keyboard
   opad-ctl term send "git status"
   opad-ctl term key ctrl-c
   opad-ctl term reconnect

   # Drive web pages text-first (no screenshots needed!)
   opad-ctl web elements                                 # compact numbered controls
   opad-ctl web click --selector "button.submit"
   opad-ctl web fill --selector "input[name=q]" --value "hello"
   opad-ctl web press --key Enter
   opad-ctl web scroll --direction down --pixels 600
   opad-ctl web read
   ```

3. **T2 — On-Device Action Chains (`POST /v1/batch`, up to 20 steps in 1 call):**
   ```bash
   opad-ctl batch '[
     {"route":"/v1/workspace","body":{"workspace":5}},
     {"route":"/v1/settings","body":{"screensaverIdleSeconds":0,"doNotDisturb":true}},
     {"route":"/v1/tile/open","body":{"kind":"gameStream","app":"steam","host":"gaming-pc"}}
   ]'
   ```
   Pass `--continue` to keep executing after a failed step, or `--delay MS` (`0..2000`) to space steps.

4. **T3 — Saved Route Book (`~/.config/opad-ctl/routes.json`):**
   ```bash
   opad-ctl route save gaming '[{"route":"/v1/workspace","body":{"workspace":5}},{"route":"/v1/tile/open","body":{"kind":"gameStream","app":"steam"}}]'
   opad-ctl go gaming
   opad-ctl route list
   opad-ctl route show gaming
   opad-ctl route rm gaming
   ```
   Override the config directory with `OPAD_CTL_CONFIG_DIR`.

## Endpoint Setup

```bash
opad-ctl config set --host http://<ipad-lan-or-tailscale-ip>:8491 --token <bearer-token>
opad-ctl config show
```
Or pass `--host` / `$OPAD_URL` and `--token` / `$OPAD_TOKEN`. Without any setting, `opad-ctl` defaults to `http://127.0.0.1:8491` for on-device Linux companions.

## Safety Boundaries (Enforced Server-Side)
- Control API never reads or writes lock PINs, SSH private keys, passwords, cookies, or private/incognito window contents.
- `web elements` omits `input[type=password]` and never reads input `.value` or storage.
- Reads (`what`, `state`, `settings`, `themes`, `capabilities`) never mutate state or wake the screensaver.
