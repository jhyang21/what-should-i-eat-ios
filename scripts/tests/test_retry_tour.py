"""Tests for scripts/ci/retry_tour.py and .github/workflows/tour-retry.yml.
Run: python -m unittest discover -s scripts/tests

fixtures/tour-runs.json holds five Screenshots run attempts as GitHub's API gave them
on 2026-12-25 (runs 51790453496, 51779706016 and 51781325848), cut to the fields the
script or these tests read and to each job's first step. Ids, commits, branches and runner names are
made up; Fixture holds the file to that."""

import copy
import io
import json
import os
import re
import subprocess
import sys
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock

SCRIPTS = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(SCRIPTS / "ci"))
sys.path.insert(0, str(SCRIPTS))

import ci_workflow  # noqa: E402
import retry_tour  # noqa: E402

GITHUB = SCRIPTS.parent / ".github"
RECORDED = json.loads((Path(__file__).parent / "fixtures" / "tour-runs.json").read_text(encoding="utf-8"))
ATTEMPT_1, ATTEMPT_2 = "queue-attempt-1", "queue-attempt-2"


class Fixture(unittest.TestCase):
    """GitHub's raw answers name people, so only listed fields may be committed."""

    def test_it_holds_only_the_listed_fields(self):
        for name, case in RECORDED.items():
            with self.subTest(name):
                self.assertEqual(set(case), {"run", "jobs"})
                run = case["run"]
                self.assertEqual(set(run), {"id", "path", "event", "status", "conclusion", "run_attempt", "run_number",
                                            "head_sha", "head_branch", "repository", "head_repository"})
                for repository in (run["repository"], run["head_repository"]):
                    self.assertEqual(set(repository), {"id"})
                for job in case["jobs"]:
                    self.assertEqual(set(job), {"name", "conclusion", "runner_name", "steps"})
                    for step in job["steps"]:
                        self.assertEqual(set(step), {"started_at"})

    def test_its_ids_and_names_are_made_up(self):
        for name, case in RECORDED.items():
            with self.subTest(name):
                run = case["run"]
                self.assertLess(max(run["id"], run["run_number"], run["repository"]["id"],
                                    run["head_repository"]["id"]), 100)
                self.assertRegex(run["head_sha"], r"^(\d)\1{39}$")
                self.assertRegex(run["head_branch"], r"^area/\d$")
                self.assertLessEqual({job["runner_name"] for job in case["jobs"]}, {"runner", "", None})


