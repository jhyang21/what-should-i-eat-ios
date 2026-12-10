"""Means with 95% intervals over independent users (normal approximation;
users are the unit, so sessions inside one life are not treated as
independent)."""

from __future__ import annotations

import math


def mean_ci(xs):
    xs = [x for x in xs if x is not None]
    n = len(xs)
    if n == 0:
        return (float("nan"), float("nan"), 0)
    m = sum(xs) / n
    if n < 2:
        return (m, float("nan"), n)
    v = sum((x - m) ** 2 for x in xs) / (n - 1)
    return (m, 1.96 * math.sqrt(v / n), n)


def fmt(ci, scale=100.0, digits=1):
    m, h, n = ci
    return "%.*f ± %.*f" % (digits, m * scale, digits, h * scale)


def pool_map(fn, items, processes=None):
    """Map over a process pool; falls back to a loop for one process."""
    import os

    procs = processes if processes is not None else int(os.environ.get("WSIE_PROCS", "12"))
    if procs <= 1 or len(items) <= 1:
        return [fn(x) for x in items]
    import multiprocessing as mp

    with mp.get_context("spawn").Pool(procs) as pool:
        return pool.map(fn, items, chunksize=max(1, len(items) // (procs * 4)))
