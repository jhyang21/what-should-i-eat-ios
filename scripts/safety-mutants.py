"""Fault injection for the restriction path.

Applies each one-line fault in Packages/WSIEKit/safety-mutants.json on its
own, runs `swift test` (less the suites the file skips), records which
tests failed, and restores the file. The gate: every mutant is caught by a
named failing test, with no crash. A crash is not a catch: it ends the run,
so it hides which check, if any, would have seen the fault. A mutant that
does not compile is a broken mutant, not a catch.

    python -I scripts/safety-mutants.py [--only ID ...] [--touching PATH ...] [--shard K[/N]] [--out results.json]

--touching keeps the mutants whose file is one of PATH or lies under a PATH
folder (with or without a trailing slash); paths may start at the repo or at
Packages/WSIEKit. --only or --touching with no value is an error, not a full
run (an empty `git diff` must not start a two-hour run); the full set is the
form with no flags. While working, run the mutants on the files you changed:

    python -I scripts/safety-mutants.py --touching $(git diff --name-only main)

A --touching run also fails when a mutant that no stored night has run
(scripts/mutant-nights.json) took twice the time of the run's fastest ordinary
one or more and slowMutants in the "nightly" entry does not hold its seconds,
and prints the seconds to record; the nightly split needs them.

The full set runs each night on main (.github/workflows/mutants.yml), so
no full local run is needed before a pull request. The nightly workflow
splits the set into the shard count in the spec's "nightly" entry, which
also holds the mutant step's time limit:
--nightly-plan prints both for the workflow, and --shard K keeps the K-th
shard, counted from 1 (scripts/mutant_shards.py splits the set by the
mutants' recorded seconds). --shard K/N uses N shards instead of the spec's
count. The shard is taken from the
selected set, so --touching with --shard splits a change's mutants the same
way. With --event, --head and --last, --nightly-plan also prints whether
the night runs (see nightly_runs).

--out is rewritten after each mutant, so a run stopped at its time limit
keeps the results so far: it holds the results, the seconds since the run
started and whether the run finished, which only the last write after the
last mutant sets (scripts/mutant-report.py reads it). A selection with no
mutant writes a finished, empty file, so it never reads as a run that did
not finish.

Run it from any folder. It edits files in place and restores them; do not
edit, stage or commit the package while it runs. While a mutant is applied
the file Packages/WSIEKit/.safety-mutant.lock (gitignored) holds its id and
the file's original text. A killed run (TerminateProcess on Windows runs no
cleanup) leaves the lock behind; the next run refuses to start until

    python -I scripts/safety-mutants.py --restore

writes the original back. The lock is written whole (a temporary file,
then a rename); a run killed before the rename leaves only the temporary
file, which also blocks the next run and which --restore deletes. If the
lock still cannot be read, --restore says how to check the tree and delete
it by hand. CI fails on a committed mutant: the catalogue
job's test_safety_mutants.py checks every find text in the tree
(test_shipped_mutants_are_not_stale).
"""

import argparse
import json
import os
import re
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "scripts"))
import mutant_shards  # noqa: E402
import strict_json  # noqa: E402
PKG = os.path.join(ROOT, "Packages", "WSIEKit")
FAILED_TEST = re.compile(r"[×✘] Test (\S+?)\(.*?\) (?:recorded an issue|failed)")
# A crash ends the test process before it names a failing test.
# "Fatal error" is the Swift trap message; a stack trace ends in
# RtlUserThreadStart on Windows and in "Crash" or "Signal" lines elsewhere.
CRASH = re.compile(r"(Fatal error: [^\r\n]*|RtlUserThreadStart|Received signal \d+|signal code \d+)")


def test_command(skips):
    if os.name == "nt":
        cmd = ["cmd", "/c", os.path.join(ROOT, "scripts", "swiftw.cmd"), "test"]
    else:
        cmd = ["swift", "test"]
    for s in skips:
        cmd += ["--skip", s]
    return cmd


def run_tests(skips):
    p = subprocess.run(test_command(skips), cwd=PKG, capture_output=True, text=True,
                       encoding="utf-8", errors="replace")
    out = p.stdout + p.stderr
    failed = sorted(set(FAILED_TEST.findall(out)))
    compiled = "Build complete!" in out
    crash = sorted(set(CRASH.findall(out)))
    return p.returncode, failed, crash, compiled, out


PKG_DIR = "Packages/WSIEKit"
# A GitHub-hosted job stops at 360 minutes; the job's limit is the mutant
# step's plus JOB_EXTRA_MINUTES (checkout, the Python install, the upload).
JOB_EXTRA_MINUTES = 15
MAX_STEP_MINUTES = 360 - JOB_EXTRA_MINUTES
LOCK = os.path.join(PKG, ".safety-mutant.lock")


