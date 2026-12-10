"""Tests for the policy prototype. Run: python -I -B -m unittest discover -s tests (from policy/)."""
import os
import random
import sys
import time
import unittest

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BENCH = os.path.dirname(HERE)
sys.path.insert(0, HERE)
sys.path.insert(0, BENCH)

from bench import costs as bench_costs  # noqa: E402
from bench.answerable import check_question  # noqa: E402
from bench.catalogue import load_catalogue  # noqa: E402
from bench.diet import allowed_ids  # noqa: E402
from bench.interface import Answer, Ask, Context, Recommendation, Refinement  # noqa: E402

import harness_engine as H  # noqa: E402
from wsie_policy import catalogue as C  # noqa: E402
from wsie_policy import policy_table as PT  # noqa: E402
from wsie_policy import questions_gen as G  # noqa: E402
from wsie_policy.engine import Engine, EngineConfig  # noqa: E402
from wsie_policy.personas import TASTE, TastePersona  # noqa: E402
from wsie_policy.slate import Kernel, coverage_slate, coverage_value  # noqa: E402

CAT = None
BCAT = None


def setUpModule():
    global CAT, BCAT
    CAT = C.Catalogue(C.DEFAULT_ROOT)
    CAT.sim_matrix()
    BCAT = load_catalogue()


def bench_ctx(presets=(), mode="guided", seed=5, minute=19 * 60):
    return Context(now=1_800_000_000.0, local_minutes=minute, weekday=3, month=6, hemisphere="north",
                   season="summer", presets=presets, allowed=allowed_ids(BCAT, presets), history=(),
                   seed=seed, mode=mode)


def drive(eng, ctx, pick=0):
    s = eng.start(ctx)
    step = s.step()
    trace = []
    while isinstance(step, Ask):
        q = step.question
        check_question(q, set(BCAT.by_id), set(BCAT.ingredients))
        oid = q.options[pick % len(q.options)].id
        trace.append((q.id, oid))
        step = s.answer(Answer(q.id, (oid,)))
    return s, step, trace


class CostTableTests(unittest.TestCase):
    def test_costs_match_bench(self):
        self.assertEqual(C.COSTS, bench_costs.COSTS)
        self.assertEqual(C.NEUTRAL_ROLES, bench_costs.NEUTRAL_ROLES)


class HarnessAdapterTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.eng = H.make_engine(load_catalogue())

    def test_guided_session_meets_interface(self):
        ctx = bench_ctx()
        s, rec, trace = drive(self.eng, ctx)
        self.assertIsInstance(rec, Recommendation)
        self.assertLessEqual(len(trace), 5)
        self.assertEqual(len(rec.alternatives), 3)
        ids = [rec.primary.dish_id] + [p.dish_id for p in rec.alternatives]
        self.assertEqual(len(set(ids)), 4)
        self.assertTrue(set(ids) <= ctx.allowed)
        self.assertTrue(all(p.reason for p in [rec.primary, *rec.alternatives]))

    def test_deterministic_for_a_seed(self):
        a = drive(self.eng, bench_ctx(seed=9), pick=1)
        b = drive(self.eng, bench_ctx(seed=9), pick=1)
        self.assertEqual(a[2], b[2])
        self.assertEqual(a[1], b[1])

    def test_diet_filter_holds(self):
        ctx = bench_ctx(presets=("vegan",))
        s, rec, _ = drive(self.eng, ctx, pick=2)
        ids = [rec.primary.dish_id] + [p.dish_id for p in rec.alternatives]
        self.assertTrue(set(ids) <= ctx.allowed)
        r = s.refine(Refinement("not_this"))
        self.assertNotIn(rec.primary.dish_id, [r.primary.dish_id] + [p.dish_id for p in r.alternatives])
        self.assertTrue({r.primary.dish_id} | {p.dish_id for p in r.alternatives} <= ctx.allowed)

    def test_instant_mode_recommends_first(self):
        s = self.eng.start(bench_ctx(mode="instant"))
        self.assertIsInstance(s.step(), Recommendation)

    def test_directional_refinement_moves_the_attribute(self):
        s, rec, _ = drive(self.eng, bench_ctx())
        before = BCAT.by_id[rec.primary.dish_id]["attr"]["price"]
        r = s.refine(Refinement("cheaper"))
        if isinstance(r, Recommendation):
            self.assertLess(BCAT.by_id[r.primary.dish_id]["attr"]["price"], before)

    def test_step_time_under_budget(self):
        s = self.eng.start(bench_ctx())
        step = s.step()
        worst = 0.0
        while isinstance(step, Ask):
            t0 = time.perf_counter()
            step = s.answer(Answer(step.question.id, (step.question.options[0].id,)))
            worst = max(worst, time.perf_counter() - t0)
        # Python online VOI is far slower than the 5 ms phone budget; this only
        # guards against a blow-up. The phone figure is in REPORT.md.
        self.assertLess(worst, 5.0)


