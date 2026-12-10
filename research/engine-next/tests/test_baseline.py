"""The baseline engine (engines/baseline): interface behaviour and a small
replay of committed Swift parity sessions.

    python -I -B tests/test_baseline.py      (from research/engine-next)
"""
import json
import os
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)
sys.path.insert(0, os.path.join(ROOT, "parity"))

from bench.answerable import check_question  # noqa: E402
from bench.catalogue import load_catalogue  # noqa: E402
from bench.diet import allowed_ids  # noqa: E402
from bench.interface import (MAX_USER_STATE_BYTES, Answer, Ask, Context, HistoryEvent, NoImprovement,  # noqa: E402
                             Recommendation, Refinement)
from engines.baseline import make_engine  # noqa: E402
from engines.baseline.engine import decode_state  # noqa: E402

import replay_sessions  # noqa: E402

SAMPLE = os.path.join(ROOT, "parity", "results", "sample_sessions.jsonl")
NOW = 1_800_000_000.0
DAY = 86400.0


def context(cat, presets=(), mode="guided", seed=1, history=(), user_state=None, allowed=None):
    return Context(now=NOW, local_minutes=12 * 60, weekday=2, month=12, hemisphere="north", season="winter",
                   presets=presets, allowed=allowed if allowed is not None else allowed_ids(cat, presets),
                   history=tuple(history), seed=seed, mode=mode, user_state=user_state)


def run(engine, ctx, pick_last=False):
    """Answer every question with its first (or last) option; return the trace."""
    s = engine.start(ctx)
    step = s.step()
    trace = []
    while isinstance(step, Ask):
        q = step.question
        trace.append((q.id, tuple(o.id for o in q.options)))
        o = q.options[-1 if pick_last else 0]
        step = s.answer(Answer(q.id, (o.id,)))
    trace.append(step)
    return s, trace


class BaselineTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cat = load_catalogue()
        cls.engine = make_engine(cls.cat)
        cls.ids = {d["id"] for d in cls.cat.dishes}

    def test_same_seed_same_trace(self):
        for seed in (1, 2, 2**63 + 5):
            a = run(self.engine, context(self.cat, seed=seed))[1]
            b = run(make_engine(self.cat), context(self.cat, seed=seed))[1]
            self.assertEqual(a, b)

    def test_questions_pass_the_harness_rules(self):
        for seed in range(1, 6):
            s = self.engine.start(context(self.cat, seed=seed))
            step = s.step()
            while isinstance(step, Ask):
                check_question(step.question, self.ids)
                step = s.answer(Answer(step.question.id, (step.question.options[0].id,)))
            self.assertIsInstance(step, Recommendation)

    def test_only_allowed_dishes(self):
        for presets in (("vegan",), ("kosher", "nut_free"), ("vegetarian", "gluten_free", "halal")):
            allowed = allowed_ids(self.cat, presets)
            for seed in range(1, 4):
                for mode in ("guided", "instant"):
                    s, trace = run(self.engine, context(self.cat, presets, mode=mode, seed=seed))
                    rec = trace[-1]
                    picks = [rec.primary] + list(rec.alternatives)
                    self.assertTrue(all(p.dish_id in allowed for p in picks), (presets, seed, mode))
                    for kind in ("not_this", "lighter", "more_like"):
                        step = s.refine(Refinement(kind))
                        if isinstance(step, Recommendation):
                            got = [step.primary] + list(step.alternatives)
                            self.assertTrue(all(p.dish_id in allowed for p in got))

    def test_instant_first_step_is_a_recommendation(self):
        for seed in range(1, 6):
            step = self.engine.start(context(self.cat, mode="instant", seed=seed)).step()
            self.assertIsInstance(step, Recommendation)
            self.assertEqual(len(step.alternatives), 3)
            self.assertTrue(step.primary.reason)

    def test_no_improvement(self):
        # Two dishes with the same price: "cheaper" cannot improve on either.
        by_price = {}
        for d in self.cat.dishes:
            by_price.setdefault(d["attr"]["price"], []).append(d["id"])
        pair = sorted(next(v for v in by_price.values() if len(v) >= 2))[:2]
        s = self.engine.start(context(self.cat, allowed=frozenset(pair)))
        step = s.recommend_now() if isinstance(s.step(), Ask) else s.step()
        self.assertIsInstance(step, Recommendation)
        out = s.refine(Refinement("cheaper"))
        self.assertIsInstance(out, NoImprovement)
        self.assertEqual(out.closest_dish_id, [i for i in pair if i != step.primary.dish_id][0])
        self.assertEqual(s.step(), step)          # a failed refinement leaves the session alone

    def test_state_round_trip(self):
        hist = [HistoryEvent("tacos-al-pastor", "accepted", NOW - 40 * DAY),
                HistoryEvent("tonkotsu-ramen", "confirmedEaten", NOW - 3 * DAY),
                HistoryEvent("tonkotsu-ramen", "confirmedEaten", NOW - 50 * DAY),
                HistoryEvent("not-a-dish", "accepted", NOW - 1 * DAY),
                HistoryEvent("pad-thai", "rejected", NOW - 400 * DAY)]
        self.assertTrue({"tacos-al-pastor", "tonkotsu-ramen", "pad-thai"} <= self.ids)
        s = self.engine.start(context(self.cat, history=hist))
        s.feedback(HistoryEvent("pad-thai", "saved", NOW))
        blob = s.close()
        self.assertIsInstance(blob, bytes)
        self.assertLessEqual(len(blob), MAX_USER_STATE_BYTES)
        kept = {(e.dish_id, e.type, e.timestamp) for e in decode_state(blob)}
        full = hist + [HistoryEvent("pad-thai", "saved", NOW)]
        want = {(e.dish_id, e.type, e.timestamp) for e in full
                if e.dish_id in self.ids and NOW - e.timestamp <= 365 * DAY}
        self.assertEqual(kept, want)
        # The state alone and the state plus the same log give one prior: no double counting.
        direct = self.engine.start(context(self.cat, history=full)).state.base.prior.log_prior
        alone = self.engine.start(context(self.cat, user_state=blob)).state.base.prior.log_prior
        both = self.engine.start(context(self.cat, history=full, user_state=blob)).state.base.prior.log_prior
        self.assertEqual(alone, both)
        self.assertEqual(alone, self.engine.start(context(
            self.cat, history=[e for e in full if (e.dish_id, e.type, e.timestamp) in want])).state.base.prior.log_prior)
        self.assertNotEqual(direct, self.engine.start(context(self.cat)).state.base.prior.log_prior)
        self.assertEqual(decode_state(b"not zlib"), [])

    def test_state_stays_small(self):
        dishes = sorted(self.ids)
        hist = [HistoryEvent(dishes[n % len(dishes)], "impression", NOW - (n % 300) * DAY - n) for n in range(5000)]
        blob = self.engine.start(context(self.cat, history=hist)).close()
        self.assertLessEqual(len(blob), MAX_USER_STATE_BYTES)
        self.assertEqual(len(decode_state(blob)), 1000)

    def test_policies(self):
        prior_only = make_engine(self.cat, max_questions=0)
        self.assertIsInstance(prior_only.start(context(self.cat)).step(), Recommendation)
        rnd = make_engine(self.cat, question_policy="random")
        a = run(rnd, context(self.cat, seed=7))[1]
        self.assertEqual(a, run(rnd, context(self.cat, seed=7))[1])
        self.assertNotEqual(a[:-1], run(self.engine, context(self.cat, seed=7))[1][:-1])
        for t in a[:-1]:
            check_question(rnd.question(t[0], t[1]), self.ids)
        with self.assertRaises(ValueError):
            make_engine(self.cat, question_policy="greedy")

    def test_reason_cites_a_phrase_once(self):
        # ae06368: two answers with the same phrase ("from the sea") cite it
        # once; the next answer takes the second slot.
        from engines.baseline.session import AnswerRecord, RecInput, reason_for
        s = self.engine.start(context(self.cat))
        base = s.state.base
        n = len(self.engine.core.ids)
        strong, weak = [0.9] * n, [0.6] * n

        def rec(phrase, row):
            return AnswerRecord(0, 0, "ax-" + phrase + str(id(row)), row, 0.3, [1.0] * n, phrase)
        answers = [rec("from the sea", strong), rec("From the sea", strong), rec("something light", weak)]
        inp = RecInput(None, base, answers, set(), "guided", lambda k: True, None, None)
        text = reason_for(0, inp)
        self.assertEqual(text.lower().count("from the sea"), 1, text)
        self.assertIn("something light", text)

    def test_replay_committed_parity_sessions(self):
        with open(SAMPLE, encoding="utf-8") as f:
            records = [json.loads(line) for line in f if line.strip()][1:]
        self.assertGreaterEqual(len(records), 6)
        for rec in records:
            self.assertIsNone(replay_sessions.replay(rec, self.engine), rec["n"])


if __name__ == "__main__":
    unittest.main()
