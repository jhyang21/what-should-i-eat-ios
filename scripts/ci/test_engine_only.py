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
    def run_decide(self, files, event="pull_request", text=LIST):
        return eo.decide(event, lambda: files, text)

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
        ok, note = eo.decide("pull_request", broken, LIST)
        self.assertFalse(ok)
        self.assertIn("could not decide", note)
        self.assertFalse(self.run_decide(["docs/PLAN.md"], text="")[0])

    def test_long_lists_are_cut(self):
        files = [f"x/{i}.swift" for i in range(eo.SHOWN_FILES + 5)]
        _, note = self.run_decide(files)
        self.assertIn("and 5 more", note)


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
        ok, _ = eo.decide("pull_request", eo.changed_files, LIST)
        self.assertFalse(ok)  # the rename leaves App/

    def test_not_a_merge_commit_runs_everything(self):
        with self.assertRaises(subprocess.CalledProcessError):
            eo.changed_files()
        self.assertFalse(eo.decide("pull_request", eo.changed_files, LIST)[0])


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
