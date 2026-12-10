"""Tests for the bayes prototype: python -I -B -m unittest discover -s tests (from research/engine-next/bayes)."""
import math
import os
import random
import sys
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
BAYES = os.path.dirname(HERE)
sys.path[:0] = [BAYES, os.path.dirname(BAYES)]

from bench.answerable import check_answer, check_question  # noqa: E402
from bench.catalogue import load_catalogue  # noqa: E402
from bench.diet import allowed_ids  # noqa: E402
from bench.interface import Answer, Ask, Context, NoDishes, Recommendation, Refinement  # noqa: E402

from bayes.engine_next import NextConfig, NextEngine  # noqa: E402
from bayes.harness_engine import FORMAT_LABELS, RECOMMENDED, BayesEngine  # noqa: E402


def context(cat, presets=(), mode="guided", seed=1, minute=12 * 60, allowed=None):
    return Context(now=1_800_000_000.0, local_minutes=minute, weekday=2, month=12, hemisphere="north",
                   season="winter", presets=presets,
                   allowed=allowed if allowed is not None else allowed_ids(cat, presets),
                   history=(), seed=seed, mode=mode)


def drive(engine, ctx, pick=0, limit=12):
    """Answer every question with option `pick` (or the last option if fewer)."""
    s = engine.start(ctx)
    step = s.step()
    asked = []
    while isinstance(step, Ask) and len(asked) < limit:
        q = step.question
        asked.append(q)
        o = q.options[min(pick, len(q.options) - 1)]
        step = s.answer(Answer(q.id, (o.id,)))
    return s, step, asked


class Toy:
    """A 4-dish core with a hand-written kernel, for exact checks."""

    def __init__(self, nbr, slate="coverage", groups=None):
        self.e = NextEngine.__new__(NextEngine)
        self.e.cfg = NextConfig(slate=slate, top_m=10)
        self.e.nbr = nbr
        self.e.groups = groups


class CoreTests(unittest.TestCase):
    def test_greedy_value_is_facility_location(self):
        # dish 0 covers targets 0,1; dish 1 covers 1; dish 2 covers 2,3
        t = Toy([[(0, 1.0), (1, 1.0)], [(1, 1.0)], [(2, 1.0), (3, 1.0)], [(3, 1.0)]])
        v, slate = t.e.value([0.4, 0.3, 0.2, 0.1], [0, 1, 2, 3], k=2)
        self.assertEqual(slate, [0, 2])
        self.assertAlmostEqual(v, 1.0)

    def test_noisy_or_rewards_hedging(self):
        # two dishes each 50% likely to suit target 0; noisy-or counts the second
        t = Toy([[(0, 0.5)], [(0, 0.5)]], slate="noisy_or")
        v, _ = t.e.value([1.0, 0.0], [0, 1], k=2)
        self.assertAlmostEqual(v, 0.75)
        t = Toy([[(0, 0.5)], [(0, 0.5)]], slate="coverage")
        v, _ = t.e.value([1.0, 0.0], [0, 1], k=2)
        self.assertAlmostEqual(v, 0.5)

    def test_distinct_groups_spread_the_slate(self):
        # dishes 0 and 1 share a group; with the constraint the second pick moves to dish 2
        nbr = [[(0, 1.0)], [(1, 1.0)], [(2, 1.0)]]
        _, s = Toy(nbr).e.value([0.5, 0.4, 0.1], [0, 1, 2], k=2)
        self.assertEqual(s, [0, 1])
        _, s = Toy(nbr, groups=["a", "a", "b"]).e.value([0.5, 0.4, 0.1], [0, 1, 2], k=2)
        self.assertEqual(s, [0, 2])
        # once every group is used, repeats are allowed
        _, s = Toy(nbr, groups=["a", "a", "b"]).e.value([0.5, 0.4, 0.1], [0, 1, 2], k=3)
        self.assertEqual(s, [0, 2, 1])

    def test_value_is_positively_homogeneous(self):
        t = Toy([[(0, 1.0), (1, 0.6)], [(1, 1.0)], [(2, 0.8), (3, 1.0)], [(3, 1.0)]])
        w = [0.4, 0.3, 0.2, 0.1]
        v1, s1 = t.e.value(w, [0, 1, 2, 3], k=2)
        v2, s2 = t.e.value([3 * x for x in w], [0, 1, 2, 3], k=2)
        self.assertAlmostEqual(3 * v1, v2)
        self.assertEqual(s1, s2)


class HarnessEngineTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cat = load_catalogue()
        cls.ids = {d["id"] for d in cls.cat.dishes}
        cls.ingredients = set(cls.cat.ingredients)
        cls.engine = BayesEngine(cls.cat, RECOMMENDED)

    def check_session(self, ctx, pick):
        s, step, asked = drive(self.engine, ctx, pick)
        for q in asked:
            check_question(q, self.ids, self.ingredients)
        self.assertIsInstance(step, Recommendation)
        shown = [step.primary] + list(step.alternatives)
        self.assertEqual(len(shown), min(4, len(ctx.allowed)))
        self.assertEqual(len({p.dish_id for p in shown}), len(shown))
        for p in shown:
            self.assertIn(p.dish_id, ctx.allowed)
            self.assertTrue(p.reason)
        return s, step, asked

    def test_sessions_meet_the_interface(self):
        for presets in ((), ("vegan",), ("gluten_free", "dairy_free"), ("vegan", "nut_free")):
            for pick in (0, 1, 3):
                self.check_session(context(self.cat, presets, seed=pick + 7), pick)

    def test_questions_stay_within_the_cap(self):
        _, _, asked = drive(self.engine, context(self.cat), 0)
        self.assertLessEqual(len(asked), RECOMMENDED.cap)

    def test_deterministic_for_a_seed(self):
        a = drive(self.engine, context(self.cat, seed=5), 1)
        b = drive(self.engine, context(self.cat, seed=5), 1)
        self.assertEqual([q.id for q in a[2]], [q.id for q in b[2]])
        self.assertEqual(a[1], b[1])

    def test_instant_mode_recommends_first(self):
        s = self.engine.start(context(self.cat, mode="instant"))
        self.assertIsInstance(s.step(), Recommendation)

    def test_empty_allowed_set(self):
        s = self.engine.start(context(self.cat, allowed=frozenset()))
        self.assertIsInstance(s.step(), NoDishes)

    def test_tiny_allowed_set(self):
        few = frozenset(sorted(self.ids)[:2])
        self.check_session(context(self.cat, allowed=few), 0)

    def test_answers_are_valid(self):
        s = self.engine.start(context(self.cat))
        step = s.step()
        q = step.question
        check_answer(q, Answer(q.id, (q.options[0].id,)))

    def test_refinements_stay_in_allowed(self):
        ctx = context(self.cat, ("vegetarian",))
        s, step, _ = drive(self.engine, ctx, 0)
        for kind in ("not_this", "more_like", "lighter", "cheaper", "less_spicy", "warmer"):
            r = s.refine(Refinement(kind))
            if isinstance(r, Recommendation):
                for p in [r.primary] + list(r.alternatives):
                    self.assertIn(p.dish_id, ctx.allowed)

    def test_every_format_has_a_label(self):
        self.assertEqual(sorted(FORMAT_LABELS), sorted(self.cat.enums["formats"]))

    def test_step_time_python(self):
        """Python is far slower than Swift; this only guards against blow-ups."""
        s = self.engine.start(context(self.cat))
        t0 = time.perf_counter()
        step = s.step()
        if isinstance(step, Ask):
            s.answer(Answer(step.question.id, (step.question.options[0].id,)))
        self.assertLess(time.perf_counter() - t0, 2.0)


if __name__ == "__main__":
    unittest.main()
