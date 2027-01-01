"""Tests for scripts/ci/retry_macos.py and .github/workflows/macos-retry.yml.
Run: python -m unittest discover -s scripts/tests

fixtures/macos-runs.json holds run attempts as GitHub's API gave them on 2026-12-26: five
of Screenshots (runs 51790453496, 51779706016 and 51781325848) and four of CI (runs
51999522875, 51979566103, 51978216123 and 51845620516), cut to the fields the script or
these tests read and to each job's first step, with each cancelled job's annotations put
beside it. Ids, commits, branches, runner names and the names inside messages are made up;
Fixture holds the file to that."""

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
import retry_macos  # noqa: E402
import strict_json  # noqa: E402

GITHUB = SCRIPTS.parent / ".github"
RECORDED = strict_json.read(Path(__file__).parent / "fixtures" / "macos-runs.json")
ATTEMPT_1, ATTEMPT_2 = "queue-attempt-1", "queue-attempt-2"
CI_MAIN, CI_PULL = "ci-queue-on-main", "ci-queue-on-a-pull-request"
LOST = (ATTEMPT_1, ATTEMPT_2, CI_MAIN, CI_PULL)


def notes(job):
    return [note["message"] for note in job["annotations"]]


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
                    self.assertEqual(set(job), {"id", "name", "conclusion", "created_at", "started_at", "runner_name",
                                                "steps", "annotations"})
                    for note in job["annotations"]:
                        self.assertEqual(set(note), {"message"})
                    for step in job["steps"]:
                        self.assertEqual(set(step), {"started_at"})

    def test_its_ids_and_names_are_made_up(self):
        for name, case in RECORDED.items():
            with self.subTest(name):
                run = case["run"]
                self.assertLess(max(run["id"], run["run_number"], run["repository"]["id"],
                                    run["head_repository"]["id"]), 100)
                self.assertRegex(run["head_sha"], r"^(\d)\1{39}$")
                self.assertRegex(run["head_branch"], r"^(area/\d|main)$")
                self.assertLess(max(job["id"] for job in case["jobs"]), 1000)
                for message in sum(map(notes, case["jobs"]), []):
                    self.assertRegex(message, r"^(The job was not acquired by Runner of type hosted even after "
                                              r"multiple attempts|The run was canceled by @someone\.|Canceling since "
                                              r"a higher priority waiting request for (ci|screenshots)-refs/pull/\d/"
                                              r"merge exists)$")
                self.assertLessEqual({job["runner_name"] for job in case["jobs"]}, {"runner", "", None})


