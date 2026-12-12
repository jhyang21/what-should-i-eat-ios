#!/usr/bin/env python3
"""Tests for scripts/ci/engine_only.py, and the real list against the real
Package.swift. Run: python3 -I -B scripts/ci/test_engine_only.py"""

import importlib.util
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location("engine_only", HERE / "engine_only.py")
eo = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(eo)

LIST = """
# comment
Packages/WSIEKit/Sources/DishEngine/**
Packages/WSIEKit/Tests/DishEngineTests/**
Packages/WSIEKit/Tests/Fixtures/**
docs/**
*.md
!App/**
"""

PACKAGE = """
// swift-tools-version: 6.2
import PackageDescription
// .target(name: "Commented"),
var targets: [Target] = [
    .target(name: "DishEngine", dependencies: ["DishCatalogue"]),
    .testTarget(name: "DishEngineTests", dependencies: ["DishEngine"]),
    .executableTarget(name: "wsie-sim", path: "Sources/Sim/"),
]
#if os(macOS)
targets += [
    .target(
        name: "WSIEData",
        dependencies: [.product(name: "GRDB", package: "GRDB.swift")]
    ),
    /* .target(name: "Hidden"), */
]
#endif
"""


class PatternTests(unittest.TestCase):
    def test_matching(self):
        p = eo.parse_list(LIST)
        yes = ["Packages/WSIEKit/Sources/DishEngine/Engine.swift",
               "Packages/WSIEKit/Sources/DishEngine/Deep/Nested/X.swift",
               "Packages/WSIEKit/Tests/Fixtures/table.json",
               "docs/PLAN.md", "docs/img/a.png", "README.md",
               "Packages/WSIEKit/Catalogue/README.md", "supabase/README.md"]
        no = ["Packages/WSIEKit/Sources/DishEngineX/A.swift",
              "Packages/WSIEKit/Sources/WSIEData/A.swift",
              "Packages/WSIEKit/Package.swift", "project.yml",
              ".github/workflows/ci.yml", ".github/engine-paths.txt",
              "scripts/ci/engine_only.py", "App/README.md", "App/Sub/x.md",
              "docsx/a.md.txt", "README.mdx"]
        for path in yes:
            self.assertTrue(eo.is_engine_path(path, p), path)
        for path in no:
            self.assertFalse(eo.is_engine_path(path, p), path)

    def test_single_star_stays_in_one_folder(self):
        p = eo.parse_list("Packages/*/x.txt")
        self.assertTrue(eo.is_engine_path("Packages/A/x.txt", p))
        self.assertFalse(eo.is_engine_path("Packages/A/B/x.txt", p))

    def test_last_match_wins(self):
        p = eo.parse_list("docs/**\n!docs/secret/**\ndocs/secret/ok.md")
        self.assertTrue(eo.is_engine_path("docs/a.md", p))
        self.assertFalse(eo.is_engine_path("docs/secret/b.md", p))
        self.assertTrue(eo.is_engine_path("docs/secret/ok.md", p))

    def test_bad_lists(self):
        for text in ["", "# only a comment", "!App/**", "/rooted", "dir/"]:
            with self.assertRaises(ValueError, msg=text):
                eo.parse_list(text)


