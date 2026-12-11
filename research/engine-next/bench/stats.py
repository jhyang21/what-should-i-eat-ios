"""Statistics used by the harness. numpy only; every draw is seeded.

- weighted_kappa: Cohen's kappa with quadratic weights, for 0-3 grades.
- krippendorff_interval: Krippendorff's alpha, interval metric, any number
  of raters per unit (missing values as None).
- paired_bootstrap: interval for mean(a - b) over paired units, resampling
  units (calibration only; the bench resamples personas).
- cluster_ratio_bootstrap: the bench's interval, resampling persona clusters
  (eval review B1); detectable / personas_needed / persona_split go with it.
- holm: Holm-Bonferroni step-down adjusted p-values.
- world_split: total variance of a paired difference split into the part
  between user-model worlds and the part from sampling inside worlds.
"""
import warnings
from statistics import NormalDist

import numpy as np

BOOTSTRAP_REPS = 2000   # 2,000 resamples: percentile CI endpoints stable to about 0.1 point at n >= 1,000
CI_LEVEL = 0.95
ALPHA = 0.05            # sections 3, 4 and 8.5: one-sided tests, Holm-adjusted p below this
WORLD_WINS = 17         # section 4 item 2: positive difference in at least 17 of 20 worlds
VERDICT_WORLDS = 20
STEP_RATIO_GATE = 10.0  # section 3 (amendment 3): p95 step time at most 10x the baseline port's; 8.4 applies it
                        # to sessions 51+ of a life


def weighted_kappa(a, b, k=4):
    a = np.asarray(a, dtype=int)
    b = np.asarray(b, dtype=int)
    if len(a) == 0:
        return float("nan")
    obs = np.zeros((k, k))
    np.add.at(obs, (a, b), 1)
    obs /= obs.sum()
    exp = np.outer(obs.sum(1), obs.sum(0))
    w = np.subtract.outer(np.arange(k), np.arange(k)) ** 2 / (k - 1) ** 2
    den = (w * exp).sum()
    return 1.0 if den == 0 else float(1 - (w * obs).sum() / den)


def krippendorff_interval(rows):
    """rows: list of units, each a list of ratings (None for missing)."""
    units = [[float(v) for v in r if v is not None] for r in rows]
    units = [u for u in units if len(u) >= 2]
    if not units:
        return float("nan")
    vals = np.concatenate([np.asarray(u) for u in units])
    n = len(vals)
    # sum over ordered pairs of (xi - xj)^2 equals 2 m sum (x - mean)^2
    do = 0.0
    for u in units:
        x = np.asarray(u)
        do += 2 * len(x) * ((x - x.mean()) ** 2).sum() / (len(x) - 1)
    do /= n
    de = 2 * n * ((vals - vals.mean()) ** 2).sum() / (n * (n - 1))
    return 1.0 if de == 0 else float(1 - do / de)


def mean_ci(x, seed=0, reps=BOOTSTRAP_REPS):
    x = np.asarray(x, dtype=float)
    if len(x) == 0:
        return (float("nan"),) * 3
    rng = np.random.default_rng(seed)
    idx = rng.integers(0, len(x), size=(reps, len(x)))
    m = x[idx].mean(1)
    lo, hi = np.quantile(m, [(1 - CI_LEVEL) / 2, 1 - (1 - CI_LEVEL) / 2])
    return float(x.mean()), float(lo), float(hi)


def paired_bootstrap(a, b, seed=0, reps=BOOTSTRAP_REPS):
    """Mean of a - b with a CI and a two-sided bootstrap p-value for zero."""
    d = np.asarray(a, dtype=float) - np.asarray(b, dtype=float)
    if len(d) == 0:
        return {"diff": float("nan"), "lo": float("nan"), "hi": float("nan"), "p": float("nan"), "n": 0}
    rng = np.random.default_rng(seed)
    idx = rng.integers(0, len(d), size=(reps, len(d)))
    m = d[idx].mean(1)
    lo, hi = np.quantile(m, [(1 - CI_LEVEL) / 2, 1 - (1 - CI_LEVEL) / 2])
    centred = m - d.mean()
    p = float(min(1.0, (np.abs(centred) >= abs(d.mean())).mean() + 1.0 / reps))
    return {"diff": float(d.mean()), "lo": float(lo), "hi": float(hi), "p": p, "n": int(len(d))}