class Decide(unittest.TestCase):
    def decide(self, name, change=lambda run, jobs: None, **given):
        case = copy.deepcopy(RECORDED[name])
        run, jobs = case["run"], case["jobs"]
        args = {"attempt": run["run_attempt"], "limit": 3, "pulls": ["open"], "head": run["head_sha"],
                "latest": run["run_number"], **given}
        change(run, jobs)
        workflow = retry_macos.workflow_of(run)
        lost = retry_macos.lost_jobs(workflow, jobs, notes)
        stopped = retry_macos.stopped_jobs(workflow, args["attempt"], jobs, lost, args.get("marks", ()))
        return retry_macos.decide(run=run, jobs=jobs, lost=lost, stopped=stopped, **args)

    def refused(self, why, name, *args, **given):
        rerun, reason = self.decide(name, *args, **given)
        self.assertFalse(rerun, reason)
        self.assertIn(why, reason)

    @staticmethod
    def job(jobs, conclusion):
        return next(job for job in jobs if job["name"].startswith("tour (") and job["conclusion"] == conclusion)

    def test_jobs_lost_to_the_queue_are_rerun(self):
        for name, lost in ((ATTEMPT_1, 4), (ATTEMPT_2, 3), (CI_MAIN, 1), (CI_PULL, 1)):
            with self.subTest(name):
                rerun, reason = self.decide(name)
                self.assertTrue(rerun, reason)
                self.assertIn(f"cancelled {lost} job(s)", reason)

    def test_a_run_that_lost_every_tour_job_is_rerun(self):
        def lose_all(run, jobs):
            for job in jobs:
                if job["name"].startswith("tour ("):
                    job.update(conclusion="cancelled", runner_name="", steps=[],
                               annotations=[{"message": retry_macos.NO_RUNNER}])
        rerun, reason = self.decide(ATTEMPT_1, lose_all)
        self.assertTrue(rerun, reason)
        self.assertIn("cancelled 10 job(s)", reason)

    def test_one_real_failure_stops_it(self):
        for conclusion in ("failure", "timed_out", "neutral", "action_required", None):
            with self.subTest(conclusion):
                self.refused("1 job(s) failed", ATTEMPT_1,
                             lambda run, jobs: self.job(jobs, "success").update(conclusion=conclusion))

    def test_a_ci_job_that_failed_stops_it_whether_or_not_the_queue_took_the_mac(self):
        self.refused("1 job(s) failed", "ci-macos-failed")
        for name in (CI_MAIN, CI_PULL):
            with self.subTest(name):
                self.refused("1 job(s) failed", name, lambda run, jobs: next(
                    job for job in jobs if job["name"] == "linux").update(conclusion="failure"))

    def test_a_job_the_queue_did_not_name_is_not_lost(self):
        messages = {note for case in RECORDED.values() for job in case["jobs"] for note in notes(job)}
        others = {message for message in messages if not message.startswith(retry_macos.NO_RUNNER)}
        self.assertEqual(len(others), 3)
        for name in LOST:
            for annotations in ([], *([{"message": message}] for message in sorted(others))):
                with self.subTest(name=name, annotations=annotations):
                    self.refused("1 job(s) failed", name, lambda run, jobs: next(
                        job for job in jobs if job["conclusion"] == "cancelled").update(annotations=annotations))

    def test_a_skipped_job_neither_stops_a_rerun_nor_starts_one(self):
        def skip(run, jobs):
            jobs.append({**jobs[0], "id": 999, "name": "later", "conclusion": "skipped", "runner_name": "", "steps": [],
                         "annotations": []})
        for name in LOST:
            with self.subTest(name):
                self.assertEqual(self.decide(name, skip), self.decide(name))
                self.assertTrue(self.decide(name, skip)[0])

        def skip_the_lost(run, jobs):
            for job in jobs:
                if job["conclusion"] == "cancelled":
                    job["conclusion"] = "skipped"
        for name in LOST:
            with self.subTest(name):
                self.refused("the queue cancelled no job", name, skip_the_lost)

    def test_only_a_mac_job_can_be_lost(self):
        def lose(run, jobs):
            next(job for job in jobs if job["name"] == "linux").update(
                conclusion="cancelled", runner_name="", steps=[], annotations=[{"message": retry_macos.NO_RUNNER}])
        self.refused("1 job(s) failed", CI_MAIN, lose)

    def test_only_a_cancelled_job_counts_as_lost_to_the_queue(self):
        for conclusion in ("failure", "timed_out"):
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
        for name in ("replaced-by-a-push", "cancelled-by-a-person", "ci-replaced-by-a-push"):
            with self.subTest(name):
                self.assertTrue(any(map(retry_macos.never_started, RECORDED[name]["jobs"])))
                self.refused("did not end as a failure", name)
                self.refused("whole run was cancelled", name, lambda run, jobs: run.update(conclusion="failure"))

    def test_a_replaced_run_is_not_rerun(self):
        number = RECORDED[ATTEMPT_1]["run"]["run_number"]
        for given in ({"head": "0" * 40}, {"head": None}, {"latest": number + 1}, {"latest": None}):
            with self.subTest(given):
                self.refused("newer push or run", ATTEMPT_1, **given)
                self.refused("newer push or run", CI_MAIN, **given)

    def test_a_closed_or_merged_pull_request_is_not_rerun(self):
        self.refused("pull request is closed", ATTEMPT_1, pulls=["closed"])
        self.assertTrue(self.decide(ATTEMPT_1, pulls=["closed", "open"])[0])

    def test_only_a_run_of_another_event_may_have_no_pull_request(self):
        self.refused("lists no pull request", ATTEMPT_1, pulls=[])
        self.assertTrue(self.decide(ATTEMPT_1, lambda run, jobs: run.update(event="workflow_dispatch"), pulls=[])[0])
        self.assertTrue(self.decide(CI_MAIN, pulls=[])[0])

    def test_a_report_job_that_did_not_run_to_its_end_stops_it(self):
        for case, name, conclusion in (
                (ATTEMPT_1, "contact-sheet", "cancelled"),
                (ATTEMPT_1, "tour-complete", "cancelled"), (CI_PULL, "vouch", "cancelled")):
            with self.subTest(name=name, conclusion=conclusion):
                self.refused("whole run was cancelled", case, lambda run, jobs: next(
                    job for job in jobs if job["name"] == name).update(conclusion=conclusion))

    def test_a_missing_report_job_stops_it(self):
        for case, workflow in ((ATTEMPT_1, "screenshots.yml"), (CI_PULL, "ci.yml")):
            for name in retry_macos.WORKFLOWS[workflow]["reports"]:
                with self.subTest(name):
                    def drop(run, jobs):
                        jobs[:] = [job for job in jobs if job["name"] != name]
                    self.refused("whole run was cancelled", case, drop)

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
        for name in retry_macos.WORKFLOWS["screenshots.yml"]["reports"]:
            with self.subTest(name):
                def fail(run, jobs):
                    run.update(conclusion="failure")
                    next(job for job in jobs if job["name"] == name)["conclusion"] = "failure"
                self.refused("the queue cancelled no job", "passed-attempt-3", fail, limit=9)

    NO_TOUR = dict.fromkeys(("tour", "contact-sheet", "vouch"), "skipped")

    def tour_run(self, ends, conclusion="failure"):
        """decide() and the loss count for a tour run whose jobs after `target` ended as `ends` says. No
        recorded run has a `build` job; the fields of each end are as GitHub gave them for other jobs. The
        run's `conclusion` is written by hand: that a run with a lost job and no failed one ends as `failure`
        rests on attempt 1 of CI run 52152291617, which lost `macos`."""
        fields = {"success": {}, "failure": {"conclusion": "failure"},
                  "lost": {"conclusion": "cancelled", "runner_name": "", "steps": [],
                           "annotations": [{"message": retry_macos.NO_RUNNER}]},
                  "skipped": {"conclusion": "skipped", "runner_name": None, "steps": []}}
        made = []

        def change(run, jobs):
            run.update(conclusion=conclusion)
            ran = next(job for job in jobs if job["name"] == "scope")
            jobs[:] = [job for job in jobs if job["name"] in ("scope", "target / read")]
            jobs += [{**ran, "id": 900 + n, "name": name, **fields[end]} for n, (name, end) in enumerate(ends.items())]
            made.extend(jobs)
        rerun, reason = self.decide(ATTEMPT_1, change)
        lost = retry_macos.lost_jobs("screenshots.yml", made, notes)
        return rerun, reason, (len(lost), retry_macos.asked("screenshots.yml", made, lost))

    def test_a_tour_run_that_lost_a_build_or_a_leg_is_rerun(self):
        full = [job["name"] for job in RECORDED[ATTEMPT_1]["jobs"] if job["name"].startswith("tour (")]
        draft = ["tour (large, large-light, light)", "tour (large, large-dark, dark)",
                 "tour (small, small-default, light)",
                 "tour (small, small-ax3, light, UICTContentSizeCategoryAccessibilityXL)"]
        no_build = {"build": "lost", **self.NO_TOUR}
        for case, ends, count in (
                ("a leg", {"build": "success", **dict.fromkeys(full, "success"), full[0]: "lost",
                           "contact-sheet": "failure", "tour-complete": "failure", "vouch": "skipped"}, (1, 11)),
                ("a draft's leg", {"build": "success", **dict.fromkeys(draft, "success"), draft[0]: "lost",
                                   "contact-sheet": "failure", "tour-complete": "skipped", "vouch": "skipped"},
                 (1, 5)),
                ("the build", {**no_build, "tour-complete": "failure"}, (1, 1)),
                ("a draft's build", {**no_build, "tour-complete": "skipped"}, (1, 1)),
                ("a manual run's build", {**no_build, "tour-complete": "success"}, (1, 1))):
            with self.subTest(case):
                rerun, reason, counted = self.tour_run(ends)
                self.assertTrue(rerun, reason)
                self.assertEqual(counted, count)

    def test_a_tour_run_that_lost_no_job_is_not_rerun(self):
        for case, ends, conclusion, why, count in (
                ("vouched", {"build": "skipped", **self.NO_TOUR, "tour-complete": "success"}, "success",
                 "did not end as a failure", (0, 0)),
                ("vouched, but the gate failed", {"build": "skipped", **self.NO_TOUR, "tour-complete": "failure"},
                 "failure", "the queue cancelled no job", (0, 0)),
                ("the build failed", {"build": "failure", **self.NO_TOUR, "tour-complete": "failure"}, "failure",
                 "1 job(s) failed", (0, 1))):
            with self.subTest(case):
                rerun, reason, counted = self.tour_run(ends, conclusion)
                self.assertFalse(rerun, reason)
                self.assertIn(why, reason)
                self.assertEqual(counted, count)

    STOPPED = ("cancelled-by-a-person", "ci-replaced-by-a-push")

    @staticmethod
    def waiting(name):
        """The id of a Mac job of the recorded run that never had a runner."""
        case = RECORDED[name]
        return next(job["id"] for job in retry_macos.mac_jobs(retry_macos.workflow_of(case["run"]), case["jobs"])
                    if retry_macos.never_started(job))

    @staticmethod
    def with_watcher(jobs, conclusion="cancelled"):
        return [*jobs, {**jobs[0], "id": 996, "name": retry_macos.WATCHER, "conclusion": conclusion}]

    @classmethod
    def only_waiting(cls, run, jobs):
        """Leave out the Mac jobs that had a runner, since with one group no job of the run has
        one then, and add the watcher, cancelled with the run."""
        jobs[:] = cls.with_watcher([job for job in jobs if job["conclusion"] != "cancelled" or not job["runner_name"]])

    def test_a_marker_whose_watcher_was_not_cancelled_with_the_run_reruns_nothing(self):
        name = self.STOPPED[0]
        given = {"marks": {(RECORDED[name]["run"]["run_attempt"], self.waiting(name))}, "wait_limit": 9}
        for conclusion in ("success", "failure"):
            with self.subTest(conclusion):
                def ended(run, jobs):
                    self.only_waiting(run, jobs)
                    jobs[-1]["conclusion"] = conclusion
                self.refused("did not end as a failure", name, ended, **given)
        self.refused("did not end as a failure", name, **given)

    def test_a_run_the_watcher_stopped_is_rerun(self):
        """STOPPED's recorded runs stand in for one the watcher cancelled: none has been yet."""
        for name in self.STOPPED:
            with self.subTest(name):
                attempt = RECORDED[name]["run"]["run_attempt"]
                rerun, reason = self.decide(name, self.only_waiting, marks={(attempt, self.waiting(name))},
                                            wait_limit=1)
                self.assertTrue(rerun, reason)
                self.assertIn("the watcher stopped the run", reason)

    def test_a_marker_that_does_not_fit_the_run_reruns_nothing(self):
        for name in self.STOPPED:
            attempt, waiting = RECORDED[name]["run"]["run_attempt"], self.waiting(name)
            linux = next(job["id"] for job in RECORDED[name]["jobs"] if job["name"] in ("scope", "linux"))
            for case, mark in (("another attempt", (attempt + 1, waiting)), ("no such job", (attempt, 998)),
                               ("a Linux job", (attempt, linux))):
                with self.subTest(name=name, case=case):
                    self.refused("did not end as a failure", name, self.only_waiting, marks={mark}, wait_limit=9)

    def test_a_marked_job_that_had_a_runner_or_that_github_cancelled_reruns_nothing(self):
        for name in self.STOPPED:
            waiting = self.waiting(name)
            mark = {(RECORDED[name]["run"]["run_attempt"], waiting)}
            for change in ({"runner_name": "runner"}, {"annotations": [{"message": retry_macos.NO_RUNNER}]}):
                with self.subTest(name=name, change=change):
                    def changed(run, jobs):
                        self.only_waiting(run, jobs)
                        next(job for job in jobs if job["id"] == waiting).update(change)
                    self.refused("did not end as a failure", name, changed, marks=mark, wait_limit=9)

    def test_a_stopped_run_keeps_every_other_rule(self):
        name = self.STOPPED[0]
        run = RECORDED[name]["run"]
        given = {"marks": {(run["run_attempt"], self.waiting(name))}, "wait_limit": 9}
        for why, more in (("newer push or run", {"head": "0" * 40}), ("newer push or run", {"latest": 99}),
                          ("pull request is closed", {"pulls": ["closed"]}), ("lists no pull request", {"pulls": []})):
            with self.subTest(more):
                self.refused(why, name, self.only_waiting, **given, **more)
        self.refused("fork", name, lambda run, jobs: run.update(head_repository={"id": 1}), **given)
        for conclusion in ("failure", "timed_out"):
            with self.subTest(conclusion):
                def failed(run, jobs):
                    self.only_waiting(run, jobs)
                    next(job for job in jobs if job["name"] == "scope").update(conclusion=conclusion)
                self.refused("1 job(s) failed", name, failed, **given)

    def test_the_watchers_reruns_have_their_own_limit(self):
        name = self.STOPPED[0]
        number, waiting = RECORDED[name]["run"]["run_attempt"], self.waiting(name)
        at = {"attempt": 9, "limit": 3}

        def ninth(run, jobs):
            run.update(run_attempt=9)
            self.only_waiting(run, jobs)
        marks = {(attempt, waiting) for attempt in range(2, 10)}
        self.assertTrue(self.decide(name, ninth, **at, marks=marks, wait_limit=8)[0])
        self.refused("stopped 8 attempts, and at most 7 are rerun", name, ninth, **at, marks=marks, wait_limit=7)
        self.refused("stopped 1 attempts, and at most 0", name, self.only_waiting, attempt=number,
                     marks={(number, waiting)}, wait_limit=0)

    def test_no_marker_lifts_the_total_of_attempts(self):
        name = self.STOPPED[0]
        waiting = self.waiting(name)
        for attempt in (10, 11, 50):
            def later(run, jobs):
                run.update(run_attempt=attempt)
                self.only_waiting(run, jobs)
            with self.subTest(attempt):
                given = {"attempt": attempt, "limit": 3, "marks": {(attempt, waiting)}, "wait_limit": 8}
                if attempt == 10:
                    self.assertTrue(self.decide(name, later, **given)[0])
                    continue
                self.refused(f"attempt {attempt} of at most 11", name, later, **given)
                self.refused("of at most 3", ATTEMPT_1, lambda run, jobs: run.update(run_attempt=attempt),
                             attempt=attempt, marks={(number, 7) for number in range(1, attempt)}, wait_limit=8)

    def test_attempts_the_watcher_stopped_do_not_count_against_the_queues_limit(self):
        def fifth(run, jobs):
            run.update(run_attempt=5)
        marks = {(attempt, 7) for attempt in (1, 2, 3)}
        self.assertTrue(self.decide(ATTEMPT_1, fifth, attempt=5, marks=marks, wait_limit=8)[0])
        self.refused("attempt 5 of at most 3", ATTEMPT_1, fifth, attempt=5)
        self.refused("attempt 4 of at most 3", ATTEMPT_1, fifth, attempt=5, marks={(1, 7), (5, 7)}, wait_limit=8)
        self.refused("attempt 3 of at most 3", ATTEMPT_1, fifth, attempt=5, marks=marks, wait_limit=2)

    def test_the_watchers_own_end_is_no_failure(self):
        for conclusion in ("failure", "cancelled", "timed_out", None):
            with self.subTest(conclusion):
                self.assertTrue(self.decide(CI_PULL, lambda run, jobs: jobs.append(
                    {**jobs[0], "id": 997, "name": retry_macos.WATCHER, "conclusion": conclusion}))[0])

    def test_only_this_repos_runs_of_the_two_workflows(self):
        with self.assertRaisesRegex(SystemExit, "not one of screenshots.yml, ci.yml"):
            self.decide(ATTEMPT_1, lambda run, jobs: run.update(path=".github/workflows/other.yml"))
        self.refused("fork", ATTEMPT_1, lambda run, jobs: run.update(head_repository={"id": 1}))
        self.refused("fork", ATTEMPT_1, lambda run, jobs: run.update(head_repository=None))


