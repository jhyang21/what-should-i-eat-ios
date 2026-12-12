"""Fault injection for the restriction path.

Applies each one-line fault in Packages/WSIEKit/safety-mutants.json on its
own, runs `swift test` (less the suites the file skips), records which
tests failed, and restores the file. The gate: every mutant is caught by a
named failing test, with no crash. A crash is not a catch: it ends the run,
so it hides which check, if any, would have seen the fault. A mutant that
does not compile is a broken mutant, not a catch.

    python -I scripts/safety-mutants.py [--only ID ...] [--out results.json]

Run it from any folder. It edits files in place and always restores them;
do not edit the package while it runs.
"""

import argparse
import json
import os
import re
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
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


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", nargs="*", default=[])
    ap.add_argument("--out")
    args = ap.parse_args()
    spec = json.load(open(os.path.join(PKG, "safety-mutants.json"), encoding="utf-8"))
    mutants = [m for m in spec["mutants"] if not args.only or m["id"] in args.only]
    ids = [m["id"] for m in spec["mutants"]]
    if len(ids) != len(set(ids)):
        sys.exit("duplicate mutant ids")
    # Only a test that states a safety rule may catch a mutant; each skip
    # says why it fails that test.
    unexplained = [s for s in spec["skip"] + spec["skipForData"] if not spec.get("skipReasons", {}).get(s)]
    if unexplained:
        sys.exit(f"skips without a reason in skipReasons: {unexplained}")

    # A killed run can leave a fault in place; refuse to start on top of one.
    for m in spec["mutants"]:
        with open(os.path.join(PKG, m["file"]), encoding="utf-8") as f:
            text = f.read()
        if m["replace"] in text and m["find"] not in text:
            sys.exit(f"{m['id']} is still applied in {m['file']}; restore the file first")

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
        find, replace = m["find"], m["replace"]
        if "\r\n" in original:
            find, replace = find.replace("\n", "\r\n"), replace.replace("\n", "\r\n")
        n = original.count(find)
        if n != 1:
            results.append({"id": m["id"], "result": "bad mutant", "detail": f"find occurs {n} times"})
            print(f"{m['id']}: BAD MUTANT (find occurs {n} times)")
            continue
        skips = spec["skip"] + (spec["skipForData"] if m["file"].startswith("Catalogue/") else [])
        started = time.time()
        try:
            with open(path, "w", encoding="utf-8", newline="") as f:
                f.write(original.replace(find, replace))
            code, failed, crash, compiled, out = run_tests(skips)
        finally:
            with open(path, "w", encoding="utf-8", newline="") as f:
                f.write(original)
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
        print(f"{m['id']}: {result} {failed or crash}", flush=True)

    caught = sum(r["result"] == "caught" for r in results)
    print(f"{caught}/{len(results)} caught")
    if args.out:
        json.dump(results, open(args.out, "w", encoding="utf-8"), indent=1)
    sys.exit(0 if caught == len(results) else 1)


if __name__ == "__main__":
    main()
