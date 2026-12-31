#!/usr/bin/env python3
"""Tests for scripts/ci/engine_only.py, and the real list against the real
Package.swift. Run: python3 -I -B scripts/ci/test_engine_only.py"""

import importlib.util
import json
import os
import posixpath
import re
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
            self.assertTrue(eo.on_list(path, p), path)
        for path in no:
            self.assertFalse(eo.on_list(path, p), path)

    def test_single_star_stays_in_one_folder(self):
        p = eo.parse_list("Packages/*/x.txt")
        self.assertTrue(eo.on_list("Packages/A/x.txt", p))
        self.assertFalse(eo.on_list("Packages/A/B/x.txt", p))

    def test_last_match_wins(self):
        p = eo.parse_list("docs/**\n!docs/secret/**\ndocs/secret/ok.md")
        self.assertTrue(eo.on_list("docs/a.md", p))
        self.assertFalse(eo.on_list("docs/secret/b.md", p))
        self.assertTrue(eo.on_list("docs/secret/ok.md", p))

    def test_bad_lists(self):
        for text in ["", "# only a comment", "!App/**", "/rooted", "dir/"]:
            with self.assertRaises(ValueError, msg=text):
                eo.parse_list(text)


SHA = "a" * 40
TRACKED = ["App/Info.plist", "docs/PLAN.md", "Packages/WSIEKit/Sources/DishEngine/A.swift"]
GATE = """
*.md
!App/**
!Packages/WSIEKit/Catalogue/**
!Packages/WSIEKit/Sources/**
!.github/**
!scripts/ci/**
docs/**
supabase/**
!supabase/contract.json
"""
TREE = [("100644", "1" * 40, "App/Info.plist"), ("100644", "2" * 40, "docs/PLAN.md"),
        ("100644", "3" * 40, "supabase/contract.json"), ("100644", "4" * 40, "supabase/f.ts")]
VOUCHER = eo.Voucher("https://github.com/o/r/actions/runs/7", "2026-12-12T00:00:00Z", 7, SHA)


class FakeIO:
    """What decide() reads; each attribute can be swapped for a test."""

    def __init__(self, files=(), live=("true", SHA), text=LIST, gate=GATE,
                 entries=TREE, voucher=None):
        self.files, self.live_state, self.text = list(files), live, text
        self.gate, self.tree, self.found = gate, entries, voucher
        self.asked = []

    def live(self):
        return self.live_state

    def changed(self):
        return self.files

    def engine_list(self):
        return self.text

    def tracked(self):
        return TRACKED + self.files

    def gate_list(self):
        return self.gate

    def entries(self):
        return self.tree

    def voucher(self, key, patterns):
        self.asked.append(key)
        return self.found


