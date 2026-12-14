"""Tests for scripts/preflight.py, and its step list against .github/workflows/ci.yml.
Run: python -m unittest discover -s scripts/tests

The rule: every command a CI job other than preflight.MACOS_JOBS runs is a `ci` line of
a preflight step or a CI_ONLY entry, and every line those two list is still in ci.yml.
A new check in ci.yml, or a step left behind after one is removed, fails here.

ci.yml is read with the small parser below, not a YAML library (the scripts use the
standard library only). It reads the shapes ci.yml uses and raises on any `run:` it
cannot read, so a new shape fails the test instead of being skipped. Commands are
normalized as commands() below says.
"""

import re
import subprocess
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import preflight  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
CI = ROOT / ".github" / "workflows" / "ci.yml"

JOB = re.compile(r"^  ([A-Za-z0-9_-]+):\s*(?:#.*)?$")
JOB_KEY = re.compile(r"^    (runs-on|uses):\s*(.*?)\s*$")
STEPS_KEY = re.compile(r"^    steps:\s*$")
STEP_START = re.compile(r"^      - ")
WORKDIR = re.compile(r"^        working-directory:\s*(.*?)\s*$")
RUN = re.compile(r"^(?:      - |        )run:\s*(.*?)\s*$")
ANY_RUN = re.compile(r"^\s*(?:- )?run:\s*\S")
BLOCK = {"|": "keep", "|-": "keep", ">": "fold", ">-": "fold"}
ASSIGN = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*)=(\"[^\"`$()]*\"|[^\s\"'`$;|&<>()]*)$")
DROPPED = re.compile(r"^(?:set -[a-z]+(?: [a-z]+)*|fi|then|else|done|exit \d+|echo [^|&;]*)$")


def cwd_of(value):
    value = value.strip("\"'").rstrip("/")
    return "." if value in ("", ".") else value


def commands(text):
    """The command lines of one `run:` block, normalized: continued lines joined; blanks,
    comments, `set -e...`, `echo` with no `|`, `&` or `;`, `exit N` and lone `fi`/`then`/`else`/`done`
    dropped; a literal assignment made once in the block is dropped and its $name and
    ${name} uses in later lines expanded."""
    joined, held = [], ""
    for raw in text.split("\n"):
        line = raw.strip()
        if line.endswith("\\"):
            held += line[:-1].rstrip() + " "
            continue
        joined.append((held + line).strip())
        held = ""
    if held:
        joined.append(held.strip())
    lines = [line for line in joined if line and not line.startswith("#")]
    values, out = {}, []
    for line in lines:
        for name, value in values.items():
            line = line.replace("${" + name + "}", value)
            line = re.sub(r"\$" + name + r"\b", value, line)
        m = ASSIGN.match(line)
        if m and sum(len(re.findall(r"\b" + m.group(1) + "=", other)) for other in lines) == 1:
            values[m.group(1)] = m.group(2).strip('"')
            continue
        if DROPPED.match(line):
            continue
        out.append(line)
    return out


def parse(text):
    """({job: {"runs-on": ..., "uses": ...}}, [(job, cwd, command line)]) for ci.yml text."""
    lines = text.split("\n")
    jobs, found, read = {}, [], 0
    in_jobs = False
    job = job_cwd = None
    in_steps = False
    step = None  # [cwd or None, [run texts]]

    def end_step():
        nonlocal step, read
        if step is not None:
            cwd = step[0] if step[0] is not None else job_cwd
            read += len(step[1])
            for run in step[1]:
                found.extend((job, cwd, line) for line in commands(run))
        step = None

    i = 0
    while i < len(lines):
        line = lines[i]
        if re.match(r"^jobs:\s*$", line):
            in_jobs = True
        elif re.match(r"^\S", line):
            end_step()
            in_jobs = False
        elif in_jobs and JOB.match(line):
            end_step()
            job, job_cwd, in_steps = JOB.match(line).group(1), ".", False
            jobs[job] = {}
        elif job and JOB_KEY.match(line):
            key, value = JOB_KEY.match(line).groups()
            jobs[job][key] = value
        elif job and STEPS_KEY.match(line):
            in_steps = True
        elif job and WORKDIR.match(line):
            if in_steps and step is not None:
                step[0] = cwd_of(WORKDIR.match(line).group(1))
            elif not in_steps:
                job_cwd = cwd_of(WORKDIR.match(line).group(1))
        if in_steps and STEP_START.match(line):
            end_step()
            step = [None, []]
        m = RUN.match(line) if in_steps and step is not None else None
        if m:
            value = m.group(1)
            if value in BLOCK:
                body, j = [], i + 1
                while j < len(lines) and (not lines[j].strip() or len(lines[j]) - len(lines[j].lstrip()) > 8):
                    body.append(lines[j])
                    j += 1
                while body and not body[-1].strip():
                    body.pop()
                indent = min(len(b) - len(b.lstrip()) for b in body if b.strip())
                body = [b[indent:] for b in body]
                step[1].append("\n".join(body) if BLOCK[value] == "keep" else " ".join(b.strip() for b in body))
                i = j
                continue
            if not value or value[0] in "\"'&*!{[":
                raise ValueError(f"ci.yml line {i + 1}: cannot read this run: {line.strip()}")
            step[1].append(value)
        i += 1
    end_step()
    runs = sum(1 for line in lines if ANY_RUN.match(line))
    if runs != read:
        raise ValueError(f"ci.yml has {runs} run: lines but the parser read {read}")
    return jobs, found


