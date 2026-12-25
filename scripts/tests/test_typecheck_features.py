"""Tests for scripts/typecheck_features.py: its cuts and the package it writes. They build
nothing. Run: python -m unittest discover -s scripts/tests"""

import contextlib
import io
import json
import re
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import typecheck_features as tc  # noqa: E402

VIEW = "Sources/WSIEFeatures/A.swift"


def cut(kind, file=VIEW, **keys):
    return {"file": file, "cut": kind, "reason": "a test", **keys}


class Kit(unittest.TestCase):
    """sources() over a small kit."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.kit = Path(folder.name)

    def write(self, name, text):
        path = self.kit / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(text.encode("utf-8"))

    def result(self, *cuts):
        return {name: data.decode("utf-8") for name, data in tc.sources(self.kit, cuts).items()}

    def assert_refused(self, words, *cuts):
        with self.assertRaisesRegex(tc.CutError, re.escape(words)):
            self.result(*cuts)

    def test_a_new_file_is_compiled_without_being_listed(self):
        self.write(VIEW, "struct A {}\n")
        self.write("Tests/WSIEFeaturesTests/B.swift", "struct B {}\n")
        self.assertEqual(self.result(), {VIEW: "struct A {}\n", "Tests/WSIEFeaturesTests/B.swift": "struct B {}\n"})

    def test_a_cut_after_the_file_was_left_out_fails(self):
        self.write(VIEW, "")
        self.assert_refused("which an earlier entry left out", cut("file"), cut("view-bodies"))

    def test_every_cut_that_names_a_missing_file_fails_at_once(self):
        self.assert_refused("cuts.json names Sources/X.swift, which does not exist\n"
                            "cuts.json names Sources/Y.swift, which does not exist",
                            cut("file", "Sources/X.swift"), cut("file", "Sources/Y.swift"))

    def test_a_text_cut_must_match_once(self):
        self.write(VIEW, "one\ntwo\none\n")
        self.assert_refused("2 times, not once", cut("text", **{"from": "one"}))
        self.assert_refused("0 times, not once", cut("text", **{"from": "three"}))
        self.assert_refused("has no 'four' after 'two'", cut("text", **{"from": "two", "upTo": "four"}))

    def test_a_text_cut_keeps_the_line_numbers(self):
        self.write(VIEW, "one\ntwo\nthree\nfour\n")
        self.assertEqual(self.result(cut("text", **{"from": "two", "upTo": "four"})), {VIEW: "one\n\n\nfour\n"})

    def test_a_view_bodies_cut_with_no_body_fails(self):
        self.write(VIEW, "struct A {}\n")
        self.assert_refused("has no view body to blank", cut("view-bodies"))

    def test_view_bodies_go_and_the_rest_and_its_lines_stay(self):
        self.write(VIEW, 'var body: some View {\n    // a } here\n    Text("}\\"{") { x }\n}\nlet a = 1\n'
                         "func f<T>() -> some View where T: View { g() }\nlet b = 2\n")
        self.assertEqual(self.result(cut("view-bodies")), {
            VIEW: "var body: some View { EmptyView() \n\n\n}\nlet a = 1\n"
                  "func f<T>() -> some View where T: View { EmptyView() }\nlet b = 2\n"})

    def test_an_unknown_cut_fails(self):
        self.write(VIEW, "")
        self.assert_refused("unknown cut 'bodies'", cut("bodies"))

    def test_url_loading_gets_its_module_on_line_one(self):
        self.write(VIEW, "import Foundation\nlet a: URLRequest\n")
        self.assertEqual(self.result(), {VIEW: "import FoundationNetworking; import Foundation\nlet a: URLRequest\n"})

    def test_asset_catalogs_stay_out(self):
        self.write("Sources/WSIEDesign/Resources/A.xcassets/Contents.json", "{}")
        self.assertEqual(self.result(), {})


class Files(unittest.TestCase):
    """The tracked cuts and stand-ins, against the tracked sources."""

    def test_every_tracked_cut_matches_the_sources(self):
        tc.sources()

    def test_a_cut_without_a_reason_fails(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "cuts.json"
            path.write_text(json.dumps({"cuts": [{**cut("file"), "reason": " "}]}), encoding="utf-8")
            with self.assertRaisesRegex(tc.CutError, "no reason given"):
                tc.read_cuts(path)

    def test_every_stand_in_says_what_it_is(self):
        files = tc.stand_ins()
        self.assertTrue(files)
        for name, data in files.items():
            with self.subTest(name):
                head = data.decode("utf-8")[:600]
                self.assertTrue(head.startswith("// STAND-IN for "))
                self.assertIn("written from memory", head)
                self.assertIn("proves nothing about", head)

    def test_a_stand_in_never_replaces_a_real_file(self):
        self.assertEqual(set(tc.stand_ins()) & set(tc.sources()), set())

    def test_the_layers_are_package_swifts(self):
        text = (tc.KIT / "Package.swift").read_text(encoding="utf-8")
        targets = set(re.findall(r'\.target\(\s*name: "(\w+)"', text))
        # Outside the layers, and no feature uses them.
        self.assertEqual(targets - {"TourAudit", "WSIESim"}, set(tc.LAYERS))

    def test_a_grdb_version_that_is_not_exact_fails(self):
        with self.assertRaisesRegex(tc.CutError, "one exact GRDB version"):
            tc.grdb_version('.package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0")')


class Run(unittest.TestCase):
    def run_main(self, *argv):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = tc.main(list(argv))
        return code, out.getvalue()

    def test_a_missing_checkout_names_the_command(self):
        with mock.patch.object(tc, "grdb_checkout", return_value=Path("no-such-folder")):
            code, out = self.run_main()
        self.assertEqual(code, 1)
        self.assertIn("--fetch", out)

    def test_a_failed_build_says_stand_in_or_real(self):
        with mock.patch.object(tc, "grdb_checkout", return_value=Path(__file__).parent), \
                mock.patch.object(tc, "grdb_files", return_value={}), mock.patch.object(tc, "write_tree"), \
                mock.patch.object(tc.subprocess, "run", return_value=mock.Mock(returncode=1)):
            code, out = self.run_main()
        self.assertEqual(code, 1)
        self.assertIn("Stand-in or real?", out)

    def test_write_tree_removes_a_stale_file_and_keeps_the_build(self):
        with tempfile.TemporaryDirectory() as name:
            folder = Path(name)
            tc.write_tree(folder, {"Sources/A/a.swift": b"a", "Sources/B/b.swift": b"b"})
            (folder / ".build").mkdir()
            (folder / ".build" / "kept").write_bytes(b"")
            before = (folder / "Sources/A/a.swift").stat().st_mtime_ns
            tc.write_tree(folder, {"Sources/A/a.swift": b"a"})
            left = {p.relative_to(folder).as_posix() for p in folder.rglob("*") if p.is_file()}
            self.assertEqual(left, {"Sources/A/a.swift", ".build/kept"})
            self.assertFalse((folder / "Sources/B").exists())
            self.assertEqual((folder / "Sources/A/a.swift").stat().st_mtime_ns, before)


if __name__ == "__main__":
    unittest.main()