class DecideTests(unittest.TestCase):
    def run_decide(self, files, event="pull_request", text=LIST, diff=""):
        return eo.decide(event, lambda: files, lambda paths: diff, text)

    def test_engine_only(self):
        ok, note = self.run_decide(["Packages/WSIEKit/Sources/DishEngine/A.swift", "docs/PLAN.md"])
        self.assertTrue(ok)
        self.assertIn("Engine-only", note)

    def test_one_file_off_the_list(self):
        ok, note = self.run_decide(["docs/PLAN.md", ".github/workflows/ci.yml"])
        self.assertFalse(ok)
        self.assertIn(".github/workflows/ci.yml", note)
        self.assertNotIn("docs/PLAN.md", note)

    def test_other_events_run_everything(self):
        for event in ["push", "workflow_dispatch", ""]:
            ok, _ = self.run_decide(["docs/PLAN.md"], event=event)
            self.assertFalse(ok, event)

    def test_empty_diff_runs_everything(self):
        self.assertFalse(self.run_decide([])[0])

    def test_errors_run_everything(self):
        def broken():
            raise subprocess.CalledProcessError(1, "git")
        ok, note = eo.decide("pull_request", broken, lambda paths: "", LIST)
        self.assertFalse(ok)
        self.assertIn("could not decide", note)
        self.assertFalse(self.run_decide(["docs/PLAN.md"], text="")[0])
        ok, note = self.run_decide(["Packages/WSIEKit/Sources/DishEngine/A.swift"],
                                   diff="garbage\n")
        self.assertFalse(ok)
        self.assertIn("could not decide", note)

    def test_diff_only_read_for_engine_sources(self):
        seen = []
        eo.decide("pull_request", lambda: ["docs/PLAN.md", "Packages/WSIEKit/Tests/Fixtures/t.json",
                                           "Packages/WSIEKit/Sources/DishEngine/A.swift"],
                  lambda paths: seen.extend(paths) or "", LIST)
        self.assertEqual(seen, ["Packages/WSIEKit/Tests/Fixtures/t.json",
                                "Packages/WSIEKit/Sources/DishEngine/A.swift"])
        self.assertTrue(self.run_decide(["docs/PLAN.md"], diff="garbage\n")[0])  # never read

    def test_long_lists_are_cut(self):
        files = [f"x/{i}.swift" for i in range(eo.SHOWN_FILES + 5)]
        _, note = self.run_decide(files)
        self.assertIn("and 5 more", note)


def diff(*hunks, path="Packages/WSIEKit/Sources/DishEngine/A.swift"):
    head = f"diff --git a/{path} b/{path}\nindex 1..2 100644\n--- a/{path}\n+++ b/{path}\n"
    return head + "".join(hunks)