def pair(a, b):
    """Row indices of a and b for the units (column "key") both arms saw, in the same order."""
    _, ia, ib = np.intersect1d(a["key"].astype(str), b["key"].astype(str), return_indices=True)
    return ia, ib


def p95_ms(steps):
    """p95 of step times given in seconds, in milliseconds."""
    return float(np.percentile(steps, 95) * 1000) if len(steps) else float("nan")


BOOT_CELLS = 4_000_000  # resamples x clusters drawn at once; keeps memory flat at 200,000 one-user clusters
POWER = 0.80            # detectable effect: power of the one-sided test (eval review B1)
PLANNED_PROTOTYPES = 4  # detectable effect: Holm's first step tests at ALPHA / 4 (four researchers, one prototype
                        # each). Owner: harness owner; changes if a fifth prototype enters
TEST_PERSONAS = 23      # graded personas in the test set (PREREGISTRATION amendment 5): the unit of a first-session claim
TEST_LIFE_PERSONAS = 18  # test life pool, craving, mood and open (8.6): the unit of a learning claim
# Effective SD per persona of a paired success difference (SE x sqrt(personas)),
# measured on dev for the harness's own arms against the baseline: 0.044 to
# 0.214, with the arms nearest the baseline at about 0.08. Planning values
# only: they print the detectable gain before and after a run. Owner: harness
# owner. Replaced by the four prototypes' measured effective SDs after their
# dev fast tier (coordinator ruling, amendment 7).
PLANNING_SD = (0.08, 0.21)
PLANNING_GAINS = (0.04, 0.05)   # gains the owner asked about: personas needed for 4 and 5 points


def unit_cluster(persona_id, key):
    """The resampling unit of a user or life (eval review B1): its persona,
    so every user and world of one persona moves together. A user with no
    persona (attribute_target: a synthetic profile) is its own unit; the
    key names the profile, not the world, when the profile repeats across
    worlds."""
    return f"persona:{persona_id}" if persona_id else f"unit:{key}"