class Decide(unittest.TestCase):
    def decide(self, name, change=lambda run, jobs: None, **given):
        case = copy.deepcopy(RECORDED[name])
        run, jobs = case["run"], case["jobs"]
        args = {"attempt": run["run_attempt"], "limit": 3, "pulls": ["open"], "head": run["head_sha"],
                "latest": run["run_number"], **given}
        change(run, jobs)
        return retry_tour.decide(run=run, jobs=jobs, **args)

    def refused(self, why, name, *args, **given):
        rerun, reason = self.decide(name, *args, **given)
        self.assertFalse(rerun, reason)
        self.assertIn(why, reason)

    @staticmethod
    def job(jobs, conclusion):
        return next(job for job in jobs if job["name"].startswith("tour (") and job["conclusion"] == conclusion)

    def test_jobs_lost_to_the_queue_are_rerun(self):
        for name, lost in ((ATTEMPT_1, 4), (ATTEMPT_2, 3)):
            with self.subTest(name):
                rerun, reason = self.decide(name)
                self.assertTrue(rerun, reason)
                self.assertIn(f"cancelled {lost} job(s)", reason)

    def test_a_run_that_lost_every_tour_job_is_rerun(self):
        def lose_all(run, jobs):
            for job in jobs:
                if job["name"].startswith("tour ("):
                    job.update(conclusion="cancelled", runner_name="", steps=[])
        rerun, reason = self.decide(ATTEMPT_1, lose_all)
        self.assertTrue(rerun, reason)
        self.assertIn("cancelled 10 job(s)", reason)

    def test_a_draft_skips_tour_complete_and_is_rerun(self):
        def draft(run, jobs):
            next(job for job in jobs if job["name"] == "tour-complete")["conclusion"] = "skipped"
        self.assertTrue(self.decide(ATTEMPT_1, draft)[0])

    def test_one_real_failure_stops_it(self):
        for conclusion in ("failure", "timed_out", "skipped"):
            with self.subTest(conclusion):
                self.refused("1 job(s) failed", ATTEMPT_1,
                             lambda run, jobs: self.job(jobs, "success").update(conclusion=conclusion))

    def test_only_a_cancelled_job_counts_as_lost_to_the_queue(self):
        for conclusion in ("skipped", "failure"):
            with self.subTest(conclusion):
                self.refused("1 job(s) failed", ATTEMPT_1, lambda run, jobs: self.job(jobs, "cancelled").update(
                    conclusion=conclusion))

    def test_a_job_cancelled_after_it_started_stops_it(self):
        started = [{"started_at": "2026-12-25T12:07:32Z"}]
        for change in ({"runner_name": "GitHub Actions 1"}, {"steps": started}):
            with self.subTest(change):
                self.refused("1 job(s) failed", ATTEMPT_1,
                             lambda run, jobs: self.job(jobs, "cancelled").update(change))

    def test_a_cancelled_run_whose_tour_jobs_look_like_the_queues_is_not_rerun(self):
        for name in ("replaced-by-a-push", "cancelled-by-a-person"):
            with self.subTest(name):
                self.assertTrue(any(map(retry_tour.never_started, RECORDED[name]["jobs"])))
                self.refused("did not end as a failure", name)
                self.refused("whole run was cancelled", name, lambda run, jobs: run.update(conclusion="failure"))

    def test_a_replaced_run_is_not_rerun(self):
        number = RECORDED[ATTEMPT_1]["run"]["run_number"]
        for given in ({"head": "0" * 40}, {"head": None}, {"latest": number + 1}, {"latest": None}):
            with self.subTest(given):
                self.refused("newer push or run", ATTEMPT_1, **given)

    def test_a_closed_or_merged_pull_request_is_not_rerun(self):
        self.refused("pull request is closed", ATTEMPT_1, pulls=["closed"])
        self.assertTrue(self.decide(ATTEMPT_1, pulls=["closed", "open"])[0])

    def test_only_a_run_of_another_event_may_have_no_pull_request(self):
        self.refused("lists no pull request", ATTEMPT_1, pulls=[])
        self.assertTrue(self.decide(ATTEMPT_1, lambda run, jobs: run.update(event="workflow_dispatch"), pulls=[])[0])

    def test_a_report_job_that_did_not_run_to_its_end_stops_it(self):
        for name, conclusion in (("contact-sheet", "cancelled"), ("contact-sheet", "skipped"),
                                 ("tour-complete", "cancelled")):
            with self.subTest(name=name, conclusion=conclusion):
                self.refused("whole run was cancelled", ATTEMPT_1, lambda run, jobs: next(
                    job for job in jobs if job["name"] == name).update(conclusion=conclusion))

    def test_a_missing_report_job_stops_it(self):
        for name in retry_tour.REPORTS:
            with self.subTest(name):
                def drop(run, jobs):
                    jobs[:] = [job for job in jobs if job["name"] != name]
                self.refused("whole run was cancelled", ATTEMPT_1, drop)

    def test_the_last_attempt_is_not_rerun(self):
        self.refused("attempt 2 of at most 2", ATTEMPT_2, limit=2)

    def test_a_run_that_moved_on_or_passed_is_not_rerun(self):
        self.refused("someone has rerun it", ATTEMPT_2, attempt=1)
        self.refused("someone has rerun it", ATTEMPT_2, lambda run, jobs: run.update(status="in_progress"), attempt=1)
        self.refused("did not end as a failure", "passed-attempt-3", limit=9)

    def test_a_run_the_api_still_calls_in_progress_is_not_rerun(self):
        self.refused("does not say yet that the run has ended", ATTEMPT_1,
                     lambda run, jobs: run.update(status="in_progress", conclusion=None))

    def test_a_report_job_that_fails_on_a_whole_tour_is_not_rerun(self):
        for name in retry_tour.REPORTS:
            with self.subTest(name):
                def fail(run, jobs):
                    run.update(conclusion="failure")
                    next(job for job in jobs if job["name"] == name)["conclusion"] = "failure"
                self.refused("the queue cancelled no job", "passed-attempt-3", fail, limit=9)

    def test_only_this_repos_screenshots_runs(self):
        self.refused("not one of", ATTEMPT_1, lambda run, jobs: run.update(path=".github/workflows/other.yml"))
        self.refused("fork", ATTEMPT_1, lambda run, jobs: run.update(head_repository={"id": 1}))
        self.refused("fork", ATTEMPT_1, lambda run, jobs: run.update(head_repository=None))


