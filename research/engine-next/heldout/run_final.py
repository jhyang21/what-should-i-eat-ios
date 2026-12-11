"""The final comparison on the held-out test set. Harness owner and lead only.

    python -I -B heldout/run_final.py PRIVATE_DIR [--engine NAME=path ...] [--jobs N] [--out DIR]

Runs the full tier on the test truth in PRIVATE_DIR/test, with worlds drawn
from the held-out seed in PRIVATE_DIR/heldout_seed.txt, never the dev seed:
first sessions under each of the three time models (section 4, item 4), then
lives. The first run makes the seed file (random, kept private) if it is
missing; later runs reuse it, so a rerun draws the same worlds. Engines run
in their own process, and the runner blocks the whole private folder for
them. Results go to PRIVATE_DIR/final/<part>/ unless --out is given.

Run once per prototype set, after every prototype is frozen (PREREGISTRATION
section 4). Do not tune anything on what it prints. The second truth view
and the seventh family (section 4, item 4) are written after the freeze and
are not here yet.

Guards (amendment 8):
- every --engine must have its folder hash in heldout/frozen_engines.json
  (bench/freeze.py); run from a clean checkout of the frozen commit;
- every start is logged to PRIVATE_DIR/final_runs.jsonl with the engines'
  hashes, the seed's SHA-256 and the output folder, whatever --out says, and
  the run refuses to start once MAX_RUNS starts are logged; the log is the
  record of how many times the test set was looked at.
"""
import argparse
import datetime
import hashlib
import json
import os
import secrets
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)

import run  # noqa: E402
from bench import freeze  # noqa: E402

SEED_FILE = "heldout_seed.txt"
SEED_BYTES = 16                     # 128 random bits: no one can guess or brute-force the worlds
TIME_MODELS = ("fast", "middle", "slow")    # section 4, item 4
LIFE_TIME_MODEL = "middle"                  # lives report learning, not the time-model check
RUN_LOG = "final_runs.jsonl"
# The reviewer's cap (amendment 8): one run, and at most two restarts after a
# crash or a broken machine. Every start counts, finished or not. A fourth
# look needs a new test set, not a change here.
MAX_RUNS = 3


def log_start(private, record):
    path = os.path.join(private, RUN_LOG)
    starts = 0
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            starts = sum(1 for line in f if json.loads(line).get("event") == "start")
    if starts >= MAX_RUNS:
        raise SystemExit(f"{starts} final runs already logged in {RUN_LOG}; the cap is {MAX_RUNS}")
    with open(path, "a", encoding="utf-8") as f:
        f.write(json.dumps(dict(record, event="start", n=starts + 1)) + "\n")
    return starts + 1


def log_end(private, n):
    with open(os.path.join(private, RUN_LOG), "a", encoding="utf-8") as f:
        f.write(json.dumps({"event": "end", "n": n, "time": now()}) + "\n")


def now():
    return datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds")


def world_seed(private):
    path = os.path.join(private, SEED_FILE)
    if not os.path.exists(path):
        with open(path, "w", encoding="utf-8") as f:
            f.write("engine-next-heldout/" + secrets.token_hex(SEED_BYTES) + "\n")
    with open(path, encoding="utf-8") as f:
        return f.read().strip()


def main(argv):
    # Only these options pass: the preregistration fixes everything else.
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0], allow_abbrev=False)
    ap.add_argument("private")
    ap.add_argument("--engine", action="append", default=[])
    ap.add_argument("--jobs")
    ap.add_argument("--out")
    args = ap.parse_args(argv)
    private = os.path.abspath(args.private)
    test = os.path.join(private, "test")
    if not os.path.exists(os.path.join(test, "personas.json")):
        raise SystemExit(f"no test truth in {test} (truth/tools/split_truth.py)")
    engines = []
    for spec in args.engine:
        name, sep, path = spec.partition("=")
        if not sep:
            raise SystemExit(f"--engine wants NAME=path, got {spec!r}")
        entry = freeze.check(path)                  # SystemExit if the folder is not frozen
        engines.append({"name": name, "frozen_as": entry["name"], "commit": entry["commit"], "hash": entry["hash"]})
    out = os.path.abspath(args.out or os.path.join(private, "final"))
    seed = world_seed(private)
    n = log_start(private, {"time": now(), "engines": engines, "out": out,
                            "world_seed_sha256": hashlib.sha256(seed.encode()).hexdigest()})
    extra = [x for e in args.engine for x in ("--engine", e)] + (["--jobs", args.jobs] if args.jobs else [])
    base = ["--truth", test, "--tier", "full", "--world-seed", seed] + extra
    for tm in TIME_MODELS:
        run.main(base + ["--time-model", tm, "--out", os.path.join(out, tm)])
    run.main(base + ["--lives", "--time-model", LIFE_TIME_MODEL, "--out", os.path.join(out, "lives")])
    log_end(private, n)


if __name__ == "__main__":
    main(sys.argv[1:])
