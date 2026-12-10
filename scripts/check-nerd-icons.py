#!/usr/bin/env python3
"""Fail if any App view draws a Nerd Font private-use glyph through a bare SwiftUI Text.

Nerd Font Material glyphs ink wider than the font's one-cell advance, so a Text sized to that advance slices the icon's
edge off. Every such glyph goes through NerdIcon (App/StockAppearance.swift), which draws the glyph's own outline,
centred, in a box that holds all of its ink.

A Text call fails when its argument has a private-use glyph (U+E000-U+F8FF, U+F0000-U+10FFFF, literal or \\u{...}),
names BarGlyph, or is a glyph-named value (`glyph`, `item.glyph`, `glyph + " "`). The one allowed bare Text is
NerdIcon's own fallback for a glyph the font lacks; any other deliberate one needs `// nerd-icons: text` on its line.
"""
import re
import sys
from pathlib import Path

root = Path(__file__).resolve().parents[1]
PUA = re.compile(r"[\ue000-\uf8ff\U000f0000-\U0010ffff]")
ESCAPE = re.compile(r"\\u\{0*([0-9a-fA-F]{1,6})\}")
GLYPH_VALUE = re.compile(r"^\s*(?:verbatim:\s*)?(?:[A-Za-z_][\w.]*)?(?:glyph|Glyph)\s*(?:\+.*)?$", re.S)
TEXT = re.compile(r"(?<![\w.])Text\s*\(")


def private_use(code: int) -> bool:
    return 0xE000 <= code <= 0xF8FF or code >= 0xF0000


def argument(src: str, start: int) -> str:
    depth, i = 1, start
    while i < len(src) and depth:
        depth += {"(": 1, ")": -1}.get(src[i], 0)
        i += 1
    return src[start:i - 1]


def problems(src: str, rel: str):
    lines = src.splitlines()
    for m in TEXT.finditer(src):
        line_no = src.count("\n", 0, m.start()) + 1
        line = lines[line_no - 1]
        if "nerd-icons: text" in line or line.lstrip().startswith("//") or line.lstrip().startswith("///"):
            continue
        if rel == "App/StockAppearance.swift" and "nerd-icons: fallback" in line:
            continue
        arg = argument(src, m.end())
        why = None
        if PUA.search(arg) or any(private_use(int(h, 16)) for h in ESCAPE.findall(arg)):
            why = "a Nerd Font private-use glyph"
        elif "BarGlyph." in arg:
            why = "a BarGlyph glyph"
        elif GLYPH_VALUE.match(arg):
            why = f"a glyph value ({arg.strip()})"
        if why:
            yield f"{rel}:{line_no}: bare Text draws {why}; use NerdIcon(...) so its ink is never clipped"


def main() -> int:
    errors = []
    for source in sorted((root / "App").rglob("*.swift")):
        rel = str(source.relative_to(root))
        errors += problems(source.read_text(), rel)
    stock = (root / "App" / "StockAppearance.swift").read_text()
    if "struct NerdIcon" not in stock:
        errors.append("App/StockAppearance.swift: NerdIcon is missing")
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
