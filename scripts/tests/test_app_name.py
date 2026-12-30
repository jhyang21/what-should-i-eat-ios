"""Tests for scripts/app_name.py. Run: python -m unittest discover -s scripts/tests"""

import contextlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import app_name  # noqa: E402

SOURCE = {
    "storeName": "Fork Oracle",
    "subtitle": "Which way is dinner? Solved.",
    "homeScreenLabel": "Fork Oracle",
    "retired": ["Which Way Is Dinner?", "Plate Pal"],
}
PLIST = """<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
\t<key>CFBundleDisplayName</key>
\t<string>Which Way Is Dinner?</string>
\t<key>CFBundleName</key>
\t<string>$(PRODUCT_NAME)</string>
</dict>
</plist>
"""


def used(text, **changes):
    return [text[a:b] for a, b in app_name.retired_uses(text, {**SOURCE, **changes})]


class SourceTests(unittest.TestCase):
    def problems(self, **changes):
        return " ".join(app_name.field_problems({**SOURCE, **changes}))

    def test_a_sound_source_passes(self):
        self.assertEqual(self.problems(), "")

    def test_each_limit_is_the_longest_that_passes(self):
        self.assertEqual(app_name.LIMITS, {"storeName": 30, "subtitle": 30, "homeScreenLabel": 12})
        for key, limit in app_name.LIMITS.items():
            self.assertEqual(self.problems(**{key: "x" * limit}), "", key)
            self.assertIn(f"{key} has {limit + 1} characters", self.problems(**{key: "x" * (limit + 1)}))

    def test_apples_naming_rules(self):
        self.assertIn("filler", self.problems(storeName="Fork App"))
        self.assertIn("filler", self.problems(subtitle="Dinner for $0"))
        self.assertIn("filler", self.problems(subtitle="Free dinner picks"))
        self.assertEqual(self.problems(subtitle="Nut-free happy dinners"), "")
        self.assertIn("repeats the name's oracle", self.problems(subtitle="Your dinner oracle"))

    def test_blank_stray_missing_and_reused_values_fail(self):
        self.assertIn("empty", self.problems(subtitle=""))
        self.assertIn("stray spaces", self.problems(storeName="Fork  Oracle"))
        self.assertIn("both current and retired", self.problems(retired=["Fork Oracle"]))
        self.assertIn("exactly these keys", self.problems(extra=1))


class NameOrCopyTests(unittest.TestCase):
    """The one rule that tells a retired name from the same words as copy."""

    def test_title_case_is_the_name(self):
        for text in ["Which Way Is Dinner? Privacy", "the Which Way Is Dinner app", "WHICH WAY IS DINNER?",
                     "Which way Is dinner?", "Welcome to Which Way Is Dinner!", "Try Plate Pal", "PLATE PAL"]:
            self.assertEqual(len(used(text)), 1, text)

    def test_a_whole_question_in_sentence_case_is_copy(self):
        for text in ["Which way is dinner?", "Which way is dinner? Solved.", '"Which way is dinner?" is the question.',
                     "Ask which way is dinner?", "Hungry. Which way is dinner?", "It asks: Which way is dinner?",
                     "# A heading\n\nWhich way is dinner?\n\nnext", "<string>Which way is dinner?</string>"]:
            self.assertEqual(used(text), [], text)

    def test_a_question_used_as_a_name_is_caught_in_sentence_case_too(self):
        for text in ["Which way is dinner? is an iPhone app", "Which way is dinner?\niPhone app",
                     "Welcome to Which way is dinner?", "Open Which way is dinner? Then tap.",
                     "Which way is dinner helps you"]:
            self.assertEqual(len(used(text)), 1, text)

    def test_ordinary_words_of_a_name_that_is_no_question_are_copy(self):
        for text in ["your plate pal", "Plate pal: ramen."]:
            self.assertEqual(used(text), [], text)

    def test_the_word_i_keeps_its_capital_in_copy(self):
        retired = ["Where Do I Go?"]
        self.assertEqual(used("Where do I go?", retired=retired), [])
        self.assertEqual(len(used("where do i go?", retired=retired)), 1)

    def test_a_name_split_over_lines_is_found(self):
        for text in ["the Which Way\nIs Dinner? page", "/// the Which\n/// Way Is Dinner? page"]:
            self.assertEqual(len(used(text)), 1, text)

    def test_identifiers_are_not_the_name(self):
        for text in ["WhichWayIsDinner", "which-way-is-dinner", "com.example.whichwayisdinner", "plate_pal"]:
            self.assertEqual(used(text), [], text)

    def test_a_retired_name_inside_the_current_one_is_not_a_use(self):
        self.assertEqual(used("Plate Pal Plus and Plate Pal", storeName="Plate Pal Plus"), ["Plate Pal"])