class Count(unittest.TestCase):
    """The loss count in the job summary: Mac jobs lost, of those that asked in this attempt."""

    def test_recorded_attempts(self):
        for name, count in {ATTEMPT_1: (4, 10), ATTEMPT_2: (3, 4), "passed-attempt-3": (0, 3), CI_MAIN: (1, 1),
                            CI_PULL: (1, 1), "ci-macos-failed": (0, 1), "ci-replaced-by-a-push": (0, 0),
                            "replaced-by-a-push": (0, 0), "cancelled-by-a-person": (0, 1)}.items():
            with self.subTest(name):
                workflow = retry_macos.workflow_of(RECORDED[name]["run"])
                jobs = RECORDED[name]["jobs"]
                lost = retry_macos.lost_jobs(workflow, jobs, notes)
                self.assertEqual((len(lost), retry_macos.asked(workflow, jobs, lost)), count)

    def test_a_job_that_started_the_second_it_was_made_asked_in_this_attempt(self):
        jobs = copy.deepcopy(RECORDED["ci-macos-failed"]["jobs"])
        for job in jobs:
            job["started_at"] = job["created_at"]
        self.assertEqual(retry_macos.asked("ci.yml", jobs, []), 1)


class Main(unittest.TestCase):
    """main() against a stand-in for the API."""

    def run_main(self, newer=(), total=None, name=ATTEMPT_1, branch="a/b c", attempt=None, pulls=("open",),
                 event=None, now=None, failing=None, act="0", artifacts=(),
                 watcher="cancelled"):
        case = copy.deepcopy(RECORDED[name])
        run, jobs = case["run"], case["jobs"]
        if run["conclusion"] == "cancelled":
            jobs = Decide.with_watcher(jobs, watcher)
        event_attempt = attempt or run["run_attempt"]
        run.update(head_branch=branch, event=event or run["event"], run_attempt=now or event_attempt)
        self.id, calls = run["id"], []

        def api(label, path, *options):
            calls.append((path, *options))
            if failing and failing in path:
                raise SystemExit(f"error: {label}")
            if path == f"actions/runs/{self.id}/attempts/{event_attempt}/jobs?per_page=100":
                return {"total_count": total or len(jobs), "jobs": jobs}
            if path == f"actions/runs/{self.id}":
                return run
            if match := re.fullmatch(r"check-runs/(\d+)/annotations\?per_page=100", path):
                return next(job["annotations"] for job in jobs if job["id"] == int(match[1]))
            if path.startswith(f"actions/workflows/{run['path'].rsplit('/', 1)[1]}/runs?"):
                return {"workflow_runs": [*newer, run]}
            if match := re.fullmatch(rf"actions/runs/{self.id}/artifacts\?per_page=100&page=(\d+)", path):
                page = artifacts[100 * int(match[1]) - 100:100 * int(match[1])]
                return {"total_count": len(artifacts), "artifacts": [{"name": name} for name in page]}
            if path.startswith("pulls?"):
                closed_at_an_older_commit = {"state": "closed", "head": {"sha": "0" * 40}}
                return [*({"state": state, "head": {"sha": run["head_sha"]}} for state in pulls),
                        closed_at_an_older_commit]
            if path.startswith("git/matching-refs/heads/"):
                return [{"ref": f"refs/heads/{branch}-2", "object": {"sha": "0" * 40}},
                        {"ref": f"refs/heads/{branch}", "object": {"sha": run["head_sha"]}}]
            self.assertEqual((path, *options), (f"actions/runs/{self.id}/rerun-failed-jobs", "--method", "POST"))

        env = {"RUN_ID": str(self.id), "RUN_ATTEMPT": str(event_attempt), "GITHUB_REPOSITORY": "o/r"}
        settings = {**ci_workflow.env_file(GITHUB / "macos.env"), "MACOS_RUNNER_WAIT_ACT": act}
        with mock.patch.dict(os.environ, env), redirect_stdout(io.StringIO()) as self.out, \
                mock.patch.object(ci_workflow, "env_file", return_value=settings):
            retry_macos.main(api)
        return calls, self.out.getvalue()

    def test_it_reruns_the_failed_jobs_once(self):
        calls, out = self.run_main()
        self.assertEqual(calls[-1], (f"actions/runs/{self.id}/rerun-failed-jobs", "--method", "POST"))
        self.assertIn(("git/matching-refs/heads/a/b%20c",), calls)
        self.assertTrue(any("branch=a%2Fb+c&event=pull_request" in call[0] for call in calls))
        self.assertEqual(out, "Mac jobs lost to the queue: 4 of 10 (screenshots.yml, run 1, attempt 1).\n\n"
                              "Asking for a rerun, because the queue cancelled 4 job(s) before they had a runner, "
                              "and no other job failed.\n\nGitHub accepted the rerun: attempt 2 follows.\n")

    def test_it_reruns_ci_on_main_and_on_a_pull_request(self):
        for name, branch, pulls in ((CI_MAIN, "main", []), (CI_PULL, "area/5", ["open"])):
            with self.subTest(name):
                calls, out = self.run_main(name=name, branch=branch, pulls=pulls)
                self.assertIn("POST", calls[-1])
                self.assertIn("lost to the queue: 1 of 1 (ci.yml, ", out)

    def test_a_run_that_passed_is_counted_and_not_rerun(self):
        calls, out = self.run_main(name="passed-attempt-3")
        self.assertFalse(any("POST" in call for call in calls))
        self.assertIn("lost to the queue: 0 of 3 (screenshots.yml, run 1, attempt 3).", out)
        self.assertIn("Not rerun, because the run did not end as a failure.", out)
        self.assertFalse([path for path, *_ in calls if not path.startswith("actions/runs/")])

    def marked(self, name="ci-replaced-by-a-push", **given):
        """main() on a recorded cancelled run that holds the watcher's marker, after a page of other artifacts."""
        case = RECORDED[name]
        attempt = case["run"]["run_attempt"]
        job = Decide.waiting(name)
        others = [f"tour-{n}" for n in range(100)] + ["runner-wait-attempt-x-job-1", "runner-wait-attempt-01-job-1"]
        return self.run_main(name=name, artifacts=[*others, f"runner-wait-attempt-{attempt}-job-{job}"], **given)

    def test_a_run_the_watcher_stopped_is_counted_and_rerun(self):
        calls, out = self.marked(act="1")
        self.assertEqual(calls[-1], (f"actions/runs/{self.id}/rerun-failed-jobs", "--method", "POST"))
        self.assertIn("lost to the queue: 1 of 1 (ci.yml, ", out)
        self.assertIn("because the watcher stopped the run", out)
        for (path, *_), start in zip(calls[-3:], ("actions/workflows/", "git/matching-refs/", "actions/runs/")):
            self.assertTrue(path.startswith(start), path)

    def test_while_the_switch_is_off_a_marker_is_not_even_read(self):
        for name in Decide.STOPPED:
            with self.subTest(name):
                calls, out = self.marked(name)
                self.assertFalse(any("artifacts" in path or "POST" in options for path, *options in calls))
                self.assertIn("Not rerun, because the run did not end as a failure.", out)

    def test_a_cancelled_run_without_a_marker_is_not_rerun(self):
        for name in ("replaced-by-a-push", *Decide.STOPPED):
            with self.subTest(name):
                calls, out = self.run_main(name=name, act="1", artifacts=["runner-wait-attempt-7-job-1", "diagnostics"])
                self.assertFalse(any("POST" in call for call in calls))
                self.assertIn("Not rerun, because the run did not end as a failure.", out)

    def test_a_newer_push_stops_the_rerun_of_a_stopped_run(self):
        run = RECORDED["ci-replaced-by-a-push"]["run"]
        calls, out = self.marked(act="1", newer=[{"run_number": run["run_number"] + 1,
                                                  "head_repository": run["repository"]}])
        self.assertFalse(any("POST" in call for call in calls))
        self.assertIn("a newer push or run replaced it", out)

    def test_a_failed_call_ends_the_script_after_the_count(self):
        for failing, counted in (("/annotations?", False), ("pulls?", True), ("/runs?", True),
                                 ("matching-refs", True), ("rerun-failed-jobs", True)):
            with self.subTest(failing):
                with self.assertRaises(SystemExit):
                    self.run_main(failing=failing)
                self.assertEqual("lost to the queue: 4 of 10" in self.out.getvalue(), counted)
                self.assertNotIn("GitHub accepted", self.out.getvalue())

    def test_a_failed_artifact_call_loses_no_count_and_no_rerun_that_needs_no_marker(self):
        calls, _ = self.run_main(act="1", failing="/artifacts?")
        self.assertIn("POST", calls[-1], "below the limit no marker can change the answer")
        with self.assertRaises(SystemExit):
            self.run_main(act="1", failing="/artifacts?", attempt=3)
        self.assertIn("lost to the queue: 4 of 10", self.out.getvalue())
        self.assertNotIn("GitHub accepted", self.out.getvalue())

    def test_markers_are_read_only_when_they_can_change_the_answer(self):
        def reads(**given):
            calls, _ = self.run_main(act="1", **given)
            return any("/artifacts?" in path for path, *_ in calls)
        self.assertEqual([attempt for attempt in range(1, 14) if reads(attempt=attempt)], list(range(3, 11)))
        for name, case in RECORDED.items():
            if case["run"]["conclusion"] == "success":
                self.assertFalse(reads(name=name, attempt=3), name)
        self.assertFalse(reads(name="ci-macos-failed", attempt=3), "the queue took no job")
        self.assertFalse(reads(name="ci-replaced-by-a-push", watcher="success"), "the watcher cancelled nothing")

    def test_an_attempt_past_the_limit_is_rerun_when_the_watcher_stopped_an_earlier_one(self):
        calls, _ = self.run_main(act="1", attempt=3, artifacts=["runner-wait-attempt-1-job-7"])
        self.assertIn("POST", calls[-1])
        calls, _ = self.run_main(act="1", attempt=3)
        self.assertNotIn("POST", calls[-1])

    def test_it_reads_annotations_only_of_mac_jobs_that_never_started(self):
        for name in RECORDED:
            with self.subTest(name):
                calls, _ = self.run_main(name=name)
                read = {int(path.split("/")[1]) for path, *_ in calls if path.startswith("check-runs/")}
                self.assertEqual(read, {job["id"] for job in RECORDED[name]["jobs"] if job["annotations"]})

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
        self.assertIn("Not rerun", out)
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
                   "/runs?": {"workflow_runs": [run]}, "pulls?": [], "matching-refs": [], "/annotations?": [],
                   "actions/runs/1": run}
        env = {"RUN_ID": "1", "RUN_ATTEMPT": "1", "GITHUB_REPOSITORY": "o/r"}
        errors = {"failed (HTTP 403)": subprocess.CalledProcessError(1, "gh CHOSEN", b"CHOSEN",
                                                                     b"gh: CHOSEN (HTTP 403)"),
                  "failed (HTTP 502)": subprocess.CalledProcessError(1, "gh CHOSEN", b"CHOSEN", b"gh: HTTP 502"),
                  "failed (no HTTP status)": subprocess.CalledProcessError(1, "gh CHOSEN", b"CHOSEN", b"CHOSEN"),
                  "timed out": subprocess.TimeoutExpired("gh CHOSEN", 60, b"CHOSEN", b"CHOSEN")}
        for failing in ("/runs?", "pulls?", "matching-refs"):
            for told, error in errors.items():
                def gh(command, **options):
                    self.assertEqual(options, {"check": True, "capture_output": True, "timeout": 60})
                    part = next(part for part in answers if part in command[2])
                    if part == failing:
                        self.assertIn("CHOSEN", command[2])
                        raise error
                    return mock.Mock(stdout=json.dumps(answers[part]).encode())

                with self.subTest(failing=failing, told=told), \
                        mock.patch.dict(os.environ, env), mock.patch("subprocess.run", gh), \
                        redirect_stdout(io.StringIO()) as out, redirect_stderr(io.StringIO()) as err:
                    with self.assertRaises(SystemExit) as stopped:
                        retry_macos.main()
                    self.assertRegex(stopped.exception.code, rf"^error: the API call {re.escape(told)}: [a-z ]+$")
                    self.assertNotIn("CHOSEN", out.getvalue() + err.getvalue())

    def test_a_run_that_always_loses_jobs_ends_after_three_attempts(self):
        """GitHub ends attempt after attempt the same way, and tells the workflow of each end twice."""
        for name in LOST:
            with self.subTest(name):
                attempt, told = 1, []
                while attempt not in told:
                    self.assertLess(attempt, 10, "a loop")
                    told.append(attempt)
                    calls, _ = self.run_main(name=name, attempt=attempt)
                    if "POST" in calls[-1]:
                        attempt += 1
                        again, out = self.run_main(name=name, attempt=attempt - 1, now=attempt)
                        self.assertNotIn("POST", again[-1])
                        self.assertIn("someone has rerun it already", out)
                self.assertEqual(told, [1, 2, 3])

    def test_a_job_list_cut_short_is_an_error(self):
        with self.assertRaises(SystemExit):
            self.run_main(total=101)


