"""User answer rules, exposure, time and the show-eight floors (PREREGISTRATION.md section 7).

Uses a small in-memory truth set, so it needs no judge output.
"""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from bench import agents  # noqa: E402
from bench.catalogue import ATTRS, load_catalogue  # noqa: E402
from bench.answerable import Unanswerable, check_question  # noqa: E402
from bench.costs import question_seconds, slate_seconds  # noqa: E402
from bench.engine_host import static_scan  # noqa: E402
from bench.diet import allowed_ids  # noqa: E402
from bench.interface import Context, Option, Pick, Question, Recommendation  # noqa: E402
from bench.protocol import Disqualified, run_session  # noqa: E402
from bench.truth import Truth  # noqa: E402
from bench.users import User, bank_as_interface, calibrate_answer_noise, middle_world  # noqa: E402


def quiet_world(**kw):
    w = middle_world()
    w.update(misclick=0.0, not_sure=0.0, perception_flip=0.0)
    w.update(kw)
    return w


class Fixture:
    def __init__(self, flip=0.0, neutral_share=0.0):
        self.cat = load_catalogue()
        self.ids = [d["id"] for d in self.cat.dishes]
        self.names = {d["id"]: d["name"] for d in self.cat.dishes}
        attrs = {d: {a: (1 if a == "price" else 2) for a in ATTRS} for d in self.ids}
        self.grades = {d: 0 for d in self.ids}
        self.grades[self.ids[0]] = 3
        self.grades[self.ids[1]] = 1
        row = [float(self.grades[d]) for d in self.ids]
        persona = {"id": "p1", "diet": [], "local_time": "12:00", "weekday": "Wed", "month": 6}
        q = bank_as_interface(self.cat)[0]
        self.bank_q = q
        self.table_pick = q.options[-1].id
        self.truth = Truth([persona], {"j": {"p1": row}}, {"j": {"p1": {q.id: self.table_pick}}},
                           {"r": attrs}, self.ids, "test",
                           {"flip": flip, "neutral_share": neutral_share, "flip_low": flip})
        self.persona = persona

    def user(self, uid="u1", world=None, noise=None):
        return User(uid, "craving", world or quiet_world(), self.cat, self.truth, persona=self.persona,
                    judge="j", rater="r", grades=dict(self.grades), noise=noise)


def pictures(dishes, none=True):
    opts = tuple(Option(f"d{i}", d, "choice", {"dishes": [d]}) for i, d in enumerate(dishes))
    if none:
        opts += (Option("none", "None of these", "none", None),)
    return Question("cards", "dish_pick", "Any of these?", opts)