def write_lock(lock, m, original):
    """Records the applied mutant and its file's original text. The lock is
    written to a temporary file and then renamed, so a run killed while
    writing it leaves no lock or a whole one, never a torn one."""
    tmp = lock + ".tmp"
    with open(tmp, "w", encoding="utf-8", newline="") as f:
        json.dump({"id": m["id"], "file": m["file"], "original": original}, f)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, lock)


class LockError(Exception):
    pass


def leftover(lock):
    """Why a run may not start: a lock or a half-written lock left by a
    killed run; None when there is neither."""
    for p in (lock, lock + ".tmp"):
        if os.path.exists(p):
            return f"{p} exists: a killed run left it; run with --restore first"
    return None


def restore(lock, pkg):
    """Writes back the file a killed run left mutated and removes the lock;
    returns the mutant id, or None when there is no lock. A half-written
    lock (lock + ".tmp") is removed: a run applies its mutant only after
    the rename, so none is applied for it. A lock it cannot read raises
    LockError with what to do."""
    if os.path.exists(lock + ".tmp"):
        os.remove(lock + ".tmp")
    if not os.path.exists(lock):
        return None
    try:
        with open(lock, encoding="utf-8", newline="") as f:
            held = json.load(f)
        path, original, mid = held["file"], held["original"], held["id"]
    except (OSError, ValueError, KeyError, TypeError) as e:
        raise LockError(
            f"{lock} cannot be read ({e}). A run writes the lock whole before it applies the mutant, so this lock "
            f"did not come from a finished write: check that `git diff -- {PKG_DIR}` shows no mutant (restore any "
            f"mutated file with `git checkout -- <file>`), then delete the lock by hand.") from e
    with open(os.path.join(pkg, path), "w", encoding="utf-8", newline="") as f:
        f.write(original)
    os.remove(lock)
    return mid


def package_path(path):
    """`path` relative to Packages/WSIEKit, with forward slashes and no
    trailing slash; "" for the package folder itself."""
    p = path.replace("\\", "/").rstrip("/")
    while p.startswith("./"):
        p = p[2:]
    if p in (".", PKG_DIR):
        return ""
    return p[len(PKG_DIR) + 1:] if p.startswith(PKG_DIR + "/") else p


def check_spec(spec):
    """The spec's own rules; a list of problems, empty when it is sound."""
    problems = []
    ids = [m["id"] for m in spec["mutants"]]
    if len(ids) != len(set(ids)):
        problems.append("duplicate mutant ids")
    # Only a test that states a spec rule may catch a mutant; each skip
    # says why it fails that test.
    unexplained = [s for s in spec["skip"] + spec["skipForData"] if not spec.get("skipReasons", {}).get(s)]
    if unexplained:
        problems.append(f"skips without a reason in skipReasons: {unexplained}")
    # A fault no test can see on today's code and data is listed with the
    # reason, never left in the run to fail the gate or dropped silently.
    for k, why in spec.get("equivalent", {}).items():
        if not why:
            problems.append(f"equivalent {k} has no reason")
        if k in ids:
            problems.append(f"{k} is both a mutant and equivalent")
    return problems + nightly_problems(spec)


def nightly_problems(spec):
    """The nightly entry's problems: a shard count that leaves no shard
    empty and is enough for the recorded seconds, a time limit a hosted job
    can hold, and the reasons."""
    nightly = spec.get("nightly")
    if nightly is None:
        return ["no nightly entry"]
    if not isinstance(nightly, dict):
        return ["nightly must be an object"]

    def whole(v, top):
        return isinstance(v, int) and not isinstance(v, bool) and 1 <= v <= top
    problems = []
    if not whole(nightly.get("shards"), len(spec["mutants"])):
        problems.append(f"nightly shards must be a whole number from 1 to {len(spec['mutants'])}, the mutant count")
    if not whole(nightly.get("timeoutMinutes"), MAX_STEP_MINUTES):
        problems.append(f"nightly timeoutMinutes must be a whole number from 1 to {MAX_STEP_MINUTES}")
    for name in ("secondsPerMutant", "startupSeconds"):
        if not whole(nightly.get(name), MAX_STEP_MINUTES * 60):
            problems.append(f"nightly {name} must be a whole number of seconds, 1 or more")
    ids = [m["id"] for m in spec["mutants"]]
    slow = nightly.get("slowMutants")
    if not isinstance(slow, dict) or not all(whole(s, MAX_STEP_MINUTES * 60) for s in slow.values()):
        problems.append("nightly slowMutants must give each slow mutant's id its seconds")
    elif not set(slow) <= set(ids):
        problems.append(f"nightly slowMutants names no mutant: {sorted(set(slow) - set(ids))}")
    elif set(slow) == set(ids):
        problems.append("nightly slowMutants leaves no ordinary mutant to measure")
    margin = nightly.get("runnerMargin")
    if isinstance(margin, bool) or not isinstance(margin, (int, float)) or not 0 < margin < 1:
        problems.append("nightly runnerMargin must be a share between 0 and 1")
    for name in ("why", "runnerMarginWhy", "refresh"):
        if not nightly.get(name):
            problems.append(f"nightly has no {name}")
    if problems:
        return problems
    need = mutant_shards.needed_shards(ids, nightly)
    if need is None:
        return ["nightly: no shard count is enough; one mutant alone is planned past "
                f"{mutant_shards.warn_seconds(nightly)} s"]
    if nightly["shards"] < need:
        return [f"nightly shards is {nightly['shards']}, but {len(ids)} mutants at the recorded seconds need {need}"]
    return []


