"""User order changes no trace: the premise of the order gate in run.py."""
import dataclasses
import os
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)

import run  # noqa: E402
from bench.catalogue import load_catalogue  # noqa: E402
from bench.truth import load_truth  # noqa: E402
from bench.users import FAMILIES, draw_world  # noqa: E402
from engines.baseline import make_engine  # noqa: E402

USERS = 4                       # per family; enough to show order, quick to run


class Leaky:
    """Baseline, but each session's seed moves with how many sessions came
    before it: state that crosses users, which the order gate must catch."""

    def __init__(self, cat):
        self.inner, self.n = make_engine(cat), 0

    def start(self, ctx):
        self.n += 1
        return self.inner.start(dataclasses.replace(ctx, seed=ctx.seed + self.n))


class Order(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cat = load_catalogue()
        cls.bench = run.Bench(cls.cat, load_truth(), "flip", "middle", "test-seed")
        cls.w = draw_world("test-seed", 0)

    def traces(self, eng, order):
        out = {}
        for fam, k in order:
            try:
                out[(fam, k)] = self.bench.one_shot(eng, fam, self.w, k)[1]
            except run.agents.NotApplicable:
                pass
        return out

    def test_shuffled_users_give_the_same_traces(self):
        order = [(f, k) for f in FAMILIES for k in range(USERS)]
        eng = make_engine(self.cat)
        forward = self.traces(eng, order)
        self.assertTrue(forward)
        self.assertEqual(self.traces(eng, order[::-1]), forward)
        self.assertEqual(self.traces(make_engine(self.cat), order[1::2] + order[::2]), forward)

    def test_an_engine_that_carries_state_across_users_is_caught(self):
        order = [("craving", k) for k in range(USERS)]
        eng = Leaky(self.cat)
        self.assertNotEqual(self.traces(eng, order[::-1]), self.traces(eng, order))


if __name__ == "__main__":
    unittest.main()
