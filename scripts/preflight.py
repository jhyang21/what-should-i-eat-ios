#!/usr/bin/env python3
"""Run, before a push, every check that CI's Linux jobs run (.github/workflows/ci.yml).

    python -I -B scripts/preflight.py           every step but the Swift package
    python -I -B scripts/preflight.py --swift   also the Swift package build, tests and safety runs (slow)
    python -I -B scripts/preflight.py --list    print the steps; run nothing

Each step runs as its own process, from the folder CI runs it in, and prints one line:
PASS, FAIL or SKIPPED and the seconds it took. A failed step's output follows its line.
A step whose tool is missing is SKIPPED with the tool's name, never passed; CI still runs
it. The exit status is 1 if any step failed.

STEPS is the one map from ci.yml to local commands. Each step lists, in `ci`, the ci.yml
command lines it stands for, keyed by the folder they run in; CI_ONLY lists the lines no
local step can run, with the reason; MACOS_JOBS names the jobs left out. A step's `run`
is None (run its one `ci` line), one of its `ci` lines (run that one; the others set up
CI's tools), or an argv tuple for a step that cannot run CI's line as written.
scripts/tests/test_preflight.py reads ci.yml and fails when a command in any other job
is in neither list, or when a listed line is no longer in ci.yml.

The test normalizes ci.yml's commands as its commands() docstring says, and its failure
message prints the (folder, line) pairs to add here.

Standard library only. To run a CI line here, its first word is swapped for this Python
(python3, python, .venv/bin/python), the Swift launcher (scripts\\swiftw.cmd on Windows,
swift elsewhere) or deno.
"""

import argparse
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import unicodedata
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
KIT = "Packages/WSIEKit"
CATALOGUE = "Packages/WSIEKit/Catalogue"
UNICODE_SCRIPT = ROOT / "scripts" / "gen-unicode-tables.py"
# The same pattern as ci.yml's "No esm.sh imports" step.
ESM_SH = re.compile(r"""['"`]https?://esm\.sh/""")


@dataclass(frozen=True)
class Step:
    name: str
    cwd: str
    ci: tuple
    run: object = None
    needs: tuple = ()


