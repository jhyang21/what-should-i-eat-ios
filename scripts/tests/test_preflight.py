"""Tests for scripts/preflight.py and scripts/ci_workflow.py, and preflight's step list
against .github/workflows/ci.yml. Run: python -m unittest discover -s scripts/tests

The parity tests have two jobs: (A) a clean local pass means CI's Linux jobs would pass,
and (B) CI cannot be weakened without a change here. Both are done the same way: fail
closed. A key or shell form the reader does not know raises, so it cannot change unseen.

The rule: every command a CI job on a Linux runner runs (in ci.yml and the local
workflows it calls) is a `ci` line of a preflight step or a CI_ONLY entry, with the env
CI gives it; every `uses:` in those jobs is a set-up action, with the inputs
CI_ACTION_INPUTS lists; each job's container is the one CI_CONTAINERS lists; every `if:`
and `continue-on-error:` is one CI_CONDITIONS lists with its reason; and every line and
setting preflight lists is still in CI. A change in either direction fails here, and so
does any shape of workflow that ci_workflow.py cannot read. Read but not compared:
timeout-minutes; a job's `needs:`; the workflow's `on:` triggers; action refs (@sha).
The Python version is printed, not compared.
"""

import contextlib
import io
import re
import shlex
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import ci_workflow  # noqa: E402
import preflight  # noqa: E402
from ci_workflow import WorkflowError, commands  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
CI = preflight.CI_FILE


def linux(wf):
    return [c for c in wf.commands if not wf.jobs[c.job].macos]


def drift(text=None, root=ROOT):
    """(CI commands no step or CI_ONLY lists, listed lines CI no longer runs)."""
    ran = {(c.cwd, c.line) for c in linux(preflight.read_ci(CI, root, text))}
    listed = set(preflight.listed_ci_lines())
    return sorted(ran - listed), sorted(listed - ran)


def linux_uses(text=None, root=ROOT):
    wf = preflight.read_ci(CI, root, text)
    return {u.action for u in wf.uses if not wf.jobs[u.job].macos}


def unlisted_uses(text=None, root=ROOT):
    return sorted(linux_uses(text, root) - set(preflight.CI_ACTIONS))


def env_drift(text=None, root=ROOT):
    """(step, CI line, CI's env, the step's env) where they differ, and (step, name) for
    each env value CI computes that the step does not substitute."""
    by_line = {}
    for c in linux(preflight.read_ci(CI, root, text)):
        by_line.setdefault((c.cwd, c.line), set()).add(c.env)
    differ, unsubstituted = [], []
    for step in preflight.STEPS:
        for line in step.ci:
            for env in by_line.get((step.cwd, line), ()):
                if dict(env) != step.env:
                    differ.append((step.name, line, dict(env), step.env))
                unsubstituted += [(step.name, k) for k, v in env if "${{" in v and k not in step.subst]
    return differ, sorted(set(unsubstituted))


def edit(text, old, new):
    assert text.count(old) == 1, old
    return text.replace(old, new)


def workflow(jobs, top=""):
    return "name: X\n" + top + "jobs:\n" + jobs


