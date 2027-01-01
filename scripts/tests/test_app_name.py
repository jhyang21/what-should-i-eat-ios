"""Tests for scripts/app_name.py. Run: python -m unittest discover -s scripts/tests"""

import contextlib
import io
import json
import plistlib
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import app_name  # noqa: E402
import strict_json  # noqa: E402

QUESTION = {"name": "Which Way Is Dinner?", "copy": "Which way is dinner?"}
SOURCE = {
    "storeName": "Fork Oracle",
    "subtitle": "Which way is dinner? Solved.",
    "homeScreenLabel": "Fork Oracle",
    "retired": [QUESTION, {"name": "Plate Pal"}],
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


def retired(*names):
    return [name if isinstance(name, dict) else {"name": name} for name in names]


def used(text, **changes):
    """The retired names `text` uses, without their marks."""
    names = app_name.Names({**SOURCE, **changes})
    return [app_name.plain(match[0]) for match, _, is_retired in names.uses(text) if is_retired]


class SourceTests(unittest.TestCase):
    def problems(self, **changes):
        return " ".join(app_name.source_problems({**SOURCE, **changes}))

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
        self.assertIn("repeats the name's fork", self.problems(storeName="Forkly Fork", subtitle="Lunch/fork sorted"))
        self.assertEqual(self.problems(storeName="Pat's Fork", subtitle="What’s for dinner"), "")

    def test_malformed_fields_fail(self):
        for changes, message in [
            ({"subtitle": ""}, "no words"), ({"storeName": "Fork  Oracle"}, "stray spaces"),
            ({"storeName": 7}, "no text"), ({"storeName": 'Fork "O"'}, "holds one of"), ({"extra": 1}, "exactly these keys"),
            ({"subtitle": "Dinner \ud83c solved"}, "unprintable"), ({"retired": retired("Pal\x01")}, "needs a name"),
            ({"retired": retired("FORK ORACLE")}, "both current and retired"),
            ({"retired": retired("Fork Oracle?")}, "both current and retired"),
            ({"storeName": "Pat’s", "retired": retired("Pat's")}, "both current and retired"),
            ({"retired": "Plate Pal"}, "must be a list"), ({"retired": ["Plate Pal"]}, "needs a name"),
            ({"retired": retired("")}, "needs a name"), ({"retired": retired("?")}, "needs a name"),
            ({"retired": [{"copy": "plate pal"}]}, "needs a name"),
            ({"retired": [{"name": "Plate Pal", "copy": "a pal"}]}, "in other capitals"),
            ({"retired": [{"name": "Plate Pal", "copy": "Plate Pal"}]}, "in other capitals"),
        ]:
            self.assertIn(message, self.problems(**changes), changes)


class MatchTests(unittest.TestCase):
    def test_a_name_matches_in_any_capitals_and_place(self):
        for text in ["Plate Pal", "# plate pal", "PLATE PAL picks", "Plate pal: ramen.", "your plate pal", "Plate Pal-style"]:
            self.assertEqual(len(used(text)), 1, text)
        for text in ["# Forkly", "Forkly picks.", "**Forkly**", "_forkly_", "Try forkly."]:
            self.assertEqual(len(used(text, retired=retired("Forkly"))), 1, text)

    def test_only_the_exact_copy_form_is_copy(self):
        for text in ["Which way is dinner?", "Which way is dinner? Solved.", "ask: Which way\nis dinner?"]:
            self.assertEqual(used(text), [], text)
        for text in ["Which Way Is Dinner?", "WHICH WAY IS DINNER?", "which way is dinner?", "Which way is dinner"]:
            self.assertEqual(len(used(text)), 1, text)

    def test_marks_do_not_change_the_verdict(self):
        for form, count in [("Which way is dinner?", 0), ("Which Way Is Dinner?", 1)]:
            split = form.replace(" is ", " **is** ").replace(" Is ", " **Is** ")
            for text in [f"Welcome to {form}", f"Welcome to **{form}**", f"_{form}_", f"`{form}`", f"## {form}",
                         f"> {form}", f'"{form}"', f"“{form}”", f"<b>{form}</b>", split, f"**{form[:-1]}**?",
                         f"[{form[:-1]}](https://a.example/b)?", f"'{form[:-1]}'?", f"<b>{form[:-1]}</b>?"]:
                self.assertEqual(len(used(text)), count, text)

    def test_links_tags_and_escapes_do_not_hide_a_name(self):
        for text in ["[Plate](u) Pal", "Plate [Pal](u)", "Plate <b>Pal</b>", "Plate&nbsp;Pal", "Plate<br>Pal",
                     "Plate\\\nPal", r"Hi\nPlate Pal", r"Plate\nPal", "iOS/Plate Pal", "Plate Pal.Then"]:
            self.assertEqual(used(text), ["Plate Pal"], text)
        self.assertEqual(len(used(r"Hi\nForkly", retired=retired("Forkly"))), 1)

    def test_a_name_is_found_over_one_line_break_only(self):
        for text in ["the Plate\nPal page", "/// the Plate\n/// Pal page", "> the Plate\n> Pal page"]:
            self.assertEqual(used(text), ["Plate Pal"], text)
        self.assertEqual(used("One plate\n\nPal two"), [])

    def test_identifiers_addresses_and_paths_are_not_the_name(self):
        for text in ["PlatePal", "plate-pal", "plate_pal", "com.example.platepal"]:
            self.assertEqual(used(text), [], text)
        for text in ["https://forkly.app/privacy", "com.example.forkly", "docs/forkly.md", "my_forkly", "forkly_id",
                     "hi@forkly.app", "Forklyish"]:
            self.assertEqual(used(text, retired=retired("Forkly")), [], text)

    def test_a_long_run_of_apostrophes_is_quick(self):
        """Fails by never ending if two marks can match one apostrophe."""
        self.assertEqual(used("Plate " + "'" * 200 + "x"), [])

    def test_the_longest_name_wins_at_a_place(self):
        both = retired("Plate Pal", "Plate Pal Plus")
        self.assertEqual(used("Try Plate Pal Plus now, Plate Pal", retired=both), ["Plate Pal Plus", "Plate Pal"])
        self.assertEqual(used("Plate Pal\nPlus and Plate Pal", storeName="Plate Pal Plus"), ["Plate Pal"])

    def test_apostrophes_and_entities_match_in_each_spelling(self):
        for text in ["Pat's Fork & Co", "Pat’s Fork &amp; Co", "Pat&#39;s Fork &amp; Co", "Pat&#x27;s Fork &#38; Co",
                     r"Pat&rsquo;s Fork \& Co"]:
            self.assertEqual(len(used(text, retired=retired("Pat's Fork & Co"))), 1, text)


class TreeCase(unittest.TestCase):
    """A small repo in a temporary folder, checked and written through main()."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.paths = set()

    def patch(self, attribute, value):
        patch = mock.patch.object(app_name, attribute, value)
        patch.start()
        self.addCleanup(patch.stop)

    def put(self, path, text):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text, encoding="utf-8")
        self.paths.add(path)

    def put_source(self, **changes):
        self.put(app_name.SOURCE, json.dumps({**SOURCE, **changes}))

    def tree(self):
        return {path: (self.root / path).read_text(encoding="utf-8") for path in self.paths}

    def run_main(self, *args):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            status = app_name.main(list(args), root=self.root, paths=sorted(self.paths))
        return status, out.getvalue()

    def assert_writes(self):
        status, out = self.run_main()
        self.assertEqual(status, 0, out)
        status, out = self.run_main("--check")
        self.assertEqual(status, 0, out)

    def assert_fails(self, message, *args):
        """The run fails with the message and changes no file."""
        before = self.tree()
        status, out = self.run_main(*args)
        self.assertEqual(status, 1)
        self.assertIn(message, out)
        self.assertEqual(self.tree(), before)


class SmallTreeTests(TreeCase):
    def setUp(self):
        super().setUp()
        self.patch("LINES", {"README.md": ("# {name}",)})
        self.patch("INTERNAL", {"logs/": "recorded"})
        self.put_source()
        self.put("App/Info.plist", PLIST)
        self.put("App/View.swift", 'Text("Hungry?")\n')
        self.put("fastlane/metadata/en-US/name.txt", "Which Way Is Dinner?\n")
        self.put("fastlane/metadata/en-US/subtitle.txt", "Old\n")
        self.put("fastlane/metadata/en-US/keywords.txt", "lunch,noodles\n")
        self.put("README.md", "# Which Way Is Dinner?\n\nWhich way is dinner?\n")
        self.put("logs/run.log", 'affecting "Which Way Is Dinner?" Application\n')

    def test_a_run_writes_every_surface_and_nothing_else(self):
        before = self.tree()
        self.assert_fails("differs from", "--check")
        self.assert_writes()
        after = self.tree()
        self.assertEqual(after["README.md"], "# Fork Oracle\n\nWhich way is dinner?\n")
        self.assertEqual(after["App/Info.plist"], PLIST.replace("Which Way Is Dinner?", "Fork Oracle"))
        self.assertEqual(after["logs/run.log"], before["logs/run.log"])

    def test_markup_characters_are_escaped_by_file_type(self):
        self.put("page.html", "<title>Plate Pal</title>\n")
        self.put_source(storeName="Fork & <Co>", homeScreenLabel="F & <Co>")
        self.assert_writes()
        tree = self.tree()
        self.assertEqual(plistlib.loads(tree["App/Info.plist"].encode())["CFBundleDisplayName"], "F & <Co>")
        self.assertEqual(tree["page.html"], "<title>Fork &amp; &lt;Co&gt;</title>\n")
        self.assertIn("# Fork & &lt;Co>\n", tree["README.md"])
        self.assertEqual(tree["fastlane/metadata/en-US/name.txt"], "Fork & <Co>\n")
        self.put_source(retired=[*SOURCE["retired"], *retired("Fork & <Co>", "F & <Co>")])
        self.assert_writes()
        self.assertEqual(self.tree()["page.html"], "<title>Fork Oracle</title>\n")

    def test_a_rename_that_forgets_an_old_name_writes_nothing(self):
        self.assert_writes()
        self.put_source(storeName="Spoon Sage", homeScreenLabel="Spoon Sage")
        self.assert_fails("the name was 'Fork Oracle'")
        self.put_source(homeScreenLabel="Oracle")
        self.assert_writes()
        self.put_source(homeScreenLabel="Forky")
        self.assert_fails("the name was 'Oracle'")

    def test_a_longer_store_name_may_keep_the_label(self):
        self.put("about.md", "FORK ORACLE and Fork Oracle\n")
        self.assert_writes()
        self.put_source(storeName="Fork Oracle: Lunch Picks")
        self.assert_fails("keywords.txt: repeats lunch")
        self.put("fastlane/metadata/en-US/keywords.txt", "noodles\n")
        self.assert_writes()
        self.assertIn("# Fork Oracle: Lunch Picks\n", self.tree()["README.md"])
        self.assertIn("<string>Fork Oracle</string>", self.tree()["App/Info.plist"])

    def test_new_capitals_need_no_retired_entry(self):
        self.put("about.md", "Fork Oracle picks.\n")
        self.assert_writes()
        self.put_source(storeName="FORK Oracle", homeScreenLabel="FORK Oracle")
        self.assert_writes()
        self.assertIn("# FORK Oracle\n", self.tree()["README.md"])
        self.assertEqual(self.tree()["about.md"], "FORK Oracle picks.\n")

    def test_a_change_of_dress_reaches_every_use(self):
        self.put("about.md", "Open Fork Oracle now.\n")
        self.assert_writes()
        for name in ["Fork Oracle?", "Fork Oracle", "FORK Oracle", "Forks' Oracle", "Forks Oracle"]:
            old = strict_json.read(self.root / app_name.SOURCE)
            extra = [] if app_name.same_name(old["storeName"], name) else retired(old["storeName"])
            self.put_source(storeName=name, homeScreenLabel="Forky", retired=[*old["retired"], *extra])
            self.assert_writes()
            self.assertEqual(self.tree()["about.md"], f"Open {name} now.\n")

    def test_a_change_of_capitals_leaves_the_words_in_prose(self):
        self.assert_writes()
        self.put("about.md", "Fork Oracle: a fork oracle, **FORK** Oracle.\n")
        self.put_source(storeName="FORK Oracle", homeScreenLabel="FORK Oracle")
        self.assert_writes()
        self.assertEqual(self.tree()["about.md"], "FORK Oracle: a fork oracle, **FORK** Oracle.\n")

    def test_a_label_that_changes_only_in_capitals_is_carried_too(self):
        self.put("about.md", "Open Fork Oracle now.\n")
        self.assert_writes()
        self.put_source(storeName="Fork Oracle: Picks")
        self.assert_writes()
        self.put_source(storeName="FORK Oracle: Picks", homeScreenLabel="FORK Oracle")
        self.assert_writes()
        self.assertEqual(self.tree()["about.md"], "Open FORK Oracle now.\n")

    def test_a_change_of_dress_stops_at_a_marked_use(self):
        self.assert_writes()
        self.put("about.md", "**Fork** Oracle picks.\n")
        self.put_source(storeName="FORK Oracle", homeScreenLabel="FORK Oracle")
        before = self.tree()
        with self.assertRaisesRegex(SystemExit, "about.md: marks split 'Fork Oracle'"):
            self.run_main()
        self.assertEqual(self.tree(), before)

    def test_a_name_with_edge_apostrophes_renames_in_and_out(self):
        self.put("about.md", "Open Fork Oracle now.\n")
        self.assert_writes()
        names = ["Fork Oracle", "Dinin' Out", "Rock 'n' Roll", "Spoon Sage"]
        for count, name in enumerate(names[1:], 1):
            self.put_source(storeName=name, homeScreenLabel="Spoon", retired=[*SOURCE["retired"], *retired(*names[:count])])
            self.assert_writes()
            self.assertEqual(self.tree()["about.md"], f"Open {name} now.\n")

    def test_a_write_that_fails_puts_the_old_files_back(self):
        before = self.tree()
        write = Path.write_bytes
        calls = []

        def fail_second(file, data):
            calls.append(file)
            if len(calls) == 2:
                write(file, b"")
                raise PermissionError(file)
            return write(file, data)

        with mock.patch.object(Path, "write_bytes", fail_second), self.assertRaises(PermissionError):
            self.run_main()
        self.assertGreater(len(calls), 2)
        self.assertEqual(self.tree(), before)

    def test_a_problem_in_any_file_writes_nothing(self):
        self.put("z.md", "The **Plate** Pal page\n")
        self.assert_fails("z.md:1: retired name 'Plate Pal'; marks split it")
        self.put("z.md", "")
        self.put("App/Info.plist", "<plist>")
        self.assert_fails("App/Info.plist: display name is 'unreadable")
        self.put("App/Info.plist", PLIST)
        self.put_source(homeScreenLabel="Fork Oracle Pro")
        self.assert_fails("the limit is 12")

    def test_each_surface_that_drifts_fails(self):
        self.assert_writes()
        for path in ["App/Info.plist", "fastlane/metadata/en-US/name.txt", "fastlane/metadata/en-US/subtitle.txt",
                     "README.md"]:
            right = self.tree()[path]
            self.put(path, right.replace("Fork Oracle", "Fork Orakel").replace("Solved", "Done"))
            self.assert_fails(path, "--check")
            self.put(path, right)

    def test_a_retired_name_in_a_new_file_fails(self):
        self.assert_writes()
        self.put("docs/new.md", "One\nplate pal helps.\n")
        self.assert_fails("docs/new.md:2: retired name", "--check")

    def test_a_name_in_address_encoding_fails(self):
        self.assert_writes()
        for address in ["?s=Plate%20Pal", "?s=About%20fork%20oracle"]:
            self.put("docs/new.md", f"One\n[m](mailto:a@b.example{address})\n")
            self.assert_fails("docs/new.md:2: a name in address encoding", "--check")
        self.put("docs/new.md", "?s=Which%20way%20is%20dinner%3F and 100% Fork Oracle\n")
        self.assertEqual(self.run_main("--check")[0], 0)

    def test_the_name_or_label_written_out_in_swift_fails(self):
        self.put_source(homeScreenLabel="Forky")
        self.assert_writes()
        for literal in ["Fork Oracle", "Forky"]:
            self.put("Packages/Kit/Sources/Kit/About.swift", f'Text("{literal}")\n')
            self.assert_fails("About.swift:1: writes out the app's name", "--check")

    def test_a_keyword_that_repeats_the_name_or_subtitle_fails(self):
        self.assert_writes()
        for word in ["oracle", "Dinner", "snack/oracle"]:
            self.put("fastlane/metadata/en-US/keywords.txt", f"lunch,{word}\n")
            self.assert_fails(f"keywords.txt: repeats {word.lower().split('/')[-1]}", "--check")

    def test_an_internal_entry_with_nothing_to_cover_fails(self):
        self.assert_writes()
        self.put("logs/run.log", "clean\n")
        self.assert_fails("INTERNAL lists logs/", "--check")


class RenameChainTests(TreeCase):
    def test_two_more_renames_cost_one_edit_each(self):
        """On a copy of this repo's own surfaces: to a one-word name, then to a two-word one."""
        self.patch("INTERNAL", {})
        listing = [app_name.LISTING + name for name in ("name.txt", "subtitle.txt", "keywords.txt")]
        for path in [app_name.SOURCE, app_name.PLIST, *listing, *app_name.LINES, "design/DesignDoc.md"]:
            self.put(path, (app_name.ROOT / path).read_text(encoding="utf-8"))
        source = strict_json.loads(self.tree()[app_name.SOURCE])
        for name in ["Zorbly", "Spoon Sage"]:
            old = source["storeName"]
            source |= {"storeName": name, "homeScreenLabel": name, "retired": [*source["retired"], {"name": old}]}
            self.put(app_name.SOURCE, json.dumps(source))
            self.assert_writes()
            for path, text in self.tree().items():
                if path != app_name.SOURCE:
                    self.assertNotIn(old.casefold(), text.casefold(), path)


if __name__ == "__main__":
    unittest.main()