STEPS = (
    # hygiene job
    Step("hygiene self-test", ".", ("python3 scripts/ci/check-hygiene.py --self-test",)),
    Step("hygiene", ".", ("python3 scripts/ci/check-hygiene.py",)),

    # Python tests (hygiene, design and catalogue jobs)
    Step("macOS gate tests", ".", ("python3 -I -B scripts/ci/test_engine_only.py",)),
    Step("shipped-migrations check tests", ".", ("python3 -I -B scripts/ci/test_check_shipped_migrations.py",)),
    Step("script tests", ".", (
        "python3 -m venv .venv",
        '.venv/bin/pip install --quiet "pillow==12.3.0"',
        ".venv/bin/python -m unittest discover -s scripts/tests -v",
    ), run=".venv/bin/python -m unittest discover -s scripts/tests -v", needs=("Pillow",)),
    Step("mutant runner tests", ".", ("python3 -I -B scripts/test_safety_mutants.py",)),
    Step("dish_check self-test", CATALOGUE, ("python3 -B -I tools/dish_check.py --self-test",)),
    Step("panel self-test", CATALOGUE, (
        'python3 -m venv "$RUNNER_TEMP/venv"',
        '"$RUNNER_TEMP/venv/bin/pip" install --disable-pip-version-check -r tools/requirements.txt',
        "python3 -B tools/panel.py --self-test --require-xlsx",
    ), run="python3 -B tools/panel.py --self-test --require-xlsx", needs=("openpyxl",)),
    Step("allergen self-test", CATALOGUE, ("python3 -B tools/allergen.py --self-test",)),
    Step("obvious_check self-test", CATALOGUE, ("python3 -B -I tools/obvious_check.py --self-test",)),
    Step("diet truth table script tests", KIT, ('python3 -I -B "Tests/Fixtures/test_diet_truth_table_scripts.py"',)),

    # Design lint, generated files and catalogue data
    Step("tokens and contrast are current", ".", ("python3 -I -B scripts/gen_tokens.py --check",)),
    Step("glyph catalog is current", ".", ("python3 -I -B scripts/gen_glyph_assets.py --check",)),
    Step("Unicode tables match their generator", ".", ("python -I -B scripts/gen-unicode-tables.py --check",),
         needs=("unicode",)),
    Step("design lint", ".", (
        'if [ -n "${BASE_SHA//0/}" ]; then',
        'git fetch --no-tags --depth=1 origin "$BASE_SHA"',
        'python3 -I -B scripts/lint_design.py --measured-outside-base "$BASE_SHA"',
    ), run=("{python}", "-I", "-B", "scripts/lint_design.py", "--measured-outside-base", "{base}")),
    Step("dish files lint and coverage", CATALOGUE, ("python3 -B -I tools/dish_check.py --coverage dishes",)),
    Step("obvious facts", CATALOGUE, ("python3 -B -I tools/obvious_check.py dishes",)),
    Step("diet truth table: validate", KIT, (
        'python3 -I -B "Tests/Fixtures/validate_diet_truth_table.py" "Tests/Fixtures/diet-truth-table.json" '
        '"Catalogue/enums.json" "Catalogue/ingredients.json" "Catalogue/synonyms.json"',)),
    Step("diet truth table: recompute", KIT, (
        'python3 -I -B "Tests/Fixtures/recompute_diet_truth_table.py" "Tests/Fixtures/diet-truth-table.json" '
        '"Catalogue/enums.json" "Catalogue/synonyms.json"',)),
    Step("diet truth table: lint", KIT, (
        'python3 -I -B "Tests/Fixtures/lint_diet_truth_table.py" "Tests/Fixtures/diet-truth-table.json" '
        '"Catalogue/tools/dish_check.py"',)),
    Step("lint cases match the oracle", KIT, (
        'python -I -B Tests/Fixtures/tools/export_lint_cases.py Catalogue/tools "$RUNNER_TEMP/lint-cases.json"',
        'cmp "$RUNNER_TEMP/lint-cases.json" Tests/Fixtures/lint-cases.json',
    ), run=("{python}", "-I", "-B", "{preflight}", "--internal", "lint-cases"), needs=("unicode",)),

    # deno job
    Step("no esm.sh imports", ".", (
        """if grep -rnE "['\\"\\`]https?://esm\\.sh/" supabase/ || grep -n "esm\\.sh" deno.lock; then""",
    ), run=("{python}", "-I", "-B", "{preflight}", "--internal", "esm-sh")),
    Step("deno fmt", ".", ("deno fmt --check",), needs=("deno",)),
    Step("deno lint", ".", ("deno lint",), needs=("deno",)),
    Step("deno type-check", ".", (
        "deno check --frozen supabase/functions/wsie_nearby/index.ts supabase/functions/wsie_event/index.ts "
        "supabase/functions/wsie_nearby/smoke/smoke.ts",), needs=("deno",)),
    Step("deno test", ".", (
        "deno test --frozen --allow-env --allow-read=supabase/migrations_reference supabase/functions/",),
        needs=("deno",)),

    # linux job: the Foundation-only Swift targets
    Step("swift build", KIT, ("swift build",), needs=("swift",)),
    Step("swift test", KIT, ("swift test",), needs=("swift",)),
    Step("draft safety sweep", KIT, ("swift run -c release wsie-safety --dishes Catalogue/dishes --as-approved",),
         needs=("swift",)),
    Step("bundle safety gates", KIT, ("swift run -c release wsie-safety --gates safety-gates.json",),
         needs=("swift",)),
)

# ci.yml lines in the Linux jobs that no local step runs: (folder, line, reason).
CI_ONLY = (
    (KIT, "swift --version", "prints the toolchain version; checks nothing"),
    (".", "judge=HEAD", "changes job: decides from the pull request and GitHub's run records whether macos runs"),
    (".", 'if [ "$GITHUB_EVENT_NAME" = pull_request ]; then judge=HEAD^1; fi', "changes job, as above"),
    (".", 'git show "$judge:scripts/ci/engine_only.py" > "$RUNNER_TEMP/engine_only.py"', "changes job, as above"),
    (".", 'python3 -I -B "$RUNNER_TEMP/engine_only.py" decide',
     "changes job, as above; its rules are tested by the macOS gate tests step"),
    (".", "python3 -I -B scripts/ci/engine_only.py vouch", "vouch job: records that macos passed on this tree"),
)