class DecideTests(unittest.TestCase):
    def run_decide(self, files=(), event="pull_request", draft="true", **kw):
        return eo.decide(event, draft, SHA, FakeIO(files, **kw))

    def test_draft_engine_only(self):
        ok, note = self.run_decide(["Packages/WSIEKit/Sources/DishEngine/A.swift", "docs/PLAN.md"])
        self.assertTrue(ok)
        self.assertIn("macOS skipped: draft, engine-only. The full run happens when "
                      "the PR is marked ready.", note)

    def test_ready_or_unknown_draft_state_only_skips_on_a_voucher(self):
        for draft in ["false", "", "True", "1"]:
            ok, note = self.run_decide(["docs/PLAN.md"], draft=draft)
            self.assertFalse(ok, draft)
            self.assertIn("no run in the last 7 days", note)
            self.assertNotIn("draft fast path", note)
            ok, note = self.run_decide(["docs/PLAN.md"], draft=draft, voucher=VOUCHER)
            self.assertTrue(ok, draft)
            self.assertIn(VOUCHER.url, note)

    def test_stale_event_data_leaves_the_fast_path(self):
        for live, why in [(("false", SHA), "no longer a draft"),
                          (("true", "b" * 40), "head is not the commit")]:
            ok, note = self.run_decide(["docs/PLAN.md"], live=live)
            self.assertFalse(ok, live)
            self.assertIn(why, note)
        ok, note = eo.decide("pull_request", "true", "", FakeIO(["docs/PLAN.md"], live=("true", "")))
        self.assertFalse(ok)  # no head SHA in the event
        self.assertIn("head is not the commit", note)

    def test_one_file_off_the_list(self):
        ok, note = self.run_decide(["docs/PLAN.md", "App/A.swift"])
        self.assertFalse(ok)
        self.assertIn("App/A.swift", note)
        self.assertNotIn("docs/PLAN.md", note)
        self.assertIn("Not the draft fast path", note)

    def test_ci_files_never_judge_themselves(self):
        # The pull request's own list sends App/ and itself down the fast path.
        widened = LIST + ".github/**\nscripts/**\nApp/**\n"
        for path in [eo.LIST_FILE, eo.NOT_INPUT_FILE, ".github/workflows/ci.yml",
                     "scripts/ci/engine_only.py", "scripts/ci/test_engine_only.py"]:
            ok, note = self.run_decide([path, "App/A.swift"], text=widened)
            self.assertFalse(ok, path)
            self.assertIn("CI files", note)

    def test_case_clashes_leave_the_fast_path(self):
        # macOS folds app/ into App/, which the list sends to the full path.
        ok, note = self.run_decide(["app/a/Info.md", "app/b/Info.md"])
        self.assertFalse(ok)
        self.assertIn("differs only by case", note)
        ok, _ = self.run_decide(["Packages/WSIEKit/Sources/DishEngine/a.swift"])
        self.assertFalse(ok)  # next to A.swift
        self.assertTrue(self.run_decide(["docs/NEW.md"])[0])

    def test_git_files_and_odd_paths_leave_the_fast_path(self):
        for path in ["docs/.gitattributes", "docs/.GITATTRIBUTES", "docs/caf\u00e9.md",
                     "docs/a\tb.md"]:
            ok, note = self.run_decide(["docs/PLAN.md", path])
            self.assertFalse(ok, path)
            self.assertIn("is a git file, or holds a control or non-ASCII", note)

    def test_manual_and_unknown_events_run_everything(self):
        for event in ["workflow_dispatch", "", "schedule"]:
            io = FakeIO(["docs/PLAN.md"], voucher=VOUCHER)
            ok, note = eo.decide(event, "true", SHA, io)
            self.assertFalse(ok, event)
            self.assertIn("always runs everything", note)
            self.assertEqual(io.asked, [])

    def test_push_skips_only_on_a_voucher(self):
        ok, note = self.run_decide(event="push", draft="")
        self.assertFalse(ok)
        self.assertIn("no run in the last 7 days", note)
        ok, note = self.run_decide(event="push", draft="", voucher=VOUCHER)
        self.assertTrue(ok)
        self.assertIn(f"macOS skipped: {VOUCHER.url} passed `macos`", note)

    def test_the_key_ignores_listed_files_only(self):
        keys = []
        for tree in [TREE,
                     TREE[:1] + [("100644", "9" * 40, "docs/PLAN.md")] + TREE[2:],
                     TREE + [("100644", "8" * 40, "supabase/new.ts")]]:
            io = FakeIO(entries=tree)
            eo.decide("push", "", SHA, io)
            keys += io.asked
        self.assertEqual(len(set(keys)), 1, keys)  # docs and supabase edits
        for changed in [TREE[:2] + [("100644", "9" * 40, "supabase/contract.json")] + TREE[3:],
                        [("100644", "9" * 40, "App/Info.plist")] + TREE[1:],
                        [("100755", "1" * 40, "App/Info.plist")] + TREE[1:],
                        TREE + [("100644", "8" * 40, "App/new.md")]]:
            io = FakeIO(entries=changed)
            eo.decide("push", "", SHA, io)
            self.assertNotEqual(io.asked, keys[:1], changed)

    def test_draft_off_the_fast_path_can_still_be_vouched(self):
        ok, note = self.run_decide(["App/A.swift"], voucher=VOUCHER)
        self.assertTrue(ok)
        self.assertIn("Not the draft fast path", note)

    def test_empty_diff_leaves_the_fast_path(self):
        ok, note = self.run_decide([])
        self.assertFalse(ok)
        self.assertIn("no changed file", note)

    def test_errors_run_everything(self):
        def broken(*_):
            raise subprocess.CalledProcessError(1, "git")
        for name in ["live", "changed", "engine_list", "gate_list", "entries",
                     "voucher"]:
            io = FakeIO(["docs/a.md", "App/x.swift"], voucher=VOUCHER)
            setattr(io, name, broken)
            ok, note = eo.decide("pull_request", "true", SHA, io)
            self.assertFalse(ok, name)
            self.assertIn("could not decide", note)
        self.assertFalse(self.run_decide(["docs/PLAN.md"], text="")[0])
        self.assertFalse(self.run_decide(["docs/a\n::warning::x.md"])[0])
        self.assertFalse(self.run_decide(event="push", gate="", voucher=VOUCHER)[0])
        link = [("120000", "5" * 40, "docs/link")]
        self.assertFalse(self.run_decide(event="push", entries=TREE + link, voucher=VOUCHER)[0])

    def test_long_lists_are_cut(self):
        files = [f"x/{i}.swift" for i in range(eo.SHOWN_FILES + 5)]
        _, note = self.run_decide(files)
        self.assertIn("and 5 more", note)


class InputKeyTests(unittest.TestCase):
    def key(self, entries, gate=GATE):
        return eo.input_key(entries, eo.parse_list(gate))

    def test_paths_that_are_always_inputs(self):
        widened = GATE + ".github/**\nscripts/**\n**\n"
        base = self.key(TREE, widened)
        # A .gitattributes decides how checkout writes the files below it
        # (say scripts/ci/ with CRLF); U+017F may fold to `s` on macOS.
        for path in [".github/macos.env", "scripts/ci/select-xcode.sh", "docs/a\tb.md",
                     "scripts/.gitattributes", "supabase/.gitattributes", ".gitmodules",
                     "docs/x/.gitignore", "scripts/.GITATTRIBUTES", "docs/caf\u00e9.md",
                     "AppTe\u017fts/x.md"]:
            self.assertNotEqual(self.key(TREE + [("100644", "7" * 40, path)], widened), base,
                                path)
        self.assertEqual(self.key(TREE + [("100644", "7" * 40, "scripts/gen.py")], widened),
                         base)

    def test_case_clashes_are_inputs(self):
        tree = TREE + [("100644", "7" * 40, "docs/a.md")]
        clash = tree + [("100644", "6" * 40, "Docs/b.md")]
        self.assertNotEqual(self.key(tree), self.key(clash))