def parse_shard(text, default_n):
    """(k, n) from "K" (n from the spec) or "K/N"."""
    k, slash, n = text.partition("/")
    try:
        return int(k), int(n) if slash else default_n
    except ValueError:
        raise ValueError(f"--shard takes K or K/N, not {text!r}") from None


def shard(mutants, k, n, nightly):
    """Shard k of n, counted from 1, in the spec's order; each mutant is in
    exactly one shard."""
    if not 1 <= k <= n:
        raise ValueError(f"shard {k} is not one of 1 to {n}")
    chosen = set(mutant_shards.split([m["id"] for m in mutants], n, nightly)[k - 1])
    return [m for m in mutants if m["id"] in chosen]


def nightly_runs(event, head, last):
    """Whether the night runs: a manual run always; a scheduled one unless
    main's head is `last`, the last successful run's commit. An empty `last`
    (no successful run yet, or the workflow could not look it up) runs: a
    failed lookup must not skip the safety check."""
    return event != "schedule" or not last or last != head


def nightly_plan(spec, event="workflow_dispatch", head="", last=""):
    """The workflow's outputs: whether to run, the shard list, the mutant
    step's limit and the job's."""
    n, minutes = spec["nightly"]["shards"], spec["nightly"]["timeoutMinutes"]
    return [f"run={str(nightly_runs(event, head, last)).lower()}",
            f"shards={json.dumps(list(range(1, n + 1)))}", f"timeout={minutes}",
            f"jobTimeout={minutes + JOB_EXTRA_MINUTES}"]


def write_results(path, results, started, finished):
    """Writes the --out file whole (a temporary file, then a rename)."""
    with open(path + ".tmp", "w", encoding="utf-8") as f:
        json.dump({"finished": finished, "seconds": round(time.time() - started), "results": results}, f, indent=1)
    os.replace(path + ".tmp", path)


def located(text, m):
    """`m`'s find and replace in the line endings of `text`."""
    find, replace = m["find"], m["replace"]
    if "\r\n" in text:
        find, replace = find.replace("\n", "\r\n"), replace.replace("\n", "\r\n")
    return find, replace


def stale(spec, read):
    """Mutants whose find text is not in its file exactly once.

    Checked for every mutant before the baseline, so a stale mutant stops
    the run at once instead of reading as missed or caught. `read(file)`
    gives a file's text."""
    problems = []
    for m in spec["mutants"]:
        text = read(m["file"])
        find, replace = located(text, m)
        n = text.count(find)
        if n == 1:
            continue
        if n == 0 and replace in text:
            problems.append(f"{m['id']} is still applied in {m['file']}; restore the file first")
        else:
            problems.append(f"{m['id']}: find occurs {n} times in {m['file']}")
    return problems


def select(spec, only=None, touching=None):
    """The mutants to run: by id (`only`), by file (`touching`), or all when
    both are None. A flag given with no values is an error, so an empty
    `git diff` never turns into a full run."""
    for flag, values in (("--only", only), ("--touching", touching)):
        if values is not None and not values:
            raise ValueError(f"{flag} needs at least one value; run with no flags for the full set")
    ids = {m["id"] for m in spec["mutants"]}
    unknown = [i for i in only or [] if i not in ids]
    if unknown:
        raise ValueError(f"unknown mutant ids: {unknown}")
    paths = [package_path(p) for p in touching or []]

    def touched(f):
        return any(p == "" or f == p or f.startswith(p + "/") for p in paths)
    return [m for m in spec["mutants"]
            if (only is None or m["id"] in only) and (touching is None or touched(m["file"]))]