# ci.yml jobs on the macOS runner, which a Windows or Linux machine cannot run.
MACOS_JOBS = {
    "target": "reads the macOS runner label for the macos job",
    "macos": "xcodebuild: the app build, app and kit tests on a simulator, privacy manifest, Release has no gallery",
}

def listed_ci_lines():
    """Every (folder, line) that a step or CI_ONLY lists, duplicates kept."""
    return [(step.cwd, line) for step in STEPS for line in step.ci] + [(cwd, line) for cwd, line, _ in CI_ONLY]


def swift_launcher():
    if os.name == "nt":
        return [str(ROOT / "scripts" / "swiftw.cmd")]
    return ["swift"]


def derive(line):
    """The local argv for a ci.yml command line."""
    words = shlex.split(line)
    head = words[0]
    if head in ("python3", "python", ".venv/bin/python"):
        launcher = [sys.executable]
    elif head == "swift":
        launcher = swift_launcher()
    elif head == "deno":
        launcher = ["deno"]
    else:
        raise ValueError(f"preflight: no local launcher for {head!r} in {line!r}")
    return [*launcher, *words[1:]]


def unicode_pin():
    m = re.search(r'^UNICODE = "([0-9.]+)"', UNICODE_SCRIPT.read_text(encoding="utf-8"), re.M)
    if not m:
        raise SystemExit(f"preflight: no UNICODE pin found in {UNICODE_SCRIPT.relative_to(ROOT).as_posix()}")
    return m.group(1)