NOW = eo.parse_time("2026-12-12T12:00:00Z")
KEY = eo.input_key(TREE, eo.parse_list(GATE))
HEAD, BASE, T = "c" * 40, "d" * 40, "e" * 40
REPO_NAME = "o/r"


def artifact(n=1, made="2026-12-12T11:00:00Z", **kw):
    return {"id": n, "name": eo.RECORD_PREFIX + KEY, "expired": False, "created_at": made,
            "size_in_bytes": 300, "workflow_run": {"id": 100 + n}, **kw}


def run(n=1, **kw):
    return {"id": 100 + n, "path": eo.WORKFLOW, "event": "pull_request", "head_sha": HEAD,
            "repository": {"full_name": REPO_NAME}, "head_repository": {"full_name": REPO_NAME},
            "html_url": f"https://github.com/o/r/actions/runs/{100 + n}", **kw}


def macos_job(conclusion="success", done="2026-12-12T10:59:00Z"):
    return {"name": "macos", "conclusion": conclusion, "completed_at": done}


class VoucherTests(unittest.TestCase):
    """find_voucher() with the API, the record and git injected."""

    def find(self, artifacts=None, runs=None, jobs=None, record=None, tree=T, entries=TREE):
        artifacts = [artifact()] if artifacts is None else artifacts
        runs = runs or {101: run()}
        jobs = jobs or {101: [{"name": "linux", "conclusion": "success",
                               "completed_at": "2026-12-12T12:00:00Z"}, macos_job()]}
        record = record or {"event": "pull_request", "head": HEAD, "base": BASE, "tree": T}

        def api(path):
            if path.startswith("actions/artifacts?"):
                self.assertIn(f"name={eo.RECORD_PREFIX}{KEY}", path)
                return {"artifacts": artifacts}
            number = int(path.split("/")[2].split("?")[0])
            return {"jobs": jobs[number]} if "/jobs" in path else runs[number]

        return eo.find_voucher(KEY, eo.parse_list(GATE), REPO_NAME, api, lambda a: record,
                               lambda r: tree, lambda t: entries if t == T else [], NOW)

    def test_a_good_record_vouches(self):
        found = self.find()
        self.assertEqual(found, eo.Voucher("https://github.com/o/r/actions/runs/101",
                                           "2026-12-12T10:59:00Z", 101, HEAD))

    def test_push_and_manual_records(self):
        for event in ["push", "workflow_dispatch"]:
            self.assertIsNotNone(self.find(runs={101: run(event=event)},
                                           record={"event": event, "head": HEAD, "tree": T}))

    def test_records_that_do_not_count(self):
        cases = {
            "none": dict(artifacts=[]),
            "expired": dict(artifacts=[artifact(expired=True)]),
            "macos passed over a week ago, recorded again": dict(
                jobs={101: [macos_job(done="2026-12-05T11:59:59Z")]}),
            "other workflow": dict(runs={101: run(path=".github/workflows/x.yml")}),
            "fork": dict(runs={101: run(head_repository={"full_name": "x/r"})}),
            "no head repo": dict(runs={101: run(head_repository=None)}),
            "other repo": dict(runs={101: run(repository={"full_name": "x/r"})}),
            "schedule": dict(runs={101: run(event="schedule")},
                             record={"event": "schedule", "head": HEAD, "tree": T}),
            "macos failed": dict(jobs={101: [macos_job("failure")]}),
            "macos skipped": dict(jobs={101: [macos_job("skipped")]}),
            "no macos": dict(jobs={101: [{"name": "linux", "conclusion": "success",
                                          "completed_at": "2026-12-12T10:00:00Z"}]}),
            "made during macos": dict(jobs={101: [macos_job(done="2026-12-12T11:00:01Z")]}),
            "other head": dict(record={"event": "pull_request", "head": "f" * 40,
                                       "base": BASE, "tree": T}),
            "other event": dict(record={"event": "push", "head": HEAD, "tree": T}),
            "conflict": dict(tree=None),
            "other tree": dict(tree="f" * 40),
            # The record's tree, rebuilt here, hashes to another key.
            "other key": dict(entries=TREE[1:]),
        }
        self.assertIsNotNone(self.find(jobs={101: [macos_job(done="2026-12-05T12:00:00Z")]}))
        for why, kw in cases.items():
            self.assertIsNone(self.find(**kw), why)

    def test_newest_good_record_wins_and_bad_ones_are_passed_over(self):
        artifacts = [artifact(1, "2026-12-12T09:00:00Z"), artifact(2, "2026-12-12T11:00:00Z")]
        runs = {101: run(1), 102: run(2, event="schedule")}
        jobs = {101: [macos_job(done="2026-12-12T08:00:00Z")], 102: [macos_job()]}
        found = self.find(artifacts=artifacts, runs=runs, jobs=jobs)
        self.assertEqual(found.url, "https://github.com/o/r/actions/runs/101")

    def test_lookup_errors_raise(self):
        with self.assertRaises(KeyError):
            self.find(runs={999: run()})


class CaseClashTests(unittest.TestCase):
    def test_folders_and_files(self):
        tracked = ["App/Info.plist", "app/x.md", "docs/A.md", "docs/a.md", "docs/b.md"]
        self.assertEqual(eo.case_clashes(["app/x.md", "docs/a.md", "docs/b.md"], tracked),
                         ["app/x.md", "docs/a.md"])
        self.assertEqual(eo.case_clashes(["docs/b.md"], ["docs/b.md", "Docs2/b.md"]), [])


