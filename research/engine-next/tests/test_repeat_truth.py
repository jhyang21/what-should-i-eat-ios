"""Pooling of repeat ratings (PREREGISTRATION 8.3) and the repeat-run audit rule."""
import json
import os
import random
import shutil
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "truth", "tools"))

from audit_judge import REPEAT_FIELDS, REPEAT_TOOLS, REPEAT_WRITES, RULE_TOOLS, audit, handback_json  # noqa: E402
from repeat_truth import (JUDGES, KEY_SPARSITY, PERSONAS_PER_RUN, TOLERANCE_DAYS, collect, opaque_keys,  # noqa: E402
                          parse, pool, run_text)


def rating(staples=(), routines=(), steps=(0, 1, 2, 3)):
    return {"staples": set(staples), "routines": set(routines), "steps": dict(zip(TOLERANCE_DAYS, steps))}


class Pool(unittest.TestCase):
    def test_both_judges_needed(self):
        prof, agree = pool(rating({"a", "b", "c"}), rating({"a", "b"}))
        self.assertEqual(prof["staples"], ["a", "b"])
        self.assertTrue(prof["habit"])
        self.assertAlmostEqual(agree["staples_jaccard"], 2 / 3)

    def test_low_agreement_means_none(self):
        self.assertIsNone(pool(rating({"a"}), rating({"b"}))[0])                       # staples disagree
        self.assertIsNone(pool(rating(steps=(0, 0, 0, 0)), rating(steps=(2, 2, 2, 2)))[0])  # two steps apart

    def test_tolerance_mean_and_variety(self):
        prof, _ = pool(rating(steps=(0, 0, 1, 2)), rating(steps=(0, 1, 1, 3)))
        self.assertAlmostEqual(prof["tolerance"]["3"], 0.5 / 3)
        self.assertTrue(prof["variety"])
        self.assertFalse(prof["habit"])

    def test_both_empty_is_no_evidence(self):
        """Amendment 6: two empty sets are neither agreement (J=1) nor low agreement."""
        prof, agree = pool(rating(), rating())
        self.assertIsNone(agree["staples_jaccard"])
        self.assertIsNotNone(prof)

    def test_parse_rejects_keys_outside_liked(self):
        run = {"run": "opus_00", "personas": [{"id": "p", "liked": [{"key": "k1"}]}]}
        out = {"run": "opus_00",
               "personas": {"p": {"staples": ["k2"], "routines": [], "tolerance": dict.fromkeys(TOLERANCE_DAYS, "yes")}}}
        with self.assertRaises(ValueError) as e:
            parse(out, run, {"k1": "d1"})
        self.assertEqual(e.exception.args[0], "p")

    def test_parse_rejects_another_runs_answer(self):
        """opus_NN and sonnet_NN hold the same personas; an empty answer from the wrong run must not pass."""
        run = {"run": "opus_00", "personas": [{"id": "p", "liked": [{"key": "k1"}]}]}
        out = {"run": "sonnet_00",
               "personas": {"p": {"staples": [], "routines": [], "tolerance": dict.fromkeys(TOLERANCE_DAYS, "yes")}}}
        with self.assertRaises(ValueError):
            parse(out, run, {"k1": "d1"})


class Collect(unittest.TestCase):
    """collect() on a fake private folder: one dev and one test persona per run."""

    def setUp(self):
        self.private = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.private)
        self.L = os.path.join(self.private, "repeat", "labels")
        for sub in ("runs", "keymaps", "out", "audit"):
            os.makedirs(os.path.join(self.L, sub))
        tol = dict.fromkeys(TOLERANCE_DAYS, "probably")
        for judge in JUDGES:
            name = f"{judge}_00"
            run = {"run": name, "personas": [{"id": "dev1", "liked": [{"key": "k1"}]},
                                             {"id": "test1", "liked": [{"key": "k2"}]}]}
            self._put("runs", name, run)
            self._put("keymaps", name, {"k1": "d1", "k2": "d2"})
            self._put("audit", name, {"pass": True})
            self._put("out", name, {"run": name, "personas": {"dev1": {"staples": ["k1"], "routines": [], "tolerance": tol},
                                                              "test1": {"staples": ["k1"], "routines": [], "tolerance": tol}}})
        self.out = os.path.join(self.private, "open")

    def _put(self, sub, name, obj):
        with open(os.path.join(self.L, sub, name + ".json"), "w", encoding="utf-8") as f:
            json.dump(obj, f)

    def _report(self):
        with open(os.path.join(self.out, "repeat_report.json"), encoding="utf-8") as f:
            return f.read()

    def test_open_report_never_names_a_test_persona(self):
        collect(self.private, self.out, ["dev1"])       # test1's k1 is outside its liked list: a broken run
        text = self._report()
        self.assertNotIn("test1", text)
        self.assertIn("a persona outside this set", text)

    def test_a_run_with_no_answer_is_reported(self):
        os.remove(os.path.join(self.L, "out", "sonnet_00.json"))
        collect(self.private, self.out, ["dev1"])
        report = json.loads(self._report())
        self.assertEqual(report["runs"]["sonnet_00"]["error"], "no answer")
        self.assertTrue(report["personas"]["dev1"]["missing_judge"])
        self.assertIsNone(report["agreement"]["mean_staples_jaccard"])

    def test_dropped_parts_are_emptied_but_tolerance_stays(self):
        """Amendment 6: staples and routines failed the dev floor, so no set keeps them,
        even one where the judges agree; who is memoryless does not change."""
        tol = dict.fromkeys(TOLERANCE_DAYS, "probably")
        for judge in JUDGES:                            # valid answers this time
            name = f"{judge}_00"
            self._put("out", name, {"run": name, "personas": {"dev1": {"staples": ["k1"], "routines": [], "tolerance": tol},
                                                              "test1": {"staples": ["k2"], "routines": [], "tolerance": tol}}})
        collect(self.private, self.out, ["dev1"])
        with open(os.path.join(self.out, "repeat.json"), encoding="utf-8") as f:
            prof = json.load(f)["personas"]["dev1"]
        report = json.loads(self._report())
        self.assertEqual(report["agreement"]["mean_staples_jaccard"], 1.0)   # agreed, still dropped
        self.assertEqual((prof["staples"], prof["routines"], prof["habit"]), ([], [], False))
        self.assertEqual(report["agreement"]["parts_dropped"], ["staples", "routines"])
        self.assertFalse(report["personas"]["dev1"]["low_agreement"])
        self.assertLess(prof["tolerance"]["7"], 1)
        self.assertEqual(report["agreement"]["boredom_curve"], 1)