def succeeds(argv):
    try:
        return subprocess.run(argv, cwd=ROOT, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
    except OSError:
        return False


UNICODE_PIN = unicode_pin()

# Each need: (the name SKIPPED prints, a probe that is true when it is there).
NEEDS = {
    "swift": (f"Swift toolchain ({Path(swift_launcher()[0]).name} --version failed)",
              lambda: succeeds([*swift_launcher(), "--version"])),
    "deno": ("deno", lambda: shutil.which("deno") is not None),
    "Pillow": ("Pillow (pip install pillow)", lambda: succeeds([sys.executable, "-c", "import PIL"])),
    "openpyxl": (f"openpyxl (pip install -r {CATALOGUE}/tools/requirements.txt)",
                 lambda: succeeds([sys.executable, "-c", "import openpyxl"])),
    # gen-unicode-tables.py --check passes with a warning on another Unicode version, so
    # running it there would print PASS for a check that did not happen.
    "unicode": (f"Python with Unicode {UNICODE_PIN}, the pin in scripts/gen-unicode-tables.py; "
                f"this one has {unicodedata.unidata_version}",
                lambda: unicodedata.unidata_version == UNICODE_PIN),
}


def merge_base():
    """The commit this branch left origin/main at, as CI's base for the design lint; ''
    (the lint says no base) when git or origin/main is missing. Nothing is fetched."""
    try:
        out = subprocess.run(["git", "merge-base", "HEAD", "origin/main"], cwd=ROOT,
                             capture_output=True, text=True)
    except OSError:
        return ""
    return out.stdout.strip() if out.returncode == 0 else ""


def argv_of(step, base):
    if isinstance(step.run, tuple):
        values = {"python": sys.executable, "preflight": str(Path(__file__).resolve()), "base": base}
        return [word.format(**values) for word in step.run]
    return derive(step.ci[0] if step.run is None else step.run)


def check_esm_sh():
    hits = []
    for folder, _, files in os.walk(ROOT / "supabase"):
        for name in sorted(files):
            path = Path(folder) / name
            text = path.read_bytes().decode("utf-8", "replace")
            for no, line in enumerate(text.split("\n"), 1):
                if ESM_SH.search(line):
                    hits.append(f"{path.relative_to(ROOT).as_posix()}:{no}: {line.strip()}")
    lock = ROOT / "deno.lock"
    if lock.exists():
        for no, line in enumerate(lock.read_text(encoding="utf-8").split("\n"), 1):
            if "esm.sh" in line:
                hits.append(f"deno.lock:{no}: {line.strip()}")
    for hit in hits:
        print(hit)
    if hits:
        print("Import with npm: or jsr:, not esm.sh (see supabase/functions/_shared_wsie/db.ts).")
        return 1
    print("no esm.sh imports")
    return 0


def check_lint_cases():
    kit = ROOT / KIT
    committed = kit / "Tests" / "Fixtures" / "lint-cases.json"
    with tempfile.TemporaryDirectory() as tmp:
        out = Path(tmp) / "lint-cases.json"
        code = subprocess.run([sys.executable, "-I", "-B", "Tests/Fixtures/tools/export_lint_cases.py",
                               "Catalogue/tools", str(out)], cwd=kit).returncode
        if code:
            return code
        if out.read_bytes() != committed.read_bytes():
            print(f"{committed.relative_to(ROOT).as_posix()} differs from a fresh export; run "
                  "Tests/Fixtures/tools/export_lint_cases.py and commit its output")
            return 1
    print("lint-cases.json matches a fresh export")
    return 0


INTERNAL = {"esm-sh": check_esm_sh, "lint-cases": check_lint_cases}


def missing_need(step, args, found):
    for need in step.needs:
        if need == "swift" and not args.swift:
            return "--swift not given"
        if need not in found:
            found[need] = NEEDS[need][1]()
        if not found[need]:
            return NEEDS[need][0]
    return None


def main(argv):
    parser = argparse.ArgumentParser(description="Run every check CI's Linux jobs run, before a push.")
    parser.add_argument("--swift", action="store_true", help="also build and test the Swift package (slow)")
    parser.add_argument("--list", action="store_true", help="print the steps; run nothing")
    parser.add_argument("--internal", choices=sorted(INTERNAL), help=argparse.SUPPRESS)
    args = parser.parse_args(argv)
    sys.stdout.reconfigure(errors="replace")
    if args.internal:
        return INTERNAL[args.internal]()
    if args.list:
        for step in STEPS:
            needs = f"  [needs {', '.join(step.needs)}]" if step.needs else ""
            shown = shlex.join(argv_of(step, "<merge-base of HEAD and origin/main>"))
            print(f"{step.name}{needs}\n    in {step.cwd}: {shown.replace(shlex.quote(sys.executable), 'python')}")
        return 0

    base = merge_base()
    print(f"design lint base: {base or 'none (no origin/main here); the lint compares no base'}")
    env = {**os.environ, "PYTHONIOENCODING": "utf-8"}
    results, found, started = [], {}, time.monotonic()
    for step in STEPS:
        skipped = missing_need(step, args, found)
        if skipped:
            results.append((step, "SKIPPED", skipped))
            print(f"SKIPPED    -     {step.name}  ({skipped})", flush=True)
            continue
        began = time.monotonic()
        try:
            done = subprocess.run(argv_of(step, base), cwd=ROOT / step.cwd, env=env,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
            code, output = done.returncode, done.stdout.decode("utf-8", "replace")
        except OSError as ex:
            code, output = 1, f"preflight: could not start: {ex}"
        status = "PASS" if code == 0 else "FAIL"
        results.append((step, status, ""))
        print(f"{status:<8}{time.monotonic() - began:7.1f}s  {step.name}", flush=True)
        if code:
            print("    " + output.rstrip().replace("\n", "\n    "), flush=True)

    counts = {s: sum(1 for _, status, _ in results if status == s) for s in ("PASS", "FAIL", "SKIPPED")}
    print(f"\npreflight: {counts['PASS']} passed, {counts['FAIL']} failed, {counts['SKIPPED']} skipped "
          f"in {time.monotonic() - started:.0f}s")
    for step, status, why in results:
        if status != "PASS":
            print(f"  {status}: {step.name}" + (f" ({why})" if why else ""))
    if counts["SKIPPED"]:
        print("Skipped steps are not passes; CI runs them.")
    return 1 if counts["FAIL"] else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