class RetryWorkflow(unittest.TestCase):
    """macos-retry.yml holds a write token after a pull request's run, so its shape is fixed."""

    @classmethod
    def setUpClass(cls):
        cls.path = GITHUB / "workflows" / "macos-retry.yml"
        cls.doc = ci_workflow.load(cls.path.read_text(encoding="utf-8"), cls.path.name)
        cls.watched = {name: ci_workflow.load((GITHUB / "workflows" / name).read_text(encoding="utf-8"), name)
                       for name in retry_macos.WORKFLOWS}
        cls.job = cls.doc["jobs"]["retry"]

    def test_it_has_no_other_key_and_no_other_expression(self):
        self.assertEqual(set(self.doc), {"name", "on", "permissions", "concurrency", "jobs"})
        self.assertEqual(set(self.job), {"if", "runs-on", "timeout-minutes", "permissions", "steps"})
        self.assertEqual([set(step) for step in self.job["steps"]], [{"name", "uses", "with"}, {"name", "env", "run"}])
        self.assertEqual(self.job["timeout-minutes"], "5")
        self.assertEqual(re.findall(r"\$\{\{ *(.*?) *\}\}", self.path.read_text(encoding="utf-8")),
                         ["github.event.workflow_run.id", "github.token", "github.event.workflow_run.id",
                          "github.event.workflow_run.run_attempt"])

    def test_it_starts_only_when_a_watched_run_ends(self):
        names = sorted(doc["name"] for doc in self.watched.values())
        self.assertEqual(self.doc["on"], {"workflow_run": {"workflows": names, "types": ["completed"]}})
        self.assertEqual(self.job["if"], "github.event.workflow_run.conclusion == 'success' "
                                         "|| github.event.workflow_run.conclusion == 'failure' "
                                         "|| github.event.workflow_run.conclusion == 'cancelled'")

    def test_its_permissions(self):
        self.assertEqual(self.doc["permissions"], {})
        self.assertEqual(list(self.doc["jobs"]), ["retry"])
        self.assertEqual(self.job["permissions"], {"actions": "write", "checks": "read", "contents": "read"})

    def test_one_at_a_time_for_each_run(self):
        self.assertEqual(self.doc["concurrency"], {"group": "macos-retry-${{ github.event.workflow_run.id }}",
                                                   "cancel-in-progress": "false"})

    def test_it_checks_out_mains_own_commit_with_no_ref_or_repository(self):
        checkout, _ = self.job["steps"]
        self.assertRegex(checkout["uses"], r"^actions/checkout@[0-9a-f]{40}$")
        self.assertEqual(checkout["with"], {
            "persist-credentials": "false", "sparse-checkout-cone-mode": "false",
            "sparse-checkout": ".github/macos.env\nscripts/ci/retry_macos.py\nscripts/ci_workflow.py"})

    def test_the_event_reaches_the_script_only_as_two_numbers(self):
        run = self.job["steps"][1]
        self.assertEqual(run["env"], {"GH_TOKEN": "${{ github.token }}",
                                      "RUN_ID": "${{ github.event.workflow_run.id }}",
                                      "RUN_ATTEMPT": "${{ github.event.workflow_run.run_attempt }}"})
        self.assertEqual(run["run"].splitlines(), [
            "set -euo pipefail", 'python3 -I -B -u scripts/ci/retry_macos.py 2>&1 | tee -a "$GITHUB_STEP_SUMMARY"'])

    def test_preflights_reader_reads_the_whole_workflow(self):
        self.assertEqual(ci_workflow.read(self.path).jobs["retry"].runner, "ubuntu-latest")

    def test_the_report_jobs_are_the_ones_that_need_the_mac_job(self):
        def needs(job):
            value = job.get("needs") or []
            return [value] if isinstance(value, str) else value
        for file, spec in retry_macos.WORKFLOWS.items():
            jobs = self.watched[file]["jobs"]
            with self.subTest(file):
                self.assertEqual([name for name, job in jobs.items()
                                  if (job.get("concurrency") or {}).get("group") == "macos-runner"], list(spec["mac"]))
                self.assertEqual({name for name, job in jobs.items() if set(spec["mac"]) & set(needs(job))}
                                 - set(spec["mac"]), set(spec["reports"]))
                for name in (*spec["mac"], *spec["reports"]):
                    self.assertNotIn("name", jobs[name], "the API gives a job's `name:`, not its key")
        for name in retry_macos.WORKFLOWS["screenshots.yml"]["reports"]:
            self.assertIn("!cancelled()", self.watched["screenshots.yml"]["jobs"][name]["if"])
        self.assertEqual(self.watched["ci.yml"]["jobs"]["vouch"]["if"], "${{ needs.macos.result == 'success' }}")

    def test_the_limit_is_set_with_its_owner_and_what_removes_it(self):
        text = (GITHUB / "macos.env").read_text(encoding="utf-8")
        self.assertEqual(ci_workflow.env_file(GITHUB / "macos.env")["MACOS_ATTEMPTS"], "3")
        comment = re.search(r"((?:^#.*\n)+)MACOS_ATTEMPTS=", text, re.M).group(1)
        self.assertIn("Owner: the repo owner. Remove this number", comment)

    def test_the_watchers_limit_is_set_with_its_owner_and_what_removes_it(self):
        text = (GITHUB / "macos.env").read_text(encoding="utf-8")
        self.assertEqual(ci_workflow.env_file(GITHUB / "macos.env")["MACOS_RUNNER_WAIT_RERUNS"], "8")
        comment = re.search(r"((?:^#.*\n)+)MACOS_RUNNER_WAIT_RERUNS=", text, re.M).group(1)
        self.assertIn("# Owner: the repo owner", comment)
        self.assertIn("Remove it with MACOS_RUNNER_WAIT.", comment)


if __name__ == "__main__":
    unittest.main()