class TreeTests(unittest.TestCase):
    """A small repo, checked and written through main()."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.files = {
            "Config/name.json": json.dumps(SOURCE),
            "App/Info.plist": PLIST,
            "App/View.swift": 'Text("Hungry?")\n',
            "fastlane/metadata/en-US/name.txt": "Which Way Is Dinner?\n",
            "fastlane/metadata/en-US/subtitle.txt": "Old\n",
            "README.md": "# Which Way Is Dinner?\n\nWhich way is dinner?\n",
            "logs/run.log": 'affecting "Which Way Is Dinner?" Application\n',
        }
        for path, text in self.files.items():
            self.put(path, text)
        for attribute, value in [("LINES", {"README.md": ("# {name}",)}), ("INTERNAL", {"logs/": "recorded"})]:
            patch = mock.patch.object(app_name, attribute, value)
            patch.start()
            self.addCleanup(patch.stop)

    def put(self, path, text):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text, encoding="utf-8")
        self.files[path] = text

    def read(self, path):
        return (self.root / path).read_text(encoding="utf-8")

    def run_main(self, *args):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            status = app_name.main(list(args), root=self.root, paths=sorted(self.files))
        return status, out.getvalue()

    def assert_check_fails(self, words):
        status, out = self.run_main("--check")
        self.assertEqual(status, 1)
        self.assertIn(words, out)

    def test_one_edit_to_the_source_renames_every_surface(self):
        self.assertEqual(self.run_main("--check")[0], 1)
        self.assertEqual(self.read("README.md"), self.files["README.md"], "--check writes nothing")
        self.assertEqual(self.run_main()[0], 0)
        self.assertEqual(self.run_main("--check")[0], 0)
        self.assertEqual(self.read("README.md"), "# Fork Oracle\n\nWhich way is dinner?\n")
        self.assertEqual(self.read("App/Info.plist"), PLIST.replace("Which Way Is Dinner?", "Fork Oracle"))
        self.assertEqual(self.read("logs/run.log"), self.files["logs/run.log"])

        again = {**SOURCE, "storeName": "Spoon & Co", "homeScreenLabel": "Spoon & Co",
                 "retired": [*SOURCE["retired"], "Fork Oracle"]}
        self.put("Config/name.json", json.dumps(again))
        self.assertEqual(self.run_main()[0], 0)
        self.assertEqual(self.run_main("--check")[0], 0)
        self.assertEqual(self.read("README.md"), "# Spoon & Co\n\nWhich way is dinner?\n")
        self.assertIn("<string>Spoon &amp; Co</string>", self.read("App/Info.plist"))

    def test_a_rename_that_forgets_the_old_name_stops(self):
        self.run_main()
        self.put("Config/name.json", json.dumps({**SOURCE, "storeName": "Spoon Sage"}))
        with self.assertRaisesRegex(SystemExit, "Fork Oracle.*add it to `retired`"):
            self.run_main()

    def test_each_surface_that_drifts_fails(self):
        self.run_main()
        for path in ["App/Info.plist", "fastlane/metadata/en-US/name.txt", "fastlane/metadata/en-US/subtitle.txt",
                     "README.md"]:
            right = self.read(path)
            self.put(path, right.replace("Fork Oracle", "Fork Orakel").replace("Solved", "Done"))
            self.assert_check_fails(path)
            self.put(path, right)
        self.assertEqual(self.run_main("--check")[0], 0)

    def test_the_old_name_in_a_new_file_fails(self):
        self.run_main()
        self.put("docs/new.md", "One\nWhich Way Is Dinner? helps.\n")
        self.assert_check_fails("docs/new.md:2: retired name")

    def test_the_name_written_out_in_swift_fails(self):
        self.run_main()
        self.put("Packages/Kit/Sources/Kit/About.swift", 'Text("Fork Oracle")\n')
        self.assert_check_fails("About.swift: writes out the app's name")

    def test_an_internal_entry_with_nothing_to_cover_fails(self):
        self.run_main()
        self.put("logs/run.log", "clean\n")
        self.assert_check_fails("INTERNAL lists logs/")

    def test_a_source_over_a_limit_writes_nothing(self):
        self.put("Config/name.json", json.dumps({**SOURCE, "homeScreenLabel": "Fork Oracle Pro"}))
        self.assertEqual(self.run_main()[0], 1)
        self.assertEqual(self.read("README.md"), self.files["README.md"])


class RepoTests(unittest.TestCase):
    def test_this_repo_passes(self):
        source = app_name.load()
        self.assertEqual(app_name.field_problems(source), [])
        self.assertEqual(app_name.surface_problems(app_name.ROOT, source, app_name.tracked()), [])


if __name__ == "__main__":
    unittest.main()
