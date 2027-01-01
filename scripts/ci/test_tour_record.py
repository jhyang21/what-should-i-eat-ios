#!/usr/bin/env python3
"""Tests for scripts/ci/tour_record.py: the record rules on a real git repo
with GitHub's answers injected, and the tour's key on this repo.
Run: python3 -I -B scripts/ci/test_tour_record.py"""

import ast
import contextlib
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent))

import tour_record as tr  # noqa: E402

eo = tr.eo

NAME = "o/r"
URL = "https://github.com/o/r/actions/runs/101"
MADE = "2026-12-12T11:00:00Z"
NOW = eo.parse_time("2026-12-12T12:00:00Z")
DONE = "2026-12-12T10:59:00Z"
FULL, PART = 3, 2  # rows of the matrix below, and of a draft's part tour


def job(name, conclusion="success", done=DONE):
    return {"name": name, "conclusion": conclusion, "completed_at": done}


def legs(count, conclusion="success", done=DONE):
    return [job(f"tour (large, c{n}, light)", conclusion, done) for n in range(count)]


class RecordTests(unittest.TestCase):
    """A run of pull request 7 toured and recorded `HEAD`; each test asks
    whether its record stands for the tree now checked out."""

    def git(self, *args):
        return subprocess.run(
            ["git", "-C", self.dir, *args], check=True, capture_output=True, text=True,
            env={**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
                 "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"}).stdout.strip()

    def write(self, path, text="x\n"):
        full = Path(self.dir, path)
        full.parent.mkdir(parents=True, exist_ok=True)
        full.write_text(text)

    def commit(self, message):
        self.git("add", "-A")
        self.git("commit", "-q", "-m", message)

    def merge(self, branch="pr"):
        """HEAD as actions/checkout leaves it: GitHub's merge of the branch
        into the base."""
        self.git("checkout", "-q", "--detach", "base")
        self.git("merge", "-q", "--no-ff", "-m", "merge", branch)

    def push(self, *paths):
        """A new commit on the pull request that changes `paths`."""
        self.git("checkout", "-q", "pr")
        for path in paths:
            self.write(path, "changed\n")
        self.commit("more")
        self.merge()

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = str(Path(tmp.name, "repo"))
        Path(self.dir).mkdir()
        self.git("init", "-q", "-b", "base")
        self.git("config", "core.autocrlf", "false")
        real = eo.REPO
        for path in (eo.NOT_INPUT_FILE, tr.TOUR_INPUT_FILE):
            self.write(path, (real / path).read_text(encoding="utf-8"))
        self.write(tr.MATRIX_FILE, json.dumps({"include": [{"config": f"c{n}"} for n in range(FULL)]}))
        for path in ("App/main.swift", "docs/a.md", "scripts/lint_design.py", "scripts/ci_workflow.py",
                     "scripts/screenshots/run_tour.sh"):
            self.write(path)
        self.commit("base")
        self.git("checkout", "-q", "-b", "pr")
        self.write("App/main.swift", "pr\n")
        self.commit("pr")
        self.merge()

        patcher = mock.patch.object(eo, "REPO", Path(self.dir))
        patcher.start()
        self.addCleanup(patcher.stop)
        self.event = Path(tmp.name, "event.json")
        self.event.write_text(json.dumps(self.payload("main")))
        env = mock.patch.dict(os.environ, {
            "GITHUB_EVENT_PATH": str(self.event),
            "GITHUB_EVENT_NAME": "pull_request", "PR_NUMBER": "7", "RUNNER_TEMP": tmp.name,
            "GITHUB_OUTPUT": str(Path(tmp.name, "output")), "GITHUB_REPOSITORY": NAME,
            "GITHUB_STEP_SUMMARY": str(Path(tmp.name, "summary"))})
        env.start()
        self.addCleanup(env.stop)
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(tr.run_vouch(), 0)
        self.outputs = Path(tmp.name, "output")
        name, path = (line.split("=", 1)[1] for line in self.outputs.read_text().splitlines())
        self.name, self.record = name, json.loads(Path(path).read_text())
        self.head = self.git("rev-parse", "pr")

    def payload(self, base, default="main"):
        return {"pull_request": {"base": {"ref": base}}, "repository": {"default_branch": default}}

    def find(self, run=None, jobs=None, record=None, pull=None):
        """passed_tour's voucher, with one record on GitHub."""
        run = {"id": 101, "path": tr.WORKFLOW, "event": "pull_request", "head_sha": self.head,
               "head_branch": "feature", "repository": {"full_name": NAME},
               "head_repository": {"full_name": NAME}, "html_url": URL, **(run or {})}
        jobs = [job("build"), *legs(FULL), job("contact-sheet"), job("tour-complete")] if jobs is None else jobs
        pull = {"head": {"ref": "feature", "repo": {"full_name": NAME}}} if pull is None else pull
        artifact = {"id": 1, "name": self.name, "expired": False, "created_at": MADE,
                    "size_in_bytes": 300, "workflow_run": {"id": 101}}

        def api(path):
            if path.startswith("actions/artifacts?"):
                return {"artifacts": [artifact] if f"name={self.name}&" in path else []}
            if path.startswith("pulls/"):
                self.assertEqual(path, "pulls/7")
                return pull
            return {"jobs": jobs} if "/jobs" in path else run

        return tr.passed_tour(NAME, api, lambda a: {**self.record, **(record or {})}, NOW)[1]

    def test_a_full_tour_of_the_same_inputs_vouches(self):
        self.assertTrue(self.name.startswith(tr.RECORD_PREFIX))
        self.assertEqual(self.find(), eo.Voucher(URL, DONE, 101, self.head, 7))

    def test_a_change_to_an_input_needs_a_new_tour(self):
        for path in ("App/main.swift", "scripts/screenshots/run_tour.sh", "scripts/screenshots/new.txt",
                     "scripts/ci_workflow.py", "scripts/ci/new.py", ".github/workflows/screenshots.yml",
                     tr.MATRIX_FILE + ".new"):
            with self.subTest(path=path):
                self.git("branch", "-f", "pr", self.head)
                self.push(path)
                self.assertIsNone(self.find())

    def test_docs_and_the_design_lint_are_no_inputs(self):
        self.push("docs/a.md", "docs/new.md", "scripts/lint_design.py")
        self.assertIsNotNone(self.find())

    def test_records_that_do_not_count(self):
        good = [job("build"), *legs(FULL), job("contact-sheet")]
        rest = [job("contact-sheet"), job("tour-complete")]
        old = "2026-12-05T11:59:59Z"  # a week and a second before NOW
        cases = {
            "manual run": dict(run={"event": "workflow_dispatch"}, record={"event": "workflow_dispatch"}),
            "push": dict(run={"event": "push"}, record={"event": "push"}),
            "fork": dict(run={"head_repository": {"full_name": "x/r"}}),
            "other repo": dict(run={"repository": {"full_name": "x/r"}}),
            "other workflow": dict(run={"path": eo.WORKFLOW}),
            "tour-complete passed over a week ago, recorded again": dict(
                jobs=[*good, job("tour-complete", done=old)]),
            "a draft: tour-complete skipped": dict(jobs=[
                job("build"), *legs(PART), job("contact-sheet"), job("tour-complete", "skipped")]),
            "a part tour": dict(jobs=[job("build"), *legs(PART), *rest]),
            "a tour that was itself skipped": dict(jobs=[
                job("build", "skipped"), job("tour", "skipped"), job("contact-sheet"), job("tour-complete")]),
            "a leg failed": dict(jobs=[job("build"), *legs(FULL - 1), *legs(1, "failure"), *rest]),
            "a leg from a week ago, recorded again": dict(jobs=[
                job("build"), *legs(FULL - 1), *legs(1, done=old), *rest]),
            "no build": dict(jobs=[*legs(FULL), *rest]),
            "two builds": dict(jobs=[job("build"), job("build"), *legs(FULL), *rest]),
            "the build failed": dict(jobs=[job("build", "failure"), *legs(FULL), *rest]),
            "a build from a week ago, recorded again": dict(jobs=[job("build", done=old), *legs(FULL), *rest]),
            "contact-sheet failed": dict(jobs=[
                job("build"), *legs(FULL), job("contact-sheet", "failure"), job("tour-complete")]),
            "no contact-sheet": dict(jobs=[job("build"), *legs(FULL), job("tour-complete")]),
            "tour-complete failed": dict(jobs=[*good, job("tour-complete", "failure")]),
            "tour-complete runs again": dict(jobs=[*good, job("tour-complete", None, None)]),
            "no tour-complete": dict(jobs=good),
            "made before tour-complete ended": dict(jobs=[*good, job("tour-complete", done="2026-12-12T11:00:01Z")]),
            "other head": dict(run={"head_sha": "f" * 40}),
            "other tree": dict(record={"tree": "f" * 40}),
            "no pull request": dict(record={"pull_request": None}),
            "a pull request that is no number": dict(record={"pull_request": "7/x"}),
            "a pull request of another branch": dict(pull={"head": {"ref": "x", "repo": {"full_name": NAME}}}),
            "a pull request from a fork": dict(pull={"head": {"ref": "feature", "repo": {"full_name": "x/r"}}}),
        }
        week = "2026-12-05T12:00:00Z"
        self.assertIsNotNone(self.find(jobs=[
            job("build", done=week), *legs(FULL, done=week), job("contact-sheet"),
            job("tour-complete", done=week)]))
        for why, case in cases.items():
            with self.subTest(why=why):
                self.assertIsNone(self.find(**case))

    def test_the_voucher_ended_when_its_oldest_job_did(self):
        early = "2026-12-08T00:00:00Z"
        for why, jobs in {
            "build": [job("build", done=early), *legs(FULL), job("contact-sheet"), job("tour-complete")],
            "a leg": [job("build"), *legs(FULL - 1), *legs(1, done=early), job("contact-sheet"), job("tour-complete")],
        }.items():
            with self.subTest(why=why):
                self.assertEqual(self.find(jobs=jobs).ended, early)

    def test_a_record_whose_tree_has_another_key_does_not_count(self):
        # Another run could store its record under our key's name.
        self.git("checkout", "-q", "-b", "other", "base")
        self.write("App/main.swift", "broken\n")
        self.commit("other")
        self.merge("other")
        other = {"head": self.git("rev-parse", "other"), "tree": self.git("rev-parse", "HEAD^{tree}")}
        self.merge()
        self.assertIsNone(self.find(run={"head_sha": other["head"]}, record=other))

    def test_the_base_commits_lists_decide(self):
        # A pull request cannot take its own change out of the key.
        self.git("checkout", "-q", "pr")
        self.write(tr.TOUR_INPUT_FILE, "scripts/ci_workflow.py\n")
        self.write(eo.NOT_INPUT_FILE, "**\n")
        self.commit("lists of its own")
        self.merge()
        seen = []
        with mock.patch.object(eo, "find_voucher", side_effect=lambda *args: seen.append(args)):
            tr.passed_tour(NAME, None, None, NOW)
        patterns, gate = seen[0][1], seen[0][8]
        for path in ("scripts/screenshots/run_tour.sh", "App/main.swift"):
            self.assertTrue(eo.is_input(path, patterns, gate), path)

    def test_decide_writes_the_run_or_nothing(self):
        self.outputs.write_text("")
        voucher = self.find()
        with mock.patch.object(tr, "passed_tour", return_value=("k" * 64, voucher)):
            self.assertEqual(tr.run_decide(), 0)
        name, value = self.outputs.read_text().rstrip("\n").split("=", 1)
        self.assertEqual(name, "vouched")
        self.assertEqual(json.loads(value), {"run": 101, "url": URL, "head": self.head, "pull_request": 7,
                                             "ended": DONE})
        self.assertIn(URL, Path(os.environ["GITHUB_STEP_SUMMARY"]).read_text())
        for case in (dict(return_value=("k" * 64, None)), dict(side_effect=OSError("no network"))):
            with self.subTest(case=case), mock.patch.object(tr, "passed_tour", **case):
                self.outputs.write_text("")
                self.assertEqual(tr.run_decide(), 0)
                self.assertEqual(self.outputs.read_text(), "vouched=\n")

    def test_only_a_pull_request_looks_for_a_record(self):
        for event in ("workflow_dispatch", "push", ""):
            with self.subTest(event=event):
                look = mock.Mock(return_value=("k" * 64, self.find()))
                self.assertIsNone(tr.decide(event, lambda: self.payload("main"), look)[0])
                look.assert_not_called()

    def test_only_a_pull_request_into_the_default_branch_looks_for_a_record(self):
        found = ("k" * 64, self.find())
        for base, default in (("main", "main"), ("trunk", "trunk")):
            with self.subTest(base=base, default=default):
                self.assertEqual(tr.decide("pull_request", lambda: self.payload(base, default), lambda: found)[0],
                                 found[1])
        for base, default in (("feature", "main"), ("main", "trunk"), ("Main", "main"), (None, "main")):
            with self.subTest(base=base, default=default):
                look = mock.Mock(return_value=found)
                voucher, note = tr.decide("pull_request", lambda: self.payload(base, default), look)
                self.assertIsNone(voucher)
                self.assertIn(f"base is `{base}`, and only one into `{default}` uses a record", note)
                look.assert_not_called()
        for event in ("{}", "", json.dumps({"pull_request": {"base": {"ref": "main"}}}),
                      json.dumps(self.payload("feature"))):
            with self.subTest(event=event), mock.patch.object(tr, "passed_tour", return_value=found) as look:
                self.event.write_text(event)
                self.outputs.write_text("")
                self.assertEqual(tr.run_decide(), 0)
                self.assertEqual(self.outputs.read_text(), "vouched=\n")
                look.assert_not_called()


