"""Tests for scripts/ci/runner_wait.py. test_screenshots.py (MacQueue) holds the workflows to
the rule, and test_retry_macos.py the rerun. Run: python -m unittest discover -s scripts/tests

The job states here are made up: no log has shown yet what GitHub gives for a job that waits."""

import io
import json
import os
import re
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest import mock

SCRIPTS = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SCRIPTS / "ci"))
sys.path.insert(0, str(SCRIPTS))

import ci_workflow  # noqa: E402
import retry_macos  # noqa: E402
import runner_wait  # noqa: E402

GITHUB = SCRIPTS.parent / ".github"
START = datetime(2026, 12, 28, 12, tzinfo=timezone.utc)
LIMIT = timedelta(minutes=10)


def job(name, status, runner=None, number=1, conclusion=None):
    return {"id": number, "name": name, "status": status, "conclusion": conclusion, "runner_name": runner,
            "created_at": "2026-12-28T12:00:00Z", "started_at": "2026-12-28T12:00:00Z"}


def asking(name="macos", number=1):
    return job(name, "queued", "", number)


def held(name="macos", number=1):
    return job(name, "pending", None, number)


def running(name="macos", number=1):
    return job(name, "in_progress", "runner", number)


def passed(name="macos", number=1):
    return job(name, "completed", "runner", number, "success")


def lost(name="macos", number=1):
    return job(name, "completed", "", number, "cancelled")


VOUCH = job("vouch", "completed", None, 90, "skipped")


class Rule(unittest.TestCase):
    def late(self, jobs, waited, workflow="ci.yml"):
        since = {each["id"]: START for each in jobs}
        return [each["id"] for each in runner_wait.over_limit(workflow, jobs, since, START + waited, LIMIT)]

    def test_the_guess_is_queued_without_a_runner(self):
        self.assertTrue(runner_wait.is_asking(asking()))
        for other in (held(), running(), passed(), lost(), job("macos", "waiting"), job("macos", "queued", "runner")):
            self.assertFalse(runner_wait.is_asking(other), other)
        self.assertIn("A GUESS", runner_wait.is_asking.__doc__)

    def test_a_job_is_late_only_after_the_limit(self):
        self.assertEqual(self.late([asking()], LIMIT), [])
        self.assertEqual(self.late([asking()], LIMIT + timedelta(seconds=1)), [1])

    def test_only_a_mac_job_that_asks_is_late(self):
        hour = timedelta(hours=1)
        for other in (held(), running(), passed(), lost(), asking("linux"), asking("vouch")):
            self.assertEqual(self.late([other], hour), [], other)
        self.assertEqual(self.late([asking("tour (large-light, 1, 2)")], hour, "screenshots.yml"), [1])

    def test_a_job_no_poll_saw_ask_is_not_late(self):
        self.assertEqual(runner_wait.over_limit("ci.yml", [asking()], {}, START, LIMIT), [])

    def test_no_job_is_late_while_another_mac_job_of_the_run_has_a_runner(self):
        hour = timedelta(hours=1)
        first, second = asking("tour (a)", 1), running("tour (b)", 2)
        self.assertEqual(self.late([first, second], hour, "screenshots.yml"), [])
        self.assertEqual(self.late([first, passed("tour (b)", 2)], hour, "screenshots.yml"), [1])

    def test_the_run_is_finished_only_when_a_report_job_shows_no_mac_job_can_follow(self):
        tour = "screenshots.yml"
        for jobs in ([], [passed("build")], [passed("build"), passed("tour (a)", 2)],
                     [passed("tour (a)"), job("contact-sheet", "queued", None, 3)],
                     [running("tour (a)"), job("contact-sheet", "completed", None, 3, "skipped")]):
            self.assertFalse(runner_wait.finished(tour, jobs), jobs)
        for status in ("in_progress", "completed"):
            self.assertTrue(runner_wait.finished(tour, [passed("tour (a)"), job("contact-sheet", status, None, 3)]))


