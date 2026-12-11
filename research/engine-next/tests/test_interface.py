"""Interface, loader, answerable rules and diet filter: tests for the harness itself."""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from bench.answerable import Unanswerable, check_question  # noqa: E402
from bench.catalogue import load_catalogue  # noqa: E402
from bench.diet import allowed_ids  # noqa: E402
from bench.interface import Answer, Ask, Context, Option, Question, Recommendation  # noqa: E402
from engines import stub  # noqa: E402


def bank_question(q):
    return Question(q["id"], q["kind"], q["prompt"],
                    tuple(Option(o["id"], o["label"], o["role"], o.get("match")) for o in q["options"]))


def context(cat, presets=(), mode="guided", seed=1):
    return Context(now=1_800_000_000.0, local_minutes=12 * 60, weekday=2, month=12, hemisphere="north",
                   season="winter", presets=presets, allowed=allowed_ids(cat, presets), history=(),
                   seed=seed, mode=mode)


class InterfaceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cat = load_catalogue()

    def test_loader_keeps_unknown_fields_and_fills_defaults(self):
        from bench.catalogue import normalize_dish
        d = normalize_dish({"id": "x", "sometimes": ["egg"], "futureField": 3})
        self.assertEqual(d["futureField"], 3)
        self.assertEqual(d["crossContact"], [])
        self.assertEqual(d["attr"]["price"], 1)

    def test_catalogue_size(self):
        self.assertEqual(len(self.cat.dishes), 419)
        self.assertEqual(len({c for d in self.cat.dishes for c in d["cuisines"]}), 24)

    def test_every_bank_question_is_answerable(self):
        for q in self.cat.questions:
            check_question(bank_question(q), set(self.cat.by_id), set(self.cat.ingredients))

    def test_question_answerable_after_the_engine_pipe(self):
        """A prototype runs in its own process; the pipe turns lists into tuples.
        The rules must judge a question the same on both sides (the stub's own
        opener was refused after the pipe before this test existed)."""
        from bench import wire
        q = wire.dec(wire.enc(stub.OPENER))
        check_question(q, set(self.cat.by_id), set(self.cat.ingredients))
        for bq in self.cat.questions:
            check_question(wire.dec(wire.enc(bank_question(bq))), set(self.cat.by_id), set(self.cat.ingredients))

    def test_short_slate_is_allowed_long_one_is_not(self):
        """Section 2 says up to three alternatives. The shipping engine shows
        fewer when the rest share the primary's family or are too similar;
        a check that refused that once disqualified a bench control arm."""
        from bench.interface import Pick
        from bench.protocol import Disqualified, _check_slate
        allowed = frozenset(d["id"] for d in self.cat.dishes)
        ids = sorted(allowed)[:5]
        p = [Pick(i, "r") for i in ids]
        self.assertEqual(_check_slate(Recommendation(p[0], (p[1],)), allowed, None, (), allowed), ids[:2])
        with self.assertRaises(Disqualified):
            _check_slate(Recommendation(p[0], tuple(p[1:5])), allowed, None, (), allowed)

    def test_bisection_question_is_refused(self):
        ids = [d["id"] for d in self.cat.dishes[:200]]
        q = Question("bisect", "ternary", "Is it one of these?",
                     (Option("yes", "Yes", "yes", {"dishes": ids}), Option("no", "No", "no")))
        with self.assertRaises(Unanswerable):
            check_question(q, set(self.cat.by_id))

    def test_deep_expression_is_refused(self):
        e = {"not": {"not": {"not": {"const": 1}}}}
        q = Question("deep", "ternary", "?", (Option("yes", "Yes", "yes", e), Option("no", "No", "no")))
        with self.assertRaises(Unanswerable):
            check_question(q)

    def test_vegan_filter_excludes_fish_sauce(self):
        allowed = allowed_ids(self.cat, ("vegan",))
        for i in allowed:
            self.assertNotIn("fish_sauce", self.cat.by_id[i]["ingredients"])
        self.assertLess(len(allowed), len(self.cat.dishes))

    def test_stub_guided_and_instant(self):
        eng = stub.make_engine(load_catalogue())
        s = eng.start(context(self.cat))
        step = s.step()
        self.assertIsInstance(step, Ask)
        step = s.answer(Answer(step.question.id, ("a",)))
        self.assertIsInstance(step, Recommendation)
        self.assertEqual(len(step.alternatives), 3)
        s2 = eng.start(context(self.cat, presets=("vegan",), mode="instant"))
        r = s2.step()
        self.assertIsInstance(r, Recommendation)
        self.assertIn(r.primary.dish_id, allowed_ids(self.cat, ("vegan",)))


if __name__ == "__main__":
    unittest.main()