class RealRepoTests(unittest.TestCase):
    """The tour's key on this repo's files."""

    STORE_SHOTS = {"scripts/screenshots/run_store_shots.sh", "scripts/screenshots/store_shots.py"}

    @classmethod
    def setUpClass(cls):
        cls.patterns = eo.parse_list((eo.REPO / eo.NOT_INPUT_FILE).read_text(encoding="utf-8"))
        cls.gate = tr.tour_gate((eo.REPO / tr.TOUR_INPUT_FILE).read_text(encoding="utf-8"))
        cls.tracked = eo.git("ls-files", "--cached", "--others", "--exclude-standard").splitlines()

    def in_key(self, path):
        return eo.is_input(path, self.patterns, self.gate)

    def test_the_key_is_the_apple_inputs_and_the_tours_own(self):
        added = {path for path in self.tracked if self.in_key(path) and not eo.is_input(path, self.patterns)}
        scripts = {path for path in self.tracked
                   if path.startswith("scripts/screenshots/") and not eo.is_input(path, self.patterns)}
        self.assertLessEqual(self.STORE_SHOTS, scripts)
        scripts -= self.STORE_SHOTS
        self.assertEqual(added, scripts | {"scripts/ci_workflow.py", "scripts/strict_json.py"})
        self.assertTrue(all(self.in_key(path) for path in self.tracked if eo.is_input(path, self.patterns)))

    def test_every_pattern_names_a_file(self):
        for pattern in self.gate.also:
            self.assertTrue(any(pattern.regex.match(path) for path in self.tracked), pattern.text)

    def test_the_tours_key_is_not_the_macos_key(self):
        entries = [("100644", "1" * 40, "App/Info.plist")]
        self.assertNotEqual(eo.input_key(entries, self.patterns, self.gate), eo.input_key(entries, self.patterns))

    def reads(self, path):
        """The tracked scripts a Python file imports, or any other names."""
        text = (eo.REPO / path).read_text(encoding="utf-8")
        if not path.endswith(".py"):
            named = re.findall(r"scripts/[\w./-]+\.(?:py|sh)\b", eo.strip_hash_comments(text))
            return set(named) & set(self.tracked)
        modules = set()
        for node in ast.walk(ast.parse(text)):
            if isinstance(node, ast.Import):
                modules.update(alias.name.split(".")[0] for alias in node.names)
            elif isinstance(node, ast.ImportFrom) and node.module:
                modules.add(node.module.split(".")[0])
        return {file for file in self.tracked if file.endswith(".py") and Path(file).stem in modules}

    def test_every_script_the_tour_runs_or_imports_is_in_the_key(self):
        reached, todo, off = set(), [tr.WORKFLOW], set()
        while todo:
            path = todo.pop()
            if path in reached:
                continue
            reached.add(path)
            for read in self.reads(path):
                if self.in_key(read):
                    todo.append(read)
                else:
                    off.add((path, read))
        self.assertEqual(off, set())
        for path in ("scripts/screenshots/watch_tour.py", "scripts/screenshots/tour_plan.py",
                     "scripts/ci_workflow.py", "scripts/ci/engine_only.py"):
            self.assertIn(path, reached)
        self.assertFalse(self.STORE_SHOTS & reached)

    def test_the_walk_sees_the_store_shots_scripts_where_they_are_used(self):
        """So their absence from the tour's walk is a finding."""
        self.assertIn("scripts/screenshots/run_store_shots.sh", self.reads(".github/workflows/store-shots.yml"))
        self.assertIn("scripts/screenshots/store_shots.py", self.reads("scripts/screenshots/run_store_shots.sh"))
        self.assertIn("scripts/screenshots/store_shots.py", self.reads("scripts/lint_design.py"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
