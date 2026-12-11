"""The final comparison on the held-out test set. Harness owner and lead only.

    python -I -B heldout/run_final.py PRIVATE_DIR [--engine NAME ...] [--jobs N] [--out DIR]

Runs the full tier on the test truth in PRIVATE_DIR/test, with worlds drawn
from the held-out seed in PRIVATE_DIR/heldout_seed.txt, never the dev seed:
first sessions under each of the three time models at both noise rates
(section 4, item 4), then lives. Then it writes the single coded verdict
(bench/verdict.py) beside the runs. The first run makes the seed file
(random, kept private) if it is missing; later runs reuse it, so a rerun
draws the same worlds. Engines run in their own process, and the runner
blocks the whole private folder for them. Results go to PRIVATE_DIR/final/
unless --out is given.

--engine names frozen engines (heldout/frozen_engines.json); with none, all
of them run. Run once per prototype set, after every prototype is frozen
(PREREGISTRATION section 4). Do not tune anything on what it prints.

Guards (amendments 8 and 9):
- the harness folder must have no uncommitted change; its commit is logged;
- each engine is checked out from its frozen commit into a new, empty
  folder (never a worktree, so no untracked file can ride along), and its
  folder hash must equal the frozen hash;
- every start is logged to PRIVATE_DIR/final_runs.jsonl with the engines'
  hashes, the harness commit, the seed's SHA-256 and the output folder,
  whatever --out says, and the run refuses to start once MAX_RUNS starts are
  logged; the log is the record of how many times the test set was looked at.
"""
import argparse
import datetime
import hashlib
import json
import os
import secrets
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)

import run  # noqa: E402
from bench import freeze, verdict  # noqa: E402

SEED_FILE = "heldout_seed.txt"
SEED_BYTES = 16                     # 128 random bits: no one can guess or brute-force the worlds
TIME_MODELS = verdict.TIME_MODELS           # section 4, item 4
NOISES = ",".join(verdict.NOISES)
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


def harness_commit(root=ROOT):
    """The commit the harness runs from, or SystemExit if the harness folder
    has any change git can see (modified, staged or untracked)."""
    def g(*a):
        return subprocess.run(["git", *a], cwd=root, capture_output=True, text=True, check=True).stdout
    dirty = g("status", "--porcelain", "--untracked-files=all", "--", ".")
    if dirty.strip():
        raise SystemExit("the harness folder has uncommitted changes; commit them before a final run:\n" + dirty)
    return g("rev-parse", "HEAD").strip()


def checkout(entry, dest):
    """Write the engine folder as committed at entry["commit"] into dest and
    return the entry file's path there; SystemExit unless its hash is the
    frozen one."""
    files = list(freeze.commit_files(entry["commit"], entry["folder"]))
    for rel, data in files:
        path = os.path.join(dest, entry["folder"], rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as f:
            f.write(data)
    h = freeze.digest(freeze.folder_files(os.path.join(dest, entry["folder"])))
    if h != entry["hash"]:
        raise SystemExit(f"engine {entry['name']}: the checkout of {entry['commit'][:7]} hashes to {h}, "
                         f"not the frozen {entry['hash']}")
    return os.path.join(dest, entry["entry"])


def main(argv):
    # Only these options pass: the preregistration fixes everything else.
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0], allow_abbrev=False)
    ap.add_argument("private")
    ap.add_argument("--engine", action="append", default=[], help="a frozen engine's name; default: all")
    ap.add_argument("--jobs")
    ap.add_argument("--out")
    args = ap.parse_args(argv)
    private = os.path.abspath(args.private)
    test = os.path.join(private, "test")
    if not os.path.exists(os.path.join(test, "personas.json")):
        raise SystemExit(f"no test truth in {test} (truth/tools/split_truth.py)")
    listed = {e["name"]: e for e in freeze.frozen()}
    unknown = [n for n in args.engine if n not in listed]
    if unknown:
        raise SystemExit(f"not in heldout/frozen_engines.json: {', '.join(unknown)}")
    entries = [listed[n] for n in (args.engine or listed)]
    commit = harness_commit()
    out = os.path.abspath(args.out or os.path.join(private, "final"))
    work = tempfile.mkdtemp(prefix="wsie-frozen-")
    try:
        paths = {e["name"]: checkout(e, work) for e in entries}
        seed = world_seed(private)
        n = log_start(private, {"time": now(), "harness_commit": commit, "out": out,
                                "engines": [{k: e[k] for k in ("name", "commit", "hash")} for e in entries],
                                "world_seed_sha256": hashlib.sha256(seed.encode()).hexdigest()})
        extra = [x for name, p in paths.items() for x in ("--engine", f"{name}={p}")]
        extra += ["--jobs", args.jobs] if args.jobs else []
        base = ["--truth", test, "--tier", "full", "--world-seed", seed] + extra
        for tm in TIME_MODELS:
            run.main(base + ["--time-model", tm, "--noise", NOISES, "--out", os.path.join(out, tm)])
        run.main(base + ["--lives", "--time-model", LIFE_TIME_MODEL, "--out", os.path.join(out, "lives")])
        verdict.write(out, list(paths), run.NI_MARGIN)
        log_end(private, n)
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main(sys.argv[1:])
