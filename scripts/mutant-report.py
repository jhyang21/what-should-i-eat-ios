"""Builds the nightly mutant run's report from the shards' result files.

    python -I -B scripts/mutant-report.py RESULTS_DIR --sha SHA --run-url URL --body FILE [--summary FILE]

Reads every *.json file in RESULTS_DIR (each one shard's `--out` file from
safety-mutants.py) and writes the issue text to --body and, with
--summary, a per-shard time table to that file (the job summary). Nothing
from a test log reaches either: an entry is used only when its id is a
mutant in Packages/WSIEKit/safety-mutants.json, its result is one of the
runner's fixed results and each failed test is a plain identifier; any
other entry counts as unreadable and only its file name is shown. Every
mutant must have exactly one readable result.

Exit status: 0 when every mutant was caught, 1 when not, 2 on bad usage.
"""

import argparse
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SPEC = os.path.join(HERE, "..", "Packages", "WSIEKit", "safety-mutants.json")
RESULTS = ("caught", "MISSED", "crash", "does not compile", "test run failed without a named test")
KEYS = {"id", "result", "failedTests", "crash", "seconds", "outputTail"}
TEST_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]{0,99}")
SHA = re.compile(r"[0-9a-f]{40}")
RUN_URL = re.compile(r"https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/actions/runs/[0-9]+")
FILE_NAME = re.compile(r"mutants-[0-9]{1,3}\.json")


def readable(e, ids):
    """Whether a result entry may reach the report: known id, fixed result, identifier test names."""
    return (isinstance(e, dict) and set(e) <= KEYS and isinstance(e.get("id"), str) and e["id"] in ids
            and e.get("result") in RESULTS
            and isinstance(e.get("failedTests"), list)
            and all(isinstance(t, str) and TEST_NAME.fullmatch(t) for t in e["failedTests"])
            and isinstance(e.get("seconds"), int) and not isinstance(e.get("seconds"), bool) and e["seconds"] >= 0)


def collect(results_dir, ids):
    """(results by id, ids reported more than once, unreadable file names, seconds by file)."""
    by_id, twice, unreadable, seconds = {}, set(), [], {}
    for name in sorted(os.listdir(results_dir)):
        if not name.endswith(".json"):
            continue
        shown = name if FILE_NAME.fullmatch(name) else "(a result file)"
        try:
            with open(os.path.join(results_dir, name), encoding="utf-8") as f:
                entries = json.load(f)
        except (OSError, ValueError):
            unreadable.append(shown)
            continue
        if not isinstance(entries, list):
            unreadable.append(shown)
            continue
        for e in entries:
            if not readable(e, ids):
                unreadable.append(shown)
                continue
            if e["id"] in by_id:
                twice.add(e["id"])
            by_id[e["id"]] = e
            seconds[shown] = seconds.get(shown, 0) + e["seconds"]
    return by_id, twice, sorted(set(unreadable)), seconds


def report(spec, results_dir, sha, run_url):
    """(issue text, summary text, every mutant caught)."""
    ids = [m["id"] for m in spec["mutants"]]
    by_id, twice, unreadable, seconds = collect(results_dir, set(ids))
    rows = []
    for i in ids:
        if i in twice:
            rows.append((i, "reported more than once", []))
        elif i not in by_id:
            rows.append((i, "no result (its shard did not finish)", []))
        elif by_id[i]["result"] != "caught":
            rows.append((i, by_id[i]["result"], by_id[i]["failedTests"]))
    caught = len(ids) - len(rows)
    ok = not rows and not unreadable
    lines = [f"Nightly mutant run on {sha}: {caught} of {len(ids)} mutants caught.", "", f"Run: {run_url}", ""]
    if rows:
        lines += ["| Mutant | Result | Failed tests |", "|---|---|---|"]
        lines += [f"| `{i}` | {r} | {', '.join(f'`{t}`' for t in tests) or '-'} |" for i, r, tests in rows]
        lines.append("")
    if unreadable:
        lines += ["Unreadable result entries in: " + ", ".join(unreadable), ""]
    lines.append("Every mutant caught." if ok else
                 "Reproduce one locally with `python -I scripts/safety-mutants.py --only <id>`.")
    summary = ["| Result file | Seconds |", "|---|---|"] + [f"| {n} | {s} |" for n, s in sorted(seconds.items())]
    return "\n".join(lines) + "\n", "\n".join(summary) + "\n", ok


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("results")
    ap.add_argument("--sha", required=True)
    ap.add_argument("--run-url", required=True)
    ap.add_argument("--body", required=True)
    ap.add_argument("--summary")
    args = ap.parse_args(argv)
    if not SHA.fullmatch(args.sha) or not RUN_URL.fullmatch(args.run_url) or not os.path.isdir(args.results):
        print("usage: a 40-hex --sha, a GitHub Actions run --run-url and a results folder", file=sys.stderr)
        return 2
    with open(SPEC, encoding="utf-8") as f:
        spec = json.load(f)
    body, summary, ok = report(spec, args.results, args.sha, args.run_url)
    with open(args.body, "w", encoding="utf-8") as f:
        f.write(body)
    if args.summary:
        with open(args.summary, "a", encoding="utf-8") as f:
            f.write(summary)
    print(body)
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
