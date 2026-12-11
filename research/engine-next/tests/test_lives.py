"""Lives (PREREGISTRATION section 8): fresh draws per session, the repeat model,
and the families. Uses a small in-memory truth set, so it needs no judge output.
"""
import math
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from bench import agents  # noqa: E402
from bench.catalogue import ATTRS, load_catalogue  # noqa: E402
from bench.lives import BUCKETS, LIFE_SESSIONS, Lives, summarise  # noqa: E402
from bench.safety_oracle import SafetyOracle  # noqa: E402
from bench.truth import Truth  # noqa: E402
from bench.users import User, draw_world, keyed, middle_world  # noqa: E402

N_PERSONAS = 8
SE_LIMIT = 4.0          # a difference of more than 4 standard errors fails (false alarm about 6e-5)
REPEAT_LIVES = 24      # lives for the re-show test; enough for a few hundred re-shows


def make_truth(cat):
    ids = [d["id"] for d in cat.dishes]
    attrs = {d: {a: (1 if a == "price" else 2) for a in ATTRS} for d in ids}
    personas, grades = [], {"j": {}}
    for i in range(N_PERSONAS):
        pid = f"p{i}"
        personas.append({"id": pid, "kind": "craving", "diet": [], "local_time": "12:00", "weekday": "Wed",
                         "month": 6})
        grades["j"][pid] = [float(min(3, int(keyed("fixture", pid, d) * 5))) for d in ids]
    return Truth(personas, grades, {"j": {}}, {"r": attrs}, ids, "test",
                 {"flip": 0.0, "neutral_share": 0.0, "flip_low": 0.0})


class Draws(unittest.TestCase):
    """The accept draw is fresh each session (the amendment 4 fix)."""

    def test_accept_after_accept_is_not_certain(self):
        cat = load_catalogue()
        truth = make_truth(cat)
        d = next(i for i, g in zip(truth.dish_ids, truth.grades["j"]["p0"]) if g == 2)
        u = User("u", "life", middle_world(), cat, truth, persona=truth.personas["p0"], judge="j", rater="r",
                 grades={d: 2})
        takes = [u.accepts(d, s) for s in range(4000)]
        after = [b for a, b in zip(takes, takes[1:]) if a]
        p = u.utility(d)
        rate = sum(after) / len(after)
        self.assertLess(abs(rate - p), SE_LIMIT * math.sqrt(p * (1 - p) / len(after)))

    def test_session_zero_keys_unchanged(self):
        cat = load_catalogue()
        truth = make_truth(cat)
        w = middle_world()
        u = User("u", "life", w, cat, truth, grades={cat.dishes[0]["id"]: 2})
        d = cat.dishes[0]["id"]
        self.assertEqual(u.accepts(d, 0), keyed(w["id"], "u", "accept", d, 0) < u.utility(d))


class WorldSeed(unittest.TestCase):
    """The held-out run's seed must change every user draw, not only the world settings."""

    def test_another_seed_shares_no_user_draw(self):
        cat = load_catalogue()
        truth = make_truth(cat)
        dev, held = draw_world("dev", 0), draw_world("held-out", 0)
        self.assertNotEqual(dev["id"], held["id"])
        draws = [[User("u", "life", w, cat, truth, grades={d["id"]: 2 for d in cat.dishes}).accepts(d["id"], 0)
                  for d in cat.dishes] for w in (dev, held)]
        self.assertNotEqual(draws[0], draws[1])


