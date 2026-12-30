"""Builds the nightly mutant run's report from the shards' result files.

    python -I -B scripts/mutant-report.py RESULTS_DIR --sha SHA --run-url URL --body FILE
        [--summary FILE] [--outputs FILE]

Reads every *.json file in RESULTS_DIR (each one shard's `--out` file from
safety-mutants.py: whether the shard finished, its seconds so far and its
results) and writes the issue text to --body and, with --summary, a table
of each shard's time to that file (the job summary). Nothing from a test
log reaches either: an entry is used only when its id is a mutant in
Packages/WSIEKit/safety-mutants.json, its result is one of the runner's
fixed results and each failed test is a plain identifier; any other entry
counts as unreadable and only its file name is shown. Every mutant must
have exactly one readable result, and every shard (mutants-1.json to
mutants-N.json, N from the spec's "nightly" entry) a file that says it
finished: a shard cancelled or stopped at its time limit "did not finish",
so the run is never "every mutant caught".

A shard that took more than half the mutant step's limit (the nightly
entry's timeoutMinutes) is named in the summary, and --outputs (the step's
$GITHUB_OUTPUT) gets `slow=true`, so the workflow can fail a check of its
own without changing the verdict. A night that ran every mutant is also
measured. The summary gives its seconds and the shard count needed for the
larger of these and the nightly entry's (scripts/mutant_shards.py). When
that count is above the entry's, or a shard passed three quarters of the
half, the script warns with the count, in the summary and as a workflow
warning. --outputs also gets `caughtAll` and `title`, the issue title. The
title and the body's first line count the
mutants that ran apart from those that did not: a night whose shards all
died says "did not finish (0 of N ran)", never that N mutants were missed.

Exit status: 0 when every mutant was caught, 1 when not, 2 on bad usage,
3 when the script itself failed. Only 0 and 1 are verdicts.
"""

import argparse
import json
import os
import re
import sys
import traceback

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import mutant_shards  # noqa: E402
SPEC = os.path.join(HERE, "..", "Packages", "WSIEKit", "safety-mutants.json")
RESULTS = ("caught", "MISSED", "crash", "does not compile", "test run failed without a named test")
KEYS = {"id", "result", "failedTests", "crash", "seconds", "outputTail"}
FILE_KEYS = {"finished", "seconds", "results"}
TEST_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]{0,99}")
SHA = re.compile(r"[0-9a-f]{40}")
RUN_URL = re.compile(r"https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/actions/runs/[0-9]+")
FILE_NAME = re.compile(r"mutants-[0-9]{1,3}\.json")
MAX_JOB_SECONDS = 360 * 60
CAUGHT_ALL, NOT_CAUGHT, BAD_USAGE, OWN_FAILURE = 0, 1, 2, 3


def seconds(v):
    return isinstance(v, int) and not isinstance(v, bool) and 0 <= v <= MAX_JOB_SECONDS


def readable(e, ids):
    """Whether a result entry may reach the report: known id, fixed result, identifier test names."""
    return (isinstance(e, dict) and set(e) <= KEYS and isinstance(e.get("id"), str) and e["id"] in ids
            and e.get("result") in RESULTS
            and isinstance(e.get("failedTests"), list)
            and all(isinstance(t, str) and TEST_NAME.fullmatch(t) for t in e["failedTests"])
            and seconds(e.get("seconds")))


