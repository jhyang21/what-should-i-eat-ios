"""The persona-cluster bootstrap (eval review B1). Each test fails if the
bench goes back to resampling users as if they were independent people."""
import os
import sys
import unittest

import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)

import run  # noqa: E402
from bench import life_stats, stats  # noqa: E402
from bench.catalogue import load_catalogue  # noqa: E402
from bench.lives import Lives  # noqa: E402
from bench.truth import load_truth  # noqa: E402
from bench.users import draw_world  # noqa: E402
from engines.baseline import make_engine  # noqa: E402

PERSONAS = 30


def width(draws):
    return float(np.nanquantile(draws, 0.975) - np.nanquantile(draws, 0.025))


def persona_data(copies, families=("craving",)):
    """Per persona one paired difference, repeated `copies` times in every family."""
    d = np.random.default_rng(1).normal(0.05, 0.1, PERSONAS)
    a, cl, fam = [], [], []
    for f in families:
        for p in range(PERSONAS):
            a += [d[p]] * copies
            cl += [f"persona:p{p}"] * copies
            fam += [f] * copies
    return np.array(a), np.zeros(len(a)), np.array(fam, dtype=object), np.array(cl, dtype=object)


class ClusterBootstrap(unittest.TestCase):
    def test_more_users_of_the_same_personas_do_not_narrow_the_ci(self):
        _, one = stats.cluster_ratio_bootstrap(*persona_data(1))
        _, many = stats.cluster_ratio_bootstrap(*persona_data(50))
        self.assertAlmostEqual(width(one), width(many), places=12)

    def test_a_persona_in_two_families_is_drawn_once_for_both(self):
        _, one = stats.cluster_ratio_bootstrap(*persona_data(3))
        _, two = stats.cluster_ratio_bootstrap(*persona_data(3, ("craving", "noisy")))
        self.assertAlmostEqual(width(one), width(two), places=12)

    def test_unit_clusters_resample_like_users(self):
        a = np.random.default_rng(2).normal(0, 1, 4000)
        cl = np.array([stats.unit_cluster(None, i) for i in range(len(a))], dtype=object)
        _, draws = stats.cluster_ratio_bootstrap(a, np.zeros(len(a)), np.array(["f"] * len(a)), cl)
        self.assertAlmostEqual(float(np.std(draws)), 1 / np.sqrt(len(a)), delta=0.15 / np.sqrt(len(a)))

    def test_run_diff_uses_persona_clusters(self):
        a, b, fam, cl = persona_data(40)
        cols = lambda x: {"key": np.array([str(i) for i in range(len(x))], dtype=object),  # noqa: E731
                          "success": x, "family": fam, "cluster": cl}
        _, draws = run.diff(cols(a), cols(b), "success")
        _, one = stats.cluster_ratio_bootstrap(*persona_data(1))
        self.assertAlmostEqual(width(draws), width(one), places=12)

    def test_detectable_and_personas_needed_agree(self):
        se = 0.02
        gain = stats.detectable(se, 49, 23)
        self.assertGreater(gain, stats.detectable(se, 49, 49))
        self.assertEqual(stats.personas_needed(se, 49, gain), 23)

    def test_planning_matches_the_prereg_figures(self):
        # amendment 7: at 23 personas, SD 0.08 and 0.21 detect 5.1 and 13.5 points
        at23 = stats.planning(23)
        self.assertEqual([round(100 * p["detectable"], 1) for p in at23], [5.1, 13.5])
        self.assertEqual([p["personas_needed"]["0.04"] for p in at23], [39, 262])

    def test_guard2_labels_a_late_gain_that_boredom_truth_reverses(self):
        def board(diffs):
            row = [{"diff": 0.0} for _ in life_stats.BUCKETS]
            for i, d in zip(life_stats.LEARN_BUCKETS, diffs):
                row[i]["diff"] = d
            return {"arms": {"x": {"vs_baseline_guided": row}}, "prototypes": {"x": {}}}
        g = life_stats.guard2(board([0.03, 0.04]), board([0.01, -0.01]), (17, 37))["x"]
        self.assertEqual((g["label"], g["buckets"], g["boredom_personas"]),
                         ("depends on repeat behaviour", ["51+"], 17))
        self.assertIsNone(life_stats.guard2(board([0.03, 0.04]), board([0.01, 0.02]), (17, 37))["x"]["label"])

    def test_persona_split_recovers_known_parts(self):
        rng = np.random.default_rng(3)
        means = rng.normal(0, 0.1, 400)
        d = np.concatenate([m + rng.normal(0, 0.5, 200) for m in means])
        cl = np.repeat([f"persona:p{i}" for i in range(400)], 200)
        s = stats.persona_split(d, cl)
        self.assertAlmostEqual(s["between_sd"], 0.1, delta=0.015)
        self.assertAlmostEqual(s["within_sd"], 0.5, delta=0.01)


class RecordedPersona(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cat = load_catalogue()
        cls.truth = load_truth()

    def test_one_shot_users_carry_their_persona(self):
        bench = run.Bench(self.cat, self.truth, "flip", "middle", "test-seed")
        eng, w = make_engine(self.cat), draw_world("test-seed", 0)
        rec, _ = bench.one_shot(eng, "craving", w, 0)
        self.assertEqual(rec["cluster"], "persona:" + bench.pop.user("craving", w, 0).persona["id"])
        rec, _ = bench.one_shot(eng, "attribute_target", w, 0)
        self.assertTrue(rec["cluster"].startswith("unit:"))

    def test_users_carry_a_target_cuisine_and_slates_count_cuisines(self):
        """G5 and cuisines-on-slate read the catalogue's real field: a wrong key
        once left every user without a cuisine and every slate at one."""
        bench = run.Bench(self.cat, self.truth, "flip", "middle", "test-seed")
        eng, w = make_engine(self.cat), draw_world("test-seed", 0)
        recs = [bench.one_shot(eng, "craving", w, k)[0] for k in range(8)]
        self.assertTrue(all(r["cuisine"] for r in recs))
        self.assertGreater(np.nanmax([r["cuisines_on_slate"] for r in recs]), 1)

    def test_lives_belong_to_their_home_persona(self):
        life = Lives(self.cat, self.truth, "test-seed")
        _, plan = life.schedule("stable", draw_world("test-seed", 0), 4)
        self.assertEqual(life.home("stable", 4), plan[0][3]["id"])
        self.assertIsNone(life.home("unsteady", 4))


if __name__ == "__main__":
    unittest.main()