class ReaderTests(unittest.TestCase):
    """ci_workflow's YAML subset: what it reads, and that it raises on the rest."""

    def test_reads_jobs_steps_folders_and_env(self):
        text = workflow("\n".join([
            "  one:",
            "    runs-on: ubuntu-latest",
            "    env:",
            "      A: one",
            "    defaults:",
            "      run:",
            "        shell: bash",
            "        working-directory: Packages/Kit",
            "    steps:",
            "      - uses: actions/checkout@abc",
            "      - name: Inline",
            "        run: swift build",
            "      - name: Block",
            "        working-directory: .",
            "        env:",
            "          B: \"two\"",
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
            "",
        ]) + "\n")
        wf = ci_workflow.read("x.yml", text=text)
        self.assertEqual([(c.cwd, c.line, c.env) for c in wf.commands], [
            ("Packages/Kit", "swift build", (("A", "one"),)),
            (".", 'python3 -I -B "Tests/Fixtures/check.py" "Tests/Fixtures/t.json" Tests/Fixtures/x',
             (("A", "one"), ("B", "two"))),
            (".", "if grep -q x a.txt; then", (("A", "one"), ("B", "two"))),
            (".", "tool --long --flag", (("A", "one"), ("B", "two"))),
            (".", 'echo "$X" >> "$GITHUB_PATH"', (("A", "one"), ("B", "two"))),
            (".", "echo a | tee b", (("A", "one"), ("B", "two"))),
            ("Packages/Kit", "deno check a.ts", (("A", "one"),)),
        ])
        self.assertEqual([u.action for u in wf.uses], ["actions/checkout"])

    def test_container_env_reaches_its_commands_under_job_and_step_env(self):
        text = workflow("  a:\n    runs-on: ubuntu-latest\n    container:\n      image: x\n      env:\n"
                        "        A: box\n        B: box\n    env:\n      B: job\n    steps:\n      - run: check\n")
        wf = ci_workflow.read("x.yml", text=text)
        self.assertEqual(wf.containers, {"a": {"image": "x", "env": {"A": "box", "B": "box"}}})
        self.assertEqual(wf.commands[0].env, (("A", "box"), ("B", "job")))

    def test_a_plain_run_continued_on_the_next_lines_is_read_whole(self):
        text = workflow("  a:\n    runs-on: ubuntu-latest\n    steps:\n"
                        "      - run: python3 check.py\n          || true\n"
                        "      - name: B\n        run: one\n          && two\n")
        self.assertEqual([c.line for c in ci_workflow.read("x.yml", text=text).commands],
                         ["python3 check.py || true", "one && two"])

    def test_colons_yaml_allows_are_kept(self):
        text = workflow("  a:\n    runs-on: ubuntu-latest\n    steps:\n"
                        "      - name: 'Lint: no loops'\n        run: curl https://x/a:b # c: d\n")
        self.assertEqual([c.line for c in ci_workflow.read("x.yml", text=text).commands], ["curl https://x/a:b"])

    def test_an_empty_flow_mapping_is_an_empty_mapping(self):
        self.assertEqual(ci_workflow.load("permissions: {} # none\non: push\n"), {"permissions": {}, "on": "push"})
        with self.assertRaises(WorkflowError):
            ci_workflow.load("permissions: {}\n  contents: read\n")

    def test_shapes_it_cannot_read_raise(self):
        steps = "  a:\n    runs-on: ubuntu-latest\n    steps:\n"
        cases = {
            "a quoted run that goes on": steps + '      - run: "check"\n          || true\n',
            "an anchor": steps + "      - run: &x check\n",
            "a flow mapping": steps + "      - with: {a: 1}\n        uses: x/y@1\n",
            "a comment inside a plain run": steps + "      - run: check\n          # c\n          more\n",
            "': ' inside a plain name": steps + "      - name: Lint: no loops\n        run: a\n",
            "':' ending a plain run": steps + "      - run: a:\n",
            "':' then a tab in a plain run": steps + "      - run: a:\tb\n",
            "': ' on a continued plain line": steps + "      - run: a\n          b: c\n",
            "': ' inside a flow item": steps + "      - run: a\n        with:\n          x: [a: b]\n",
            "a key twice": steps + "      - run: a\n        run: b\n",
            "an unknown step key": steps + "      - run: a\n        services: b\n",
            "an unknown job key": "  a:\n    runs-on: ubuntu-latest\n    services:\n      - run: make\n",
            "a step with no run or uses": steps + "      - name: nothing\n",
            "another shell": steps + "      - run: a\n        shell: pwsh\n",
            "a job default shell": "  a:\n    runs-on: ubuntu-latest\n    defaults:\n      run:\n"
                                   "        shell: python\n    steps:\n      - run: a\n",
            "a job default it does not know": "  a:\n    runs-on: ubuntu-latest\n    defaults:\n"
                                              "      run:\n        timeout: 1\n    steps:\n      - run: a\n",
            "a runner neither Linux nor macOS": "  a:\n    runs-on: windows-latest\n    steps:\n      - run: a\n",
            "a runner it cannot trace": "  a:\n    runs-on: ${{ matrix.os }}\n    steps:\n      - run: a\n",
            "a write to GITHUB_ENV": steps + '      - run: echo "A=1" >> "$GITHUB_ENV"\n',
            "set -a": steps + "      - run: |\n          set -a\n          check\n",
            "export": steps + "      - run: |\n          export A=1\n          check\n",
            "source": steps + "      - run: |\n          source env.sh\n          check\n",
            "an unknown escape": steps + '      - run: "a\\qb"\n',
            "a quote not closed on its line": steps + '      - run: "check\n',
            "text after a quote": steps + '      - run: "a" b\n',
            "an empty flow item": steps + "      - run: a\n        with:\n          x: [a, , b]\n",
            "text after a quoted flow item": steps + "      - run: a\n        with:\n          x: ['a' b]\n",
            "a special first character in a flow item": steps + "      - run: a\n        with:\n          x: [*a]\n",
            "a nested flow sequence": steps + "      - run: a\n        with:\n          x: [a, [b]]\n",
            "an indent indicator": steps + "      - run: |2\n          check\n",
            "a block whose first line is deeper": steps + "      - run: |\n            a\n          b\n",
            "a deeper line in a folded block": steps + "      - run: >\n          a\n            b\n",
            "a tab indent": steps + "      - run: a\n\tname: b\n",
            "a sequence where a key belongs": steps + "      - run: a\n        - b\n",
            "a line that is not key: value": steps + "      - run: a\n        just text\n",
            "env that is not a mapping": steps + "      - run: a\n        env: x\n",
            "with that is not a mapping": steps + "      - uses: a/b@1\n        with: x\n",
            "runs-on as a list": "  a:\n    runs-on: [ubuntu-latest]\n    steps:\n      - run: a\n",
            "runs-on reading a job that calls no workflow":
                "  t:\n    runs-on: ubuntu-latest\n    steps:\n      - run: a\n"
                "  a:\n    runs-on: ${{ needs.t.outputs.runner }}\n    steps:\n      - run: a\n",
            "runs-on that cannot be traced through the called workflow":
                "  t:\n    uses: ./.github/workflows/macos-target.yml\n"
                "  a:\n    runs-on: ${{ needs.t.outputs.other }}\n    steps:\n      - run: a\n",
            "a variable used inside single quotes": steps + "      - run: |\n          x=a\n          grep '$x' f\n",
            "inputs to a called workflow": "  t:\n    uses: ./.github/workflows/macos-target.yml\n"
                                           "    with:\n      strict: false\n",
            "inputs to a remote workflow": "  t:\n    uses: org/repo/.github/workflows/w.yml@v1\n"
                                           "    with:\n      strict: false\n",
            "a container key it does not know": "  a:\n    runs-on: ubuntu-latest\n    container:\n"
                                                "      image: x\n      network: none\n    steps:\n      - run: a\n",
            "an assignment to a name the job env gives": "  a:\n    runs-on: ubuntu-latest\n    env:\n"
                                                         "      mode: strict\n    steps:\n"
                                                         "      - run: |\n          mode=lax\n          check $mode\n",
            "an assignment to a name the container env gives":
                "  a:\n    runs-on: ubuntu-latest\n    container:\n      image: x\n      env:\n        mode: strict\n"
                "    steps:\n      - run: |\n          mode=lax\n          check $mode\n",
        }
        for why, jobs in cases.items():
            with self.subTest(why), self.assertRaises(WorkflowError):
                ci_workflow.read("x.yml", text=workflow(jobs))
        with self.subTest("a workflow default shell"), self.assertRaises(WorkflowError):
            ci_workflow.read("x.yml", text=workflow(steps + "      - run: a\n",
                                                    top="defaults:\n  run:\n    shell: pwsh\n"))
        with self.subTest("a top level that is not a mapping"), self.assertRaises(WorkflowError):
            ci_workflow.load("- a\n")

    def test_a_value_is_put_in_as_text(self):
        self.assertEqual(commands("x=a\\1\nrun $x"), ["run a\\1"])

    def test_a_variable_set_twice_is_not_expanded(self):
        self.assertEqual(commands("x=A\nif y; then x=B; fi\nrun $x"), ["x=A", "if y; then x=B; fi", "run $x"])

    def test_an_assignment_from_a_command_is_kept(self):
        self.assertEqual(commands("x=$(date)\nrun $x"), ["x=$(date)", "run $x"])
        self.assertEqual(commands('x="$(date)"\nrun $x'), ['x="$(date)"', "run $x"])

    def test_an_echo_that_runs_more_or_writes_a_file_is_kept(self):
        self.assertEqual(commands("echo a && check\necho b; check\necho c | check\necho d > f\necho e"),
                         ["echo a && check", "echo b; check", "echo c | check", "echo d > f"])

    def test_exit_0_is_kept(self):
        self.assertEqual(commands("if x; then\nexit 0\nfi\nexit 2"), ["if x; then", "exit 0"])

    def test_an_echo_that_runs_a_command_is_kept(self):
        self.assertEqual(commands('echo "$(check)"\necho `check`\necho "$HOME"'), ['echo "$(check)"', "echo `check`"])

    def test_only_set_e_u_x_and_pipefail_are_dropped(self):
        for line in ("set -e", "set -eu", "set -eux", "set -euo pipefail", "set -o pipefail", "set -e -o pipefail",
                     "set -x"):
            with self.subTest(line):
                self.assertEqual(commands(line + "\ncheck"), ["check"])
        for line in ("set -n", "set -o noexec", "set -eun", "set +e", "set -a", "set -o allexport", "set -f",
                     "set", "check; set +e", "if x; then set +e; fi"):
            with self.subTest(line), self.assertRaises(WorkflowError):
                commands(line + "\ncheck")

    def test_an_assignment_no_later_line_uses_raises(self):
        for text in ("x=1\ncheck", "check $x\nx=1", "check\nif y; then x=1; fi", "x=1 check"):
            with self.subTest(text), self.assertRaises(WorkflowError):
                commands(text)

    def test_an_assignment_to_a_runner_or_env_name_raises(self):
        for name in ("PATH", "HOME", "CI", "GITHUB_WORKSPACE", "RUNNER_TEMP", "pythonLocation", "LANG"):
            with self.subTest(name), self.assertRaises(WorkflowError):
                commands(f"{name}=/x\ncheck ${name}")
        for line in ("{ PATH=/x; check $PATH; }", "( PATH=/x; check $PATH )", "! PATH=/x"):
            with self.subTest(line), self.assertRaises(WorkflowError):
                commands(line)
        with self.assertRaises(WorkflowError):
            commands("mode=lax\ncheck $mode", exported={"mode"})
        self.assertEqual(commands("mode=lax\ncheck $mode"), ["check lax"])