def collect(results_dir, ids):
    """(results by id, ids reported more than once, unreadable file names,
    {file name: (finished, seconds, {id: seconds})} for each readable file)."""
    by_id, twice, unreadable, files = {}, set(), [], {}
    for name in sorted(os.listdir(results_dir)):
        if not name.endswith(".json"):
            continue
        shown = name if FILE_NAME.fullmatch(name) else "(a result file)"
        try:
            with open(os.path.join(results_dir, name), encoding="utf-8") as f:
                data = json.load(f)
        except (OSError, ValueError, RecursionError):
            data = None
        if not (isinstance(data, dict) and set(data) == FILE_KEYS and isinstance(data["finished"], bool)
                and seconds(data["seconds"]) and isinstance(data["results"], list)):
            unreadable.append(shown)
            continue
        took = {}
        files[shown] = (data["finished"], data["seconds"], took)
        for e in data["results"]:
            if not readable(e, ids):
                unreadable.append(shown)
                continue
            if e["id"] in by_id:
                twice.add(e["id"])
            by_id[e["id"]] = e
            took[e["id"]] = e["seconds"]
    return by_id, twice, sorted(set(unreadable)), files


def counts(n, ran, caught, did_not_run, twice):
    """The headline's counts: what ran and what it found, then what did not run."""
    if ran == 0 and not twice:
        return f"did not finish: 0 of {n} mutants ran"
    parts = [f"{caught} of {n} mutants caught"]
    if ran - caught:
        parts.append(f"{ran - caught} not caught")
    if did_not_run:
        parts.append(f"{did_not_run} did not run")
    if twice:
        parts.append(f"{twice} reported more than once")
    return ", ".join(parts)


def title(n, ran, caught, did_not_run, twice, ok):
    """The issue title. It agrees with counts(): a night where nothing ran
    says it did not finish, and is never called a miss; a mutant reported
    more than once ran, so its night is not called unfinished."""
    if ok:
        return "Nightly mutant run: every mutant caught"
    if ran == 0 and not twice:
        return f"Nightly mutant run: did not finish (0 of {n} ran)"
    faults = [(c, what) for c, what in ((ran - caught, "not caught"), (twice, "reported more than once"),
                                        (did_not_run, "did not run")) if c]
    if not faults:
        return "Nightly mutant run: results incomplete"
    if faults == [(did_not_run, "did not run")]:
        return f"Nightly mutant run: did not finish ({ran} of {n} ran, all caught)"
    *rest, (c, what) = faults
    return "Nightly mutant run: " + ", ".join([f"{k} {w}" for k, w in rest] + [f"{c} of {n} {what}"])


def timing(spec, files, slow):
    """(the night's measured seconds and the shard count they need, a warning
    or None). The count is from the larger of these and the entry's seconds."""
    nightly, ids = spec["nightly"], [m["id"] for m in spec["mutants"]]
    shards = [(s, took) for _, s, took in files.values()]
    if {i for _, took in shards for i in took} == set(ids):
        measured = mutant_shards.measure(shards, nightly["slowMutants"])
        line = f"Measured: {json.dumps(measured)}. With the larger of these and the recorded seconds"
        nightly = mutant_shards.larger(nightly, measured)
    else:
        line = "Not measured: the night did not run every mutant. With the recorded seconds"
    need = mutant_shards.needed_shards(ids, nightly)
    count = (f"the rule needs {need} shards, the nightly entry has {nightly['shards']}" if need else
             "no shard count is enough, since one mutant alone is too slow")
    near = sorted(n for n, (_, s, _) in files.items() if s > mutant_shards.warn_seconds(nightly) and n not in slow)
    faults = []
    if slow:
        faults.append(f"{', '.join(slow)} took more than half the mutant step's limit ({nightly['timeoutMinutes']} min)")
    if near:
        faults.append(f"{', '.join(near)} passed {mutant_shards.warn_seconds(nightly)} s")
    if need is None or need > nightly["shards"]:
        faults.append("the nightly entry has too few shards")
    warning = (f"{'; '.join(faults)}: {count}. See refresh in the nightly entry of "
               "Packages/WSIEKit/safety-mutants.json.") if faults else None
    return f"{line}, {count}.", warning