class GitTests(unittest.TestCase):
    """The git side on a real repo: merge commits as actions/checkout leaves
    them, the CI-change check, and a record from `vouch` checked as
    `changes` checks it."""

    def git(self, *args):
        return subprocess.run(
            ["git", "-C", self.dir, *args], check=True, capture_output=True, text=True,
            env={**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
                 "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"}).stdout.strip()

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
        self.write(eo.NOT_INPUT_FILE, GATE)
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "base")
        self.old_repo, self.old_env = eo.REPO, dict(os.environ)
        eo.REPO = Path(self.dir)
        os.environ["GITHUB_EVENT_NAME"] = "pull_request"

    def tearDown(self):
        eo.REPO = self.old_repo
        os.environ.clear()
        os.environ.update(self.old_env)
        self.tmp.cleanup()

    def decide(self, voucher=None):
        io = eo.GitHubIO()
        io.live = lambda: ("true", SHA)
        io.voucher = lambda key, patterns: voucher
        return eo.decide("pull_request", "true", SHA, io)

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

    def test_the_base_lists_decide(self):
        def change():
            self.write(eo.LIST_FILE, LIST + "App/**\n.github/**\n")
            self.write(eo.NOT_INPUT_FILE, GATE + "App/**\n")
            self.write("App/main.swift", "broken\n")
        self.merge(change)
        self.assertEqual(eo.GitHubIO().engine_list(), LIST)
        self.assertEqual(eo.GitHubIO().gate_list(), GATE)
        self.assertIn("CI files", self.decide()[1])
        old = eo.ALWAYS_FULL, eo.odd_path
        eo.ALWAYS_FULL, eo.odd_path = (), lambda path: False
        try:  # the base list alone also stops the fast path
            ok, note = self.decide()
        finally:
            eo.ALWAYS_FULL, eo.odd_path = old
        self.assertFalse(ok)
        self.assertIn("App/main.swift", note)

    def test_a_git_file_in_a_listed_folder_is_a_new_key(self):
        def keys():
            patterns = eo.parse_list(GATE)
            return [eo.input_key(eo.tree_entries(c), patterns) for c in ("HEAD^1", "HEAD")]
        self.merge(lambda: self.write("docs/b.md"))
        base, docs = keys()
        self.assertEqual(base, docs)
        self.git("checkout", "-q", "-b", "attrs")
        self.write("docs/.gitattributes", "*.md text eol=crlf\n")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "attrs")
        self.assertNotEqual(*keys())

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
        before = eo.input_key(eo.tree_entries("HEAD^1"), eo.parse_list(GATE))
        self.assertNotEqual(eo.input_key(eo.tree_entries("HEAD"), eo.parse_list(GATE)), before)

    def test_not_a_merge_commit_runs_everything(self):
        with self.assertRaises(subprocess.CalledProcessError):
            eo.changed_files()
        self.assertFalse(self.decide()[0])

    def vouch(self, event):
        out = tempfile.TemporaryDirectory()  # outside the repo: `git add -A`
        self.addCleanup(out.cleanup)
        self.output = Path(out.name, "github-output")
        os.environ.update(GITHUB_EVENT_NAME=event, RUNNER_TEMP=out.name,
                          GITHUB_OUTPUT=str(self.output))
        self.assertEqual(eo.run_vouch(), 0)
        return json.loads(Path(out.name, "macos-pass", eo.RECORD_FILE).read_text())

    def test_a_pull_request_record_rebuilds_to_its_tree(self):
        self.merge(lambda: (self.write("App/main.swift", "y\n"), self.write("docs/d.md")))
        record = self.vouch("pull_request")
        self.assertEqual(record["head"], self.git("rev-parse", "pr"))
        self.assertEqual(record["base"], self.git("rev-parse", "HEAD^1"))
        self.assertEqual(eo.tested_tree(record), self.git("rev-parse", "HEAD^{tree}"))
        self.assertEqual(record["tree"], self.git("rev-parse", "HEAD^{tree}"))
        patterns = eo.parse_list(GATE)
        self.assertEqual(eo.input_key(eo.tree_entries(record["tree"]), patterns), record["key"])
        output = self.output.read_text()
        self.assertIn(f"name={eo.RECORD_PREFIX}{record['key']}", output)
        # A later docs-only commit has the same key; an App change does not.
        self.write("docs/e.md")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "docs")
        self.assertEqual(eo.input_key(eo.tree_entries("HEAD"), patterns), record["key"])
        self.write("App/main.swift", "z\n")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "app")
        self.assertNotEqual(eo.input_key(eo.tree_entries("HEAD"), patterns), record["key"])

    def test_a_push_record_and_bad_records(self):
        record = self.vouch("push")
        self.assertIsNone(record["base"])
        self.assertEqual(eo.tested_tree(record), self.git("rev-parse", "HEAD^{tree}"))
        for bad in [{"event": "push", "head": "--upload-pack=x"},
                    {"event": "pull_request", "head": record["head"], "base": "HEAD"},
                    {"event": "push"}]:
            with self.assertRaises(ValueError, msg=bad):
                eo.tested_tree(bad)

    def test_a_conflicted_merge_rebuilds_to_nothing(self):
        self.git("checkout", "-q", "-b", "pr")
        self.write("App/main.swift", "pr\n")
        self.git("commit", "-q", "-am", "pr")
        self.git("checkout", "-q", "base")
        self.write("App/main.swift", "base\n")
        self.git("commit", "-q", "-am", "base")
        os.environ["GITHUB_EVENT_NAME"] = "push"  # the base is HEAD's own history
        record = {"event": "pull_request", "head": self.git("rev-parse", "pr"),
                  "base": self.git("rev-parse", "base")}
        self.assertIsNone(eo.tested_tree(record))
        record["head"] = self.git("rev-parse", "base~1")
        self.assertIsNotNone(eo.tested_tree(record))

    def test_a_base_outside_our_history_rebuilds_to_nothing(self):
        # The run that wrote the record picks the base: one off to the side
        # could make the merge any tree at all.
        self.merge(lambda: self.write("App/main.swift", "y\n"))
        record = self.vouch("pull_request")
        self.git("checkout", "-q", "-b", "side", "pr")
        self.write("App/main.swift", "broken\n")
        self.git("commit", "-q", "-am", "side")
        side = self.git("rev-parse", "HEAD")
        self.git("checkout", "-q", "base")
        self.assertIsNotNone(eo.tested_tree(record))
        self.assertIsNone(eo.tested_tree({**record, "base": side}))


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


