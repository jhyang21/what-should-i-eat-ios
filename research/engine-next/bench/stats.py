"""Statistics used by the harness. numpy only; every draw is seeded.

- weighted_kappa: Cohen's kappa with quadratic weights, for 0-3 grades.
- krippendorff_interval: Krippendorff's alpha, interval metric, any number
  of raters per unit (missing values as None).
- paired_bootstrap: interval for mean(a - b) over paired units, resampling
  units (whole users for long-lived users).
- holm: Holm-Bonferroni step-down adjusted p-values.
- world_split: total variance of a paired difference split into the part
  between user-model worlds and the part from sampling inside worlds.
"""
import numpy as np

BOOTSTRAP_REPS = 2000   # 2,000 resamples: percentile CI endpoints stable to about 0.1 point at n >= 1,000
CI_LEVEL = 0.95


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
