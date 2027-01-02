#!/usr/bin/env python3
"""Run, before a push, every check that CI's Linux jobs run (.github/workflows/ci.yml and
the local workflows it calls).

    python -I -B scripts/preflight.py           every step but the Swift package
    python -I -B scripts/preflight.py --swift   also the Swift package build, tests and safety runs, and the features typecheck and tests (slow)
    python -I -B scripts/preflight.py --list    print the steps; run nothing

Each step runs as its own process, from the folder CI runs it in, and prints one line:
PASS, FAIL or SKIPPED and the seconds it took. A failed step's output follows its line.
A step whose tool is missing is SKIPPED with the tool's name, never passed; CI still runs
it. A step whose tool differs from CI's pinned version still runs, and its line says
"version differs from CI". Exit status: 0 only when every step passed on CI's versions;
1 when any step failed; 2 when none failed but a step was skipped or ran on another
version (argparse also exits 2 on a bad option).

STEPS is the one map from CI to local commands. Each step lists, in `ci`, the CI command
lines it stands for, in the folder they run in, and in `env` the env CI gives them;
CI_ONLY lists the lines no local step runs, with the reason; CI_ACTIONS lists every
`uses:` action, with the reason no local step stands for it. A step's `run` is None (run
its one `ci` line), one of its `ci` lines (run that one; the others set up CI's tools),
or Internal(name) for a step whose local code in this file stands in for CI's line (a
test ties that code to the line). `subst` names the value each $VAR in the line takes
here, from VALUES. CI_CONTAINERS (with CI_SWIFT), CI_ACTION_INPUTS and CI_CONDITIONS
write down the rest of how CI runs those jobs; read_ci() raises on any difference.
LOCAL_STEPS are checks CI cannot make, so no CI line stands for them: a workflow that
does not parse runs no job, so no CI run reports it.
scripts/tests/test_preflight.py reads the workflows with scripts/ci_workflow.py and fails
on any difference; jobs on a macOS runner (as traced) are left out.

Standard library only (the PyYAML step uses PyYAML where it is installed, and is
SKIPPED where it is not). To run a CI line here, its first word is swapped for this Python
(python3, python, .venv/bin/python), the Swift launcher (scripts\\swiftw.cmd on Windows,
swift elsewhere), deno, or this script's cmp.

Its Python packages must be CI's versions too. Keep them in the worktree's own `.venv`
(gitignored) and run preflight with that Python (Scripts\\python on Windows, bin/python
elsewhere): `python -m venv .venv`, then its `-m pip install` with the pillow pin of
ci.yml, pyyaml, and -r Packages/WSIEKit/Catalogue/tools/requirements.txt.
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
from collections import Counter
from dataclasses import dataclass, field
from functools import cache
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ci_workflow  # noqa: E402
import typecheck_features  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
WORKFLOWS = ".github/workflows"
CI_FILE = ROOT / WORKFLOWS / "ci.yml"
KIT = "Packages/WSIEKit"
CATALOGUE = "Packages/WSIEKit/Catalogue"
UNICODE_SCRIPT = ROOT / "scripts" / "gen-unicode-tables.py"
OPENPYXL_PINS = ROOT / CATALOGUE / "tools" / "requirements.txt"

# The local code that stands in for CI lines; test_preflight.py takes each value out of
# the CI line and compares.
ESM_DIR, ESM_PATTERN = "supabase/", r"""['"`]https?://esm\.sh/"""
LOCK_FILE, LOCK_PATTERN = "deno.lock", r"esm\.sh"
MACOS_ENV, MACOS_RUNNER_PATTERN = ".github/macos.env", "^MACOS_RUNNER=."

# The catalogue job's env.
CATALOGUE_ENV = {"PYTHONIOENCODING": "utf-8"}

# The values a step's `subst` can name, and how --list shows each.
VALUES = {"runner-temp": "<temporary folder, one per run, as CI's RUNNER_TEMP>"}


@dataclass(frozen=True)
class Internal:
    """A check in INTERNAL below, run in its own process as every step is."""
    name: str


def internal_argv(name):
    return [sys.executable, "-I", "-B", str(Path(__file__).resolve()), "--internal", name]


@dataclass(frozen=True)
class Step:
    name: str
    cwd: str
    ci: tuple
    run: object = None
    needs: tuple = ()
    env: dict = field(default_factory=dict)
    subst: dict = field(default_factory=dict)


STEPS = (
    # hygiene job
    Step("hygiene self-test", ".", ("python3 scripts/ci/check-hygiene.py --self-test",)),
    Step("hygiene", ".", ("python3 scripts/ci/check-hygiene.py",)),

    # target job (macos-target.yml, on Ubuntu)
    Step("macOS runner is set", ".", (
        """grep -q '^MACOS_RUNNER=.' .github/macos.env || { echo "::error::MACOS_RUNNER missing from """
        """.github/macos.env"; exit 1; }""",), run=Internal("macos-runner")),

    # Python tests (hygiene, design and catalogue jobs)
    Step("macOS gate tests", ".", ("python3 -I -B scripts/ci/test_engine_only.py",)),
    Step("tour record tests", ".", ("python3 -I -B scripts/ci/test_tour_record.py",)),
    Step("shipped-migrations check tests", ".", ("python3 -I -B scripts/ci/test_check_shipped_migrations.py",)),
    Step("shipped migrations are frozen", ".", ("python3 -I -B scripts/ci/check_shipped_migrations.py --frozen-only",),
         needs=("merge-base",)),
    Step("script tests", ".", (
        "python3 -m venv .venv",
        '.venv/bin/pip install --quiet "pillow==12.3.0"',
        ".venv/bin/python -m unittest discover -s scripts/tests -v",
    ), run=".venv/bin/python -m unittest discover -s scripts/tests -v", needs=("Pillow",)),
    Step("app icon", ".", (".venv/bin/python -I -B scripts/ci/check_app_icon.py --known-gap",), needs=("Pillow",)),
    Step("mutant runner tests", ".", ("python3 -I -B scripts/test_safety_mutants.py",), env=CATALOGUE_ENV),
    Step("dish_check self-test", CATALOGUE, ("python3 -B -I tools/dish_check.py --self-test",), env=CATALOGUE_ENV),
    Step("panel self-test", CATALOGUE, (
        'python3 -m venv "$RUNNER_TEMP/venv"',
        '"$RUNNER_TEMP/venv/bin/pip" install --disable-pip-version-check -r tools/requirements.txt',
        'echo "$RUNNER_TEMP/venv/bin" >> "$GITHUB_PATH"',
        "python3 -B tools/panel.py --self-test --require-xlsx",
    ), run="python3 -B tools/panel.py --self-test --require-xlsx", needs=("openpyxl",), env=CATALOGUE_ENV),
    Step("allergen self-test", CATALOGUE, ("python3 -B tools/allergen.py --self-test",), env=CATALOGUE_ENV),
    Step("obvious_check self-test", CATALOGUE, ("python3 -B -I tools/obvious_check.py --self-test",),
         env=CATALOGUE_ENV),
    Step("diet truth table script tests", KIT, ('python3 -I -B "Tests/Fixtures/test_diet_truth_table_scripts.py"',),
         env=CATALOGUE_ENV),

    # Design lint, generated files and catalogue data
    Step("tokens and contrast are current", ".", ("python3 -I -B scripts/gen_tokens.py --check",)),
    Step("glyph SVGs are current", ".", ("node design/glyphs/build.mjs --check",), needs=("node",)),
    Step("glyph catalog is current", ".", ("python3 -I -B scripts/gen_glyph_assets.py --check",)),
    Step("app name is current", ".", ("python3 -I -B scripts/app_name.py --check",)),
    Step("Unicode tables match their generator", ".", ("python -I -B scripts/gen-unicode-tables.py --check",),
         needs=("unicode",)),
    Step("design lint", ".", ("python3 -I -B scripts/lint_design.py",)),
    Step("swift test waits: no yield or sleep loops, one Wait.swift", ".", ("python3 -I -B scripts/lint_test_waits.py",)),
    Step("swift feature tests: main-actor tests run one at a time", ".",
         ("python3 -I -B scripts/lint_main_actor_tests.py",)),
    Step("dish files lint and coverage", CATALOGUE, ("python3 -B -I tools/dish_check.py --coverage dishes",),
         env=CATALOGUE_ENV),
    Step("obvious facts", CATALOGUE, ("python3 -B -I tools/obvious_check.py dishes",), env=CATALOGUE_ENV),
    Step("diet truth table: validate", KIT, (
        'python3 -I -B "Tests/Fixtures/validate_diet_truth_table.py" "Tests/Fixtures/diet-truth-table.json" '
        '"Catalogue/enums.json" "Catalogue/ingredients.json" "Catalogue/synonyms.json"',), env=CATALOGUE_ENV),
    Step("diet truth table: recompute", KIT, (
        'python3 -I -B "Tests/Fixtures/recompute_diet_truth_table.py" "Tests/Fixtures/diet-truth-table.json" '
        '"Catalogue/enums.json" "Catalogue/synonyms.json"',), env=CATALOGUE_ENV),
    Step("diet truth table: lint", KIT, (
        'python3 -I -B "Tests/Fixtures/lint_diet_truth_table.py" "Tests/Fixtures/diet-truth-table.json" '
        '"Catalogue/tools/dish_check.py"',), env=CATALOGUE_ENV),
    Step("lint cases export", KIT, (
        'python -I -B Tests/Fixtures/tools/export_lint_cases.py Catalogue/tools "$RUNNER_TEMP/lint-cases.json"',),
        needs=("unicode",), env=CATALOGUE_ENV, subst={"RUNNER_TEMP": "runner-temp"}),
    # Compares the file the step above wrote, so it needs what that step needs.
    Step("lint cases match the oracle", KIT, ('cmp "$RUNNER_TEMP/lint-cases.json" Tests/Fixtures/lint-cases.json',),
         needs=("unicode",), env=CATALOGUE_ENV, subst={"RUNNER_TEMP": "runner-temp"}),

    # deno job
    Step("no esm.sh imports", ".", (
        """if grep -rnE "['\\"\\`]https?://esm\\.sh/" supabase/ || grep -n "esm\\.sh" deno.lock; then""",
    ), run=Internal("esm-sh")),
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
    Step("bundle quality gates", KIT, ("swift run -c release wsie-sim --gates quality-gates.json",),
         needs=("swift",)),

    # features-typecheck job
    Step("features compile", ".", ("python3 -I -B scripts/typecheck_features.py",), needs=("swift", "GRDB")),
    # Its own step, so a red or slow test run never hides the compile's result.
    Step("features tests", ".", ("python3 -I -B scripts/typecheck_features.py --test",), needs=("swift", "GRDB")),
)

# Checks CI cannot make: Internal steps with no CI line.
LOCAL_STEPS = (
    Step("workflows load in PyYAML as ci_workflow reads them", ".", (), run=Internal("workflow-yaml"),
         needs=("PyYAML",)),
)

# CI lines in Linux jobs that no local step runs: (folder, line, reason).
CI_ONLY = (
    (KIT, "swift --version", "prints the toolchain version; checks nothing"),
    (".", "apt-get update", "features-typecheck job: installs what the Swift image lacks; checks nothing"),
    (".", "apt-get install --yes --no-install-recommends git libsqlite3-dev python3", "as above"),
    (".", "python3 -I -B scripts/typecheck_features.py --fetch",
     "features-typecheck job: clones GRDB; preflight uses no network, so its GRDB need names this command"),
    (".", "judge=HEAD", "changes job: decides from the pull request and GitHub's run records whether macos runs"),
    (".", 'if [ "$GITHUB_EVENT_NAME" = pull_request ]; then judge=HEAD^1; fi', "changes job, as above"),
    (".", 'git show "$judge:scripts/ci/engine_only.py" > "$RUNNER_TEMP/engine_only.py"', "changes job, as above"),
    (".", 'python3 -I -B "$RUNNER_TEMP/engine_only.py" decide',
     "changes job, as above; its rules are tested by the macOS gate tests step"),
    (".", "python3 -I -B scripts/ci/engine_only.py vouch", "vouch job: records that macos passed on this tree"),
    (".", """grep -E '^[A-Z_]+=' .github/macos.env | tee -a "$GITHUB_OUTPUT\"""",
     "target job: hands macos.env's values to the macos job; its one failure (no KEY= line) is the "
     "MACOS_RUNNER check's too"),
    (".", "python3 -I -B -u scripts/ci/runner_wait.py watch",
     "runner-wait job: watches the run's own Mac jobs through GitHub's API; test_runner_wait.py tests it"),
    (".", "python3 -I -B -u scripts/ci/runner_wait.py cancel", "runner-wait job, as above"),
)

# Every `uses:` in a Linux job (an action, or a workflow that cannot be read here), with
# the reason no local step stands for it. Today all four set up a runner and check nothing.
CI_ACTIONS = {
    "actions/checkout": "puts the commit's files on the runner; a local run has them",
    "actions/setup-python": "picks CI's Python; preflight runs on one Python and skips the Unicode steps on "
                            "another Unicode version",
    "denoland/setup-deno": "installs CI's deno; preflight compares the local deno with its deno-version",
    "actions/upload-artifact": "stores files from the run; checks nothing",
}

# How CI runs the Linux jobs, apart from their command lines. read_ci() compares ci.yml
# with each table and raises on any difference, so a change there fails the tests until
# the table (and, where it matters, a local step) follows it.

# Each Linux job's `container:`, as ci_workflow reads it ({"image": ..., "env": {...}}).
# ci.yml gives the Swift image's version only in a comment beside the digest, so
# CI_SWIFT writes it down; a test ties scripts/swiftw.cmd's toolchain to it, and the
# Swift steps compare `swift --version` with it.
CI_SWIFT_IMAGE = "swift@sha256:27e5cc21c07d96c69772d5ac5051c96fbb5c0ea4732ffcc598f173d8a29e4670"
CI_CONTAINERS = {"linux": {"image": CI_SWIFT_IMAGE, "env": {}},
                 "features-typecheck": {"image": CI_SWIFT_IMAGE, "env": {}}}
CI_SWIFT = "6.2.4"

# Every `uses:` of a Linux job: (job, action, its `with:` inputs). deno's version is read
# from ci.yml when compared (ci_deno); this table only makes its change visible here.
CI_ACTION_INPUTS = (
    ("linux", "actions/checkout", ()),
    ("features-typecheck", "actions/checkout", (("persist-credentials", "false"),)),
    ("hygiene", "actions/checkout", (("fetch-depth", "0"),)),
    ("hygiene", "actions/setup-python", (("python-version", "3.13"),)),
    ("design", "actions/checkout", ()),
    ("changes", "actions/checkout", (("fetch-depth", "0"),)),
    ("deno", "actions/checkout", ()),
    ("deno", "denoland/setup-deno", (("deno-version", "v2.9.5"),)),
    ("catalogue", "actions/checkout", ()),
    ("catalogue", "actions/setup-python", (("python-version", "3.13"),)),
    ("target/read", "actions/checkout", (("sparse-checkout", ".github/macos.env"),
                                         ("sparse-checkout-cone-mode", "false"))),
    ("runner-wait/watch", "actions/checkout", (
        ("persist-credentials", "false"),
        ("sparse-checkout", ".github/macos.env\nscripts/ci/retry_macos.py\nscripts/ci/runner_wait.py\n"
                            "scripts/ci_workflow.py"),
        ("sparse-checkout-cone-mode", "false"))),
    ("runner-wait/watch", "actions/upload-artifact", (
        ("if-no-files-found", "error"), ("name", "${{ steps.watch.outputs.marker }}"),
        ("path", "${{ steps.watch.outputs.path }}"), ("retention-days", "7"))),
    ("vouch", "actions/checkout", (("fetch-depth", "2"),)),
    ("vouch", "actions/upload-artifact", (
        ("if-no-files-found", "error"), ("name", "${{ steps.record.outputs.name }}"), ("overwrite", "true"),
        ("path", "${{ steps.record.outputs.path }}"), ("retention-days", "7"))),
)

# Every `if:` and `continue-on-error:` on a Linux job or step ("" for the job), with the
# reason it does not stop a check that preflight runs from running or failing CI.
ALWAYS = "${{ !cancelled() }}"
AFTER_PACKAGES = "${{ !cancelled() && steps.packages.outcome == 'success' }}"
WHY_ALWAYS = "runs even when an earlier check failed, so one failure does not hide another"
WHY_PACKAGES = "as above, but not when the Python packages step failed; that step fails the job then"
WHY_CHANGES = "changes job: picks whether macos runs; a manual run skips it and a failure here means macos runs"
WHY_VOUCH = "vouch job: records a macos pass after it; it checks nothing, so it may fail without failing the run"
WHY_WATCH = "runner-wait job: watches the Mac job's wait for a runner; it checks nothing"
CI_CONDITIONS = (
    ("hygiene", "macOS gate tests", "if", ALWAYS, WHY_ALWAYS),
    ("hygiene", "Tour record tests", "if", ALWAYS, WHY_ALWAYS),
    ("hygiene", "Shipped-migrations check tests", "if", ALWAYS, WHY_ALWAYS),
    ("hygiene", "Shipped migrations are frozen", "if", ALWAYS, WHY_ALWAYS),
    ("hygiene", "Python for the Unicode tables", "if", ALWAYS, WHY_ALWAYS),
    ("hygiene", "Unicode tables match their generator", "if", ALWAYS, WHY_ALWAYS),
    ("changes", "Decide", "if", "${{ github.event_name != 'workflow_dispatch' }}", WHY_CHANGES),
    ("changes", "Decide", "continue-on-error", "true", WHY_CHANGES),
    ("catalogue", "Self-tests", "if", AFTER_PACKAGES, WHY_PACKAGES),
    ("catalogue", "Lint and coverage of every dish file", "if", AFTER_PACKAGES, WHY_PACKAGES),
    ("catalogue", "Obvious facts", "if", ALWAYS, WHY_ALWAYS),
    ("catalogue", "Diet truth table", "if", AFTER_PACKAGES, WHY_PACKAGES),
    ("catalogue", "Mutant runner", "if", ALWAYS, WHY_ALWAYS),
    ("catalogue", "Python for the lint cases", "if", ALWAYS, WHY_ALWAYS),
    ("catalogue", "Lint cases match the oracle", "if", ALWAYS, WHY_ALWAYS),
    ("runner-wait", "", "if", "${{ !cancelled() && needs.target.result == 'success' && "
                              "needs.changes.outputs.skip_macos != 'true' }}", WHY_WATCH),
    ("runner-wait/watch", "", "continue-on-error", "true", WHY_WATCH),
    ("runner-wait/watch", "Upload the marker", "if", "${{ steps.watch.outputs.marker != '' }}", WHY_WATCH),
    ("runner-wait/watch", "Cancel the run", "if", "${{ steps.watch.outputs.marker != '' }}", WHY_WATCH),
    ("vouch", "", "if", "${{ needs.macos.result == 'success' }}", WHY_VOUCH),
    ("vouch", "", "continue-on-error", "true", WHY_VOUCH),
)


def read_ci(path=CI_FILE, root=ROOT, text=None):
    """ci.yml as ci_workflow reads it, after a check that its Linux jobs' containers,
    action inputs, `if:` and `continue-on-error:` are the ones the tables above list;
    any difference raises WorkflowError."""
    wf = ci_workflow.read(path, root, text=text)
    linux = {name for name, job in wf.jobs.items() if not job.macos}

    def frozen(container):
        return container["image"], tuple(sorted(container["env"].items()))

    seen = {
        "container": Counter((j, frozen(c)) for j, c in wf.containers.items() if j in linux),
        "action input": Counter((u.job, u.action, u.inputs) for u in wf.uses if u.job in linux),
        "condition": Counter((c.job, c.step, c.key, c.value) for c in wf.conditions if c.job in linux),
    }
    listed = {
        "container": Counter((j, frozen(c)) for j, c in CI_CONTAINERS.items()),
        "action input": Counter(CI_ACTION_INPUTS),
        "condition": Counter(row[:4] for row in CI_CONDITIONS),
    }
    problems = []
    for what in seen:
        problems += [f"ci.yml has this {what}, which preflight.py does not list: {x}"
                     for x in sorted((seen[what] - listed[what]).elements())]
        problems += [f"preflight.py lists this {what}, which ci.yml does not have: {x}"
                     for x in sorted((listed[what] - seen[what]).elements())]
    if problems:
        raise ci_workflow.WorkflowError("\n".join(problems))
    return wf


def listed_ci_lines():
    """Every (folder, line) that a step or CI_ONLY lists, duplicates kept."""
    return [(step.cwd, line) for step in STEPS for line in step.ci] + [(cwd, line) for cwd, line, _ in CI_ONLY]


def swift_launcher():
    if os.name == "nt":
        return [str(ROOT / "scripts" / "swiftw.cmd")]
    return ["swift"]


def derive(line, values=None):
    """The local argv for a CI command line; each $VAR comes from `values`, and one
    left over raises (it would mean something else here)."""
    words = shlex.split(line)
    for name, value in (values or {}).items():
        words = [w.replace("${" + name + "}", value).replace("$" + name, value) for w in words]
    for word in words:
        if re.search(r"\$\{?[A-Za-z_]", word):
            raise ValueError(f"preflight: {word!r} in {line!r} has a variable with no local value")
    head = words[0]
    if head in ("python3", "python", ".venv/bin/python"):
        launcher = [sys.executable]
    elif head == "swift":
        launcher = swift_launcher()
    elif head in ("deno", "node"):
        launcher = [head]
    elif head == "cmp":
        launcher = internal_argv("cmp")
    else:
        raise ValueError(f"preflight: no local launcher for {head!r} in {line!r}")
    return [*launcher, *words[1:]]


def unicode_pin():
    m = re.search(r'^UNICODE = "([0-9.]+)"', UNICODE_SCRIPT.read_text(encoding="utf-8"), re.M)
    if not m:
        raise SystemExit(f"preflight: no UNICODE pin found in {UNICODE_SCRIPT.relative_to(ROOT).as_posix()}")
    return m.group(1)


UNICODE_PIN = unicode_pin()


def output_of(argv):
    """The process's stdout, or None when it cannot start or fails."""
    try:
        done = subprocess.run(argv, cwd=ROOT, capture_output=True, text=True)
    except OSError:
        return None
    return done.stdout if done.returncode == 0 else None


@cache
def merge_base():
    """The commit this branch left origin/main at; '' when git or origin/main is missing. Nothing is fetched."""
    return (output_of(["git", "merge-base", "HEAD", "origin/main"]) or "").strip()


# Each need: (the name SKIPPED prints, or a function that gives it; a probe that is true
# when the need is met).
NEEDS = {
    "swift": (f"Swift toolchain ({Path(swift_launcher()[0]).name} --version failed)",
              lambda: output_of([*swift_launcher(), "--version"]) is not None),
    "GRDB": (lambda: f"GRDB {typecheck_features.grdb_version()} sources; run python -I -B "
                     "scripts/typecheck_features.py --fetch",
             lambda: typecheck_features.grdb_checkout().is_dir()),
    "deno": ("deno", lambda: shutil.which("deno") is not None),
    "node": ("Node.js", lambda: shutil.which("node") is not None),
    "Pillow": ("Pillow (pip install pillow)", lambda: output_of([sys.executable, "-c", "import PIL"]) is not None),
    "openpyxl": (f"openpyxl (pip install -r {CATALOGUE}/tools/requirements.txt)",
                 lambda: output_of([sys.executable, "-c", "import openpyxl"]) is not None),
    # gen-unicode-tables.py --check passes with a warning on another Unicode version, so
    # running it there would print PASS for a check that did not happen.
    "unicode": (lambda: f"Python with Unicode {UNICODE_PIN}, the pin in scripts/gen-unicode-tables.py; "
                        f"this one has {unicodedata.unidata_version}",
                lambda: unicodedata.unidata_version == UNICODE_PIN),
    "merge-base": ("a merge base with origin/main: no origin/main here; run git fetch origin",
                   lambda: bool(merge_base())),
    # The check runs under -I, so the probe does too. Preflight installs nothing.
    "PyYAML": (f"PyYAML: {Path(sys.executable).name} -I cannot import yaml; -I leaves out user "
               "site-packages, so a pip --user copy is not seen",
               lambda: output_of([sys.executable, "-I", "-c", "import yaml"]) is not None),
}


@cache
def ci_workflow_read():
    try:
        return ci_workflow.read(CI_FILE)
    except ci_workflow.WorkflowError as ex:
        raise SystemExit(f"preflight: cannot read ci.yml: {ex}") from None


def one(found, what):
    if len(found) != 1:
        raise SystemExit(f"preflight: expected one {what}, found {sorted(found) or 'none'}")
    return found.pop()


def ci_deno():
    uses = [u for u in ci_workflow_read().uses if u.action == "denoland/setup-deno"]
    pins = {dict(u.inputs).get("deno-version") for u in uses}
    if None in pins:
        raise SystemExit("preflight: a denoland/setup-deno step in ci.yml has no deno-version, so CI's deno "
                         "is whatever the action picks; pin it")
    return one(pins, "deno-version in ci.yml").lstrip("v")


def version_of(argv, pattern):
    """The version `pattern` finds in the output of `argv`, or "unknown"."""
    m = re.search(pattern, output_of(argv) or "", re.M)
    return m.group(1) if m else "unknown"


def local_swift():
    return version_of([*swift_launcher(), "--version"], r"Swift version (\S+)")


def ci_pillow():
    pins = {m for c in ci_workflow_read().commands for m in re.findall(r"(?i)\bpillow==([0-9][^\"'\s]*)", c.line)}
    return one(pins, "pillow== pin in ci.yml")


def ci_openpyxl():
    pins = set(re.findall(r"(?m)^openpyxl==(\S+)", OPENPYXL_PINS.read_text(encoding="utf-8")))
    return one(pins, f"openpyxl== pin in {OPENPYXL_PINS.relative_to(ROOT).as_posix()}")


def local_deno():
    return version_of(["deno", "--version"], r"\Adeno (\S+)")


def local_module(module):
    return lambda: (output_of([sys.executable, "-c", f"import {module}; print({module}.__version__)"])
                    or "unknown").strip()


# Needs whose version CI pins: (CI's pin, the local version), both read when asked.
VERSIONS = {
    "swift": (lambda: CI_SWIFT, local_swift),
    "deno": (ci_deno, local_deno),
    "Pillow": (ci_pillow, local_module("PIL")),
    "openpyxl": (ci_openpyxl, local_module("openpyxl")),
}

def argv_of(step, values):
    """The local argv of a step; `values` maps each VALUES name to its value."""
    if isinstance(step.run, Internal):
        return internal_argv(step.run.name)
    line = step.ci[0] if step.run is None else step.run
    return derive(line, {var: values[name] for var, name in step.subst.items()})


def check_esm_sh(root=ROOT):
    hits = []
    pattern, lock_pattern = re.compile(ESM_PATTERN), re.compile(LOCK_PATTERN)
    for folder, _, files in os.walk(root / ESM_DIR):
        for name in sorted(files):
            path = Path(folder) / name
            for no, line in enumerate(path.read_bytes().decode("utf-8", "replace").split("\n"), 1):
                if pattern.search(line):
                    hits.append(f"{path.relative_to(root).as_posix()}:{no}: {line.strip()}")
    lock = root / LOCK_FILE
    if lock.exists():
        for no, line in enumerate(lock.read_text(encoding="utf-8").split("\n"), 1):
            if lock_pattern.search(line):
                hits.append(f"{LOCK_FILE}:{no}: {line.strip()}")
    for hit in hits:
        print(hit)
    if hits:
        print("Import with npm: or jsr:, not esm.sh (see supabase/functions/_shared_wsie/db.ts).")
        return 1
    print("no esm.sh imports")
    return 0


def check_macos_runner(root=ROOT):
    path = root / MACOS_ENV
    if path.exists() and re.search(MACOS_RUNNER_PATTERN, path.read_text(encoding="utf-8"), re.M):
        print(f"{MACOS_ENV} sets MACOS_RUNNER")
        return 0
    print(f"MACOS_RUNNER missing from {MACOS_ENV}")
    return 1


def check_cmp(first, second):
    """cmp's exit codes: 0 same bytes, 1 they differ, 2 a file cannot be read."""
    try:
        a, b = Path(first).read_bytes(), Path(second).read_bytes()
    except OSError as ex:
        print(f"cmp: {ex}")
        return 2
    if a != b:
        print(f"{first} {second} differ")
        return 1
    return 0


def as_reader_reads(value):
    """A loaded YAML value in ci_workflow's terms: every scalar as text, with no last line
    break (the reader drops a block's last one; no step reads it), and the key YAML 1.1
    reads as true named `on`, as GitHub reads it."""
    if isinstance(value, dict):
        return {"on" if k is True else as_reader_reads(k): as_reader_reads(v) for k, v in value.items()}
    if isinstance(value, list):
        return [as_reader_reads(v) for v in value]
    if isinstance(value, bool):
        return "true" if value else "false"
    return None if value is None else str(value).rstrip("\n")


def first_difference(a, b, path=""):
    """Where two values from as_reader_reads first differ, or None; `a` is PyYAML's."""
    if isinstance(a, dict) and isinstance(b, dict):
        for key in sorted(a.keys() | b.keys(), key=str):
            if key not in a or key not in b:
                return f"{path}.{key}: only in {'PyYAML' if key in a else 'ci_workflow'}"
            found = first_difference(a[key], b[key], f"{path}.{key}")
            if found:
                return found
        return None
    if isinstance(a, list) and isinstance(b, list):
        if len(a) != len(b):
            return f"{path}: {len(a)} items against {len(b)}"
        for i, (x, y) in enumerate(zip(a, b)):
            found = first_difference(x, y, f"{path}[{i}]")
            if found:
                return found
        return None
    if isinstance(a, (dict, list)) or isinstance(b, (dict, list)):
        return f"{path}: {type(a).__name__} against {type(b).__name__}"
    return None if a == b else f"{path}: {a!r} against {b!r}"


def check_workflow_yaml(root=ROOT, yaml_load=None):
    """Every workflow loads in PyYAML and in ci_workflow, to the same values. GitHub runs
    no job of a workflow that does not parse, so CI cannot catch one; ci_workflow reads a
    subset and could take a line real YAML refuses."""
    if yaml_load is None:
        import yaml
        yaml_load = yaml.safe_load
    folder = root / WORKFLOWS
    paths = sorted(p for p in folder.glob("*") if p.suffix in (".yml", ".yaml"))
    problems = [] if paths else [f"no workflows in {folder}"]
    for path in paths:
        text = path.read_text(encoding="utf-8")
        try:
            real = yaml_load(text)
        except Exception as ex:  # any error PyYAML raises is a refusal
            problems.append(f"{path.name}: PyYAML refuses it: {ex}")
            continue
        try:
            read = ci_workflow.load(text, path.name)
        except ci_workflow.WorkflowError as ex:
            problems.append(f"{path.name}: ci_workflow refuses it: {ex}")
            continue
        found = first_difference(as_reader_reads(real), as_reader_reads(read))
        if found:
            problems.append(f"{path.name}: PyYAML and ci_workflow differ at {found}")
    for problem in problems:
        print(problem)
    if not problems:
        print(f"{len(paths)} workflows load in PyYAML as ci_workflow reads them")
    return 1 if problems else 0


INTERNAL = {"esm-sh": check_esm_sh, "macos-runner": check_macos_runner, "cmp": check_cmp,
            "workflow-yaml": check_workflow_yaml}


def missing_need(step, args, found):
    for need in step.needs:
        if need == "swift" and not args.swift:
            return "--swift not given"
        if need not in found:
            found[need] = NEEDS[need][1]()
        if not found[need]:
            label = NEEDS[need][0]
            return label() if callable(label) else label
    return None


def version_note(step, seen):
    notes = []
    for need in step.needs:
        if need in VERSIONS:
            if need not in seen:
                ci_pin, local = VERSIONS[need]
                seen[need] = (local(), ci_pin())
            here, there = seen[need]
            if here != there:
                notes.append(f"{need} local {here}, CI {there}")
    return "version differs from CI: " + "; ".join(notes) if notes else ""


def main(argv):
    parser = argparse.ArgumentParser(
        description="Run every check CI's Linux jobs run, before a push.",
        epilog="Exit status: 0 when every step passed on CI's versions; 1 when a step failed; 2 when none "
               "failed but a step was skipped or ran on a version that differs from CI (or on a bad option).")
    parser.add_argument("--swift", action="store_true", help="also build and test the Swift package (slow)")
    parser.add_argument("--list", action="store_true", help="print the steps; run nothing")
    parser.add_argument("--internal", choices=sorted(INTERNAL), help=argparse.SUPPRESS)
    parser.add_argument("args", nargs="*", help=argparse.SUPPRESS)
    args = parser.parse_args(argv)
    if args.args and not args.internal:
        parser.error(f"unknown arguments: {' '.join(args.args)}")
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(errors="replace")
    if args.internal:
        return INTERNAL[args.internal](*args.args)
    if args.list:
        for step in STEPS + LOCAL_STEPS:
            needs = f"  [needs {', '.join(step.needs)}]" if step.needs else ""
            shown = (shlex.join(argv_of(step, VALUES)).replace(shlex.quote(sys.executable), "python")
                     .replace(str(ROOT) + os.sep, ""))
            print(f"{step.name}{needs}\n    in {step.cwd}: {shown}")
        return 0

    print(f"preflight: Python {sys.version.split()[0]} (Unicode {unicodedata.unidata_version}); "
          f"merge base with origin/main: {merge_base() or 'none (no origin/main)'}")
    # Steps' output is read as UTF-8; this changes what a child Python writes, not what it checks.
    base_env = {**os.environ, "PYTHONIOENCODING": "utf-8"}
    results, found, seen, started = [], {}, {}, time.monotonic()
    with tempfile.TemporaryDirectory() as runner_temp:
        values = {"runner-temp": runner_temp}
        for step in STEPS + LOCAL_STEPS:
            skipped = missing_need(step, args, found)
            if skipped:
                results.append((step.name, "SKIPPED", skipped))
                print(f"SKIPPED    -     {step.name}  ({skipped})", flush=True)
                continue
            note = version_note(step, seen)
            env = {**base_env, **{k: v for k, v in step.env.items() if "${{" not in v}}
            began = time.monotonic()
            try:
                done = subprocess.run(argv_of(step, values), cwd=ROOT / step.cwd, env=env,
                                      stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
                code, output = done.returncode, done.stdout.decode("utf-8", "replace")
            except (OSError, ValueError) as ex:
                code, output = 1, f"preflight: could not start: {ex}"
            status = "FAIL" if code else ("PASS*" if note else "PASS")
            results.append((step.name, status, note))
            print(f"{status:<8}{time.monotonic() - began:7.1f}s  {step.name}" + (f"  ({note})" if note else ""),
                  flush=True)
            if code:
                print("    " + output.rstrip().replace("\n", "\n    "), flush=True)

    count = {s: sum(1 for _, status, _ in results if status == s) for s in ("PASS", "PASS*", "FAIL", "SKIPPED")}
    print(f"\npreflight: {count['PASS']} passed, {count['PASS*']} passed on a version that differs from CI, "
          f"{count['FAIL']} failed, {count['SKIPPED']} skipped in {time.monotonic() - started:.0f}s")
    for name, status, why in results:
        if status != "PASS":
            print(f"  {status}: {name}" + (f" ({why})" if why else ""))
    if count["FAIL"]:
        return 1
    if count["SKIPPED"] or count["PASS*"]:
        print("Not a clean pass: skipped steps and other versions are not what CI runs.")
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