class Main(unittest.TestCase):
    """main() against a stand-in for the API."""

    def run_main(self, newer=(), total=None, name=ATTEMPT_1, branch="a/b c", attempt=None, pulls=("open",),
                 event="pull_request"):
        case = copy.deepcopy(RECORDED[name])
        run, jobs = case["run"], case["jobs"]
        run["run_attempt"] = attempt or run["run_attempt"]
        run.update(head_branch=branch, event=event)
        self.id, calls = run["id"], []

        def api(label, path, *options):
            calls.append((path, *options))
            if path == f"actions/runs/{self.id}/attempts/{run['run_attempt']}/jobs?per_page=100":
                return {"total_count": total or len(jobs), "jobs": jobs}
            if path == f"actions/runs/{self.id}":
                return run
            if path.startswith("actions/workflows/screenshots.yml/runs?"):
                return {"workflow_runs": [*newer, run]}
            if path.startswith("pulls?"):
                closed_at_an_older_commit = {"state": "closed", "head": {"sha": "0" * 40}}
                return [*({"state": state, "head": {"sha": run["head_sha"]}} for state in pulls),
                        closed_at_an_older_commit]
            if path.startswith("git/matching-refs/heads/"):
                return [{"ref": f"refs/heads/{branch}-2", "object": {"sha": "0" * 40}},
                        {"ref": f"refs/heads/{branch}", "object": {"sha": run["head_sha"]}}]
            self.assertEqual((path, *options), (f"actions/runs/{self.id}/rerun-failed-jobs", "--method", "POST"))

        env = {"RUN_ID": str(self.id), "RUN_ATTEMPT": str(run["run_attempt"]), "GITHUB_REPOSITORY": "o/r"}
        with mock.patch.dict(os.environ, env), redirect_stdout(io.StringIO()) as out:
            retry_tour.main(api)
        return calls, out.getvalue()

    def test_it_reruns_the_failed_jobs_once(self):
        calls, out = self.run_main()
        self.assertEqual(calls[-1], (f"actions/runs/{self.id}/rerun-failed-jobs", "--method", "POST"))
        self.assertIn(("git/matching-refs/heads/a/b%20c",), calls)
        self.assertTrue(any("branch=a%2Fb+c&event=pull_request" in call[0] for call in calls))
        self.assertIn("attempt 1: rerun", out)

    def test_the_checks_for_a_newer_push_come_last(self):
        calls, _ = self.run_main()
        for (path, *_), start in zip(calls[-3:], ("actions/workflows/", "git/matching-refs/", "actions/runs/")):
            self.assertTrue(path.startswith(start), path)

    def test_the_pull_request_is_read_from_the_api(self):
        calls, out = self.run_main(pulls=["closed"])
        self.assertIn(("pulls?head=o%3Aa%2Fb+c&state=all&per_page=100",), calls)
        self.assertFalse(any("POST" in call for call in calls))
        self.assertIn("pull request is closed", out)
        calls, _ = self.run_main(pulls=[])
        self.assertFalse(any("POST" in call for call in calls))
        calls, _ = self.run_main(pulls=[], event="workflow_dispatch")
        self.assertIn("POST", calls[-1])

    def test_a_newer_run_stops_it_and_a_forks_does_not(self):
        run = RECORDED[ATTEMPT_1]["run"]
        newer = {"run_number": run["run_number"] + 1, "head_repository": run["repository"]}
        calls, out = self.run_main(newer=[newer])
        self.assertFalse(any("POST" in call for call in calls))
        self.assertIn("not rerun", out)
        calls, _ = self.run_main(newer=[{**newer, "head_repository": {"id": 1}}, {**newer, "head_repository": None}])
        self.assertIn("POST", calls[-1])

    def test_it_prints_no_text_a_pull_request_chose(self):
        for name in RECORDED:
            _, out = self.run_main(name=name, branch="CHOSEN")
            self.assertNotIn("CHOSEN", out)
            for job in RECORDED[name]["jobs"]:
                self.assertNotIn(job["name"], out)

    def test_a_failed_call_prints_no_branch_name(self):
        case = RECORDED[ATTEMPT_1]
        run = {**case["run"], "head_branch": "CHOSEN"}
        answers = {"/jobs?": {"total_count": len(case["jobs"]), "jobs": case["jobs"]},
                   "/runs?": {"workflow_runs": [run]}, "pulls?": [], "matching-refs": [], "actions/runs/1": run}
        env = {"RUN_ID": "1", "RUN_ATTEMPT": "1", "GITHUB_REPOSITORY": "o/r"}
        errors = (subprocess.CalledProcessError(1, "gh CHOSEN", b"CHOSEN", b"CHOSEN"),
                  subprocess.TimeoutExpired("gh CHOSEN", 60, b"CHOSEN", b"CHOSEN"))
        for failing in ("/runs?", "pulls?", "matching-refs"):
            for error in errors:
                def gh(command, **options):
                    self.assertEqual(options, {"check": True, "capture_output": True, "timeout": 60})
                    part = next(part for part in answers if part in command[2])
                    if part == failing:
                        self.assertIn("CHOSEN", command[2])
                        raise error
                    return mock.Mock(stdout=json.dumps(answers[part]).encode())

                with self.subTest(failing=failing, error=type(error).__name__), \
                        mock.patch.dict(os.environ, env), mock.patch("subprocess.run", gh), \
                        redirect_stdout(io.StringIO()) as out, redirect_stderr(io.StringIO()) as err:
                    with self.assertRaises(SystemExit) as stopped:
                        retry_tour.main()
                    self.assertRegex(stopped.exception.code, r"^error: the API call failed or timed out: [a-z ]+$")
                    self.assertNotIn("CHOSEN", out.getvalue() + err.getvalue())

    def test_a_run_gets_at_most_three_attempts(self):
        for attempt, rerun in ((1, True), (2, True), (3, False)):
            with self.subTest(attempt):
                calls, _ = self.run_main(attempt=attempt)
                self.assertEqual("POST" in calls[-1], rerun)

    def test_a_job_list_cut_short_is_an_error(self):
        with self.assertRaises(SystemExit):
            self.run_main(total=101)