class AuditRule(unittest.TestCase):
    def test_rule_based_staples_caught(self):
        code = "import re\nout['staples'] = [i['key'] for i in p['liked'] if re.search('pizza', i['name'])]"
        self.assertTrue(REPEAT_WRITES.search(code) and (REPEAT_FIELDS.search(code) or RULE_TOOLS.search(code)))
        self.assertTrue(REPEAT_FIELDS.search("x = p['story']"))

    def _log(self, calls):
        """A fake judge transcript holding these (tool, input) calls."""
        fd, path = tempfile.mkstemp(suffix=".jsonl")
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            for name, inp in calls:
                f.write(json.dumps({"message": {"content": [{"type": "tool_use", "name": name, "input": inp}]}}) + "\n")
        self.addCleanup(os.remove, path)
        return path

    def test_repeat_judge_may_only_read(self):
        folder = os.path.join(tempfile.gettempdir(), "judge_x")
        ok = self._log([("Read", {"file_path": os.path.join(folder, "run.json")}),
                        ("SubagentHandback", {"message": "done"})])
        self.assertTrue(audit(ok, folder, only_tools=REPEAT_TOOLS)["pass"])
        bad = self._log([("Read", {"file_path": os.path.join(folder, "run.json")}),
                         ("Bash", {"command": "python check.py"})])
        self.assertFalse(audit(bad, folder, only_tools=REPEAT_TOOLS)["pass"])

    def test_answer_comes_from_the_last_json_block_of_the_report(self):
        msg = 'p01: 1 staple\n```json\n{"run": "old"}\n```\nthen\n```json\n{"run": "opus_00", "personas": {}}\n```'
        self.assertEqual(handback_json(self._log([("SubagentHandback", {"message": msg})])),
                         {"run": "opus_00", "personas": {}})
        self.assertIsNone(handback_json(self._log([("SubagentHandback", {"message": "Could not decide"})])))
        gave_up = 'p01: unsure. Could not decide\n```json\n{"run": "opus_00", "personas": {}}\n```'
        self.assertIsNone(handback_json(self._log([("SubagentHandback", {"message": gave_up})])))


class RunFile(unittest.TestCase):
    def test_run_text_is_json_with_one_dish_a_line(self):
        ps = [{"id": "p01", "story": "s", "liked": [{"key": "k1001", "name": "a"}, {"key": "k1002", "name": "b"}]},
              {"id": "p02", "story": "t", "liked": []}]
        text = run_text("opus_00", ps)
        self.assertEqual(json.loads(text), {"run": "opus_00", "personas": ps})
        self.assertIn('\n{"key": "k1002", "name": "b"}\n', text)


class Keys(unittest.TestCase):
    def test_keys_scale_with_the_catalogue(self):
        """A 2,500-dish catalogue (scaling tier) times a full batch still gets distinct, same-width keys."""
        for need in (10, 900, 901, 999, 9001, 2500 * PERSONAS_PER_RUN):
            keys = opaque_keys(random.Random(0), need)
            self.assertEqual(len(set(keys)), need)
            widths = {len(str(k)) for k in keys}
            self.assertEqual(len(widths), 1)
            space = 9 * 10 ** (widths.pop() - 1)          # w-digit numbers
            self.assertLessEqual(need * KEY_SPARSITY, space)
        self.assertEqual(len(str(opaque_keys(random.Random(0), 900)[0])), 4)


if __name__ == "__main__":
    unittest.main()
