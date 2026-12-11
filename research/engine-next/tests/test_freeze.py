"""The prototype freeze, the final run's guards and the writer audit."""
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)
sys.path.insert(0, os.path.join(ROOT, "heldout"))

from bench import freeze  # noqa: E402
import run_final  # noqa: E402
import writer_audit  # noqa: E402


def put(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="") as f:
        f.write(text)


class Freeze(unittest.TestCase):
    def test_hash_ignores_order_line_endings_and_caches(self):
        a = freeze.digest([("x.py", b"a\r\nb\n"), ("pkg/y.py", b"y")])
        self.assertEqual(a, freeze.digest([("pkg\\y.py", b"y"), ("x.py", b"a\nb\n")]))
        self.assertNotEqual(a, freeze.digest([("x.py", b"a\nb\n"), ("pkg/y.py", b"z")]))
        self.assertTrue(freeze.skipped("pkg/__pycache__/y.cpython-313.pyc"))

    def test_engine_folder_is_the_top_folder_under_the_bench_root(self):
        with tempfile.TemporaryDirectory() as d:
            put(os.path.join(d, "bench", "interface.py"), "")
            put(os.path.join(d, "proto", "proto", "engine.py"), "def make_engine(c): pass\n")
            put(os.path.join(d, "proto", "README.md"), "x\n")
            folder, h = freeze.engine_hash(os.path.join(d, "proto", "proto", "engine.py"))
            self.assertEqual(os.path.realpath(folder), os.path.realpath(os.path.join(d, "proto")))
            put(os.path.join(d, "proto", "scratch.py"), "x = 1\n")      # any new file changes it
            self.assertNotEqual(h, freeze.engine_hash(os.path.join(d, "proto", "proto", "engine.py"))[1])


ENGINE_FILES = [("proto/engine.py", b"def make_engine(c): pass\r\n"), ("README.md", b"x\n")]


