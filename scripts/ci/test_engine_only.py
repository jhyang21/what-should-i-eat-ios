#!/usr/bin/env python3
"""Tests for scripts/ci/engine_only.py, and the real list against the real
Package.swift. Run: python3 -I -B scripts/ci/test_engine_only.py"""

import importlib.util
import os
import subprocess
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


SHA = "a" * 40
TRACKED = ["App/Info.plist", "docs/PLAN.md", "Packages/WSIEKit/Sources/DishEngine/A.swift"]


class DecideTests(unittest.TestCase):
    def run_decide(self, files, event="pull_request", draft="true", text=LIST,
                   live=("true", SHA)):
        return eo.decide(event, draft, SHA, lambda: live, lambda: files, lambda: text,
                         lambda: TRACKED + files)

    def test_draft_engine_only(self):
        ok, note = self.run_decide(["Packages/WSIEKit/Sources/DishEngine/A.swift", "docs/PLAN.md"])
        self.assertTrue(ok)
        self.assertIn("macOS skipped: draft, engine-only. The full run happens when "
                      "the PR is marked ready.", note)

    def test_ready_or_unknown_draft_state_runs_everything(self):
        for draft in ["false", "", "True", "1"]:
            ok, note = self.run_decide(["docs/PLAN.md"], draft=draft)
            self.assertFalse(ok, draft)
            self.assertIn("ready for review", note)

    def test_stale_event_data_runs_everything(self):
        for live, why in [(("false", SHA), "no longer a draft"),
                          (("true", "b" * 40), "head is not the commit")]:
            ok, note = self.run_decide(["docs/PLAN.md"], live=live)
            self.assertFalse(ok, live)
            self.assertIn(why, note)
        ok, note = eo.decide("pull_request", "true", "", lambda: ("true", ""),
                             lambda: ["docs/PLAN.md"], lambda: LIST, lambda: TRACKED)
        self.assertFalse(ok)  # no head SHA in the event
        self.assertIn("head is not the commit", note)

    def test_one_file_off_the_list(self):
        ok, note = self.run_decide(["docs/PLAN.md", "App/A.swift"])
        self.assertFalse(ok)
        self.assertIn("App/A.swift", note)
        self.assertNotIn("docs/PLAN.md", note)

    def test_ci_files_never_judge_themselves(self):
        # The pull request's own list sends App/ and itself down the fast path.
        widened = LIST + ".github/**\nscripts/**\nApp/**\n"
        for path in [eo.LIST_FILE, ".github/workflows/ci.yml", "scripts/ci/engine_only.py",
                     "scripts/ci/test_engine_only.py"]:
            ok, note = self.run_decide([path, "App/A.swift"], text=widened)
            self.assertFalse(ok, path)
            self.assertIn("CI files", note)

    def test_case_clashes_run_everything(self):
        # macOS folds app/ into App/, which the list sends to the full path.
        ok, note = self.run_decide(["app/a/Info.md", "app/b/Info.md"])
        self.assertFalse(ok)
        self.assertIn("differs only by case", note)
        ok, _ = self.run_decide(["Packages/WSIEKit/Sources/DishEngine/a.swift"])
        self.assertFalse(ok)  # next to A.swift
        self.assertTrue(self.run_decide(["docs/NEW.md"])[0])

    def test_other_events_run_everything(self):
        for event in ["push", "workflow_dispatch", ""]:
            ok, _ = self.run_decide(["docs/PLAN.md"], event=event)
            self.assertFalse(ok, event)

    def test_empty_diff_runs_everything(self):
        self.assertFalse(self.run_decide([])[0])

    def test_errors_run_everything(self):
        def broken():
            raise subprocess.CalledProcessError(1, "git")
        works = (lambda: ("true", SHA), lambda: ["docs/a.md"], lambda: LIST, lambda: TRACKED)
        for n in range(4):
            calls = list(works)
            calls[n] = broken
            ok, note = eo.decide("pull_request", "true", SHA, *calls)
            self.assertFalse(ok, n)
            self.assertIn("could not decide", note)
        self.assertFalse(self.run_decide(["docs/PLAN.md"], text="")[0])
        self.assertFalse(self.run_decide(["docs/a\n::warning::x.md"])[0])

    def test_long_lists_are_cut(self):
        files = [f"x/{i}.swift" for i in range(eo.SHOWN_FILES + 5)]
        _, note = self.run_decide(files)
        self.assertIn("and 5 more", note)


