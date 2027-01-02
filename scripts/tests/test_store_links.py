"""The privacy policy and support addresses: one source each, shipped in
the app, and no TestFlight build while one is a placeholder.

Run: python -m unittest discover -s scripts/tests
"""

import re
import sys
import tempfile
import unittest
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "ci"))
import check_store_links as links  # noqa: E402

SWIFT = ROOT / "Packages/WSIEKit/Sources/WSIEFeatures/Settings/SettingsLinks.swift"


class AddressTests(unittest.TestCase):
    def test_a_public_https_address_passes(self):
        for text in ["https://whatshouldieat.app/privacy\n", "https://a-b.github.io", "https://x.co:8443/p?q=1#top"]:
            self.assertIsNone(links.problem(text), text)

    def test_anything_else_fails(self):
        for text in ["", "PLACEHOLDER-OWNER: privacy policy URL.\n", "http://whatshouldieat.app/privacy",
                     "https://", "https://localhost/privacy", "https://127.0.0.1/privacy", "https://whatshouldieat.app/PLACEHOLDER", "https://example.com/privacy",
                     "https://www.example.org", "https://pages.test/p", "whatshouldieat.app/privacy",
                     "https://whatshouldieat.app/privacy PLACEHOLDER", "https://a.app\nhttps://b.app"]:
            self.assertIsNotNone(links.problem(text), text)

    def test_unready_knows_each_mark_and_an_empty_text(self):
        with tempfile.TemporaryDirectory() as folder:
            page = Path(folder, "page.md")
            self.assertEqual(links.unready(page), "is missing")
            for text, why in [
                ("", "is empty"), ("\ufeff\n", "is empty"), ("# --- _ * \n", "is empty"),
                *((f"Write to {mark}.\n", "still holds 1 placeholder(s)")
                  for mark in ["PLACEHOLDER-OWNER", "Place Holder", "place\nholder", "TODO", "todo", "Tbd", "FIXME", "Lorem  ipsum"]),
                *((text, None) for text in ["5", "\u00e9", "A to-do list.\n", "Todos and mastodon.\n", "A place holders like.\n"]),
            ]:
                page.write_text(text, encoding="utf-8")
                self.assertEqual(links.unready(page), why, text)

    def test_every_file_and_page_is_checked(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            good = {**{path: "https://whatshouldieat.app/page\n" for path in links.LINKS},
                    **{page: "# A page\n" for page in links.LINKS.values()}}
            self.assertEqual(len(links.check(root)), len(good))
            for path, text in good.items():
                (root / path).parent.mkdir(parents=True, exist_ok=True)
                (root / path).write_text(text, encoding="utf-8")
            self.assertEqual(links.check(root), [])
            for path, text in good.items():
                for bad in ["PLACEHOLDER-OWNER: to fill in.\n", "Placeholder: to fill in.\n", "\ufeff\n"]:
                    (root / path).write_text(bad, encoding="utf-8")
                    self.assertEqual(len(links.check(root)), 1, (path, bad))
                (root / path).write_text(text, encoding="utf-8")


class WiringTests(unittest.TestCase):
    def test_the_app_ships_and_reads_the_checked_files(self):
        project = (ROOT / "project.yml").read_text(encoding="utf-8")
        app = project.split("\n  WhatShouldIEat:\n", 1)[1].split("\n  WhatShouldIEatTests:\n", 1)[0]
        shipped = re.findall(r"- path: (fastlane/\S+)\n\s+buildPhase: resources\n", app)
        self.assertEqual(sorted(shipped), sorted(links.LINKS))
        read = re.findall(r'file: "(\w+)"', SWIFT.read_text(encoding="utf-8"))
        self.assertEqual(sorted(read), sorted(PurePosixPath(path).stem for path in links.LINKS))

    def test_the_testflight_job_checks_before_it_builds(self):
        text = (ROOT / ".github/workflows/testflight.yml").read_text(encoding="utf-8")
        command = "run: python3 -I -B scripts/ci/check_store_links.py\n"
        self.assertEqual(text.count(command), 1)
        self.assertLess(text.index(command), text.index("run: xcodegen generate"))


if __name__ == "__main__":
    unittest.main()