GATE_FILES = {
    "project.yml": "targets:\n  App:\n    sources:\n      - path: App\n"
                   "    settings:\n      INFOPLIST_FILE: App/Info.plist  # docs/x.md\n",
    eo.WORKFLOW: "jobs:\n  linux:\n    run: cat docs/a.md\n  macos:\n    steps:\n"
                 "      - run: xcodegen generate\n  vouch:\n    run: x\n",
    f"{eo.PACKAGE_DIR}/Package.swift": '.target(name: "DishEngine")',
    "fastlane/Fastfile": "lane :beta do\nend\n",
    "App/A.swift": "let a = 1",
}
GATE_TARGETS = [eo.Target("DishEngine", "Sources/DishEngine", False)]


class GateTests(unittest.TestCase):
    """gate_faults(): the not-an-input list against what the macos job reads."""

    def faults(self, gate=GATE, dirs=("App", "docs", "supabase", ".github", "scripts/ci",
                                      eo.PACKAGE_DIR, f"{eo.PACKAGE_DIR}/Catalogue",
                                      f"{eo.PACKAGE_DIR}/Sources", "fastlane/metadata"),
               single_files=(), **changed):
        files = {**GATE_FILES, **changed}
        return eo.gate_faults(eo.parse_list(gate), files, GATE_TARGETS,
                              lambda d: d in dirs, lambda f: f in single_files)

    def test_clean(self):
        # The linux job and a YAML comment may name listed paths.
        self.assertEqual(self.faults(), [])

    def test_ci_paths_cannot_be_listed(self):
        for line in [".github/**", "scripts/**", "*.yml", "**"]:
            self.assertTrue(any("always an input" in f for f in self.faults(GATE + line)), line)

    def test_readers_naming_listed_paths(self):
        cases = {
            "project.yml": GATE_FILES["project.yml"] + "      - path: docs/fonts\n",
            eo.WORKFLOW: GATE_FILES[eo.WORKFLOW].replace("xcodegen generate",
                                                         "cat supabase/f.ts"),
            "fastlane/Fastfile": "lane :x do\n  sh('cat ../docs/notes.md')\nend\n",
            f"{eo.PACKAGE_DIR}/Package.swift":
                '.target(name: "DishEngine", resources: [.copy("../../docs/a.json")])',
        }
        for reader, text in cases.items():
            faults = self.faults(**{reader: text})
            self.assertTrue(any(reader in f or "reads docs/" in f for f in faults),
                            (reader, faults))

    def test_a_listed_fastlane_file_is_not_a_reader(self):
        text = {"fastlane/metadata/url.txt": "PLACEHOLDER (docs/page.md, hosted)."}
        self.assertEqual(self.faults(GATE + "fastlane/metadata/**\n", **text), [])
        # Unlisted, it is an input, and what it names counts as read.
        self.assertTrue(any("reads docs/page.md" in f for f in self.faults(**text)))

    def test_a_single_file_the_app_ships_must_be_an_input(self):
        shipped = "fastlane/metadata/url.txt"
        project = {"project.yml": GATE_FILES["project.yml"] + f"      - path: {shipped}\n"}
        listed = GATE + "fastlane/metadata/**\n"
        self.assertTrue(any(f"project.yml reads {shipped}" in f for f in
                            self.faults(listed, single_files=[shipped], **project)))
        self.assertEqual(self.faults(listed + f"!{shipped}\n", single_files=[shipped], **project), [])

    def test_xcconfig_includes(self):
        clean = '#include? "Secrets.xcconfig"\n'
        self.assertEqual(self.faults(**{"Config/Debug.xcconfig": clean}), [])
        faults = self.faults(**{"Config/Debug.xcconfig": clean + '#include "../docs/x.xcconfig"\n'})
        self.assertTrue(any("Config/Debug.xcconfig reads docs/x.xcconfig" in f for f in faults),
                        faults)

    def test_source_folders_must_not_hold_listed_files(self):
        for line in ["*.png", "App/**", "**/*.json", f"{eo.PACKAGE_DIR}/Sources/**"]:
            faults = self.faults(GATE + line)
            self.assertTrue(any("the Apple build reads" in f for f in faults), line)

    def test_swift_that_reads_the_source_tree(self):
        faults = self.faults(**{"App/B.swift": "let here = #filePath"})
        self.assertTrue(any("App/B.swift reads the source tree" in f for f in faults))
        reader = next(iter(eo.SOURCE_TREE_READERS))
        faults = self.faults(GATE + "!supabase/contract.json\nsupabase/**\n",
                             **{reader: "let here = #filePath"})
        self.assertTrue(any("supabase/contract.json" in f for f in faults), faults)

    HELPER = """enum Paths {
    static let root: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
    static let data = root.appendingPathComponent("Data")
    static let loaded = try! Store(at: data)
    static func file(_ name: String) -> URL { data.appendingPathComponent(name) }
    static func count(_ name: String) -> Int { name.count }
    static let bytes: Data = try! Data(contentsOf: data)
    private static let hidden = root.appendingPathComponent("Hidden")
}
let top = Paths.root.deletingLastPathComponent()
"""
    TESTS = f"{eo.PACKAGE_DIR}/Tests/"

    def unlisted(self, **swift):
        """The readers the gate asks for, with HELPER in target ATests."""
        files = {self.TESTS + "ATests/Paths.swift": self.HELPER,
                 **{self.TESTS + name.replace("__", "/") + ".swift": text for name, text in swift.items()}}
        return [f.split(" ")[0].removeprefix(self.TESTS) for f in self.faults(**files)]

    def test_swift_that_reads_through_a_path_from_another_file(self):
        for use in ["Paths.root", "Paths.data.path", "Paths.file(name)", "let x = [top]"]:
            self.assertEqual(self.unlisted(ATests__B=use), ["ATests/B.swift", "ATests/Paths.swift"], use)
        self.assertEqual(self.unlisted(ATests__Sub__B="Paths.data"), ["ATests/Paths.swift", "ATests/Sub/B.swift"])

    def test_every_form_of_a_path_helper_is_found(self):
        root = "static let root = URL(fileURLWithPath: #filePath)\n"
        for form in ["static let x = Self.root.appendingPathComponent(n)", "static let x = P.root.path",
                     "static let x = [root]", "static let x = URL(fileURLWithPath: root.path + n)",
                     "static let x: URL = {\n        root.appendingPathComponent(n)\n    }()",
                     "static var x: URL { root }", "static var x: String { #filePath }",
                     "static func x() -> [URL] { [root] }", "static func x(_ n: String) throws -> URL? { root }",
                     "static func x(\n        _ n: String\n    ) -> URL {\n        root\n    }",
                     "static func x(_ n: String) throws -> String { try String(contentsOf: root) }",
                     "static func x(_ n: String) throws -> Data { try Data(contentsOf: root) }",
                     "static func x(_ n: String) -> URL {\n        let y = n\n\n        return root\n    }"]:
            for opening in ["enum P {", "@Suite(.serialized) struct P {"]:
                helper = f"enum Q {{\n}}\n{opening}\n    {root}    {form}\n}}\n"
                self.assertEqual(self.unlisted(ATests__B="P.x", ATests__P=helper),
                                 ["ATests/B.swift", "ATests/P.swift", "ATests/Paths.swift"], (opening, form))

    def test_an_extension_of_the_helper_is_a_reader_when_it_uses_a_path(self):
        for use, found in (("root.path", True), ("Self.data", True), ("name", False)):
            for text in (f"extension Paths {{\n    func x() {{ print({use}) }}\n}}\n",
                         f"struct B {{\n}}\n@MainActor extension Paths {{\n    func x() {{ print({use}) }}\n}}\n"):
                self.assertEqual(self.unlisted(ATests__B=text), ["ATests/B.swift"] * found + ["ATests/Paths.swift"], text)
        elsewhere = "extension Paths {\n    func x() {}\n}\nstruct B {\n    let y = root\n}\n"
        self.assertEqual(self.unlisted(ATests__B=elsewhere), ["ATests/Paths.swift"])

    def test_a_path_made_from_a_path_of_another_file_counts(self):
        middle = "struct Middle {\n    static let sources = Paths.root.appendingPathComponent(name)\n}\n"
        self.assertEqual(self.unlisted(ATests__B="Middle.sources", ATests__Middle=middle),
                         ["ATests/B.swift", "ATests/Middle.swift", "ATests/Paths.swift"])

    def test_swift_that_uses_no_path_of_the_helper_is_not_a_reader(self):
        for use in ["Paths.loaded", "Paths.bytes", "Paths.count(name)", "Paths.hidden", "Other.Paths.root", "x.top", "Paths.rooted"]:
            self.assertEqual(self.unlisted(ATests__B=use), ["ATests/Paths.swift"], use)
        self.assertEqual(self.unlisted(BTests__B="Paths.root"), ["ATests/Paths.swift"])

    def test_listed_folders_must_exist(self):
        faults = self.faults(GATE + "gone/**\n")
        self.assertTrue(any("gone, which does not exist" in f for f in faults))


