#!/usr/bin/env python3
"""The release being made has What's New notes (Shared/WhatsNew.swift).

2.3's first candidate had none: an update from 2.2 would have shown nothing, and Settings ▸
What's New the notes of 2.2 (#451). release-tooling runs this, and the release PR changes version.txt.
"""
from __future__ import annotations

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def releases(catalog: str) -> list[str]:
    return re.findall(r'WhatsNewRelease\(version: "(\d+\.\d+)"', catalog)


class WhatsNew(unittest.TestCase):
    def test_the_release_being_made_has_notes(self):
        catalog = releases((ROOT / "Shared/WhatsNew.swift").read_text(encoding="utf-8"))
        version = (ROOT / "version.txt").read_text(encoding="utf-8").strip()
        self.assertRegex(version, r"^\d+\.\d+\.\d+$")
        self.assertIn(version.rsplit(".", 1)[0], catalog, "add this release to WhatsNewCatalog.releases")
        self.assertEqual(len(catalog), len(set(catalog)))

    def test_the_layout_test_looks_for_the_newest_last_row(self):
        """The Duo layout test scrolls to the last row by name, so new notes rename what it looks for."""
        newest = (ROOT / "Shared/WhatsNew.swift").read_text(encoding="utf-8").split("WhatsNewRelease(version:")[-1]
        rows = re.findall(r'title: String\(localized: "([^"]+)".*?platforms: (\w+|\[[^\]]*\])(, isHighlight: false)?',
                          newest, re.S)
        on_devices = [(title, bool(small)) for title, platforms, small in rows if platforms != "[.mac]"]
        # Highlights come first on the screen, then "Also New".
        last = [title for title, small in on_devices if small] or [title for title, _ in on_devices]
        test = (ROOT / "iOSUITests/AdaptiveLayoutTests.swift").read_text(encoding="utf-8")
        test = test.split("func testWhatsNewScrollsClearOfContinueAndClosesInBothOrientations")[1]
        looked_for = re.search(r'"label BEGINSWITH %@", "([^"]+)"', test)
        self.assertEqual(looked_for and looked_for.group(1), last[-1])


if __name__ == "__main__":
    unittest.main()