class RetryWorkflow(unittest.TestCase):
    """tour-retry.yml holds a write token after a pull request's run, so its shape is fixed."""

    @classmethod
    def setUpClass(cls):
        cls.path = GITHUB / "workflows" / "tour-retry.yml"
        cls.doc = ci_workflow.load(cls.path.read_text(encoding="utf-8"), cls.path.name)
        cls.tour = ci_workflow.load((GITHUB / "workflows" / "screenshots.yml").read_text(encoding="utf-8"),
                                    "screenshots.yml")
        cls.job = cls.doc["jobs"]["retry"]

    def test_it_has_no_other_key_and_no_other_expression(self):
        self.assertEqual(set(self.doc), {"name", "on", "permissions", "concurrency", "jobs"})
        self.assertEqual(set(self.job), {"if", "runs-on", "timeout-minutes", "permissions", "steps"})
        self.assertEqual([set(step) for step in self.job["steps"]], [{"name", "uses", "with"}, {"name", "env", "run"}])
        self.assertEqual(self.job["timeout-minutes"], "5")
        self.assertEqual(re.findall(r"\$\{\{ *(.*?) *\}\}", self.path.read_text(encoding="utf-8")),
                         ["github.event.workflow_run.id", "github.token", "github.event.workflow_run.id",
                          "github.event.workflow_run.run_attempt"])

    def test_it_starts_only_when_a_screenshots_run_ends(self):
        self.assertEqual(self.doc["on"], {"workflow_run": {"workflows": [self.tour["name"]], "types": ["completed"]}})
        self.assertEqual(self.job["if"], "github.event.workflow_run.conclusion == 'failure'")

    def test_its_permissions(self):
        self.assertEqual(self.doc["permissions"], {})
        self.assertEqual(list(self.doc["jobs"]), ["retry"])
        self.assertEqual(self.job["permissions"], {"actions": "write", "contents": "read"})

    def test_one_at_a_time_for_each_run(self):
        self.assertEqual(self.doc["concurrency"], {"group": "tour-retry-${{ github.event.workflow_run.id }}",
                                                   "cancel-in-progress": "false"})

    def test_it_checks_out_mains_own_commit_with_no_ref_or_repository(self):
        checkout, _ = self.job["steps"]
        self.assertRegex(checkout["uses"], r"^actions/checkout@[0-9a-f]{40}$")
        self.assertEqual(checkout["with"], {
            "persist-credentials": "false", "sparse-checkout-cone-mode": "false",
            "sparse-checkout": ".github/macos.env\nscripts/ci/retry_tour.py\nscripts/ci_workflow.py"})

    def test_the_event_reaches_the_script_only_as_two_numbers(self):
        run = self.job["steps"][1]
        self.assertEqual(run["env"], {"GH_TOKEN": "${{ github.token }}",
                                      "RUN_ID": "${{ github.event.workflow_run.id }}",
                                      "RUN_ATTEMPT": "${{ github.event.workflow_run.run_attempt }}"})
        self.assertEqual(run["run"].splitlines(), [
            "set -euo pipefail", 'python3 -I -B scripts/ci/retry_tour.py | tee -a "$GITHUB_STEP_SUMMARY"'])

    def test_preflights_reader_reads_the_whole_workflow(self):
        self.assertEqual(ci_workflow.read(self.path).jobs["retry"].runner, "ubuntu-latest")

    def test_the_report_jobs_are_the_ones_that_need_the_tour(self):
        def needs(job):
            value = job.get("needs") or []
            return [value] if isinstance(value, str) else value
        self.assertEqual({name for name, job in self.tour["jobs"].items() if "tour" in needs(job)},
                         set(retry_tour.REPORTS))
        for name in retry_tour.REPORTS:
            self.assertIn("!cancelled()", self.tour["jobs"][name]["if"])
            self.assertNotIn("name", self.tour["jobs"][name], "the API gives a job's `name:`, not its key")

    def test_the_limit_is_set_with_its_owner_and_what_removes_it(self):
        text = (GITHUB / "macos.env").read_text(encoding="utf-8")
        self.assertEqual(ci_workflow.env_file(GITHUB / "macos.env")["TOUR_ATTEMPTS"], "3")
        comment = re.search(r"((?:^#.*\n)+)TOUR_ATTEMPTS=", text, re.M).group(1)
        self.assertIn("Owner: the repo owner. Remove this number", comment)


if __name__ == "__main__":
    unittest.main()