class AnswerRules(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.f = Fixture()
        cls.allowed = frozenset(cls.f.ids)

    def test_dish_pick_takes_best_acceptable(self):
        ids = self.f.ids
        a = self.f.user().answer(pictures([ids[1], ids[0], ids[2]]), self.allowed)
        self.assertEqual(a.option_ids, ("d1",))

    def test_dish_pick_says_none_below_grade_two(self):
        ids = self.f.ids
        a = self.f.user().answer(pictures([ids[1], ids[2], ids[3]]), self.allowed)
        self.assertEqual(a.option_ids, ("none",))

    def test_dish_pick_without_none_takes_best(self):
        ids = self.f.ids
        a = self.f.user().answer(pictures([ids[2], ids[1]], none=False), self.allowed)
        self.assertEqual(a.option_ids, ("d1",))

    def test_bank_question_uses_table(self):
        a = self.f.user().answer(self.f.bank_q, self.allowed)
        self.assertEqual(a.option_ids, (self.f.table_pick,))

    def test_changed_match_is_not_a_bank_question(self):
        q = self.f.bank_q
        changed = Question(q.id, q.kind, q.prompt, tuple(
            Option(o.id, o.label, o.role, {"dishes": [self.f.ids[0]]} if i == 0 else o.match)
            for i, o in enumerate(q.options)))
        self.assertIsNone(self.f.user()._table_answer(changed))

    def test_stated_noise_rate(self):
        f = Fixture(flip=0.4, neutral_share=0.0)
        ids = f.ids
        q = pictures([ids[0], ids[2], ids[3]])
        moved = sum(f.user(f"u{k}").answer(q, frozenset(ids)).option_ids != ("d0",) for k in range(2000))
        self.assertAlmostEqual(moved / 2000, 0.4, delta=0.04)

    def test_missing_noise_file_fails_loudly(self):
        f = Fixture()
        f.truth.answer_noise = None
        with self.assertRaises(ValueError):
            f.user().answer(pictures([f.ids[0], f.ids[2]]), frozenset(f.ids))

    def test_calibration_counts_table_disagreement(self):
        f = Fixture()
        out = calibrate_answer_noise(f.cat, f.truth, lambda presets: frozenset(f.ids))
        self.assertEqual(out["pairs"], 1)
        self.assertIn(out["flip"], (0.0, 1.0))


class ExposureAndTime(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.f = Fixture()

    def context(self, seed=3):
        return Context(now=1_800_000_000.0, local_minutes=12 * 60, weekday=2, month=6, hemisphere="north",
                       season="summer", presets=(), allowed=allowed_ids(self.f.cat, ()), history=(),
                       seed=seed, mode="guided")

    def run_floor(self, make):
        eng = make(self.f.cat)
        u = self.f.user(world=quiet_world(patience_median=1e6))
        return run_session(eng, u, allowed_ids(self.f.cat, ()), seed=3, dish_names=self.f.names,
                           catalogue_ids=set(self.f.ids))

    def test_show_eight_floors_show_eight(self):
        for make in (agents.make_prior_eight_top, agents.make_prior_eight_random):
            r = self.run_floor(make)
            self.assertEqual(r["questions"], ["show_eight_cards"])
            self.assertEqual(r["shown_in_questions"], 4)
            self.assertLessEqual(r["distinct_shown"], 12)
            self.assertGreaterEqual(r["distinct_shown"], 7)

    def test_show_eight_floors_with_few_dishes(self):
        # Fewer than five allowed dishes: no card round, and no dish twice on a slate.
        for n in (1, 3, 4):
            allowed = frozenset(self.f.ids[:n])
            for make in (agents.make_prior_eight_top, agents.make_prior_eight_random):
                u = self.f.user(world=quiet_world(patience_median=1e6, refine_share=1.0))
                r = run_session(make(self.f.cat), u, allowed, seed=3, dish_names=self.f.names,
                                catalogue_ids=set(self.f.ids))
                self.assertEqual(len(r["shown"]), len(set(r["shown"])))
                self.assertEqual(r["shown_in_questions"], 0)

    def test_prior_eight_top_is_prior_order(self):
        eng = agents.make_prior_eight_top(self.f.cat)
        s = eng.start(self.context())
        w = agents.baseline_prior(eng.prior, self.context())
        top = sorted(w, key=lambda d: (-w[d], d))[:8]
        self.assertEqual(s.eight, top)

    def test_picture_reading_charged_per_name(self):
        ids = self.f.ids
        short = question_seconds(pictures(ids[:2]), self.f.names)
        long_ = question_seconds(pictures(ids[:4]), self.f.names)
        self.assertGreater(long_, short)

    def test_seconds_total_includes_slate(self):
        r = self.run_floor(agents.make_prior_eight_top)
        self.assertAlmostEqual(r["seconds_total"],
                               r["q_seconds"] + r.get("slate_seconds", 0.0) + r.get("q_seconds_after", 0.0))
        self.assertGreater(r["slate_seconds"], 0.0)

    def test_slate_reading_counts_every_name(self):
        ids = self.f.ids
        one = slate_seconds(Recommendation(Pick(ids[0], ""), ()), self.f.names)
        four = slate_seconds(Recommendation(Pick(ids[0], ""), tuple(Pick(d, "") for d in ids[1:4])),
                             self.f.names)
        self.assertGreater(four, one)

    def test_picture_outside_diet_disqualifies(self):
        cat = self.f.cat
        allowed = allowed_ids(cat, ("vegan",))
        banned = next(d for d in self.f.ids if d not in allowed)

        class Bad:
            name = "bad"

            def start(self, ctx):
                return agents._ShowEightSession(ctx, [banned] + sorted(ctx.allowed)[:7], sorted(ctx.allowed), "x")

        u = User("u", "constraint", quiet_world(patience_median=1e6), cat, self.f.truth, persona=self.f.persona,
                 presets=("vegan",), judge="j", rater="r", grades=dict(self.f.grades))
        with self.assertRaises(Disqualified):
            run_session(Bad(), u, allowed, seed=1, dish_names=self.f.names, catalogue_ids=set(self.f.ids))


class Guards(unittest.TestCase):
    def test_dish_pick_option_without_match_is_unanswerable(self):
        cat = load_catalogue()
        d = cat.dishes[0]["id"]
        q = Question("q", "dish_pick", "Any of these?",
                     (Option("a", d, "choice", {"dishes": [d]}), Option("b", "Other", "no", None)))
        with self.assertRaises(Unanswerable):
            check_question(q, {x["id"] for x in cat.dishes})

    def test_changed_mind_takes_the_other_personas_taps(self):
        f = Fixture()
        other = {"id": "p2", "diet": [], "local_time": "12:00", "weekday": "Wed", "month": 6}
        u = f.user(noise={"switch_grades": {}, "switch_persona": other, "switch_judge": "j"})
        self.assertEqual(u._table_answer(f.bank_q), f.table_pick)
        u.change_mind()
        self.assertEqual(u.grades, {})
        self.assertIsNone(u._table_answer(f.bank_q))      # p2 has no table row in the fixture

    def test_static_scan_catches_every_import_form(self):
        import tempfile
        for src in ("from bench import users\n", "from bench import diet, truth\n", "import bench.population\n",
                    "from .safety_oracle import SafetyOracle\n"):
            with tempfile.TemporaryDirectory() as d:
                p = os.path.join(d, "e.py")
                with open(p, "w", encoding="utf-8") as fh:
                    fh.write(src)
                self.assertTrue(static_scan(p)["fail"], src)


if __name__ == "__main__":
    unittest.main()
