"""Means with bootstrap confidence intervals, and paired differences."""
import random


def mean_ci(vals, reps=2000, seed=1, level=0.95):
    if not vals:
        return 0.0, 0.0, 0.0
    rng = random.Random(seed)
    n = len(vals)
    m = sum(vals) / n
    boots = []
    for _ in range(reps):
        boots.append(sum(vals[rng.randrange(n)] for _ in range(n)) / n)
    boots.sort()
    lo = boots[int((1 - level) / 2 * reps)]
    hi = boots[int((1 + level) / 2 * reps) - 1]
    return m, lo, hi


def paired_diff_ci(a, b, reps=2000, seed=1):
    """Mean of a - b over paired samples, with a bootstrap CI."""
    return mean_ci([x - y for x, y in zip(a, b)], reps=reps, seed=seed)


def median(xs):
    s = sorted(xs)
    return s[(len(s) - 1) // 2] if s else 0
