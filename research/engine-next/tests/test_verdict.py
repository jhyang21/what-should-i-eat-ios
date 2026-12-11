"""The single coded verdict (bench/verdict.py): reading (a), item 4's cells,
the learning upgrade (amendment 10) and the cases that give no verdict."""
import copy
import json
import os
import sys
import tempfile
import unittest
from unittest import mock

import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)

from bench import verdict  # noqa: E402
import run  # noqa: E402

FAMILIES = ("a", "b")
MARGIN = -0.02


def arm(diff, fam=(0.6, 0.6)):
    return {"vs_baseline": {"diff": diff, "lo": diff - 0.01, "hi": diff + 0.01},
            "world_wins": 20 if diff > 0 else 0, "worlds_above_margin": 20 if diff > MARGIN else 0,
            "world_diffs": [diff] * 20, "by_family": dict(zip(FAMILIES, fam))}


def cell(better=True, diff=0.1, noninferior=None, fam=None):
    ni = better if noninferior is None else noninferior
    return {"sanity": {"valid": True},
            "arms": {"p": arm(diff, fam or (0.5 + diff,) * 2), "baseline": arm(0.0, (0.5, 0.5))},
            "verdict": {"p": {"better": better, "primary_p_holm": 0.001 if better else 0.3,
                              "noninferior": ni, "noninferior_p_holm": 0.001 if ni else 0.3,
                              "guardrails": {"G1": {"pass_": True}}, "gates": {"steps": True}}}}


def oneshot(**over):
    out = {tm: {"tier": "full", "runs": {nz: cell() for nz in verdict.NOISES}} for tm in verdict.TIME_MODELS}
    for k, v in over.items():
        tm, nz = k.split("__")
        out[tm]["runs"][nz] = v
    return out


def lives(learns=True, label=None):
    rows = [{"pooled": 0.5, verdict.NO_TASTE: 0.49}] * 5
    base = [{"pooled": 0.5, verdict.NO_TASTE: 0.5}] * 5
    return {"tier": "full", "runs": {verdict.LIFE_RUN: {"arms": {"p": {"guided": rows}, "baseline": {"guided": base}},
                                                       "prototypes": {"p": {
        "learns_better": learns, "H1_pass": True, "H2_pass": True, "late_gate": True,
        "learn_pass": learns, "guard1_pass": True,
        "guard2": {"label": label, "boredom_personas": 3}}}}}}


class FirstSession(unittest.TestCase):
    def test_better_when_the_primary_cell_wins_and_every_cell_is_positive(self):
        fs = verdict.first_session(oneshot(), "p")
        self.assertEqual(fs["verdict"], "better")
        self.assertEqual(len(fs["cells"]), len(verdict.TIME_MODELS) * len(verdict.NOISES))

    def test_one_family_below_zero_in_one_cell_is_depends_not_a_win(self):
        c = cell()
        c["arms"]["p"]["by_family"]["b"] = 0.4
        fs = verdict.first_session(oneshot(slow__flip_low=c), "p")
        self.assertTrue(fs["verdict"].startswith("depends on slow/flip_low b"), fs["verdict"])

    def test_a_zero_pooled_difference_off_the_primary_cell_is_depends(self):
        fs = verdict.first_session(oneshot(fast__flip=cell(diff=0.0)), "p")
        self.assertIn("fast/flip pooled", fs["verdict"])

    def test_primary_cell_failure_is_not_better_with_reasons(self):
        fs = verdict.first_session(oneshot(middle__flip=cell(better=False)), "p")
        self.assertEqual(fs["verdict"], "not better")
        self.assertIn("Holm p", fs["reasons"][0])

    def test_missing_run_wrong_tier_failed_card_or_disqualified_arm_gives_no_verdict(self):
        cases = []
        o = oneshot(); del o["slow"]; cases.append(o)
        o = oneshot(); o["fast"]["tier"] = "fast"; cases.append(o)
        o = oneshot(); del o["fast"]["runs"]["flip_low"]; cases.append(o)
        c = cell(); c["sanity"]["valid"] = False; cases.append(oneshot(middle__flip=c))
        c = cell(); c["arms"]["p"] = {"disqualified": "crashed"}; cases.append(oneshot(fast__flip=c))
        for o in cases:
            fs = verdict.first_session(o, "p")
            self.assertEqual(fs["verdict"], "no verdict")
            self.assertTrue(fs["reasons"])


class Learning(unittest.TestCase):
    def test_claim_label_and_missing_runs(self):
        self.assertIs(verdict.learning(lives(), "p")["claim"], True)
        lv = verdict.learning(lives(False), "p")
        self.assertIs(lv["claim"], False)
        self.assertIn("late gain against the baseline", lv["reasons"])
        self.assertIsNone(verdict.learning(None, "p")["claim"])
        self.assertIsNone(verdict.learning(dict(lives(), tier="fast"), "p")["claim"])
        d = lives(); d["runs"][verdict.LIFE_RUN]["disqualified"] = {"p": "timed out"}
        self.assertIs(verdict.learning(d, "p")["claim"], False)

    def test_guard_2_is_a_label_and_never_blocks_the_claim(self):
        lv = verdict.learning(lives(label="tires under boredom"), "p")
        self.assertIs(lv["claim"], True)
        self.assertEqual(lv["label"], "tires under boredom")