def drift(text):
    """(CI commands no step or CI_ONLY lists, listed lines ci.yml no longer runs)."""
    jobs, found = parse(text)
    ran = {(cwd, line) for job, cwd, line in found if job not in preflight.MACOS_JOBS}
    listed = set(preflight.listed_ci_lines())
    return sorted(ran - listed), sorted(listed - ran)


class ParserTests(unittest.TestCase):
    YML = "\n".join([
        "name: X",
        "jobs:",
        "  one:",
        "    runs-on: ubuntu-latest",
        "    defaults:",
        "      run:",
        "        working-directory: Packages/Kit",
        "    steps:",
        "      - uses: actions/checkout@abc",
        "      - name: Inline",
        "        run: swift build",
        "      - name: Block",
        "        working-directory: .",
        "        run: |",
        "          set -eu",
        "          # a comment",
        "          dir=Tests/Fixtures",
        "          table=\"$dir/t.json\"",
        "          python3 -I -B \"$dir/check.py\" \"$table\" ${dir}/x",
        "          if grep -q x a.txt; then",
        "            echo \"found x\"",
        "            exit 1",
        "          fi",
        "          tool --long \\",
        "            --flag",
        "          echo \"$X\" >> \"$GITHUB_PATH\"",
        "          echo a | tee b",
        "",
        "      - name: Folded",
        "        run: >-",
        "          deno check",
        "          a.ts",
        "          b.ts",
        "  two:",
        "    uses: ./.github/workflows/other.yml",
        "  # a comment between jobs",
        "  three:",
        "    runs-on: ${{ needs.x.outputs.runner }}",
        "    steps:",
        "      - run: make",
        "",
    ])

    def test_reads_jobs_steps_and_folders(self):
        jobs, found = parse(self.YML)
        self.assertEqual(jobs, {"one": {"runs-on": "ubuntu-latest"},
                                "two": {"uses": "./.github/workflows/other.yml"},
                                "three": {"runs-on": "${{ needs.x.outputs.runner }}"}})
        self.assertEqual(found, [
            ("one", "Packages/Kit", "swift build"),
            ("one", ".", 'python3 -I -B "Tests/Fixtures/check.py" "Tests/Fixtures/t.json" Tests/Fixtures/x'),
            ("one", ".", "if grep -q x a.txt; then"),
            ("one", ".", "tool --long --flag"),
            ("one", ".", "echo a | tee b"),
            ("one", "Packages/Kit", "deno check a.ts b.ts"),
            ("three", ".", "make"),
        ])

    def test_a_variable_set_twice_is_not_expanded(self):
        self.assertEqual(commands("x=A\nif y; then x=B; fi\nrun $x"),
                         ["x=A", "if y; then x=B; fi", "run $x"])

    def test_an_assignment_from_a_command_is_kept(self):
        self.assertEqual(commands("x=$(date)\nrun $x"), ["x=$(date)", "run $x"])
        self.assertEqual(commands('x="$(date)"\nrun $x'), ['x="$(date)"', "run $x"])

    def test_an_echo_that_runs_more_is_kept(self):
        self.assertEqual(commands("echo a && check\necho b; check\necho c | check\necho d"),
                         ["echo a && check", "echo b; check", "echo c | check"])

    def test_a_run_outside_a_step_list_raises(self):
        # The parser reads run: only under `steps:`; one anywhere else must not pass unread.
        with self.assertRaises(ValueError):
            parse("jobs:\n  a:\n    runs-on: ubuntu-latest\n    services:\n      - run: make\n")

    def test_a_run_it_cannot_read_raises(self):
        with self.assertRaises(ValueError):
            parse("jobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: \"quoted\"\n")


