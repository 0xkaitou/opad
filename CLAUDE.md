# OPad

## Product Law: Treat Every WebApp Like a Native App

1. **Persist auth, cookies and app state forever.** Every Web tile that is not ephemeral uses `WKWebsiteDataStore.default()`, never a per-URL hashed store, so one sign-in covers every tile and survives relaunches. The tile `private` flag hides a tile from agents; it is not incognito and stays on the shared store.
2. **Resume cleanly where the user left off.** No cold reloads, and no backend disconnect or login screens (such as the Xpra `connect.html` page) on a workspace switch or after sleep.
3. **Carry real native identity.** Use the real app name, its custom icon and the Dock running dot, never a generic monitor glyph or raw backend chrome.
4. **Strip browser and iPadOS noise.** Set `writingToolsBehavior = .none`. No Speak, Apple Intelligence or accidental edit-callout pills. Keep native Cmd+C/V/R/[/], keep Password AutoFill on web login fields, and support a one-finger edge pull for Back/Forward.

## Nerd Font Icons

Never draw a Nerd Font private-use glyph through a bare SwiftUI `Text(...)`: its ink is wider than the font's advance, so Text clips it. Always use `NerdIcon(glyph, size:)` (App/StockAppearance.swift).
`python3 scripts/check-nerd-icons.py` must exit 0 on every commit.

## Everything else

The repo map, build and test commands, and recipes for extending OPad live in AGENTS.md, which Claude Code loads through the import below. Other agents read [AGENTS.md](AGENTS.md) directly.

@AGENTS.md