def report(spec, results_dir, sha, run_url):
    """(issue text, summary text, every mutant caught, a shard passed half its
    limit, issue title, timing warning or None)."""
    ids = [m["id"] for m in spec["mutants"]]
    by_id, twice, unreadable, files = collect(results_dir, set(ids))
    expected = [f"mutants-{k}.json" for k in range(1, spec["nightly"]["shards"] + 1)]
    unfinished = [n for n in expected if not files.get(n, (False,))[0]]
    slow = sorted(n for n, (_, s, _) in files.items() if s > mutant_shards.fail_seconds(spec["nightly"]))
    rows = []
    for i in ids:
        if i in twice:
            rows.append((i, "reported more than once", []))
        elif i not in by_id:
            rows.append((i, "no result (its shard did not finish)", []))
        elif by_id[i]["result"] != "caught":
            rows.append((i, by_id[i]["result"], by_id[i]["failedTests"]))
    ran_results = [by_id[i]["result"] for i in ids if i in by_id and i not in twice]
    caught = ran_results.count("caught")
    did_not_run = sum(1 for i in ids if i not in by_id)
    ok = not rows and not unreadable and not unfinished
    head = counts(len(ids), len(ran_results), caught, did_not_run, len(twice))
    lines = [f"Nightly mutant run on {sha}: {head}.", "", f"Run: {run_url}", ""]
    if rows:
        lines += ["| Mutant | Result | Failed tests |", "|---|---|---|"]
        lines += [f"| `{i}` | {r} | {', '.join(f'`{t}`' for t in tests) or '-'} |" for i, r, tests in rows]
        lines.append("")
    if unfinished:
        lines += ["Shards that did not finish (cancelled, stopped at the time limit or no result file): "
                  + ", ".join(unfinished), ""]
    if unreadable:
        lines += ["Unreadable result entries in: " + ", ".join(unreadable), ""]
    lines.append("Every mutant caught." if ok else
                 "Reproduce one locally with `python -I scripts/safety-mutants.py --only <id>`.")
    summary = ["| Result file | Seconds | Finished |", "|---|---|---|"]
    summary += [f"| {n} | {s} | {'yes' if done else 'no'} |" for n, (done, s, _) in sorted(files.items())]
    line, warning = timing(spec, files, slow)
    summary += ["", line]
    if warning:
        summary += ["", f"Warning: {warning}"]
    return ("\n".join(lines) + "\n", "\n".join(summary) + "\n", ok, bool(slow),
            title(len(ids), len(ran_results), caught, did_not_run, len(twice), ok), warning)


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("results")
    ap.add_argument("--sha", required=True)
    ap.add_argument("--run-url", required=True)
    ap.add_argument("--body", required=True)
    ap.add_argument("--summary")
    ap.add_argument("--outputs")
    args = ap.parse_args(argv)
    if not SHA.fullmatch(args.sha) or not RUN_URL.fullmatch(args.run_url) or not os.path.isdir(args.results):
        print("usage: a 40-hex --sha, a GitHub Actions run --run-url and a results folder", file=sys.stderr)
        return BAD_USAGE
    with open(SPEC, encoding="utf-8") as f:
        spec = json.load(f)
    body, summary, ok, slow, name, warning = report(spec, args.results, args.sha, args.run_url)
    with open(args.body, "w", encoding="utf-8") as f:
        f.write(body)
    if args.summary:
        with open(args.summary, "a", encoding="utf-8") as f:
            f.write(summary)
    if args.outputs:
        with open(args.outputs, "a", encoding="utf-8") as f:
            f.write(f"caughtAll={str(ok).lower()}\nslow={str(slow).lower()}\ntitle={name}\n")
    print(body)
    if warning:
        print(f"::warning::{warning}")
    return CAUGHT_ALL if ok else NOT_CAUGHT


def run(argv):
    """main, with any failure of the script's own as OWN_FAILURE, so a crash
    never reads as "not caught". argparse's usage errors exit with 2."""
    try:
        return main(argv)
    except SystemExit:
        raise
    except BaseException:
        traceback.print_exc()
        return OWN_FAILURE


if __name__ == "__main__":
    sys.exit(run(sys.argv[1:]))
