"""Tests for the embedding prototype. Run from research/engine-next/embed:

    python -I -B -m unittest discover -s tests
"""
import math
import os
import sys
import time
import unittest

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.dirname(HERE))

from bench.answerable import check_question  # noqa: E402
from bench.catalogue import load_catalogue  # noqa: E402
from bench.diet import allowed_ids  # noqa: E402
from bench.interface import (MAX_USER_STATE_BYTES, Answer, Ask, Context, HistoryEvent, NoDishes,  # noqa: E402
                             NoImprovement, Recommendation, Refinement)

import elicit  # noqa: E402
import engine  # noqa: E402
import reason  # noqa: E402
import views  # noqa: E402


def ctx(cat, presets=(), mode="guided", seed=1, history=(), state=None, minutes=12 * 60):
    return Context(now=1_800_000_000.0, local_minutes=minutes, weekday=2, month=12, hemisphere="north",
                   season="winter", presets=presets, allowed=allowed_ids(cat, presets), history=history,
                   seed=seed, mode=mode, user_state=state)


def drive(session, pick="c0"):
    steps = []
    step = session.step()
    while isinstance(step, Ask):
        steps.append((step.question.id, tuple(o.id for o in step.question.options),
                      tuple(o.label for o in step.question.options)))
        ids = [o.id for o in step.question.options]
        step = session.answer(Answer(step.question.id, (pick if pick in ids else ids[0],)))
    return steps, step


class MathTests(unittest.TestCase):
    def test_card_likelihood_sums_to_one(self):
        c = elicit.Config()
        row = [0.1, 0.5, 0.97, 0.99, 0.3]
        for cards in ([0, 1], [2, 3, 4], [0, 1, 2, 3]):
            total = sum(elicit.card_lik_row(cards, o, row, c) for o in range(len(cards) + 1))
            self.assertAlmostEqual(total, 1.0, places=9)

    def test_bank_probs_sum_to_one(self):
        c = elicit.Config()
        q = elicit.BankQuestion("q", "pair", "?", [("a", "A", "a", {}), ("b", "B", "b", {}),
                                                   ("either", "E", "either", None)],
                                {"a": [1.0, 0.2], "b": [0.0, 0.2]})
        for t in (0, 1):
            self.assertAlmostEqual(sum(elicit.bank_probs(q, t, c).values()), 1.0, places=9)

    def test_eig_is_one_bit_for_a_clean_split(self):
        # Two equally likely targets; each card is the other's opposite.
        c = elicit.Config(eps=0.0, beta=400.0, theta_none=0.0)
        R = [[1.0, 0.0], [0.0, 1.0]]
        post = elicit.Posterior([0, 1], 1, [0.0, 0.0], [0.0])
        ctx_ = elicit._Ctx(post, post.support(10), elicit.Model([R]), c)
        self.assertAlmostEqual(elicit.eig_cards([0, 1], ctx_, c), 1.0, places=6)

    def test_rank_rows(self):
        R = views.rank_rows([[1.0, 0.2, 0.2, 0.9], [0.1, 1.0, 0.5, 0.5], [0, 0, 1, 0], [0.9, 0.1, 0.3, 1.0]])
        self.assertEqual(R[0][0], 1.0)
        self.assertEqual(R[0][1], R[0][2])        # ties share a rank
        self.assertGreater(R[0][3], R[0][1])

    def test_slate_covers_two_modes(self):
        # Half the mass wants dish 0's region, half dish 3's: the slate must hold both.
        c = elicit.Config(slate=2, wildcard=False, acc_theta=0.5, acc_beta=40)
        R = [[1, .9, .1, .1], [.9, 1, .1, .1], [.1, .1, 1, .9], [.1, .1, .9, 1]]
        post = elicit.Posterior([0, 3], 1, [0.0, 0.0], [0.0])
        slate, _, cov = elicit.build_slate(post, elicit.Model([R]), c, ["x", "x", "y", "y"])
        self.assertEqual(sorted(slate), [0, 3])
        self.assertGreater(cov, 0.99)


class EngineTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cat = load_catalogue()
        cls.eng = engine.make_engine(cls.cat)
        cls.bank_eng = engine.make_engine(cls.cat, elicit.Config(use_bank=True))

    def test_deterministic(self):
        a = drive(self.eng.start(ctx(self.cat, seed=5)))
        b = drive(self.eng.start(ctx(self.cat, seed=5)))
        self.assertEqual(a[0], b[0])
        self.assertEqual(a[1], b[1])

    def test_slate_policy_shows_new_cards_and_is_deterministic(self):
        e = engine.make_engine(self.cat, elicit.Config(policy="slate", sparse_top=0.15))
        runs = []
        for _ in range(2):
            s = e.start(ctx(self.cat, seed=8))
            step, seen, trace = s.step(), set(), []
            while isinstance(step, Ask):
                ids = [o.match["dishes"][0] for o in step.question.options if o.match]
                self.assertFalse(seen & set(ids), "a card was shown twice in one session")
                seen.update(ids)
                trace.append(tuple(ids))
                step = s.answer(Answer(step.question.id, ("c0",)))
            self.assertIsInstance(step, Recommendation)
            runs.append((trace, step.primary.dish_id))
        self.assertEqual(runs[0], runs[1])

    def test_questions_are_answerable(self):
        for e in (self.eng, self.bank_eng):
            for pick in ("c0", "none", "c1", "a", "yes"):
                s = e.start(ctx(self.cat, seed=3))
                step = s.step()
                while isinstance(step, Ask):
                    check_question(step.question, set(self.cat.by_id), set(self.cat.ingredients))
                    ids = [o.id for o in step.question.options]
                    step = s.answer(Answer(step.question.id, (pick if pick in ids else ids[-1],)))
                self.assertIsInstance(step, Recommendation)

    def test_diet_filter_is_respected_and_slate_is_four(self):
        for presets in ((), ("vegan",), ("vegan", "gluten_free"), ("gluten_free", "dairy_free")):
            allowed = allowed_ids(self.cat, presets)
            _, rec = drive(self.eng.start(ctx(self.cat, presets)))
            ids = [rec.primary.dish_id] + [a.dish_id for a in rec.alternatives]
            self.assertTrue(set(ids) <= allowed, presets)
            self.assertEqual(len(ids), min(4, len(allowed)))
            self.assertEqual(len(set(ids)), len(ids))
            for p in [rec.primary, *rec.alternatives]:
                self.assertTrue(p.reason)

    def test_no_dishes(self):
        c = ctx(self.cat)
        c = Context(**{**c.__dict__, "allowed": frozenset()})
        self.assertIsInstance(self.eng.start(c).step(), NoDishes)

    def test_instant_mode_recommends_first(self):
        self.assertIsInstance(self.eng.start(ctx(self.cat, mode="instant")).step(), Recommendation)

    def test_at_most_five_questions(self):
        steps, _ = drive(self.eng.start(ctx(self.cat, seed=9)), pick="none")
        self.assertLessEqual(len(steps), 5)

    def test_refinements(self):
        s = self.eng.start(ctx(self.cat))
        _, rec = drive(s)
        first = rec.primary.dish_id
        r = s.refine(Refinement("not_this"))
        self.assertNotIn(first, [r.primary.dish_id] + [a.dish_id for a in r.alternatives])
        ref = self.cat.by_id[r.primary.dish_id]["attr"]["rich"]
        r2 = s.refine(Refinement("lighter"))
        if isinstance(r2, Recommendation):
            for p in [r2.primary, *r2.alternatives]:
                self.assertLess(self.cat.by_id[p.dish_id]["attr"]["rich"], ref)
        else:
            self.assertIsInstance(r2, NoImprovement)

    def test_user_state_round_trip(self):
        s = self.eng.start(ctx(self.cat))
        drive(s)
        blob = s.close()
        self.assertLessEqual(len(blob), MAX_USER_STATE_BYTES)
        s2 = self.eng.start(ctx(self.cat, state=blob))
        self.assertAlmostEqual(sum(s2.view_prior), 1.0, places=6)

    def test_history_moves_the_prior(self):
        hist = tuple(HistoryEvent("pho-bo", "accepted", 1_800_000_000.0 - 86400 * k, "lunch") for k in (3, 10))
        s0 = self.eng.start(ctx(self.cat))
        s1 = self.eng.start(ctx(self.cat, history=hist))
        m0, m1 = s0.post.dish_mass(), s1.post.dish_mass()
        k = self.eng.cat.index["pho-ga"]
        self.assertGreater(m1[k], m0[k])
        # The dish itself was eaten three days ago: the repeat penalty holds it back.
        j = self.eng.cat.index["pho-bo"]
        self.assertLess(m1[j] / m1[k], m0[j] / m0[k])

    def test_step_time(self):
        s = self.eng.start(ctx(self.cat, seed=2))
        step = s.step()
        t = time.perf_counter()
        step = s.answer(Answer(step.question.id, ("c0",)))
        ms = (time.perf_counter() - t) * 1000
        print(f"\n  python step time: {ms:.0f} ms (all 419 dishes, six views)")
        self.assertLess(ms, 3000)


class ReasonTests(unittest.TestCase):
    def test_reason_claims_only_shared_facts(self):
        cat = engine.make_engine(load_catalogue()).cat
        d = next(x for x in cat.dishes if x["id"] == "pho-ga")
        p = next(x for x in cat.dishes if x["id"] == "pad-thai")
        text = reason.reason(d, "cuisine", [p], cat, {}, {}, "lunch")
        self.assertNotIn("Thai,", text)          # pho-ga is not Thai
        self.assertIn("pad thai", text.lower())


if __name__ == "__main__":
    unittest.main()