class RepeatLastUnderMemorylessTruth(unittest.TestCase):
    """A repeat-last engine earns nothing beyond the grade of the dish it
    repeats: under memoryless truth, when it re-shows the dish the user took
    last time, the user takes it at that dish's accept chance. Under the old
    accept key (no session) a dish taken once was taken every time."""

    def test_reshown_primary_taken_at_its_accept_chance(self):
        cat = load_catalogue()
        truth = make_truth(cat)
        lives = Lives(cat, truth, split_seed=1)
        eng = agents.RepeatLastEngine(cat)
        names = {d["id"]: d["name"] for d in cat.dishes}
        oracle = SafetyOracle(cat.directory)
        taken, chance, n = 0.0, 0.0, 0
        for k in range(REPEAT_LIVES):
            recs, _ = lives.run(eng, "stable", middle_world(), k, oracle=oracle, names=names, ids=set(names),
                             time_model="middle")
            self.assertEqual(len(recs), LIFE_SESSIONS)
            last = None
            for r in recs:
                if r["primary"] is not None and r["primary"] == last:
                    taken += r["primary_taken"]
                    chance += r["p_primary"]
                    n += 1
                if r["success"] and r["primary_taken"]:
                    last = r["primary"]
        self.assertGreater(n, 100)
        p = chance / n
        self.assertLess(abs(taken / n - p), SE_LIMIT * math.sqrt(p * (1 - p) / n))

    def test_summary_buckets(self):
        recs = [{"s": s, "mode": "guided" if s % 4 else "instant", "success": 1.0, "p_hit": 0.5, "steps": [],
                 "state_bytes": 0} for s in range(1, LIFE_SESSIONS + 1)]
        out = summarise(recs)
        self.assertEqual(sum(out[f"guided_n_{i}"] + out[f"instant_n_{i}"] for i in range(len(BUCKETS))),
                         LIFE_SESSIONS)
        self.assertAlmostEqual(out["late_p_hit"], 0.5)


class Families(unittest.TestCase):
    def setUp(self):
        self.cat = load_catalogue()
        self.truth = make_truth(self.cat)

    def test_repeat_families_empty_without_repeat_truth(self):
        lives = Lives(self.cat, self.truth, split_seed=1)
        self.assertEqual(lives.families(), ["stable", "unexplained", "unsteady", "shift"])

    def test_schedule_same_for_every_arm_and_shift_in_range(self):
        lives = Lives(self.cat, self.truth, split_seed=1)
        w = middle_world()
        _, a = lives.schedule("shift", w, 3)
        _, b = lives.schedule("shift", w, 3)
        self.assertEqual(a, b)
        changes = [s for (s, _, _, p), (_, _, _, q) in zip(a[1:], a) if p["id"] != q["id"]]
        self.assertEqual(len(changes), 1)
        self.assertTrue(21 <= changes[0] <= 40)

    def test_repeat_model(self):
        u = User("u", "life", middle_world(), self.cat, self.truth, grades={"x": 3, "y": 3})
        u.repeat = {"staples": frozenset({"y"}), "routines": {}, "tolerance": {1: 0.0, 3: 1 / 3, 7: 2 / 3, 14: 1.0}}
        u.day, u.last_eaten = 10, {"x": 8, "y": 9}
        self.assertAlmostEqual(u.accept_chance("x"), u.utility("x") * 0.0)   # 2 days: tolerance at D=1
        self.assertAlmostEqual(u.accept_chance("y"), u.utility("y"))         # staple: never bored
        u.day = 16
        self.assertAlmostEqual(u.accept_chance("x"), u.utility("x") * 2 / 3)  # 8 days: tolerance at D=7


class Guardrails(unittest.TestCase):
    """H1 and H2 (PREREGISTRATION 8.5) on made-up columns."""

    def cols(self, late, early_hit, n=200):
        import numpy as np
        fam = np.array(["stable", "shift"] * (n // 2), dtype=object)
        return {"key": np.array([f"0|{f}|{i}" for i, f in enumerate(fam)], dtype=object), "family": fam,
                "cluster": np.array([f"persona:p{i % 20}" for i in range(n)], dtype=object),
                "late_p_hit": np.full(n, late), "early_hit": np.full(n, early_hit), "early_n": np.full(n, 4.0)}

    def test_equal_arms_pass_and_a_drop_fails(self):
        from bench import life_stats
        base = self.cols(0.6, 2.0)
        same = life_stats.h1(self.cols(0.6, 2.0), base, base)
        self.assertTrue(all(v["upper"] <= life_stats.HARM_MARGIN for v in same.values()))
        worse = life_stats.h1(self.cols(0.45, 2.0), base, base)
        self.assertTrue(all(v["harmed"] == 1.0 for v in worse.values()))
        self.assertGreater(life_stats.h2(self.cols(0.6, 2.0), base)["lower"], life_stats.EARLY_MARGIN)
        self.assertFalse(life_stats.h2(self.cols(0.6, 1.0), base)["family_floor_ok"])


if __name__ == "__main__":
    unittest.main()
