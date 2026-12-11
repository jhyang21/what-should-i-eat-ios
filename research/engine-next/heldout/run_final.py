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
"""
import argparse
import os
import secrets
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)

import run  # noqa: E402

SEED_FILE = "heldout_seed.txt"
SEED_BYTES = 16                     # 128 random bits: no one can guess or brute-force the worlds
TIME_MODELS = ("fast", "middle", "slow")    # section 4, item 4
LIFE_TIME_MODEL = "middle"                  # lives report learning, not the time-model check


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
    out = args.out or os.path.join(private, "final")
    extra = [x for e in args.engine for x in ("--engine", e)] + (["--jobs", args.jobs] if args.jobs else [])
    base = ["--truth", test, "--tier", "full", "--world-seed", world_seed(private)] + extra
    for tm in TIME_MODELS:
        run.main(base + ["--time-model", tm, "--out", os.path.join(out, tm)])
    run.main(base + ["--lives", "--time-model", LIFE_TIME_MODEL, "--out", os.path.join(out, "lives")])


if __name__ == "__main__":
    main(sys.argv[1:])