class SlateTests(unittest.TestCase):
    def test_greedy_coverage_value_and_bayes_first_pick(self):
        k = Kernel(CAT, "hard")
        rng = random.Random(3)
        sup = list(range(len(CAT)))
        w = [rng.random() ** 4 for _ in sup]
        tot = sum(w)
        p = [x / tot for x in w]
        slate, val = coverage_slate(p, sup, k, CAT.sim_matrix())
        self.assertEqual(len(slate), 4)
        self.assertAlmostEqual(val, coverage_value(slate, p, k), places=9)
        best_single = max(k.mass(s, p) for s in sup)
        self.assertAlmostEqual(k.mass(slate[0], p), best_single, places=12)
        for j in range(1, 4):   # monotone: each pick adds value
            self.assertGreaterEqual(coverage_value(slate[:j + 1], p, k), coverage_value(slate[:j], p, k))


class PolicyTableTests(unittest.TestCase):
    def test_table_walk_matches_online_rule_and_round_trips(self):
        cfg = EngineConfig(selector="voi", slate="coverage", stop="budget", budget=2)
        eng = Engine(CAT, cfg)
        ctx = C.Context(minute=12 * 60 + 30, weekend=False, month=4)
        lp = C.log_prior(CAT, ctx)
        allowed = list(range(len(CAT)))
        table = PT.build(eng, [lp], allowed, selector="voi", budget=2)
        again = PT.PolicyTable.from_json(table.to_json())
        self.assertEqual(again.entries, table.entries)
        root = table.entries[""]
        online = eng.session(ctx, allowed, 0, lp)
        kind, plan = online.next()
        self.assertEqual(kind, "ask")
        self.assertEqual(root["q"], plan.cq.id)
        walk = Engine(CAT, EngineConfig(selector="policy", policy=again, slate="coverage", stop="budget",
                                        budget=2))
        s = walk.session(ctx, allowed, 0, lp)
        t0 = time.perf_counter()
        kind, plan2 = s.next()
        self.assertEqual(plan2.cq.id, root["q"])
        self.assertEqual(getattr(s, "table_hits", 0), 1)
        self.assertLess(time.perf_counter() - t0, 0.5)

    def test_pruned_table_falls_back_on_missing_paths(self):
        cfg = EngineConfig(selector="voi", stop="budget", budget=3, min_questions=0)
        eng = Engine(CAT, cfg)
        ctx = C.Context(minute=19 * 60, weekend=False, month=10)
        lp = C.log_prior(CAT, ctx)
        allowed = list(range(len(CAT)))
        full = PT.build(eng, [lp], allowed, budget=3, min_reach=0.0)
        pruned = PT.build(eng, [lp], allowed, budget=3, min_reach=0.2)
        self.assertLess(len(pruned.entries), len(full.entries))
        self.assertTrue(set(pruned.entries) <= set(full.entries))
        walk = Engine(CAT, EngineConfig(selector="policy", policy=pruned, stop="budget", budget=3, min_questions=0))
        rng = random.Random(1)
        misses = 0
        for seed in range(6):
            s = walk.session(ctx, allowed, seed, lp)
            kind, plan = s.next()
            while kind == "ask":
                s.answer(rng.randrange(len(plan.options)))
                kind, plan = s.next()
            self.assertEqual(len(s.asked), 3)   # fallback keeps asking to the budget
            misses += getattr(s, "table_misses", 0)
        self.assertGreater(misses, 0)


class GeneratedQuestionTests(unittest.TestCase):
    def test_every_candidate_is_answerable(self):
        from bench.interface import Option, Question
        for q in G.candidates(CAT):
            opts = [o for o in q.options if o.role != "choice"]
            ch = [o for o in q.options if o.role == "choice"][:q.groups] if q.dynamic else \
                [o for o in q.options if o.role == "choice"]
            bq = Question(q.id, q.kind, q.prompt, tuple(Option(o.id, o.label, o.role, o.match) for o in ch + opts))
            check_question(bq, set(BCAT.by_id), set(BCAT.ingredients))


class PersonaTests(unittest.TestCase):
    def test_acceptable_share_and_determinism(self):
        ctx = C.Context(minute=19 * 60, weekend=False, month=10)
        allowed = list(range(len(CAT)))
        a = TastePersona(CAT, ctx, allowed, TASTE, random.Random(4))
        b = TastePersona(CAT, ctx, allowed, TASTE, random.Random(4))
        self.assertEqual(a.acceptable, b.acceptable)
        self.assertTrue(0.025 * len(allowed) <= len(a.acceptable) <= 0.105 * len(allowed))
        q = next(x for x in CAT.questions if x.id == "light_or_hearty")
        self.assertEqual(a.answer(q, [0, 1, 2]), b.answer(q, [0, 1, 2]))


if __name__ == "__main__":
    unittest.main()
