"""The nightly mutant run's split and the shard count it needs.

safety-mutants.py splits the set and checks the count with this module;
mutant-report.py measures a night with it. The numbers live in "nightly" in
Packages/WSIEKit/safety-mutants.json and are seconds on a runner of the
night's average speed:

- secondsPerMutant: an ordinary mutant, compile and test run.
- startupSeconds: a shard's first build and its run without a mutant.
- slowMutants: each mutant that takes SLOW_RATIO times an ordinary one or
  more, with its own seconds.
- runnerMargin: the share added to all of them, since a hosted runner can be
  that much slower than the average.

A shard's planned seconds are its start-up and its mutants, with the margin.
The count is enough when no shard is planned past warn_seconds.
"""

import math
import statistics

SLOW_RATIO = 2


def fail_seconds(nightly):
    """Half the step's limit: a shard past it fails the report job."""
    return nightly["timeoutMinutes"] * 60 // 2


def warn_seconds(nightly):
    """Three quarters of fail_seconds: a shard past it gets a warning."""
    return fail_seconds(nightly) * 3 // 4


def cost(i, nightly):
    return nightly["slowMutants"].get(i, nightly["secondsPerMutant"])


def split(ids, n, nightly):
    """The ids of each of n shards: the costliest first, each to the shard
    with the least so far, so a slow mutant's shard takes fewer others. The
    same input always gives the same shards."""
    shards, load = [[] for _ in range(n)], [0] * n
    for i in sorted(ids, key=lambda i: -cost(i, nightly)):
        k = load.index(min(load))
        shards[k].append(i)
        load[k] += cost(i, nightly)
    return shards


def planned_seconds(ids, n, nightly):
    """The planned seconds of the longest of n shards."""
    longest = max(sum(cost(i, nightly) for i in s) for s in split(ids, n, nightly))
    return math.ceil((nightly["startupSeconds"] + longest) * (1 + nightly["runnerMargin"]))


def needed_shards(ids, nightly):
    """The smallest count that is enough, or None when none is: one mutant
    alone is then planned past warn_seconds."""
    return next((n for n in range(1, len(ids) + 1)
                 if planned_seconds(ids, n, nightly) <= warn_seconds(nightly)), None)


def larger(nightly, measured):
    """The entry with the larger of its own and the measured seconds, so one
    fast night never argues for fewer shards."""
    slow = {i: max(cost(i, nightly), cost(i, measured)) for i in {**nightly["slowMutants"], **measured["slowMutants"]}}
    return dict(nightly, slowMutants=slow, **{k: max(nightly[k], measured[k])
                                              for k in ("secondsPerMutant", "startupSeconds")})


def measure(shards, recorded_slow):
    """The three measured numbers of a night that ran every mutant. `shards`
    holds (seconds, {mutant id: seconds}) for each shard. A shard's ordinary
    mutant is the lower median of those not in `recorded_slow`, which also
    gives its runner's speed against the night's average; a shard with only
    slow mutants shows neither, so its mutants keep their own seconds."""
    ran, slow = [], {}
    for total, by_id in shards:
        ordinary = [s for i, s in by_id.items() if i not in recorded_slow]
        if ordinary:
            ran.append((total, by_id, max(1, statistics.median_low(ordinary))))
        else:
            slow.update(by_id)
    usual = statistics.mean(m for _, _, m in ran)
    return {
        "secondsPerMutant": math.ceil(usual),
        "startupSeconds": math.ceil(statistics.mean(max(0, total - sum(by_id.values())) for total, by_id, _ in ran)),
        "slowMutants": {**slow, **{i: math.ceil(s / m * usual) for _, by_id, m in ran
                                   for i, s in sorted(by_id.items()) if s >= SLOW_RATIO * m}},
    }
