"""The personal engine through the bench interface (bench/interface.py v1)."""

from __future__ import annotations

import os
import sys
import unittest

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.dirname(HERE))

import engine_personal  # noqa: E402
from bench.answerable import check_question  # noqa: E402
from bench.catalogue import load_catalogue  # noqa: E402
from bench.diet import allowed_ids  # noqa: E402
from bench.interface import (Answer, Ask, Context, HistoryEvent, NoImprovement, Recommendation,  # noqa: E402
                             Refinement)

T0 = 1_800_000_000.0


def ctx(cat, history=(), mode="guided", seed=1, presets=(), now=T0, minute=19 * 60, weekday=3):
    return Context(now=now, local_minutes=minute, weekday=weekday, month=3, hemisphere="north",
                   season="spring", presets=presets, allowed=allowed_ids(cat, presets),
                   history=tuple(history), seed=seed, mode=mode)


def drive(engine, context, pick=0):
    s = engine.start(context)
    step = s.step()
    asked = []
    while isinstance(step, Ask):
        asked.append(step.question)
        step = s.answer(Answer(step.question.id, (step.question.options[pick].id,)))
    return s, step, asked


class AdapterTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cat = load_catalogue()
        cls.engine = engine_personal.make_engine(cls.cat)

    def test_guided_meets_interface(self):
        for presets in ((), ("vegan",)):
            c = ctx(self.cat, presets=presets)
            s, rec, asked = drive(self.engine, c)
            self.assertIsInstance(rec, Recommendation)
            self.assertEqual(len(rec.alternatives), 3)
            ids = [rec.primary.dish_id] + [p.dish_id for p in rec.alternatives]
            self.assertTrue(all(i in c.allowed for i in ids))
            self.assertEqual(len(set(ids)), 4)
            self.assertTrue(rec.primary.reason)
            self.assertTrue(1 <= len(asked) <= 6)
            for q in asked:
                check_question(q, set(self.cat.by_id), set(self.cat.ingredients))

    def test_instant_first_step_is_a_recommendation(self):
        s = self.engine.start(ctx(self.cat, mode="instant"))
        self.assertIsInstance(s.step(), Recommendation)

    def test_deterministic(self):
        a = drive(self.engine, ctx(self.cat, seed=9), pick=1)[1]
        b = drive(engine_personal.make_engine(self.cat), ctx(self.cat, seed=9), pick=1)[1]
        self.assertEqual(a, b)

    def test_history_changes_instant_pick(self):
        thai = [d["id"] for d in self.cat.dishes if "thai" in d["cuisines"]]
        other = [d["id"] for d in self.cat.dishes if "thai" not in d["cuisines"]]
        hist = []
        for k in range(15):
            t = T0 - (20 - k) * 86400
            d = thai[k % len(thai)]
            for x in [d] + other[3 * k:3 * k + 3]:
                hist.append(HistoryEvent(x, "impression", t, "dinner", "instant"))
            hist.append(HistoryEvent(d, "accepted", t + 30, "dinner", "instant"))
            hist.append(HistoryEvent(d, "confirmedEaten", t + 5400, "dinner", "instant"))
        n_thai = 0
        for seed in range(10):
            rec = self.engine.start(ctx(self.cat, history=hist, mode="instant", seed=seed)).step()
            n_thai += rec.primary.dish_id in thai
        self.assertGreaterEqual(n_thai, 5)

    def test_refinements(self):
        s, rec, _ = drive(self.engine, ctx(self.cat))
        r = s.refine(Refinement("not_this"))
        self.assertIsInstance(r, Recommendation)
        self.assertNotEqual(r.primary.dish_id, rec.primary.dish_id)
        r2 = s.refine(Refinement("lighter"))
        if isinstance(r2, Recommendation):
            self.assertLess(self.cat.by_id[r2.primary.dish_id]["attr"]["rich"],
                            self.cat.by_id[r.primary.dish_id]["attr"]["rich"])
        else:
            self.assertIsInstance(r2, NoImprovement)

    def test_recommend_now(self):
        s = self.engine.start(ctx(self.cat))
        step = s.step()
        self.assertIsInstance(step, Ask)
        self.assertIsInstance(s.recommend_now(), Recommendation)

    def test_close_returns_small_state(self):
        s, _, _ = drive(self.engine, ctx(self.cat))
        self.assertLessEqual(len(s.close()), 64 * 1024)


if __name__ == "__main__":
    unittest.main()