class CiParity(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.text = CI.read_text(encoding="utf-8")
        cls.jobs, cls.found = parse(cls.text)

    def test_every_ci_command_is_listed_and_every_listed_line_is_in_ci(self):
        missing, extra = drift(self.text)
        self.assertEqual(missing, [], "ci.yml runs these (folder, command) lines, but no preflight step's "
                                      "`ci` and no CI_ONLY entry lists them; add a step to STEPS in "
                                      "scripts/preflight.py, or a CI_ONLY entry with the reason")
        self.assertEqual(extra, [], "scripts/preflight.py lists these lines, but ci.yml no longer runs them")

    def test_a_new_ci_command_fails_the_check(self):
        # The check above must be able to fail: add a step to the design job.
        anchor = "      - name: Tokens and contrast are current\n"
        self.assertIn(anchor, self.text)
        added = self.text.replace(anchor, "      - name: New\n        run: python3 scripts/new_check.py\n\n"
                                  + anchor)
        self.assertEqual(drift(added), ([(".", "python3 scripts/new_check.py")], []))

    def test_a_removed_ci_command_fails_the_check(self):
        line = "        run: python3 -I -B scripts/gen_tokens.py --check\n"
        self.assertIn(line, self.text)
        missing, extra = drift(self.text.replace(line, "        run: true\n"))
        self.assertEqual(missing, [(".", "true")])
        self.assertEqual(extra, [(".", "python3 -I -B scripts/gen_tokens.py --check")])

    def test_only_macos_jobs_are_left_out(self):
        for job, why in preflight.MACOS_JOBS.items():
            self.assertIn(job, self.jobs, f"MACOS_JOBS names {job}, which ci.yml has no more")
            self.assertTrue(why)
            head = self.jobs[job]
            self.assertTrue("macos" in head.get("uses", "") or "needs.target.outputs.runner" in head.get("runs-on", ""),
                            f"{job} is in MACOS_JOBS but does not run on the macOS runner")
        for job, head in self.jobs.items():
            if job not in preflight.MACOS_JOBS:
                self.assertTrue(head.get("runs-on", "").startswith("ubuntu"),
                                f"{job} runs on {head}; preflight covers only Linux jobs, so add it to "
                                "MACOS_JOBS (macOS) or teach preflight its runner")


class StepTableTests(unittest.TestCase):
    def test_names_are_unique_and_each_step_stands_for_ci_lines(self):
        names = [step.name for step in preflight.STEPS]
        self.assertEqual(len(names), len(set(names)))
        for step in preflight.STEPS:
            self.assertTrue(step.ci, step.name)

    def test_no_line_is_listed_twice(self):
        lines = preflight.listed_ci_lines()
        self.assertEqual(len(lines), len(set(lines)))

    def test_a_derived_step_runs_its_ci_line(self):
        for step in preflight.STEPS:
            if isinstance(step.run, tuple):
                continue
            line = step.ci[0] if step.run is None else step.run
            if step.run is None:
                self.assertEqual(len(step.ci), 1, f"{step.name}: several ci lines; say which one `run` is")
            self.assertIn(line, step.ci, step.name)
            preflight.derive(line)  # raises ValueError for a first word with no local launcher

    def test_every_need_is_known(self):
        for step in preflight.STEPS:
            for need in step.needs:
                self.assertIn(need, preflight.NEEDS, step.name)

    def test_list_prints_every_step(self):
        out = subprocess.run([sys.executable, "-I", "-B", str(ROOT / "scripts" / "preflight.py"), "--list"],
                             capture_output=True, text=True, encoding="utf-8")
        self.assertEqual(out.returncode, 0, out.stderr)
        for step in preflight.STEPS:
            self.assertIn(step.name, out.stdout)


class EsmShTests(unittest.TestCase):
    def test_finds_an_esm_sh_import(self):
        self.assertTrue(preflight.ESM_SH.search("import x from 'https://esm.sh/x@1';"))
        self.assertTrue(preflight.ESM_SH.search("await import(\"http://esm.sh/y\")"))
        self.assertFalse(preflight.ESM_SH.search("import x from 'npm:x@1';"))


if __name__ == "__main__":
    unittest.main()
