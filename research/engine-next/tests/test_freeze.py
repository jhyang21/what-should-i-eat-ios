"""The prototype freeze, the final run's guards and the writer audit."""
import json
import os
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


class FinalRun(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.private = self.tmp.name
        put(os.path.join(self.private, "test", "personas.json"), "{}")
        put(os.path.join(self.private, "e", "bench", "interface.py"), "")
        self.engine = os.path.join(self.private, "e", "proto", "engine.py")
        put(self.engine, "def make_engine(c): pass\n")

    def tearDown(self):
        self.tmp.cleanup()

    def frozen(self, h):
        return mock.patch.object(freeze, "frozen", return_value=[{"name": "p", "commit": "c", "hash": h}])

    def test_refuses_an_engine_that_is_not_frozen(self):
        with self.frozen("0" * 64), mock.patch.object(run_final.run, "main") as m:
            with self.assertRaises(SystemExit):
                run_final.main([self.private, "--engine", f"p={self.engine}"])
        m.assert_not_called()
        self.assertFalse(os.path.exists(os.path.join(self.private, run_final.RUN_LOG)))

    def test_every_start_is_logged_and_the_cap_holds_whatever_out_says(self):
        h = freeze.engine_hash(self.engine)[1]
        with self.frozen(h), mock.patch.object(run_final.run, "main") as m:
            for i in range(run_final.MAX_RUNS):
                run_final.main([self.private, "--engine", f"p={self.engine}", "--out", os.path.join(self.private, f"o{i}")])
            with self.assertRaises(SystemExit):
                run_final.main([self.private, "--engine", f"p={self.engine}", "--out", os.path.join(self.private, "new")])
        self.assertEqual(m.call_count, run_final.MAX_RUNS * 4)
        with open(os.path.join(self.private, run_final.RUN_LOG), encoding="utf-8") as f:
            log = [json.loads(line) for line in f]
        starts = [r for r in log if r["event"] == "start"]
        self.assertEqual([r["n"] for r in starts], [1, 2, 3])
        self.assertEqual(starts[0]["engines"][0]["hash"], h)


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
