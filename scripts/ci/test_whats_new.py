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


if __name__ == "__main__":
    unittest.main()