class ApiLineTests(unittest.TestCase):
    def test_tokens(self):
        api = ["public func f()", "  public var x: Int", "public struct S {",
               "public init(seed: UInt64)", "public(set) var n = 0",
               "open class A", "open override func f()", "package func f()",
               "package(set) var x", "package import Foo", "@inlinable func f()",
               "@usableFromInline internal var x", "case open", "    open",
               "let s = \"\"\"public", "x = \"unclosed public"]
        not_api = ["internal func g()", "func g()", "// public API", "/// the public list",
                   "let s = \"public\"", "let s = \"a \\\" public\"", "/* public */ func h()",
                   "func open() {}", "x.open(1)", "let package = 1", "publicity",
                   "var isOpen = true", "`public` = 1", "private var p = 0"]
        for line in api:
            self.assertTrue(eo.API_TOKEN.search(eo.code_part(line)), line)
        for line in not_api:
            self.assertFalse(eo.API_TOKEN.search(eo.code_part(line)), line)

    def test_added_removed_and_changed_lines(self):
        self.assertEqual(eo.full_run_lines(diff("@@ -3,0 +4 @@\n+public func pick() {}\n")),
                         ["Packages/WSIEKit/Sources/DishEngine/A.swift: public func pick() {} (public API)"])
        self.assertEqual(len(eo.full_run_lines(diff("@@ -4 +3,0 @@\n-    public var seed: Int\n"))), 1)
        changed = diff("@@ -5 +5 @@\n-public func f(a: Int)\n+public func f(a: Int, b: Int)\n")
        self.assertEqual(len(eo.full_run_lines(changed)), 2)

    def test_internal_and_comment_changes_stay_fast(self):
        text = diff("@@ -2,2 +2,3 @@\n-    let x = 1\n-// old public note\n"
                    "+    let x = 2\n+/// Returns the public list.\n+    func g() {}\n",
                    "@@ -9 +10 @@\n-print(\"public\")\n+print(\"open\")\n\\ No newline at end of file\n")
        self.assertEqual(eo.full_run_lines(text), [])

    def test_hunk_lines_that_look_like_headers(self):
        # A removed line "-- public x" shows as "--- public x" inside a hunk.
        self.assertEqual(len(eo.full_run_lines(diff("@@ -1 +0,0 @@\n--- public x\n"))), 1)
        self.assertEqual(eo.full_run_lines(diff("@@ -1 +0,0 @@\n--- a/note\n")), [])

    def test_added_coregraphics_types(self):
        for path in ["Packages/WSIEKit/Sources/DishEngine/A.swift",
                     "Packages/WSIEKit/Tests/DishEngineTests/T.swift"]:
            for line in ["let r = CGRect(x: 0, y: 0, width: 1, height: 1)",
                         "    var w: CGFloat = 0", "func f(_ p: CoreGraphics.CGPoint)",
                         "XCTAssertEqual(size, CGSize.zero)"]:
                found = eo.full_run_lines(diff(f"@@ -1,0 +2 @@\n+{line}\n", path=path))
                self.assertEqual(len(found), 1, (path, line))
                self.assertIn("CoreGraphics", found[0])
        quiet = diff("@@ -1 +1,2 @@\n-let w: CGFloat = 0\n+// CGRect is not used here\n"
                     "+let s = \"CGRect\"\n", path="Packages/WSIEKit/Tests/DishEngineTests/T.swift")
        self.assertEqual(eo.full_run_lines(quiet), [])  # removed, comment, string
        for line in ["let cgCount = 1", "let MyCGRect = 0", "let c = CGX"]:
            self.assertEqual(eo.full_run_lines(diff(f"@@ -1,0 +2 @@\n+{line}\n")), [], line)

    def test_public_in_tests_stays_fast(self):
        tests = diff("@@ -1,0 +2 @@\n+public func helper() {}\n",
                     path="Packages/WSIEKit/Tests/DishEngineTests/T.swift")
        self.assertEqual(eo.full_run_lines(tests), [])

    def test_doubt_raises(self):
        for bad in [diff("@@ -1,2 +1 @@\n-a\n"),                     # ends inside a hunk
                    diff("@@ -1 +1 @@\n-a\n?b\n"),                   # stray line
                    diff("@@ bad @@\n"),
                    diff("Binary files a/x and b/x differ\n"),
                    'diff --git "a/Packages/WSIEKit/Sources/\\303\\251.swift" "b/x"\n',
                    "something else\n"]:
            with self.assertRaises(ValueError, msg=bad):
                eo.full_run_lines(bad)
        self.assertEqual(eo.full_run_lines(""), [])