def untrue_reads(text, reads, tracked):
    """Faults in one SOURCE_TREE_READERS entry, against the Swift text of its
    file: a path the text does not name, and a path the text writes out that
    the entry leaves out. A file is named by a string with its name, a folder
    by its last part as a word. A read built from single names is not seen to
    be missing."""
    code = re.sub(r"^(@testable )?import .*", "", eo.strip_comments(text), flags=re.M)
    strings = re.findall(r'"([^"\n\\]*)"', code)
    parts = {part for string in strings for part in string.split("/")}
    faults, folders, exact = [], [], []
    for path in reads:
        folder, name = posixpath.split(path)
        if name.startswith("Probe."):
            folders.append(folder)
            named = re.search(rf"\b{re.escape(posixpath.basename(folder))}\b", code, re.I)
        else:
            exact.append(path)
            named = {name, posixpath.splitext(name)[0]} & parts
        if not named:
            faults.append(f"does not name {path}")
    held = {folder.as_posix() for path in tracked for folder in Path(path).parents}
    for string in strings:
        for base in ("", eo.PACKAGE_DIR):
            path = posixpath.normpath(posixpath.join(base, string))
            if "/" in string and (path in tracked or path in held) and not (
                    any(eo.inside(path, folder) or eo.inside(folder, path) for folder in folders)
                    or any(eo.inside(entered, path) for entered in exact)):
                faults.append(f"reads {path}, which its entry leaves out")
    return faults