class RunnerTests(unittest.TestCase):
    """Which jobs are left out depends on the runner as traced, not on a job's name."""

    def tree(self, called_runner="ubuntu-latest", env="MACOS_RUNNER=mac-label\n"):
        root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, root)
        (root / ".github" / "workflows").mkdir(parents=True)
        (root / ".github" / "macos.env").write_text(env, encoding="utf-8")
        (root / ".github" / "workflows" / "t.yml").write_text("\n".join([
            "on:",
            "  workflow_call:",
            "    outputs:",
            "      runner:",
            "        value: ${{ jobs.read.outputs.runner }}",
            "jobs:",
            "  read:",
            f"    runs-on: {called_runner}",
            "    outputs:",
            "      runner: ${{ steps.r.outputs.MACOS_RUNNER }}",
            "    steps:",
            "      - id: r",
            "        run: grep -E '^[A-Z_]+=' .github/macos.env | tee -a \"$GITHUB_OUTPUT\"",
            "",
        ]), encoding="utf-8")
        return root

    def read(self, root, jobs):
        return ci_workflow.read(root / "ci.yml", root, text=workflow(jobs))

    TRACED = ("  target:\n    uses: ./.github/workflows/t.yml\n"
              "  mac:\n    needs: target\n    runs-on: ${{ needs.target.outputs.runner }}\n"
              "    steps:\n      - run: xcodebuild\n")

    def test_a_runner_read_from_macos_env_is_macos_and_the_called_job_is_read(self):
        wf = self.read(self.tree(), self.TRACED)
        self.assertTrue(wf.jobs["mac"].macos)
        self.assertEqual(wf.jobs["mac"].runner, "mac-label")
        self.assertFalse(wf.jobs["target/read"].macos)
        self.assertIn(("target/read", "grep -E '^[A-Z_]+=' .github/macos.env | tee -a \"$GITHUB_OUTPUT\""),
                      [(c.job, c.line) for c in wf.commands])

    def test_a_called_job_on_macos_is_left_out_and_a_linux_one_is_not(self):
        wf = self.read(self.tree(called_runner="macos-15"), self.TRACED)
        self.assertTrue(wf.jobs["target/read"].macos)
        wf = self.read(self.tree(), "  a:\n    runs-on: macos-15\n    steps:\n      - run: a\n"
                                    "  b:\n    runs-on: ubuntu-24.04\n    steps:\n      - run: b\n")
        self.assertEqual((wf.jobs["a"].macos, wf.jobs["b"].macos), (True, False))

    def test_a_runner_label_macos_env_does_not_give_raises(self):
        with self.assertRaises(WorkflowError):
            self.read(self.tree(env="XCODE_VERSION=1\n"), self.TRACED)

    def test_a_remote_reusable_workflow_is_a_use_to_list(self):
        wf = self.read(self.tree(), "  r:\n    uses: org/repo/.github/workflows/w.yml@v1\n")
        self.assertEqual([u.action for u in wf.uses], ["org/repo/.github/workflows/w.yml"])