class GitTests(unittest.TestCase):
    """changed_files() on a real merge commit, as actions/checkout leaves it."""

    def git(self, *args):
        subprocess.run(["git", "-C", self.dir, *args], check=True, capture_output=True,
                       env={**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
                            "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"})

    def write(self, path, text="x\n"):
        full = Path(self.dir, path)
        full.parent.mkdir(parents=True, exist_ok=True)
        full.write_text(text)

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        self.git("init", "-q", "-b", "base")
        self.write("App/main.swift")
        self.write("docs/a.md")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "base")
        self.old_repo = eo.REPO
        eo.REPO = Path(self.dir)

    def tearDown(self):
        eo.REPO = self.old_repo
        self.tmp.cleanup()

    def test_merge_commit_diff_includes_rename_sources(self):
        self.git("checkout", "-q", "-b", "pr")
        self.git("mv", "App/main.swift", "docs/main.swift")
        self.write("docs/b.md")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "pr")
        self.git("checkout", "-q", "base")
        self.write("other.txt")  # the base moved on
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "base moved")
        self.git("merge", "-q", "--no-ff", "-m", "merge", "pr")
        files = sorted(eo.changed_files())
        self.assertEqual(files, ["App/main.swift", "docs/b.md", "docs/main.swift"])
        ok, _ = eo.decide("pull_request", eo.changed_files, eo.code_diff, LIST)
        self.assertFalse(ok)  # the rename leaves App/

    def test_not_a_merge_commit_runs_everything(self):
        with self.assertRaises(subprocess.CalledProcessError):
            eo.changed_files()
        self.assertFalse(eo.decide("pull_request", eo.changed_files, eo.code_diff, LIST)[0])

    ENGINE = "Packages/WSIEKit/Sources/DishEngine"
    BEFORE = ("import Foundation\n\n/// Picks a dish.\npublic struct Picker {\n"
              "    public var seed: Int\n    let depth = 3\n\n"
              "    public func pick(from list: [String]) -> String? {\n"
              "        list.first\n    }\n}\n")

    def merged_pr(self, change):
        """Base has BEFORE in the engine; the pull request applies change()."""
        self.write(f"{self.ENGINE}/Picker.swift", self.BEFORE)
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "engine")
        self.git("checkout", "-q", "-b", "pr")
        change()
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "pr")
        self.git("checkout", "-q", "base")
        self.git("merge", "-q", "--no-ff", "-m", "merge", "pr")
        return eo.decide("pull_request", eo.changed_files, eo.code_diff, LIST)

    def edit(self, old, new):
        path = Path(self.dir, self.ENGINE, "Picker.swift")
        text = path.read_text()
        self.assertIn(old, text)
        path.write_text(text.replace(old, new))

    def test_added_public_func_runs_everything(self):
        ok, note = self.merged_pr(lambda: self.edit(
            "        list.first\n    }\n", "        list.first\n    }\n\n    public func reset() {}\n"))
        self.assertFalse(ok)
        self.assertIn("public func reset()", note)

    def test_removed_public_var_runs_everything(self):
        self.assertFalse(self.merged_pr(lambda: self.edit("    public var seed: Int\n", ""))[0])

    def test_changed_signature_runs_everything(self):
        self.assertFalse(self.merged_pr(lambda: self.edit(
            "pick(from list: [String])", "pick(from list: [String], limit: Int)"))[0])

    def test_comment_and_internal_changes_stay_fast(self):
        def change():
            self.edit("/// Picks a dish.", "/// Picks a dish; public callers see `pick`.")
            self.edit("let depth = 3", "let depth = 4")
            self.write("docs/a.md", "y\n")
        ok, note = self.merged_pr(change)
        self.assertTrue(ok, note)

    def test_coregraphics_type_in_engine_tests_runs_everything(self):
        def change():
            self.write("Packages/WSIEKit/Tests/DishEngineTests/T.swift",
                       "import Foundation\nlet origin = CGPoint.zero\n")
        ok, note = self.merged_pr(change)
        self.assertFalse(ok)
        self.assertIn("CGPoint", note)

    def test_renamed_file_with_public_decls_runs_everything(self):
        self.assertFalse(self.merged_pr(lambda: self.git(
            "mv", f"{self.ENGINE}/Picker.swift", f"{self.ENGINE}/DishPicker.swift"))[0])


