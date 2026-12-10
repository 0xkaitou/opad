#!/usr/bin/env python3
"""Tests for scripts/check-nerd-icons.py. Run: python3 scripts/tests/test_check_nerd_icons.py"""
import importlib.util
import os
import sys
import unittest

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("check_nerd_icons", os.path.join(HERE, "..", "check-nerd-icons.py"))
gate = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gate)


def flagged(src, rel="App/X.swift"):
    return list(gate.problems(src, rel))


class CheckNerdIconsTests(unittest.TestCase):
    def test_bare_text_glyphs_fail(self):
        for src in ['Text("\\u{F0209}").font(f)', 'Text("\\u{e0b0}")', 'Text("\U000F012C")', 'Text(" Home")',
                    "Text(glyph)", "Text(glyph + \" \")", "Text(item.glyph)", "Text(QuickCommandMenu.glyph)",
                    "Text(BarGlyph.close)", "Text(verbatim: content.glyph)", "  Text(\n    BarGlyph.magnify\n  )"]:
            self.assertEqual(len(flagged(src)), 1, src)

    def test_text_and_nerd_icons_pass(self):
        for src in ['Text("Leader \\(wm.leader.glyph)")', 'Text(title)', 'Text("\\u{2318} Q")', 'NerdIcon("\\u{F0209}", size: 28)',
                    "NerdIcon(BarGlyph.close, size: 12)", "// Text(glyph) was clipped", "AddressText(glyph)",
                    'Text(glyph) // nerd-icons: text']:
            self.assertEqual(flagged(src), [], src)

    def test_only_nerd_icons_own_fallback_is_allowed(self):
        line = 'Text(glyph + " ").font(f) // nerd-icons: fallback'
        self.assertEqual(flagged(line, "App/StockAppearance.swift"), [])
        self.assertEqual(len(flagged(line, "App/BarPanels.swift")), 1)

    def test_the_app_is_clean(self):
        self.assertEqual(gate.main(), 0)


if __name__ == "__main__":
    unittest.main()