def slow_report(results, nightly, measured):
    """(whether each new slow mutant of a --touching run is recorded, the lines to print)."""
    times = {r["id"]: r["seconds"] for r in results if r["result"] == "caught"}
    slow = mutant_shards.unrecorded_slow(times, nightly, measured)
    if slow is None:
        return True, ["new mutant's time not judged: no other ordinary mutant was caught; run it with --touching a file "
                      "that has one"]
    return not slow, [f"{i} took {mutant_shards.SLOW_RATIO} times an ordinary mutant's time or more: record "
                      f"\"{i}\": {s} in nightly.slowMutants of safety-mutants.json" for i, s in slow.items()]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", nargs="*")
    ap.add_argument("--touching", nargs="*")
    ap.add_argument("--shard", metavar="K[/N]")
    ap.add_argument("--out")
    ap.add_argument("--restore", action="store_true")
    ap.add_argument("--nightly-plan", action="store_true")
    ap.add_argument("--event", default="workflow_dispatch", help="with --nightly-plan: the workflow's event")
    ap.add_argument("--head", default="", help="with --nightly-plan: the commit to test")
    ap.add_argument("--last", default="", help="with --nightly-plan: the last successful run's commit, or empty")
    args = ap.parse_args()
    if args.restore:
        try:
            held = restore(LOCK, PKG)
        except LockError as e:
            sys.exit(str(e))
        print(f"restored {held}" if held else "no mutant is applied")
        return
    spec = strict_json.read(os.path.join(PKG, "safety-mutants.json"))
    measured = mutant_shards.measured_ids(strict_json.read(mutant_shards.NIGHTS))
    problems = check_spec(spec)
    if problems:
        sys.exit("; ".join(problems))
    if args.nightly_plan:
        print("\n".join(nightly_plan(spec, args.event, args.head, args.last)))
        return
    why = leftover(LOCK)
    if why:
        sys.exit(why)
    try:
        selected = select(spec, args.only, args.touching)
        mutants = selected
        if args.shard is not None:
            mutants = shard(selected, *parse_shard(args.shard, spec["nightly"]["shards"]), spec["nightly"])
    except ValueError as e:
        sys.exit(str(e))
    if not mutants:
        # A shard with nothing to run still writes a finished result file,
        # so an empty shard never reads as one that did not finish.
        if args.out:
            write_results(args.out, [], time.time(), True)
        print(f"shard {args.shard} has no mutant" if selected else "no mutant targets these files")
        return

    # A killed run can leave a fault in place, and an edit can leave a
    # mutant's find text behind; refuse to start on either.
    def read(file):
        with open(os.path.join(PKG, file), encoding="utf-8", newline="") as f:
            return f.read()
    problems = stale(spec, read)
    if problems:
        sys.exit("stale mutants:\n  " + "\n  ".join(problems))

    run_started = time.time()
    code, failed, _, _, out = run_tests(spec["skip"])
    if code != 0:
        print(out[-4000:])
        sys.exit(f"baseline fails ({failed}); fix the tests before injecting faults")
    print(f"baseline passes; {len(mutants)} mutants")

    results = []
    for m in mutants:
        path = os.path.join(PKG, m["file"])
        with open(path, encoding="utf-8", newline="") as f:
            original = f.read()
        find, replace = located(original, m)
        if original.count(find) != 1:  # a file changed during the run
            sys.exit(f"{m['id']}: find text changed in {m['file']} during the run")
        skips = spec["skip"] + (spec["skipForData"] if m["file"].startswith("Catalogue/") else [])
        started = time.time()
        write_lock(LOCK, m, original)
        try:
            with open(path, "w", encoding="utf-8", newline="") as f:
                f.write(original.replace(find, replace))
            code, failed, crash, compiled, out = run_tests(skips)
        finally:
            restore(LOCK, PKG)
        if not compiled:
            result = "does not compile"
        elif crash:
            result = "crash"
        elif code != 0 and failed:
            result = "caught"
        elif code != 0:
            result = "test run failed without a named test"
        else:
            result = "MISSED"
        entry = {"id": m["id"], "result": result, "failedTests": failed, "crash": crash,
                 "seconds": round(time.time() - started)}
        if result != "caught":
            entry["outputTail"] = out[-3000:]
        results.append(entry)
        if args.out:
            write_results(args.out, results, run_started, False)
        print(f"{m['id']}: {result} {failed or crash}", flush=True)
    if args.out:
        write_results(args.out, results, run_started, True)

    caught = sum(r["result"] == "caught" for r in results)
    print(f"{caught}/{len(results)} caught")
    times_ok = True
    if args.touching:
        times_ok, lines = slow_report(results, spec["nightly"], measured)
        for line in lines:
            print(line)
    sys.exit(0 if caught == len(results) and times_ok else 1)


if __name__ == "__main__":
    main()
