# Contributing to OPad

Thanks for helping. OPad aims at one thing: Omarchy 4.6 parity on iPad, so a stock Omarchy user feels at home in one click. Upstream Omarchy behaviour is the spec; when OPad differs, say why in the PR.

## Before you start

- The window manager lives in `Core/` as plain Swift. Its rules, with test vectors, are in [docs/SHARED-WM-CONTRACT.md](docs/SHARED-WM-CONTRACT.md). Change the contract and its vectors together with the code.
- Design tokens, the palette format and the full chord map are in [DESIGN.md](DESIGN.md).
- Keep the repo generic: no personal host names, addresses, accounts, team IDs or keys. Personal values go in the gitignored `Local.xcconfig` and `local/`.

## Build and test

```sh
brew install xcodegen
xcodegen generate
xcodebuild -project OPad.xcodeproj -scheme OPad \
  -destination 'platform=iOS Simulator,id=SIMULATOR_UUID' \
  -onlyUsePackageVersionsFromResolvedFile -skipPackagePluginValidation test
```

Tests in `Tests/` (CoreTests) cover `Core/` and must not import the app. Tests in `AppTests/` (ShellIntegrationTests) run against the app with `@testable import OPad`.

## Checks every commit must pass

```sh
python3 scripts/check-motion.py       # only the stock Omarchy motion table
python3 scripts/check-nerd-icons.py   # Nerd Font glyphs go through NerdIcon, never a bare Text
```

- **Motion:** panels and windows use only the animations in `App/StockMotion.swift`, which mirror upstream. No springs, slides or sheets.
- **Icons:** a Nerd Font private-use glyph drawn by a bare SwiftUI `Text` gets clipped. Use `NerdIcon(glyph, size:)`.
- Build both Wi-Fi variants when you touch networking: `OPAD_MANAGED_WIFI=NO` (the default) and `YES`.

## Pull requests

One topic per PR, with tests. Fill in the template: what changed, how it matches upstream Omarchy, and how you tested it (Simulator, device, or both).
