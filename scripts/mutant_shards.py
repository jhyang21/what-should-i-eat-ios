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

The recorded seconds are what `recorded` gives for the nights stored in
scripts/mutant-nights.json (test_safety_mutants.py). To print the entry's
numbers and its runnerMarginWhy, after storing a night from its downloaded
result files when one is given:

    python -I -B scripts/mutant_shards.py [--store RUN_ID RESULTS_DIR]
"""

import argparse
import json
import math
import statistics
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import strict_json  # noqa: E402

SLOW_RATIO = 2
NIGHTS = HERE / "mutant-nights.json"
SPEC = HERE.parent / "Packages" / "WSIEKit" / "safety-mutants.json"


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


def measured_ids(nights):
    return {i for shards in nights.values() for _, by_id in shards for i in by_id}


def recorded(nights, known_slow):
    """The seconds to record: the largest that `measure` gives for any of the
    nights. A mutant slow on one night, or in `known_slow` (the entry's
    slowMutants), is not an ordinary one on any. A known one that no night
    has run keeps its seconds."""
    unmeasured = {i: s for i, s in known_slow.items() if i not in measured_ids(nights)}
    slow = set(known_slow)
    while True:
        out = {"secondsPerMutant": 1, "startupSeconds": 0, "slowMutants": unmeasured}
        for shards in nights.values():
            out = larger(out, measure(shards, slow))
        if set(out["slowMutants"]) <= slow:
            return out
        slow |= set(out["slowMutants"])


def unrecorded_slow(by_id, nightly, measured):
    """The seconds to record for each mutant of one local run that no stored
    night has run (`measured` holds those), that is not in slowMutants, and
    that took SLOW_RATIO times the run's fastest ordinary mutant or more; None
    when such a mutant has no other ordinary one to be compared with. The
    nights judge the rest: they decide what the entry holds for them."""
    ordinary = {i: s for i, s in by_id.items() if i not in nightly["slowMutants"]}
    new = set(ordinary) - set(measured)
    if new and len(ordinary) < 2:
        return None
    fastest = max(1, min(ordinary.values(), default=1))
    return {i: math.ceil(s / fastest * nightly["secondsPerMutant"])
            for i, s in ordinary.items() if i in new and s >= SLOW_RATIO * fastest}


def margin_why(nights, nightly):
    """The entry's runnerMarginWhy: how far the nights' runners were from
    their night's average, and what the recorded seconds with the margin cover."""
    margin, startup = nightly["runnerMargin"], nightly["startupSeconds"]
    speeds, startups, times = [], [], []
    for shards in nights.values():
        ordinary = [statistics.median_low(own) for _, by_id in shards
                    if (own := [s for i, s in by_id.items() if i not in nightly["slowMutants"]])]
        speeds += [m / statistics.mean(ordinary) for m in ordinary]
        startups += [total - sum(by_id.values()) for total, by_id in shards]
        times += [s / cost(i, nightly) for _, by_id in shards for i, s in by_id.items()]
    over = [t / (1 + margin) - 1 for t in times if t > 1 + margin]
    covered = sum(s <= startup * (1 + margin) for s in startups)
    return (f"Hosted runners differ. Over the {len(nights)} stored nights, a shard's ordinary mutant took from "
            f"{min(speeds):.2f} to {max(speeds):.2f} times its night's average, and the longest start-up was "
            f"{max(startups)} s against a recorded {startup} s. With {margin}, the seconds here cover {covered} of the "
            f"{len(startups)} start-ups and {len(times) - len(over)} of the {len(times)} mutant times; the largest "
            f"excess was {math.ceil(max(over, default=0) * 100)} percent.")


def read_night(folder, ids):
    """One night from its shards' result files, in `folder` or in a folder
    each; ValueError unless every shard finished and caught each of `ids` once."""
    files = [json.loads(path.read_text(encoding="utf-8")) for path in sorted(Path(folder).rglob("mutants-*.json"))]
    if not all(f["finished"] for f in files):
        raise ValueError(f"{folder} holds a shard that did not finish")
    if not all(r["result"] == "caught" for f in files for r in f["results"]):
        raise ValueError(f"{folder} holds a mutant that was not caught, so its seconds may not be a full run's")
    if sorted(r["id"] for f in files for r in f["results"]) != sorted(ids):
        raise ValueError(f"{folder} does not hold each mutant of the spec once: a shard's file is missing, "
                         "or the spec has changed since that run")
    return [[f["seconds"], {r["id"]: r["seconds"] for r in f["results"]}] for f in files]


def main():
    ap = argparse.ArgumentParser(description="Print what the nightly entry must say of the stored nights.")
    ap.add_argument("--store", nargs=2, metavar=("RUN_ID", "RESULTS_DIR"), help="store this night first")
    args = ap.parse_args()
    spec = strict_json.read(SPEC)
    nights = strict_json.read(NIGHTS)
    if args.store:
        run, folder = args.store
        nights[run] = read_night(folder, [m["id"] for m in spec["mutants"]])
        shards = ",\n".join(f' "{r}": [\n' + ",\n".join(f"  {json.dumps(s)}" for s in night) + "\n ]"
                            for r, night in sorted(nights.items()))
        NIGHTS.write_text(f"{{\n{shards}\n}}\n", encoding="utf-8", newline="\n")
    seconds = recorded(nights, spec["nightly"]["slowMutants"])
    print(json.dumps(seconds, indent=2), margin_why(nights, {**spec["nightly"], **seconds}), sep="\n")


if __name__ == "__main__":
    main()