class LearningUpgrade(unittest.TestCase):
    """Amendment 10: a tie on the first session plus the learning claim is a
    learning upgrade, never the better next engine."""
    def tie(self, diff=-0.001, **kw):
        return oneshot(**{f"{tm}__{nz}": cell(better=False, diff=diff, noninferior=True, **kw)
                          for tm in verdict.TIME_MODELS for nz in verdict.NOISES})

    def test_a_tie_that_learns_is_an_upgrade_not_the_better_engine(self):
        r = verdict.verdict(self.tie(), lives(), ["p"], MARGIN)["p"]
        self.assertEqual((r["first_session"]["verdict"], r["first_session_noninferior"]["verdict"]),
                         ("not better", "non-inferior"))
        self.assertEqual((r["better_next_engine"], r["learning_upgrade"], r["outcome"]),
                         (False, True, "learning upgrade"))

    def test_a_cell_below_the_margin_is_depends_and_no_upgrade(self):
        o = self.tie()
        o["slow"]["runs"]["flip"] = cell(better=False, diff=-0.001, noninferior=True, fam=(0.47, 0.5))
        r = verdict.verdict(o, lives(), ["p"], MARGIN)["p"]
        self.assertTrue(r["first_session_noninferior"]["verdict"].startswith("depends on slow/flip a"))
        self.assertEqual(r["outcome"], "neither")

    def test_no_upgrade_without_the_learning_claim_and_the_better_engine_wins_outright(self):
        self.assertEqual(verdict.verdict(self.tie(), lives(False), ["p"], MARGIN)["p"]["outcome"], "neither")
        self.assertEqual(verdict.verdict(oneshot(), lives(), ["p"], MARGIN)["p"]["outcome"], "better next engine")

    def test_the_no_taste_row_prints_on_the_board(self):
        v = verdict.verdict(self.tie(), lives(), ["p"], MARGIN)
        self.assertAlmostEqual(v["p"]["learning"]["no_taste"][0], -0.01)
        self.assertIn("No-taste lives (unsteady), point difference by session bucket: -1.0", verdict.board(v, MARGIN))


class RunFlags(unittest.TestCase):
    """run.verdicts: the non-inferiority tests are their own Holm family, so
    the preregistered superiority p-values do not move (amendment 10)."""
    def flags(self, p_ni):
        names = ["p", "q"]
        arms = {n: {"vs_baseline": {"diff": d, "p_one_sided": p, "p_noninferior": q},
                    "world_diffs": [d] * run.VERDICT_WORLDS, "world_wins": run.VERDICT_WORLDS if d > 0 else 0,
                    "worlds_above_margin": run.VERDICT_WORLDS, "step_ratio": 1.0, "max_state_bytes": 0}
                for n, d, p, q in zip(names, (0.03, -0.001), (0.001, 0.6), p_ni)}
        results = {n: {} for n in names + ["baseline"]}
        with mock.patch.object(run, "GUARDRAILS", {}), \
                mock.patch.object(run, "g5", return_value=(0.0, np.zeros(100))):     # G5 passes
            return run.verdicts(results, arms, names, {}, "full", {"valid": True, "shown": True})

    def test_superiority_p_values_do_not_depend_on_the_noninferiority_tests(self):
        a, b = self.flags((0.001, 0.001)), self.flags((0.9, 0.9))
        self.assertEqual([a[n]["primary_p_holm"] for n in "pq"], [b[n]["primary_p_holm"] for n in "pq"])
        self.assertEqual((a["p"]["better"], a["q"]["better"]), (True, False))
        self.assertEqual((a["q"]["noninferior"], b["q"]["noninferior"]), (True, False))

    def test_the_margin_is_g3s(self):
        self.assertEqual(run.NI_MARGIN, run.GUARDRAILS["G3_instant"][1])
        self.assertEqual(run.NI_MARGIN, -0.02)


class ReadingA(unittest.TestCase):
    """The overall claim needs both parts; each part is reported alone."""
    def test_both_parts_are_needed(self):
        for o, lv, want in [(oneshot(), lives(), True),
                            (oneshot(), lives(False), False),
                            (oneshot(), None, False),
                            (oneshot(middle__flip=cell(better=False)), lives(), False),
                            (oneshot(fast__flip=cell(diff=-0.01)), lives(), False)]:
            r = verdict.verdict(o, lv, ["p"], MARGIN)["p"]
            self.assertIs(r["better_next_engine"], want)

    def test_write_reads_the_run_final_layout_and_writes_both_files(self):
        with tempfile.TemporaryDirectory() as d:
            for tm, s in oneshot().items():
                os.makedirs(os.path.join(d, tm))
                with open(os.path.join(d, tm, "summary.json"), "w", encoding="utf-8") as f:
                    json.dump(s, f)
            os.makedirs(os.path.join(d, "lives"))
            with open(os.path.join(d, "lives", "lives_summary.json"), "w", encoding="utf-8") as f:
                json.dump(lives(), f)
            v = verdict.write(d, ["p"], MARGIN)
            self.assertTrue(v["p"]["better_next_engine"])
            with open(os.path.join(d, "verdict.json"), encoding="utf-8") as f:
                self.assertIn("middle/flip", json.load(f)["p"]["first_session"]["cells"])
            with open(os.path.join(d, "verdict.md"), encoding="utf-8") as f:
                self.assertIn("Better next engine: **yes**", f.read())

    def test_inputs_are_not_changed(self):
        o, lv = oneshot(), lives()
        before = copy.deepcopy((o, lv))
        verdict.verdict(o, lv, ["p"], MARGIN)
        self.assertEqual((o, lv), before)


if __name__ == "__main__":
    unittest.main()
