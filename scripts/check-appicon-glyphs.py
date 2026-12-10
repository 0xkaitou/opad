#!/usr/bin/env python3
"""Checks every AppIconResolver fallback glyph has a non-empty outline in the bundled JetBrainsMono Nerd Font.

Needs fontTools (`pip install fonttools`, or a venv). Exits 1 if a codepoint is missing or has no ink.
"""
import pathlib
import re
import sys

from fontTools.pens.boundsPen import BoundsPen
from fontTools.ttLib import TTFont

root = pathlib.Path(__file__).resolve().parent.parent
source = (root / "Core/AppIconResolver.swift").read_text()
table = source.split("static let glyphCodepoints", 1)[1].split("= [", 1)[1].split("\n    ]", 1)[0]
codes = re.findall(r'"([^"]+)":\s*0x([0-9A-Fa-f]+)', table)
font = TTFont(root / "Resources/Fonts/JetBrainsMonoNerdFont-Regular.ttf")
cmap, glyphs = font.getBestCmap(), font.getGlyphSet()
bad = 0
for app, hexcode in codes:
    cp = int(hexcode, 16)
    name = cmap.get(cp)
    bounds = None
    if name:
        pen = BoundsPen(glyphs)
        glyphs[name].draw(pen)
        bounds = pen.bounds
    ok = bounds is not None and bounds[2] > bounds[0] and bounds[3] > bounds[1]
    bad += not ok
    print(f"{'ok ' if ok else 'BAD'} {app:<16} U+{cp:X} {name or 'missing from cmap'} {bounds}")
print(f"{len(codes) - bad}/{len(codes)} glyphs have ink")
sys.exit(1 if bad or not codes else 0)