class CaseClashTests(unittest.TestCase):
    def test_folders_and_files(self):
        tracked = ["App/Info.plist", "app/x.md", "docs/A.md", "docs/a.md", "docs/b.md"]
        self.assertEqual(eo.case_clashes(["app/x.md", "docs/a.md", "docs/b.md"], tracked),
                         ["app/x.md", "docs/a.md"])
        self.assertEqual(eo.case_clashes(["docs/b.md"], ["docs/b.md", "Docs2/b.md"]), [])


class GitTests(unittest.TestCase):
    """changed_files() and tracked_files() on a real merge commit, as
    actions/checkout leaves it."""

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
        self.git("config", "core.ignorecase", "false")
        self.write("App/main.swift")
        self.write("docs/a.md")
        self.write(eo.LIST_FILE, LIST)
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "base")
        self.old_repo = eo.REPO
        eo.REPO = Path(self.dir)

    def tearDown(self):
        eo.REPO = self.old_repo
        self.tmp.cleanup()

    def decide(self):
        return eo.decide("pull_request", "true", SHA, lambda: ("true", SHA),
                         eo.changed_files, eo.base_list, eo.tracked_files)

    def merge(self, change, stage=True):
        self.git("checkout", "-q", "-b", "pr")
        change()
        if stage:
            self.git("add", "-A")
        self.git("commit", "-q", "-m", "pr")
        self.git("checkout", "-q", "base")
        self.write("other.txt")  # the base moved on
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "base moved")
        self.git("merge", "-q", "--no-ff", "-m", "merge", "pr")

    def test_merge_commit_diff_includes_rename_sources(self):
        def change():
            self.git("mv", "App/main.swift", "docs/main.swift")
            self.write("docs/b.md")
        self.merge(change)
        self.assertEqual(sorted(eo.changed_files()), ["App/main.swift", "docs/b.md", "docs/main.swift"])
        self.assertFalse(self.decide()[0])  # the rename leaves App/

    def test_the_base_list_decides(self):
        def change():
            self.write(eo.LIST_FILE, LIST + "App/**\n.github/**\n")
            self.write("App/main.swift", "broken\n")
        self.merge(change)
        self.assertEqual(eo.base_list(), LIST)
        self.assertIn("CI files", self.decide()[1])
        old, eo.ALWAYS_FULL = eo.ALWAYS_FULL, ()
        try:  # the base list alone also stops it
            ok, note = self.decide()
        finally:
            eo.ALWAYS_FULL = old
        self.assertFalse(ok)
        self.assertIn("App/main.swift", note)

    def test_docs_only_draft_is_fast(self):
        self.merge(lambda: self.write("docs/c.md"))
        ok, note = self.decide()
        self.assertTrue(ok, note)

    def test_case_clash_on_a_real_tree(self):
        def change():
            # Through the index alone: a case-folding file system (Windows,
            # macOS) would write app/ into App/.
            blob = subprocess.run(["git", "-C", self.dir, "hash-object", "-w", "--stdin"],
                                  input="x\n", text=True, check=True,
                                  capture_output=True).stdout.strip()
            self.git("update-index", "--add", "--cacheinfo", f"100644,{blob},app/Info.md")
        self.merge(change, stage=False)
        self.assertIn("app/Info.md", eo.tracked_files())
        ok, note = self.decide()
        self.assertFalse(ok)
        self.assertIn("differs only by case", note)

    def test_not_a_merge_commit_runs_everything(self):
        with self.assertRaises(subprocess.CalledProcessError):
            eo.changed_files()
        self.assertFalse(self.decide()[0])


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

    def test_ci_runs_the_base_script_on_ready_events(self):
        ci = (eo.REPO / ".github/workflows/ci.yml").read_text(encoding="utf-8")
        self.assertIn("git show HEAD^1:scripts/ci/engine_only.py", ci)
        self.assertIn("ready_for_review", ci)
        for line in ["PR_DRAFT: ${{ github.event.pull_request.draft }}",
                     "PR_HEAD_SHA: ${{ github.event.pull_request.head.sha }}",
                     "PR_NUMBER: ${{ github.event.pull_request.number }}",
                     "GH_TOKEN: ${{ github.token }}", "pull-requests: read"]:
            self.assertIn(line, ci)


if __name__ == "__main__":
    unittest.main(verbosity=2)