class Script(unittest.TestCase):
    """main() against a list of answers, one for each poll; the last one repeats."""

    def run_main(self, polls, act="0", command="watch", marker="", run=None):
        self.clock, self.calls, self.slept = START, [], []
        polls = list(polls)

        def api(label, path, *options):
            self.calls.append((path, *options))
            if path == "actions/runs/7":
                return run or {"path": ".github/workflows/ci.yml"}
            if path == "actions/runs/7/cancel":
                return None
            self.assertEqual(path, "actions/runs/7/attempts/2/jobs?per_page=100")
            jobs = polls.pop(0) if len(polls) > 1 else polls[0]
            if isinstance(jobs, BaseException):
                raise jobs
            return {"total_count": len(jobs), "jobs": jobs}

        def sleep(seconds):
            self.slept.append(seconds)
            self.clock += timedelta(seconds=seconds)
        settings = {**ci_workflow.env_file(GITHUB / "macos.env"), "MACOS_RUNNER_WAIT_ACT": act}
        with tempfile.TemporaryDirectory() as tmp:
            summary, output = Path(tmp) / "summary.md", Path(tmp) / "output"
            env = {"GITHUB_RUN_ID": "7", "GITHUB_RUN_ATTEMPT": "2", "GITHUB_STEP_SUMMARY": str(summary),
                   "GITHUB_OUTPUT": str(output), "RUNNER_TEMP": tmp, "MARKER": marker}
            with mock.patch.dict(os.environ, env), redirect_stdout(io.StringIO()) as out, \
                    redirect_stderr(io.StringIO()) as err, \
                    mock.patch.object(ci_workflow, "env_file", return_value=settings):
                code = runner_wait.main([command], api, lambda: self.clock, sleep)
            self.out, self.err = out.getvalue(), err.getvalue()
            self.summary = summary.read_text(encoding="utf-8") if summary.exists() else ""
            self.output = output.read_text(encoding="utf-8") if output.exists() else ""
            self.marker = {path.name: json.loads(path.read_text(encoding="utf-8")) for path in Path(tmp).glob("*.json")}
        return code

    def posts(self):
        return [call for call in self.calls if "POST" in call]

    def test_observing_it_logs_every_poll_and_what_it_would_have_done(self):
        code = self.run_main([[held()], [held()], *[[asking()]] * 15, [lost(), VOUCH]])
        self.assertEqual((code, self.posts(), self.output, self.marker), (0, [], "", {}))
        lines = [line for line in self.out.splitlines() if "status=" in line]
        self.assertEqual(len(lines), 17)
        self.assertEqual(lines[0], "2026-12-28T12:00:00Z macos: status='pending' created_at='2026-12-28T12:00:00Z' "
                                   "started_at='2026-12-28T12:00:00Z' runner_name=None")
        self.assertEqual(self.out.count("past the limit"), 1)
        self.assertIn("observing only", self.summary)
        self.assertIn("| macos | 14 | 2026-12-28T12:17:00Z | no | cancelled |", self.summary)
        self.assertIn("the true one is up to 4 minutes longer", self.summary)

    def test_a_turn_in_the_group_does_not_count(self):
        self.run_main([*[[held()]] * 60, *[[asking()]] * 6, [running()], [passed(), VOUCH]])
        self.assertIn("| macos | 5 | never | yes | success |", self.summary)

    def test_a_job_that_stops_asking_starts_again_from_zero(self):
        self.run_main([*[[asking()]] * 6, [held()], *[[asking()]] * 8, [passed(), VOUCH]])
        self.assertIn("| macos | 7 | never | yes | success |", self.summary)

    def test_it_waits_between_the_jobs_of_a_run(self):
        self.run_main([[], [passed("build")], [passed("build"), asking("tour (a|b)", 2)],
                       [passed("build"), passed("tour (a|b)", 2), job("contact-sheet", "in_progress", "x", 3)]],
                      run={"path": ".github/workflows/screenshots.yml"})
        self.assertEqual(self.slept, [180.0, 180.0, 60.0])
        self.assertIn("| tour (a\\|b) | 0 | never | yes | success |", self.summary)
        self.assertNotIn("| build |", self.summary)

    def test_it_ends_by_itself_when_the_run_goes_on(self):
        self.assertEqual(self.run_main([[held()]]), 0)
        self.assertEqual(self.clock - START, runner_wait.WATCH)
        self.assertIn("with the run still going", self.out)
        self.assertIn("| macos | none | never | no | pending |", self.summary)

    def test_a_failed_poll_costs_one_poll(self):
        self.assertEqual(self.run_main([SystemExit("error: the API call failed"), [passed(), VOUCH]]), 0)
        self.assertIn("the next poll asks again", self.out)
        self.assertEqual(self.slept, [180.0])

    def test_it_asks_every_minute_only_while_a_mac_job_asks_for_a_runner(self):
        failed = SystemExit("error: the API call failed (HTTP 403)")
        self.run_main([[held()], [asking("linux", 2), held()], [asking()], failed, [asking()], [running()],
                       [passed(), VOUCH]])
        self.assertEqual(self.slept, [180.0, 180.0, 60.0, 180.0, 60.0, 180.0])

    def test_ten_waiting_runs_leave_room_in_the_repositorys_allowance(self):
        def calls(jobs):
            self.run_main([jobs])
            hours = (self.clock - START) / timedelta(hours=1)
            return len(self.calls) / hours
        waiting, asks = calls([held()]), calls([asking()])
        self.assertLess(asks + 9 * waiting, 250)
        self.assertLess(10 * asks, 610, "if is_asking() is wrong, a held job is polled as often")

    def test_observing_it_exits_0_whatever_happens(self):
        for error in (KeyError("status"), OSError("gone")):
            self.assertEqual(self.run_main([error]), 0)
            self.assertIn(type(error).__name__, self.err)
            self.assertTrue(self.summary)
            self.assertEqual(self.run_main([error], act="1"), 1)

    def test_a_missing_or_bad_setting_is_logged_and_only_a_switch_that_is_on_fails_the_step(self):
        limit, off = {"MACOS_RUNNER_WAIT": "10"}, {"MACOS_RUNNER_WAIT_ACT": "0"}
        for command, given, error, code in (
                ("watch", {"return_value": limit}, "KeyError: 'MACOS_RUNNER_WAIT_ACT'", 0),
                ("cancel", {"return_value": limit}, "KeyError: 'MACOS_RUNNER_WAIT_ACT'", 0),
                ("watch", {"return_value": {**limit, "MACOS_RUNNER_WAIT_ACT": "yes"}}, "is not 0 or 1", 0),
                ("watch", {"return_value": off}, "KeyError: 'MACOS_RUNNER_WAIT'", 0),
                ("watch", {"return_value": {**off, "MACOS_RUNNER_WAIT": "ten"}}, "ValueError", 0),
                ("watch", {"side_effect": FileNotFoundError("macos.env")}, "FileNotFoundError", 0),
                ("watch", {"return_value": {"MACOS_RUNNER_WAIT": "ten", "MACOS_RUNNER_WAIT_ACT": "1"}},
                 "ValueError", 1)):
            with self.subTest(command=command, given=given), redirect_stderr(io.StringIO()) as err, \
                    mock.patch.object(ci_workflow, "env_file", **given):
                api, sleep = mock.Mock(), mock.Mock()
                self.assertEqual(runner_wait.main([command], api=api, sleep=sleep), code)
                self.assertIn(error, err.getvalue())
                api.assert_not_called()
                sleep.assert_not_called()

    def test_acting_it_hands_over_a_marker_for_the_first_late_job_and_stops(self):
        self.assertEqual(self.run_main([[asking(number=41)]], act="1"), 0)
        self.assertEqual(self.clock - START, timedelta(minutes=11))
        name = "runner-wait-attempt-2-job-41"
        self.assertTrue(retry_macos.MARKER_NAME.fullmatch(name))
        self.assertRegex(self.output, rf"^marker={name}\npath=.*{name}\.json\n$")
        self.assertEqual(self.marker, {f"{name}.json": {"attempt": 2, "job": 41, "name": "macos"}})
        self.assertEqual(self.posts(), [], "the marker must be up before the cancel")
        self.assertIn("| macos | 11 | 2026-12-28T12:11:00Z | no | queued |", self.summary)

    def test_cancel_cancels_the_run_and_waits_to_go_with_it(self):
        code = self.run_main([[asking(number=41)]], "1", "cancel", "runner-wait-attempt-2-job-41")
        self.assertEqual(self.posts(), [("actions/runs/7/cancel", "--method", "POST")])
        self.assertEqual(self.slept, [runner_wait.CANCEL_GRACE.total_seconds()])
        self.assertEqual(code, 1, "a watcher that passed is left out of the rerun")

    def test_cancel_leaves_a_run_whose_job_got_a_runner(self):
        for jobs in ([running(number=41)], [lost(number=41)], [asking(number=40)]):
            self.assertEqual(self.run_main([jobs], "1", "cancel", "runner-wait-attempt-2-job-41"), 0)
            self.assertEqual(self.posts(), [])

    def test_cancel_does_nothing_with_the_switch_off_or_a_wrong_marker(self):
        for act, marker in (("0", "runner-wait-attempt-2-job-41"), ("1", "runner-wait-attempt-1-job-41"),
                            ("1", ""), ("1", "runner-wait-attempt-2-job-41 ")):
            with self.subTest(act=act, marker=marker):
                self.assertEqual(self.run_main([[asking(number=41)]], act, "cancel", marker), int(act))
                self.assertEqual(self.calls, [])


class Settings(unittest.TestCase):
    def test_the_limit_and_the_switch_have_an_owner_and_what_removes_them(self):
        text = (GITHUB / "macos.env").read_text(encoding="utf-8")
        values = ci_workflow.env_file(GITHUB / "macos.env")
        self.assertEqual((values["MACOS_RUNNER_WAIT"], values["MACOS_RUNNER_WAIT_ACT"]), ("10", "0"),
                         "to set the switch, meet the condition beside it in macos.env and change this test")
        for key in ("MACOS_RUNNER_WAIT", "MACOS_RUNNER_WAIT_ACT"):
            comment = re.search(rf"((?:^#.*\n)+){key}=", text, re.M).group(1)
            self.assertIn("# Owner: the repo owner", comment)
            self.assertIn("Remove", comment)


if __name__ == "__main__":
    unittest.main()