class CiParity(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.text = CI.read_text(encoding="utf-8")
        cls.wf = preflight.read_ci()

    def test_every_ci_command_is_listed_and_every_listed_line_is_in_ci(self):
        missing, extra = drift()
        self.assertEqual(missing, [], "CI runs these (folder, command) lines, but no preflight step's `ci` and "
                                      "no CI_ONLY entry lists them; add a step to STEPS in scripts/preflight.py, "
                                      "or a CI_ONLY entry with the reason")
        self.assertEqual(extra, [], "scripts/preflight.py lists these lines, but CI no longer runs them")

    def test_a_new_ci_command_fails_the_check(self):
        anchor = "      - name: Tokens and contrast are current\n"
        added = edit(self.text, anchor, "      - name: New\n        run: python3 scripts/new_check.py\n\n" + anchor)
        self.assertEqual(drift(added), ([(".", "python3 scripts/new_check.py")], []))

    def test_a_removed_ci_command_fails_the_check(self):
        line = "        run: python3 -I -B scripts/gen_tokens.py --check\n"
        missing, extra = drift(edit(self.text, line, "        run: true\n"))
        self.assertEqual(missing, [(".", "true")])
        self.assertEqual(extra, [(".", "python3 -I -B scripts/gen_tokens.py --check")])

    def test_a_continued_plain_run_fails_the_check(self):
        line = "        run: python3 -I -B scripts/gen_tokens.py --check\n"
        for tail in ("|| true", "&& other_check"):
            with self.subTest(tail):
                missing, extra = drift(edit(self.text, line, line + "          " + tail + "\n"))
                self.assertEqual(missing, [(".", "python3 -I -B scripts/gen_tokens.py --check " + tail)])
                self.assertEqual(extra, [(".", "python3 -I -B scripts/gen_tokens.py --check")])

    def test_every_use_is_listed_and_every_listed_use_is_in_ci(self):
        self.assertEqual(unlisted_uses(), [], "a `uses:` in a Linux job that CI_ACTIONS does not list")
        used = linux_uses()
        for action, why in preflight.CI_ACTIONS.items():
            self.assertTrue(why, action)
            self.assertIn(action, used, f"CI_ACTIONS lists {action}, which no Linux job uses")

    def test_a_new_use_or_composite_action_fails_the_check(self):
        anchor = "      - name: Tokens and contrast are current\n"
        for action in ("someone/lint-action", "./.github/actions/check"):
            with self.subTest(action):
                added = edit(self.text, anchor, f"      - uses: {action}@v1\n" + anchor)
                self.assert_settings_drift(added, action)

    def test_ci_env_matches_each_steps_env(self):
        differ, unsubstituted = env_drift()
        self.assertEqual(differ, [], "a step's `env` differs from what CI gives its lines")
        self.assertEqual(unsubstituted, [], "CI computes these env values; the step must say what each is here")

    def test_a_new_env_on_a_check_step_fails_the_check(self):
        line = "        run: python3 -I -B scripts/gen_tokens.py --check\n"
        differ, _ = env_drift(edit(self.text, line, "        env:\n          STRICT: \"1\"\n" + line))
        self.assertEqual([(d[0], d[2]) for d in differ], [("tokens and contrast are current", {"STRICT": "1"})])
        _, unsubstituted = env_drift(edit(self.text, line, "        env:\n          REF: ${{ github.sha }}\n" + line))
        self.assertEqual(unsubstituted, [("tokens and contrast are current", "REF")])

    def assert_settings_drift(self, edited, *words):
        with self.assertRaises(WorkflowError) as caught:
            preflight.read_ci(text=edited)
        for word in words:
            self.assertIn(word, str(caught.exception))

    LINUX_JOB = "  linux:\n    runs-on: ubuntu-latest\n"
    DESIGN_JOB = "  design:\n    runs-on: ubuntu-latest\n"
    DIGEST = preflight.CI_CONTAINERS["linux"]["image"]

    def test_a_changed_or_new_container_fails_the_check(self):
        cases = {
            "the Swift image": self.text.replace(self.DIGEST, "swift:5.10"),
            "a container on another job": edit(self.text, self.DESIGN_JOB, self.DESIGN_JOB + "    container: python:3.9\n"),
            "container env": self.text.replace(f"container: {self.DIGEST}\n",
                                               f"container:\n      image: {self.DIGEST}\n      env:\n        STRICT: \"0\"\n"),
        }
        for why, edited in cases.items():
            with self.subTest(why):
                self.assert_settings_drift(edited, "container")

    def test_a_changed_or_new_action_input_fails_the_check(self):
        anchor = "      - name: Tokens and contrast are current\n"
        cases = {
            "setup-python's version": edit(self.text, '          python-version: "3.13"\n\n      - name: Unicode tables',
                                           '          python-version: "3.10"\n\n      - name: Unicode tables'),
            "setup-deno's version": edit(self.text, "deno-version: v2.9.5", "deno-version: v2.0.0"),
            "a new checkout input": edit(self.text, "          fetch-depth: 2\n",
                                         "          fetch-depth: 2\n          ref: main\n"),
            "a listed action in another job": edit(self.text, anchor, "      - uses: actions/setup-python@x\n"
                                                   "        with:\n          python-version: \"3.9\"\n\n" + anchor),
        }
        for why, edited in cases.items():
            with self.subTest(why):
                self.assert_settings_drift(edited, "action input")

    def test_a_new_or_changed_condition_fails_the_check(self):
        glyph = "      - name: Glyph catalog is current\n"
        cases = {
            "step if": edit(self.text, glyph, glyph + "        if: false\n"),
            "step continue-on-error": edit(self.text, glyph, glyph + "        continue-on-error: true\n"),
            "job if": edit(self.text, self.DESIGN_JOB, self.DESIGN_JOB + "    if: false\n"),
            "job continue-on-error": edit(self.text, self.LINUX_JOB, self.LINUX_JOB + "    continue-on-error: true\n"),
            "a listed value changed": edit(self.text, "  vouch:\n    needs: macos\n    if: ${{ needs.macos.result == 'success' }}",
                                           "  vouch:\n    needs: macos\n    if: ${{ always() }}"),
        }
        for why, edited in cases.items():
            with self.subTest(why):
                self.assert_settings_drift(edited, "condition")

    def test_a_listed_setting_ci_no_longer_has_fails_the_check(self):
        gone = edit(self.text, "    timeout-minutes: 5\n    continue-on-error: true\n", "    timeout-minutes: 5\n")
        self.assert_settings_drift(gone, "does not have", "'vouch', '', 'continue-on-error'")

    def test_every_listed_condition_has_a_reason(self):
        for row in preflight.CI_CONDITIONS:
            self.assertTrue(row[4], row)

    def test_every_set_up_action_has_its_inputs_listed(self):
        self.assertEqual(set(preflight.CI_ACTIONS), {action for _, action, _ in preflight.CI_ACTION_INPUTS})

    def test_ci_swift_is_the_version_ci_names_and_swiftw_runs(self):
        named = set(re.findall(r"#\s*swift:(\d[\d.]*)\b", self.text))
        self.assertEqual(named, {preflight.CI_SWIFT}, "ci.yml's comment beside the Swift image digest")
        swiftw = (ROOT / "scripts" / "swiftw.cmd").read_text(encoding="utf-8")
        used = set(re.findall(r"\\(?:Toolchains|Runtimes|Platforms)\\(\d[\d.]*)", swiftw))
        self.assertEqual(used, {preflight.CI_SWIFT}, "scripts/swiftw.cmd's toolchain")

    def test_only_macos_runners_are_left_out(self):
        out = {name for name, job in self.wf.jobs.items() if job.macos}
        self.assertEqual(out, {"macos"})
        self.assertEqual(self.wf.jobs["macos"].runner,
                         ci_workflow.env_file(ROOT / ".github" / "macos.env")["MACOS_RUNNER"])
        self.assertFalse(self.wf.jobs["target/read"].macos, "the target job's called workflow runs on Linux")


class StepTableTests(unittest.TestCase):
    def test_names_are_unique_and_each_step_stands_for_ci_lines(self):
        names = [step.name for step in preflight.STEPS + preflight.LOCAL_STEPS]
        self.assertEqual(len(names), len(set(names)))
        for step in preflight.STEPS:
            self.assertTrue(step.ci, step.name)
        for step in preflight.LOCAL_STEPS:
            self.assertEqual(step.ci, (), step.name)
            self.assertIsInstance(step.run, preflight.Internal, step.name)
            self.assertIn(step.run.name, preflight.INTERNAL, step.name)
        for cwd, line, why in preflight.CI_ONLY:
            self.assertTrue(why, line)

    def test_no_line_is_listed_twice(self):
        lines = preflight.listed_ci_lines()
        self.assertEqual(len(lines), len(set(lines)))

    def test_a_derived_step_runs_its_ci_line(self):
        for step in preflight.STEPS:
            if isinstance(step.run, preflight.Internal):
                self.assertIn(step.run.name, preflight.INTERNAL, step.name)
                continue
            if step.run is None:
                self.assertEqual(len(step.ci), 1, f"{step.name}: several ci lines; say which one `run` is")
            else:
                self.assertIn(step.run, step.ci, step.name)
            # Raises for an unknown value name, a first word with no local launcher, or a
            # $VAR the step does not fill.
            preflight.argv_of(step, preflight.VALUES)

    def test_every_need_is_known(self):
        for step in preflight.STEPS + preflight.LOCAL_STEPS:
            for need in step.needs:
                self.assertIn(need, preflight.NEEDS, step.name)

    def test_list_prints_every_step(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(preflight.main(["--list"]), 0)
        for step in preflight.STEPS + preflight.LOCAL_STEPS:
            self.assertIn(step.name, out.getvalue())


def step(name):
    return next(s for s in preflight.STEPS if s.name == name)


def ci_line(name):
    """The CI line of a step whose local code stands in for it, as bash words."""
    lines = step(name).ci
    assert len(lines) == 1, name
    # shlex splits as bash does here, but for \` in double quotes, which bash reads as `.
    return shlex.split(lines[0].replace("\\`", "`"))


class TiedToCiTests(unittest.TestCase):
    """Each step with its own local code takes its pattern and paths from the CI line."""

    def test_esm_sh_check_uses_the_ci_pattern_and_paths(self):
        self.assertEqual(ci_line("no esm.sh imports"), [
            "if", "grep", "-rnE", preflight.ESM_PATTERN, preflight.ESM_DIR, "||",
            "grep", "-n", preflight.LOCK_PATTERN, preflight.LOCK_FILE + ";", "then"])

    def test_macos_runner_check_uses_the_ci_pattern_and_path(self):
        words = ci_line("macOS runner is set")
        self.assertEqual(words[:4], ["grep", "-q", preflight.MACOS_RUNNER_PATTERN, preflight.MACOS_ENV])

    def test_design_lint_runs_the_ci_line_on_the_merge_base(self):
        s = step("design lint")
        self.assertEqual(s.subst, {"BASE_SHA": "merge-base"})
        argv = preflight.argv_of(s, {"merge-base": "abc123"})
        self.assertEqual(argv, [sys.executable, "-I", "-B", "scripts/lint_design.py", "--measured-outside-base",
                                "abc123"])

    def test_lint_cases_compare_reads_the_file_the_export_wrote(self):
        values = {"runner-temp": "TMP"}
        export = preflight.argv_of(step("lint cases export"), values)
        compare = preflight.argv_of(step("lint cases match the oracle"), values)
        self.assertEqual(export[-1], "TMP/lint-cases.json")
        self.assertEqual(compare[-2:], ["TMP/lint-cases.json", "Tests/Fixtures/lint-cases.json"])
        self.assertEqual(compare[-3], "cmp")


class InternalCheckTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        (self.root / "supabase" / "functions" / "f").mkdir(parents=True)
        (self.root / "supabase" / "functions" / "f" / "index.ts").write_text("import x from 'npm:x@1';\n",
                                                                            encoding="utf-8")

    def run_quiet(self, fn, *args):
        with contextlib.redirect_stdout(io.StringIO()) as out:
            return fn(*args), out.getvalue()

    def workflow_file(self, text, name="w.yml"):
        folder = self.root / preflight.WORKFLOWS
        folder.mkdir(parents=True, exist_ok=True)
        (folder / name).write_text(text, encoding="utf-8")

    WORKFLOW = "on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: |\n          x\n"
    # What PyYAML gives for WORKFLOW: YAML 1.1 reads `on` as true and keeps the block's
    # last line break.
    LOADED = {True: "push", "jobs": {"a": {"runs-on": "ubuntu-latest", "steps": [{"run": "x\n"}]}}}

    def test_workflows_that_load_alike_pass(self):
        self.workflow_file(self.WORKFLOW)
        self.assertEqual(self.run_quiet(preflight.check_workflow_yaml, self.root, lambda _: self.LOADED)[0], 0)

    def test_a_workflow_pyyaml_refuses_fails(self):
        self.workflow_file(self.WORKFLOW)

        def refuse(_):
            raise ValueError("mapping values are not allowed here")
        code, out = self.run_quiet(preflight.check_workflow_yaml, self.root, refuse)
        self.assertEqual(code, 1)
        self.assertIn("w.yml: PyYAML refuses it", out)

    def test_a_workflow_the_reader_refuses_fails(self):
        self.workflow_file("on: push\njobs:\n  a:\n    steps:\n      - run: &x a\n")
        code, out = self.run_quiet(preflight.check_workflow_yaml, self.root, lambda _: {})
        self.assertEqual(code, 1)
        self.assertIn("w.yml: ci_workflow refuses it", out)

    def test_a_workflow_read_otherwise_fails_and_names_where(self):
        self.workflow_file(self.WORKFLOW)
        other = {True: "push", "jobs": {"a": {"runs-on": "ubuntu-latest", "steps": [{"run": "y\n"}]}}}
        code, out = self.run_quiet(preflight.check_workflow_yaml, self.root, lambda _: other)
        self.assertEqual(code, 1)
        self.assertIn(".jobs.a.steps[0].run: 'y' against 'x'", out)

    def test_a_difference_names_the_side_and_the_types(self):
        cases = [
            ({"a": "x", "b": "y"}, {"a": "x"}, ".b: only in PyYAML"),
            ({"a": "x"}, {"a": "x", "b": "y"}, ".b: only in ci_workflow"),
            ({"a": ["x"]}, {"a": {"x": "y"}}, ".a: list against dict"),
            ({"a": "x"}, {"a": ["x"]}, ".a: str against list"),
            ({"a": ["x", "y"]}, {"a": ["x"]}, ".a: 2 items against 1"),
        ]
        for real, read, expected in cases:
            with self.subTest(expected=expected):
                self.assertEqual(preflight.first_difference(real, read), expected)
        self.assertIsNone(preflight.first_difference({"a": ["x"]}, {"a": ["x"]}))

    def test_no_workflows_fails(self):
        self.assertEqual(self.run_quiet(preflight.check_workflow_yaml, self.root, lambda _: {})[0], 1)

    def test_esm_sh_walk_finds_an_import_in_any_file(self):
        self.assertEqual(self.run_quiet(preflight.check_esm_sh, self.root)[0], 0)
        deep = self.root / "supabase" / "functions" / "f" / "deep" / "x.ts"
        deep.parent.mkdir()
        deep.write_text('const m = await import("https://esm.sh/m@1");\n', encoding="utf-8")
        code, out = self.run_quiet(preflight.check_esm_sh, self.root)
        self.assertEqual(code, 1)
        self.assertIn("supabase/functions/f/deep/x.ts:1", out)

    def test_esm_sh_in_deno_lock_fails_and_no_lock_passes(self):
        (self.root / "deno.lock").write_text('{"remote": {}}\n', encoding="utf-8")
        self.assertEqual(self.run_quiet(preflight.check_esm_sh, self.root)[0], 0)
        (self.root / "deno.lock").write_text('{"remote": {"https://esm.sh/x": "1"}}\n', encoding="utf-8")
        code, out = self.run_quiet(preflight.check_esm_sh, self.root)
        self.assertEqual(code, 1)
        self.assertIn("deno.lock:1", out)

    def test_macos_runner_check(self):
        env = self.root / ".github" / "macos.env"
        env.parent.mkdir()
        env.write_text("XCODE_VERSION=1\nMACOS_RUNNER=\n", encoding="utf-8")
        self.assertEqual(self.run_quiet(preflight.check_macos_runner, self.root)[0], 1)
        env.write_text("MACOS_RUNNER=x\n", encoding="utf-8")
        self.assertEqual(self.run_quiet(preflight.check_macos_runner, self.root)[0], 0)

    def test_cmp(self):
        a, b = self.root / "a", self.root / "b"
        a.write_bytes(b"one\n")
        b.write_bytes(b"one\n")
        self.assertEqual(self.run_quiet(preflight.check_cmp, a, b)[0], 0)
        b.write_bytes(b"one\r\n")
        self.assertEqual(self.run_quiet(preflight.check_cmp, a, b)[0], 1)
        self.assertEqual(self.run_quiet(preflight.check_cmp, a, self.root / "none")[0], 2)


ARGS = preflight.argparse.Namespace(swift=True)


class NeedTests(unittest.TestCase):
    def test_a_missing_tool_names_the_tool(self):
        s = preflight.Step("x", ".", ("deno lint",), needs=("deno",))
        with mock.patch.dict(preflight.NEEDS, {"deno": ("deno", lambda: False)}):
            self.assertEqual(preflight.missing_need(s, ARGS, {}), "deno")
        with mock.patch.dict(preflight.NEEDS, {"deno": ("deno", lambda: True)}):
            self.assertIsNone(preflight.missing_need(s, ARGS, {}))

    def test_pyyaml_is_probed_as_the_check_runs_and_a_skip_says_why(self):
        s = preflight.Step("x", ".", (), run=preflight.Internal("workflow-yaml"), needs=("PyYAML",))
        calls = []
        with mock.patch.object(preflight, "output_of", lambda argv: calls.append(argv)):
            skipped = preflight.missing_need(s, ARGS, {})
        self.assertEqual(calls, [[preflight.sys.executable, "-I", "-c", "import yaml"]])
        self.assertIn("-I cannot import yaml", skipped)
        self.assertIn("pip --user copy is not seen", skipped)

    def test_swift_needs_the_flag(self):
        s = preflight.Step("x", ".", ("swift build",), needs=("swift",))
        self.assertEqual(preflight.missing_need(s, preflight.argparse.Namespace(swift=False), {}),
                         "--swift not given")

    def test_unicode_need_follows_the_pin(self):
        s = preflight.Step("x", ".", ("x",), needs=("unicode",))
        with mock.patch.object(preflight, "UNICODE_PIN", "0.0.0"):
            self.assertIn("Unicode 0.0.0", preflight.missing_need(s, ARGS, {}) or "")
        with mock.patch.object(preflight, "UNICODE_PIN", preflight.unicodedata.unidata_version):
            self.assertIsNone(preflight.missing_need(s, ARGS, {}))

    def test_no_merge_base_skips_the_design_lint(self):
        with mock.patch.object(preflight, "merge_base", lambda: ""):
            self.assertIn("no origin/main", preflight.missing_need(step("design lint"), ARGS, {}) or "")

    def test_ci_pins_are_read(self):
        for need, (ci_pin, _) in preflight.VERSIONS.items():
            self.assertRegex(ci_pin(), r"^\d+(\.\d+)+$", need)
        self.assertEqual(preflight.ci_pillow(),
                         re.search(r"pillow==([\d.]+)", CI.read_text(encoding="utf-8")).group(1))

    def test_a_setup_deno_with_no_version_is_a_readable_error(self):
        wf = ci_workflow.Workflow(uses=[ci_workflow.Uses("deno", "denoland/setup-deno", ())])
        with mock.patch.object(preflight, "ci_workflow_read", lambda: wf), \
                self.assertRaisesRegex(SystemExit, "no deno-version"):
            preflight.ci_deno()

    def test_swift_steps_compare_the_local_swift_with_ci_swift(self):
        self.assertIs(preflight.VERSIONS["swift"][1], preflight.local_swift)
        self.assertEqual(preflight.VERSIONS["swift"][0](), preflight.CI_SWIFT)
        for out, seen in (("Swift version 6.2.4 (swift-6.2.4-RELEASE)\nTarget: x86_64-unknown-windows-msvc\n", "6.2.4"),
                          ("odd output\n", "unknown"), (None, "unknown")):
            with self.subTest(out), mock.patch.object(preflight, "output_of", lambda _argv: out):
                self.assertEqual(preflight.local_swift(), seen)


class MainTests(unittest.TestCase):
    """main's status per step, its summary and its exit code."""

    def run_main(self, steps, needs=None, versions=None):
        out = io.StringIO()
        with mock.patch.object(preflight, "STEPS", steps), mock.patch.object(preflight, "LOCAL_STEPS", ()), \
                mock.patch.object(preflight, "merge_base", lambda: "base"), \
                mock.patch.dict(preflight.NEEDS, needs or {}), \
                mock.patch.dict(preflight.VERSIONS, versions or {}), \
                contextlib.redirect_stdout(out):
            code = preflight.main([])
        return code, out.getvalue()

    PASS = preflight.Step("ok", ".", ("python3 -c pass",))
    FAIL = preflight.Step("bad", ".", ("""python3 -c "print('broke'); raise SystemExit(3)\"""",))
    NEEDY = preflight.Step("needy", ".", ("python3 -c pass",), needs=("deno",))

    def test_all_pass_exits_0(self):
        code, out = self.run_main((self.PASS,))
        self.assertEqual(code, 0)
        self.assertRegex(out, r"(?m)^PASS\s.*ok$")
        self.assertIn(f"Python {sys.version.split()[0]}", out)

    def test_a_failure_exits_1_and_shows_its_output(self):
        code, out = self.run_main((self.PASS, self.FAIL, self.NEEDY), needs={"deno": ("deno", lambda: False)})
        self.assertEqual(code, 1)
        self.assertRegex(out, r"(?m)^FAIL\s.*bad$")
        self.assertIn("    broke", out)

    def test_a_missing_tool_is_skipped_never_passed_and_exits_2(self):
        code, out = self.run_main((self.PASS, self.NEEDY), needs={"deno": ("deno (missing)", lambda: False)})
        self.assertEqual(code, 2)
        self.assertRegex(out, r"(?m)^SKIPPED .*needy  \(deno \(missing\)\)$")
        self.assertNotRegex(out, r"(?m)^PASS.*needy")
        self.assertIn("1 passed, 0 passed on a version that differs from CI, 0 failed, 1 skipped", out)

    def test_another_version_is_marked_and_exits_2(self):
        code, out = self.run_main((self.NEEDY,), needs={"deno": ("deno", lambda: True)},
                                  versions={"deno": (lambda: "2.0.0", lambda: "1.0.0")})
        self.assertEqual(code, 2)
        self.assertRegex(out, r"(?m)^PASS\*.*needy  \(version differs from CI: deno local 1\.0\.0, CI 2\.0\.0\)$")
        self.assertIn("0 passed, 1 passed on a version that differs from CI", out)

    def test_the_same_version_is_a_clean_pass(self):
        code, _ = self.run_main((self.NEEDY,), needs={"deno": ("deno", lambda: True)},
                                versions={"deno": (lambda: "2.0.0", lambda: "2.0.0")})
        self.assertEqual(code, 0)


if __name__ == "__main__":
    unittest.main()