class PackageTests(unittest.TestCase):
    def test_parse(self):
        got = {(t.name, t.folder, t.conditional) for t in eo.parse_targets(PACKAGE)}
        self.assertEqual(got, {
            ("DishEngine", "Sources/DishEngine", False),
            ("DishEngineTests", "Tests/DishEngineTests", False),
            ("wsie-sim", "Sources/Sim", False),
            ("WSIEData", "Sources/WSIEData", True),
        })

    def test_parse_failures(self):
        for src in ['.target(dependencies: ["A"])', '.target(name: "A"',
                    '#if os(macOS)\n.target(name: "A")\n#endif', "/* open"]:
            with self.assertRaises(ValueError, msg=src):
                eo.parse_targets(src)

    def check(self, text, exists=lambda d: True):
        return eo.check_list(eo.parse_list(text), eo.parse_targets(PACKAGE), exists)

    def test_list_covers_every_unconditional_target(self):
        faults = self.check("Packages/WSIEKit/Sources/DishEngine/**\n"
                            "Packages/WSIEKit/Tests/DishEngineTests/**")
        self.assertEqual(len(faults), 1)
        self.assertIn("target wsie-sim", faults[0])
        # Taken out by name: the target is linked by something built on macOS.
        self.assertEqual(self.check("Packages/WSIEKit/Sources/DishEngine/**\n"
                                    "Packages/WSIEKit/Tests/DishEngineTests/**\n"
                                    "!Packages/WSIEKit/Sources/Sim/**"), [])
        # A broad negation is not a decision about this target.
        faults = self.check("!Packages/WSIEKit/Sources/**\n"
                            "Packages/WSIEKit/Sources/DishEngine/**\n"
                            "Packages/WSIEKit/Tests/DishEngineTests/**")
        self.assertEqual(len(faults), 1)
        self.assertIn("target wsie-sim", faults[0])

    def test_list_must_not_reach_into_a_conditional_target(self):
        base = ("Packages/WSIEKit/Sources/DishEngine/**\n"
                "Packages/WSIEKit/Tests/DishEngineTests/**\n"
                "Packages/WSIEKit/Sources/Sim/**\n")
        self.assertEqual(self.check(base), [])
        for extra in ["Packages/WSIEKit/Sources/WSIEData/**",
                      "Packages/WSIEKit/Sources/WSIEData/Sub/**",
                      "Packages/WSIEKit/Sources/**",
                      "Packages/WSIEKit/**/*.json",
                      "**/*.json"]:
            faults = self.check(base + extra)
            self.assertTrue(any("WSIEData" in f for f in faults), extra)

    def test_list_must_name_existing_folders(self):
        faults = self.check("Packages/WSIEKit/Sources/DishEngine/**\n"
                            "Packages/WSIEKit/Tests/DishEngineTests/**\n"
                            "Packages/WSIEKit/Sources/Sim/**\n*.md\n!Gone/**",
                            exists=lambda d: d not in ("Packages/WSIEKit/Sources/Sim", "Gone"))
        self.assertEqual(len(faults), 2)
        self.assertTrue(all("does not exist" in f for f in faults))


class RepoTests(unittest.TestCase):
    """The real list against the real Package.swift: the list cannot rot."""

    def test_real_list_matches_package(self):
        repo = eo.REPO
        p = eo.parse_list((repo / eo.LIST_FILE).read_text(encoding="utf-8"))
        targets = eo.parse_targets((repo / eo.PACKAGE_DIR / "Package.swift").read_text(encoding="utf-8"))
        self.assertTrue(any(t.conditional for t in targets), "no #if targets found")
        self.assertEqual(eo.check_list(p, targets, lambda d: (repo / d).is_dir()), [])

    def test_real_list_sends_ci_files_to_the_full_path(self):
        p = eo.parse_list((eo.REPO / eo.LIST_FILE).read_text(encoding="utf-8"))
        for path in [".github/workflows/ci.yml", ".github/engine-paths.txt",
                     ".github/macos.env", "Packages/WSIEKit/Package.swift",
                     "project.yml", "scripts/ci/engine_only.py", "App/Info.plist",
                     "Config/Debug.xcconfig", "App/README.md",
                     "Packages/WSIEKit/Sources/WSIEFeatures/README.md"]:
            self.assertFalse(eo.is_engine_path(path, p), path)
        for path in ["README.md", "docs/PLAN.md", "Packages/WSIEKit/Catalogue/README.md",
                     "Packages/WSIEKit/Sources/DishEngine/README.md"]:
            self.assertTrue(eo.is_engine_path(path, p), path)


if __name__ == "__main__":
    unittest.main(verbosity=2)