class FinalRun(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.private = self.tmp.name
        put(os.path.join(self.private, "test", "personas.json"), "{}")
        self.hash = freeze.digest(ENGINE_FILES)
        self.seen = []

    def tearDown(self):
        self.tmp.cleanup()

    def entry(self, h):
        return {"name": "p", "commit": "c" * 40, "folder": "proto", "entry": "proto/proto/engine.py", "hash": h}

    def final(self, argv, h=None):
        """run_final.main with git, the frozen list and run.main replaced; run.main
        records each engine file it was given and whether it existed then."""
        def fake_run(args):
            for a in args:
                if "=" in a and a.endswith(".py"):
                    path = a.split("=", 1)[1]
                    with open(path, "rb") as f:
                        self.seen.append((path, f.read()))
        with mock.patch.object(freeze, "frozen", return_value=[self.entry(h or self.hash)]), \
                mock.patch.object(freeze, "commit_files", return_value=iter(ENGINE_FILES)), \
                mock.patch.object(run_final, "harness_commit", return_value="h" * 40), \
                mock.patch.object(run_final.run, "main", side_effect=fake_run) as m:
            run_final.main([self.private] + argv)
        return m

    def test_refuses_a_checkout_whose_hash_is_not_the_frozen_one(self):
        with self.assertRaises(SystemExit):
            self.final([], h="0" * 64)
        self.assertEqual(self.seen, [])
        self.assertFalse(os.path.exists(os.path.join(self.private, run_final.RUN_LOG)))

    def test_refuses_an_engine_that_is_not_listed(self):
        with self.assertRaises(SystemExit):
            self.final(["--engine", "other"])
        self.assertFalse(os.path.exists(os.path.join(self.private, run_final.RUN_LOG)))

    def test_runs_each_engine_from_a_fresh_checkout_of_its_commit(self):
        m = self.final([])
        self.assertEqual(m.call_count, len(run_final.TIME_MODELS) + 1)
        paths = {p for p, _ in self.seen}
        self.assertEqual(len(paths), 1)
        path = paths.pop()
        self.assertTrue(path.replace("\\", "/").endswith("proto/proto/engine.py"))
        self.assertEqual({b for _, b in self.seen}, {ENGINE_FILES[0][1]})
        self.assertFalse(os.path.exists(path))                       # the checkout is removed afterwards
        self.assertTrue(os.path.exists(os.path.join(self.private, "final", "verdict.md")))

    def test_every_start_is_logged_and_the_cap_holds_whatever_out_says(self):
        for i in range(run_final.MAX_RUNS):
            self.final(["--out", os.path.join(self.private, f"o{i}")])
        with self.assertRaises(SystemExit):
            self.final(["--out", os.path.join(self.private, "new")])
        with open(os.path.join(self.private, run_final.RUN_LOG), encoding="utf-8") as f:
            log = [json.loads(line) for line in f]
        starts = [r for r in log if r["event"] == "start"]
        self.assertEqual([r["n"] for r in starts], [1, 2, 3])
        self.assertEqual((starts[0]["engines"][0]["hash"], starts[0]["harness_commit"]), (self.hash, "h" * 40))


class HarnessTree(unittest.TestCase):
    """run_final refuses a harness folder with any change git can see."""
    def git(self, *a):
        subprocess.run(["git", *a], cwd=self.repo, capture_output=True, check=True)

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.repo = self.tmp.name
        self.git("init", "-q")
        put(os.path.join(self.repo, "run.py"), "x = 1\n")
        self.git("add", "-A")
        self.git("-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "t")

    def tearDown(self):
        self.tmp.cleanup()

    def test_a_clean_tree_gives_its_commit_and_any_change_is_refused(self):
        self.assertRegex(run_final.harness_commit(self.repo), "^[0-9a-f]{40}$")
        put(os.path.join(self.repo, "new.py"), "y = 2\n")             # untracked
        with self.assertRaises(SystemExit):
            run_final.harness_commit(self.repo)
        os.remove(os.path.join(self.repo, "new.py"))
        put(os.path.join(self.repo, "run.py"), "x = 2\n")             # modified
        with self.assertRaises(SystemExit):
            run_final.harness_commit(self.repo)


class FrozenCommits(unittest.TestCase):
    def test_every_frozen_entry_hashes_to_its_listed_hash_as_committed(self):
        for e in freeze.frozen():
            try:
                files = list(freeze.commit_files(e["commit"], e["folder"]))
            except subprocess.CalledProcessError:
                self.skipTest(f"commit {e['commit'][:7]} is not in this clone")
            with tempfile.TemporaryDirectory() as d:
                with mock.patch.object(freeze, "commit_files", return_value=iter(files)):
                    path = run_final.checkout(e, d)
                self.assertTrue(os.path.isfile(path), e["name"])
                self.assertEqual(len(files), e["files"], e["name"])


class WriterAudit(unittest.TestCase):
    def test_counts_tool_calls_that_name_the_private_folder(self):
        with tempfile.TemporaryDirectory() as d:
            session = os.path.join(d, "s")
            sub = os.path.join(session, "subagents")

            def agent(aid, calls, **meta):
                put(os.path.join(sub, f"agent-{aid}.meta.json"), json.dumps(dict(meta, name=aid)))
                put(os.path.join(sub, f"agent-{aid}.jsonl"), "\n".join(json.dumps(
                    {"message": {"content": [{"type": "tool_use", "name": n, "input": i}]}}) for n, i in calls))
            agent("w1", [("Read", {"file_path": "a/b.py"}), ("Bash", {"command": "ls ../wsie-eval-private/test"})])
            agent("kid", [("Glob", {"pattern": "../wsie-eval*/**"})], parentAgentId="w1")
            agent("w2", [("Read", {"file_path": "x.py"})])
            agent("other", [("Edit", {"file_path": "worktrees/agent-w2/p.py"})])
            out = os.path.join(d, "audit.json")
            writer_audit.main([session, "--writer", "one=w1", "--writer", "two=w2", "--writer", "three=gone",
                               "--out", out])
            with open(out, encoding="utf-8") as f:
                rep = {w["prototype"]: w for w in json.load(f)["writers"]}
        self.assertEqual((rep["one"]["agents_in_scope"], rep["one"]["strict"], rep["one"]["loose"]), (2, 1, 2))
        self.assertEqual(rep["one"]["status"], "NAMED THE FOLDER")
        self.assertEqual((rep["two"]["status"], rep["two"]["other_agents_editing_its_worktree"]), ("clean", ["other"]))
        self.assertEqual(rep["three"]["status"], "writer not audited")


if __name__ == "__main__":
    unittest.main()