class RepoTests(unittest.TestCase):
    """The real lists against the real repo: they cannot rot."""

    def read(self, path):
        return (eo.REPO / path).read_text(encoding="utf-8")

    def test_real_list_matches_package(self):
        repo = eo.REPO
        p = eo.parse_list(self.read(eo.LIST_FILE))
        targets = eo.parse_targets(self.read(f"{eo.PACKAGE_DIR}/Package.swift"))
        self.assertTrue(any(t.conditional for t in targets), "no #if targets found")
        self.assertEqual(eo.check_list(p, targets, lambda d: (repo / d).is_dir()), [])

    def test_real_list_sends_ci_files_to_the_full_path(self):
        p = eo.parse_list(self.read(eo.LIST_FILE))
        for path in [".github/workflows/ci.yml", ".github/engine-paths.txt",
                     ".github/macos.env", "Packages/WSIEKit/Package.swift",
                     "project.yml", "scripts/ci/engine_only.py", "App/Info.plist",
                     "Config/Debug.xcconfig", "App/README.md",
                     "Packages/WSIEKit/Sources/WSIEFeatures/README.md"]:
            self.assertFalse(eo.on_list(path, p), path)
        for path in ["README.md", "docs/PLAN.md", "Packages/WSIEKit/Catalogue/README.md",
                     "Packages/WSIEKit/Sources/DishEngine/README.md"]:
            self.assertTrue(eo.on_list(path, p), path)

    def test_real_gate_list(self):
        files = {path: self.read(path) for path in eo.tracked_files()
                 if path in ("project.yml", eo.WORKFLOW, f"{eo.PACKAGE_DIR}/Package.swift")
                 or path.startswith("fastlane/") or path.endswith(".xcconfig")
                 or (path.endswith(".swift") and path.startswith(eo.SWIFT_ROOTS))}
        self.assertIn("Config/Debug.xcconfig", files)
        patterns = eo.parse_list(self.read(eo.NOT_INPUT_FILE))
        targets = eo.parse_targets(files[f"{eo.PACKAGE_DIR}/Package.swift"])
        self.assertEqual(eo.gate_faults(patterns, files, targets,
                                        lambda d: (eo.REPO / d).is_dir(),
                                        lambda f: (eo.REPO / f).is_file()), [])
        self.assertEqual(set(eo.SOURCE_TREE_READERS) - eo.source_tree_readers(files), set(),
                         "entries for files that read no source tree")
        for path, listed in [("docs/PLAN.md", True), ("README.md", True),
                             ("supabase/functions/wsie_nearby/index.ts", True),
                             ("supabase/contract.json", False), ("deno.lock", True),
                             ("scripts/swiftw.cmd", True), ("scripts/ci/select-xcode.sh", False),
                             ("Packages/WSIEKit/Catalogue/dishes/a.json", False),
                             ("Packages/WSIEKit/Catalogue/README.md", False),
                             ("Packages/WSIEKit/Catalogue/tools/dish_check.py", True),
                             ("Packages/WSIEKit/Tests/Fixtures/diet-truth-table.json", False),
                             ("Packages/WSIEKit/Tests/Fixtures/lint_diet_truth_table.py", True),
                             ("Packages/WSIEKit/Tests/DishEngineTests/README.md", False),
                             ("App/Info.plist", False), ("project.yml", False),
                             ("Gemfile.lock", False), ("Config/Debug.xcconfig", False),
                             ("fastlane/Fastfile", False), ("Packages/WSIEKit/Package.swift", False),
                             ("fastlane/metadata/en-US/name.txt", True),
                             ("fastlane/metadata/en-US/privacy_url.txt", False),
                             ("fastlane/metadata/en-US/support_url.txt", False),
                             ("Packages/WSIEKit/Package.resolved", False)]:
            self.assertEqual(eo.on_list(path, patterns), listed, path)

    def test_git_files_and_odd_paths_are_inputs_in_every_listed_folder(self):
        patterns = eo.parse_list(self.read(eo.NOT_INPUT_FILE))
        entries = eo.tree_entries("HEAD")
        base = eo.input_key(entries, patterns)
        folders = {eo.literal_prefix(p) for p in patterns if not p.negated} - {None}
        for folder in sorted(folders | {""}):
            for name in (".gitattributes", ".gitmodules", "caf\u00e9.md", "AppTe\u017fts/x.md"):
                path = posixpath.join(folder, name)
                added = entries + [("100644", "7" * 40, path)]
                self.assertNotEqual(eo.input_key(added, patterns), base, path)

    def test_each_entry_holds_the_paths_its_file_names(self):
        tracked = set(eo.tracked_files())
        for reader, reads in eo.SOURCE_TREE_READERS.items():
            self.assertEqual(untrue_reads(self.read(reader), reads, tracked), [], reader)

    def test_an_untrue_entry_is_found(self):
        fixtures, ci = f"{eo.PACKAGE_DIR}/Tests/Fixtures", eo.WORKFLOW
        tracked = {f"{fixtures}/dishes/a.json", f"{fixtures}/cases.json", ci, "project.yml"}
        text = 'let d = root.appendingPathComponent("Tests/Fixtures/dishes") // "project.yml"\nlet c = file("cases")'
        true = [f"{fixtures}/dishes/Probe.json", f"{fixtures}/cases.json"]
        self.assertEqual(untrue_reads(text, true, tracked), [])
        self.assertEqual(untrue_reads(text, [*true, ci, "project.yml"], tracked),
                         [f"does not name {ci}", "does not name project.yml"])
        self.assertEqual(untrue_reads(text, true[1:], tracked), [f"reads {fixtures}/dishes, which its entry leaves out"])

    def test_no_file_of_a_source_folder_is_listed_at_any_depth(self):
        text, tracked = self.read(eo.NOT_INPUT_FILE), eo.tracked_files()

        def listed(folder, text):
            held = [file for file in tracked if eo.inside(file, folder)]
            self.assertTrue(held, folder)
            return [file for file in held if eo.on_list(file, eo.parse_list(text))]
        sources = f"{eo.PACKAGE_DIR}/Sources"
        for folder in ("App", "AppTests", "UITests", sources):
            self.assertEqual(listed(folder, text), [], folder)
        self.assertTrue(listed(sources, f"{text}\n{sources}/WSIEDesign/Resources/**\n"))

    def test_no_file_in_a_folder_read_whole_is_listed(self):
        patterns, tracked = eo.parse_list(self.read(eo.NOT_INPUT_FILE)), eo.tracked_files()
        for path in {path for reads in eo.SOURCE_TREE_READERS.values() for path in reads if "/Probe." in path}:
            folder, suffix = posixpath.dirname(path), posixpath.splitext(path)[1]
            read = [file for file in tracked if file.endswith(suffix) and (
                eo.inside(file, folder) if suffix == ".swift" else posixpath.dirname(file) == folder)]
            self.assertTrue(read, path)
            self.assertEqual([file for file in read if eo.on_list(file, patterns)], [], path)

    def test_contract_test_reads_what_the_table_says(self):
        reader, reads = next(iter(eo.SOURCE_TREE_READERS.items()))
        text = self.read(reader)
        self.assertIn('"supabase/contract.json"', text)
        self.assertIn('"Sources/WSIEServices"', text)
        self.assertTrue((eo.REPO / reads[0]).is_file())

    def test_ci_wires_the_gate(self):
        ci = self.read(eo.WORKFLOW)
        for line in ['if [ "$GITHUB_EVENT_NAME" = pull_request ]; then judge=HEAD^1; fi',
                     'git show "$judge:scripts/ci/engine_only.py"',
                     "if: ${{ github.event_name != 'workflow_dispatch' }}",
                     "ready_for_review", "fetch-depth: 0", "actions: read",
                     "PR_DRAFT: ${{ github.event.pull_request.draft }}",
                     "PR_HEAD_SHA: ${{ github.event.pull_request.head.sha }}",
                     "PR_NUMBER: ${{ github.event.pull_request.number }}",
                     "GH_TOKEN: ${{ github.token }}", "pull-requests: read",
                     "needs.changes.outputs.skip_macos != 'true'",
                     "skip_macos: ${{ steps.decide.outputs.skip_macos }}",
                     "if: ${{ needs.macos.result == 'success' }}",
                     "run: python3 -I -B scripts/ci/engine_only.py vouch",
                     f"retention-days: {eo.MAX_AGE.days}",
                     "run: bash scripts/ci/install-xcodegen.sh"]:
            self.assertIn(line, ci)
        self.assertNotIn("brew install", eo.macos_job(ci))  # XcodeGen is pinned
        testflight = self.read(".github/workflows/testflight.yml")
        self.assertIn("run: bash scripts/ci/install-xcodegen.sh", testflight)
        self.assertNotIn("brew install xcodegen", testflight)
        env = self.read(".github/macos.env")
        self.assertRegex(env, r"(?m)^XCODEGEN_VERSION=[0-9]+(\.[0-9]+)+$")
        self.assertRegex(env, r"(?m)^XCODEGEN_SHA256=[0-9a-f]{64}$")
        vouch = re.search(r"^  vouch:\n(.*?)(?=^  \S|\Z)", ci, re.M | re.S).group(1)
        self.assertIn("needs: macos", vouch)
        self.assertNotIn("permissions", vouch)  # the workflow's contents: read


if __name__ == "__main__":
    unittest.main(verbosity=2)
