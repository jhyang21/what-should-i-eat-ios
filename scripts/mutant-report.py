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
own without changing the verdict. --outputs also gets `caughtAll`.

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
SPEC = os.path.join(HERE, "..", "Packages", "WSIEKit", "safety-mutants.json")
RESULTS = ("caught", "MISSED", "crash", "does not compile", "test run failed without a named test")
KEYS = {"id", "result", "failedTests", "crash", "seconds", "outputTail"}
FILE_KEYS = {"finished", "seconds", "results"}
TEST_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]{0,99}")
SHA = re.compile(r"[0-9a-f]{40}")
RUN_URL = re.compile(r"https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/actions/runs/[0-9]+")
FILE_NAME = re.compile(r"mutants-[0-9]{1,3}\.json")
CAUGHT_ALL, NOT_CAUGHT, BAD_USAGE, OWN_FAILURE = 0, 1, 2, 3


def seconds(v):
    return isinstance(v, int) and not isinstance(v, bool) and v >= 0


def readable(e, ids):
    """Whether a result entry may reach the report: known id, fixed result, identifier test names."""
    return (isinstance(e, dict) and set(e) <= KEYS and isinstance(e.get("id"), str) and e["id"] in ids
            and e.get("result") in RESULTS
            and isinstance(e.get("failedTests"), list)
            and all(isinstance(t, str) and TEST_NAME.fullmatch(t) for t in e["failedTests"])
            and seconds(e.get("seconds")))


def collect(results_dir, ids):
    """(results by id, ids reported more than once, unreadable file names,
    {file name: (finished, seconds)} for each readable file)."""
    by_id, twice, unreadable, files = {}, set(), [], {}
    for name in sorted(os.listdir(results_dir)):
        if not name.endswith(".json"):
            continue
        shown = name if FILE_NAME.fullmatch(name) else "(a result file)"
        try:
            with open(os.path.join(results_dir, name), encoding="utf-8") as f:
                data = json.load(f)
        except (OSError, ValueError):
            data = None
        if not (isinstance(data, dict) and set(data) == FILE_KEYS and isinstance(data["finished"], bool)
                and seconds(data["seconds"]) and isinstance(data["results"], list)):
            unreadable.append(shown)
            continue
        files[shown] = (data["finished"], data["seconds"])
        for e in data["results"]:
            if not readable(e, ids):
                unreadable.append(shown)
                continue
            if e["id"] in by_id:
                twice.add(e["id"])
            by_id[e["id"]] = e
    return by_id, twice, sorted(set(unreadable)), files


def report(spec, results_dir, sha, run_url):
    """(issue text, summary text, every mutant caught, a shard passed half its limit)."""
    ids = [m["id"] for m in spec["mutants"]]
    by_id, twice, unreadable, files = collect(results_dir, set(ids))
    expected = [f"mutants-{k}.json" for k in range(1, spec["nightly"]["shards"] + 1)]
    unfinished = [n for n in expected if not files.get(n, (False, 0))[0]]
    limit = spec["nightly"]["timeoutMinutes"] * 60
    slow = sorted(n for n, (_, s) in files.items() if 2 * s > limit)
    rows = []
    for i in ids:
        if i in twice:
            rows.append((i, "reported more than once", []))
        elif i not in by_id:
            rows.append((i, "no result (its shard did not finish)", []))
        elif by_id[i]["result"] != "caught":
            rows.append((i, by_id[i]["result"], by_id[i]["failedTests"]))
    caught = len(ids) - len(rows)
    ok = not rows and not unreadable and not unfinished
    lines = [f"Nightly mutant run on {sha}: {caught} of {len(ids)} mutants caught.", "", f"Run: {run_url}", ""]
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
    summary += [f"| {n} | {s} | {'yes' if done else 'no'} |" for n, (done, s) in sorted(files.items())]
    if slow:
        summary += ["", f"Warning: {', '.join(slow)} took more than half the mutant step's limit "
                    f"({limit // 60} min). Raise the nightly entry's shards or timeoutMinutes in "
                    "Packages/WSIEKit/safety-mutants.json."]
    return "\n".join(lines) + "\n", "\n".join(summary) + "\n", ok, bool(slow)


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
    body, summary, ok, slow = report(spec, args.results, args.sha, args.run_url)
    with open(args.body, "w", encoding="utf-8") as f:
        f.write(body)
    if args.summary:
        with open(args.summary, "a", encoding="utf-8") as f:
            f.write(summary)
    if args.outputs:
        with open(args.outputs, "a", encoding="utf-8") as f:
            f.write(f"caughtAll={str(ok).lower()}\nslow={str(slow).lower()}\n")
    print(body)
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