def _components(si, ci, n_strata):
    """Strata linked by a shared cluster, transitively (union-find). A
    persona in two families ties them: its draws must be shared."""
    parent = list(range(n_strata))

    def find(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x
    first = {}
    for s, c in zip(si.tolist(), ci.tolist()):
        if c in first:
            a, b = find(first[c]), find(s)
            if a != b:
                parent[max(a, b)] = min(a, b)
        else:
            first[c] = s
    return [find(s) for s in range(n_strata)]


def cluster_index(strata, clusters):
    _, si = np.unique(np.asarray(strata).astype(str), return_inverse=True)
    _, ci = np.unique(np.asarray(clusters).astype(str), return_inverse=True)
    return si, ci, int(si.max()) + 1, int(ci.max()) + 1


def cluster_weights(si, ci, S, C, reps, seed):
    """Yields (first resample, weights): how often each cluster is drawn in
    each resample. Clusters are drawn with replacement, all at once for strata
    that share any cluster (a persona in the craving and noisy families comes
    back in both or neither); a group of strata keeps its cluster count."""
    root = _components(si, ci, S)
    groups = [np.unique(ci[np.isin(si, [s for s in range(S) if root[s] == r])]) for r in sorted(set(root))]
    rng = np.random.default_rng(seed)
    chunk = max(1, min(reps, BOOT_CELLS // C))
    for lo in range(0, reps, chunk):
        n = min(chunk, reps - lo)
        w = np.zeros((n, C))
        for g in groups:
            w[:, g] = rng.multinomial(len(g), np.full(len(g), 1.0 / len(g)), size=n)
        yield lo, w


def cluster_ratio_bootstrap(a_num, b_num, strata, clusters, a_den=None, b_den=None, seed=0, reps=BOOTSTRAP_REPS):
    """Paired difference of sum(num)/sum(den) between two arms, computed per
    stratum and averaged with equal stratum weights (PREREGISTRATION section 2:
    families weighted equally).

    The resampled unit is the cluster (eval review B1): a persona, with all its
    users, worlds and families inside it. Users of one persona share its
    grades, so resampling users would treat a few dozen personas as thousands
    of independent people (cluster_weights). Missing (nan) units drop out; a
    stratum that a draw leaves empty drops out of that draw's mean. With den
    None the ratio is a plain mean. Returns (point, draws)."""
    a_num, b_num = np.asarray(a_num, float), np.asarray(b_num, float)
    a_den = np.ones_like(a_num) if a_den is None else np.asarray(a_den, float)
    b_den = np.ones_like(b_num) if b_den is None else np.asarray(b_den, float)
    ok = np.isfinite(a_num) & np.isfinite(b_num)
    strata, clusters = np.asarray(strata)[ok].astype(str), np.asarray(clusters)[ok].astype(str)
    if len(strata) == 0:
        return float("nan"), np.full(reps, np.nan)
    si, ci, S, C = cluster_index(strata, clusters)
    sums = np.zeros((4, C, S))
    for k, v in enumerate((a_num[ok], a_den[ok], b_num[ok], b_den[ok])):
        np.add.at(sums[k], (ci, si), v)
    tot = sums.sum(1)
    valid = (tot[1] > 0) & (tot[3] > 0)
    if not valid.any():
        return float("nan"), np.full(reps, np.nan)
    point = float(np.mean((tot[0] / np.where(valid, tot[1], 1) - tot[2] / np.where(valid, tot[3], 1))[valid]))
    draw_tot = np.zeros((reps, 4, S))
    for lo, w in cluster_weights(si, ci, S, C, reps, seed):
        draw_tot[lo:lo + len(w)] = np.einsum("rc,kcs->rks", w, sums)
    with np.errstate(invalid="ignore", divide="ignore"):
        per = draw_tot[:, 0] / draw_tot[:, 1] - draw_tot[:, 2] / draw_tot[:, 3]
    per[:, ~valid] = np.nan
    per[~np.isfinite(per)] = np.nan
    with np.errstate(invalid="ignore"), warnings.catch_warnings():
        warnings.simplefilter("ignore", RuntimeWarning)
        return point, np.nanmean(per, axis=1)


def clusters_in(clusters):
    """Number of persona clusters (the n behind every CI; unit clusters excluded)."""
    return len({c for c in np.asarray(clusters).astype(str).tolist() if c.startswith("persona:")})


def detectable(se, n_now, n_at=None, tests=PLANNED_PROTOTYPES, power=POWER):
    """Smallest true gain the one-sided test finds with the given power, at
    Holm's first step (ALPHA / tests), from a bootstrap SE measured with n_now
    persona clusters, scaled to n_at clusters (SE ~ 1 / sqrt(n)). A smaller
    gain is "not detected", never "no gain"."""
    n_at = n_now if n_at is None else n_at
    z = NormalDist().inv_cdf(1 - ALPHA / tests) + NormalDist().inv_cdf(power)
    return float(z * se * np.sqrt(n_now / n_at))


def personas_needed(se, n_now, gain, tests=PLANNED_PROTOTYPES, power=POWER):
    """Persona clusters needed for `detectable` to reach `gain`."""
    z = NormalDist().inv_cdf(1 - ALPHA / tests) + NormalDist().inv_cdf(power)
    return int(np.ceil(n_now * (z * se / gain) ** 2))


def planning(n_at, sds=PLANNING_SD, gains=PLANNING_GAINS):
    """Detectable gain at n_at personas, and personas needed for each gain,
    for each planning SD (an SE of sd / sqrt(n) at n personas)."""
    return [{"effective_sd": sd, "personas": n_at, "detectable": detectable(sd, 1, n_at),
             "personas_needed": {f"{g:g}": personas_needed(sd, 1, g) for g in gains}} for sd in sds]


def persona_only(cols, skip=("steps", "late_steps")):
    """The rows of an arm's columns whose unit is a persona cluster (single-unit
    clusters dropped); per-step columns, which are not rows, are left out."""
    keep = np.char.startswith(np.asarray(cols["cluster"]).astype(str), "persona:")
    return {c: v[keep] for c, v in cols.items() if c not in skip}


def power_report(draws, d, clusters, n_test, persona_draws):
    """For one paired comparison: the persona count, the bootstrap SE, the
    gain this run could detect (`detectable`) and the gain the test set's
    n_test personas could, the SD per persona that the SE implies (SE x
    sqrt(personas), family weights included) and the variance split of the
    per-unit difference d (persona_split).

    Two figures for the test set (ruling 9), both printed:
    - `detectable_at_test_all_units`: the SE of the whole comparison, which
      also carries the single-unit clusters (users with no persona, unsteady
      lives), scaled as if all of it shrank with personas. It leans high.
    - `detectable_at_test_personas_only`: the SE of the same comparison on
      persona-cluster rows alone (persona_draws), scaled the same way.
    `detectable_at_test` and `effective_sd` are the larger of the two: the
    conservative figure, the one every planning line and amendment uses."""
    n = clusters_in(clusters)
    se = float(np.nanstd(draws, ddof=1))
    se_p = float(np.nanstd(persona_draws, ddof=1))
    at = {"all_units": detectable(se, n, n_test) if n else float("nan"),
          "personas_only": detectable(se_p, n, n_test) if n else float("nan")}
    sd = {"all_units": se * float(np.sqrt(n)), "personas_only": se_p * float(np.sqrt(n))}
    return {"se": se, "se_personas_only": se_p, "detectable": detectable(se, n) if n else float("nan"),
            "detectable_at_test": float(np.nanmax(list(at.values()))) if n else float("nan"),
            **{f"detectable_at_test_{k}": v for k, v in at.items()}, "test_personas": n_test,
            "effective_sd": float(np.nanmax(list(sd.values()))),
            **{f"effective_sd_{k}": v for k, v in sd.items()}, **persona_split(d, clusters)}


def persona_split(d, clusters):
    """Variance of a paired per-unit difference d split by persona cluster
    (method of moments): between-persona SD of the true persona means, and
    the within-persona SD of single units. Unit clusters are left out."""
    d, clusters = np.asarray(d, float), np.asarray(clusters).astype(str)
    keep = np.isfinite(d) & np.char.startswith(clusters, "persona:")
    d, clusters = d[keep], clusters[keep]
    names = sorted(set(clusters.tolist()))
    if len(names) < 2:
        return {"personas": len(names)}
    means = np.array([d[clusters == c].mean() for c in names])
    within = np.array([d[clusters == c].var(ddof=1) if (clusters == c).sum() > 1 else np.nan for c in names])
    sizes = np.array([(clusters == c).sum() for c in names])
    raw = float(means.var(ddof=1))
    if not np.isfinite(within).any():          # one unit per persona: no split possible
        return {"personas": len(names), "units_per_persona": float(sizes.mean()), "persona_mean_sd": float(np.sqrt(raw))}
    noise = float(np.nanmean(within / sizes))
    return {"personas": len(names), "units_per_persona": float(sizes.mean()), "mean": float(means.mean()),
            "between_sd": float(np.sqrt(max(raw - noise, 0.0))), "persona_mean_sd": float(np.sqrt(raw)),
            "within_sd": float(np.sqrt(np.nanmean(within))), "noise_share_of_persona_mean_var":
            float(noise / raw) if raw > 0 else float("nan")}


def one_sided_p(draws, margin, higher_is_better=True):
    """Bootstrap p for 'the difference is above the margin' (or below, when
    lower is better). Add-one so p is never 0."""
    d = np.asarray(draws, float)
    d = d[np.isfinite(d)]
    if len(d) == 0:
        return float("nan")
    bad = (d <= margin) if higher_is_better else (d >= margin)
    return float(min(1.0, (bad.sum() + 1) / (len(d) + 1)))


def holm(pvalues):
    """Holm-Bonferroni adjusted p-values, same order as the input."""
    p = np.asarray(pvalues, dtype=float)
    order = np.argsort(p)
    m = len(p)
    adj = np.empty(m)
    running = 0.0
    for rank, i in enumerate(order):
        running = max(running, (m - rank) * p[i])
        adj[i] = min(1.0, running)
    return adj.tolist()


def world_split(diffs_by_world):
    """diffs_by_world: list of arrays of paired differences, one per world.
    Returns the between-world sd of the world means, the mean within-world
    sampling SE, and the share of worlds where the mean difference is > 0."""
    means = np.array([np.mean(d) for d in diffs_by_world])
    ses = np.array([np.std(d, ddof=1) / np.sqrt(len(d)) if len(d) > 1 else np.nan for d in diffs_by_world])
    between = float(np.std(means, ddof=1)) if len(means) > 1 else float("nan")
    return {"worlds": len(means), "mean": float(means.mean()), "between_world_sd": between,
            "sampling_se": float(np.nanmean(ses)), "wins": int((means > 0).sum())}
