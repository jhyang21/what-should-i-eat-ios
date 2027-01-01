#!/usr/bin/env python3
"""Watch the Mac jobs of the run this script is part of, and say which one asked for a
runner longer than MACOS_RUNNER_WAIT (.github/workflows/runner-wait.yml; docs/app-spec.md, 7.1).

  GITHUB_RUN_ID=1 GITHUB_RUN_ATTEMPT=1 GITHUB_REPOSITORY=o/r GH_TOKEN=... python3 -I -B scripts/ci/runner_wait.py watch
  (and MARKER=runner-wait-attempt-1-job-2)                               ... scripts/ci/runner_wait.py cancel

`watch` polls until the run has no Mac job left, or WATCH is over. While
MACOS_RUNNER_WAIT_ACT is 0 it only writes down what it would have done, and it exits 0
whatever happens. When it is 1, `watch` stops at the first job past the limit and hands a
marker to the workflow, which uploads it and then runs `cancel`; retry_macos.py reads the
marker's name.

WATCH stays under the job's timeout, which stays under the 6 hours GitHub gives a job, so
the summary is written before either ends the job. A run whose Mac jobs take longer is not
watched to its end. Owner: the CI maintainer; change it with that timeout.
CANCEL_GRACE is how long GitHub lets a cancelled job stop by itself.

`watch` asks every POLL while a Mac job of the run asks for a runner, and every IDLE_POLL
otherwise and after a failed call. The two support ten runs that wait at once:
- Calls. GitHub gives `github.token` 1,000 an hour for the whole repository. One Mac serves
  one job at a time, so one run asks (60 calls an hour) and nine wait their turn (20 each):
  240. If is_asking() is wrong and a held job looks the same, ten runs make 600.
- Linux runners. Each watcher holds one, and GitHub's free plan runs 20 jobs at a time, so
  ten leave ten for everything else.
Owner: the CI maintainer, who sets the two again if more than ten runs wait at once. The
price is precision: a wait starts up to IDLE_POLL late and ends up to POLL early. A job that
asked before the watcher itself had a runner loses that time too.
"""

import json
import os
import sys
import time
import traceback
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "scripts"), str(ROOT / "scripts" / "ci")]

import ci_workflow  # noqa: E402
import retry_macos  # noqa: E402

POLL = timedelta(minutes=1)
IDLE_POLL = timedelta(minutes=3)
WATCH = timedelta(minutes=345)
CANCEL_GRACE = timedelta(minutes=5)


def is_asking(job):
    """A GUESS: `queued` with no runner means that the job has left the group
    `macos-runner` and asks for a machine, and a job the group still holds shows another
    status (`pending` or `waiting`). GitHub's docs name the values and not the difference.
    Phase 1 must show, in the lines `watch` logs, that a job is `queued` only from when the
    Mac is free for it, and that a job GitHub cancels in the queue was `queued` for the
    whole wait. If both kinds of wait show one status, this rule cannot work as it is."""
    return job["status"] == "queued" and not job["runner_name"]


def unfinished(workflow, jobs):
    return [job for job in retry_macos.mac_jobs(workflow, jobs) if job["status"] != "completed"]


def over_limit(workflow, jobs, since, now, limit):
    """The Mac jobs that have asked for a runner longer than `limit`. `since` gives, by job
    id, when a poll first saw the job ask: the API's own times cannot say it, because every
    job GitHub cancelled in the queue has a `started_at` equal to its `created_at`
    (scripts/tests/fixtures/macos-runs.json), and `created_at` counts the turn in the group.
    No job is late while another Mac job of the run is on a runner: GitHub can only cancel
    the whole run."""
    waiting = unfinished(workflow, jobs)
    if any(job["runner_name"] for job in waiting):
        return []
    return [job for job in waiting if is_asking(job) and now - since.get(job["id"], now) > limit]


def finished(workflow, jobs):
    """True when no Mac job is unfinished and none can follow. GitHub lists a tour job only
    when the one before it has ended, so an empty list proves nothing; a job that needs the
    Mac jobs (WORKFLOWS' reports) starts, or is skipped, only after the last of them."""
    reports = retry_macos.WORKFLOWS[workflow]["reports"]
    return not unfinished(workflow, jobs) and any(
        job["name"] in reports and job["status"] in ("in_progress", "completed") for job in jobs)


def stamp(moment):
    return moment.strftime("%Y-%m-%dT%H:%M:%SZ")


def minutes(span):
    return f"{span.total_seconds() / 60:.0f}"


class Record:
    """What the polls saw: `since` as over_limit() takes it, and for the summary each job's
    longest wait, its first moment past the limit and its last state."""

    def __init__(self):
        self.since, self.longest, self.acted, self.last = {}, {}, {}, {}

    def poll(self, workflow, jobs, now, limit):
        """Take in one answer, log each unfinished Mac job, and return the jobs past the limit."""
        for job in retry_macos.mac_jobs(workflow, jobs):
            if job["status"] == "completed" and job["id"] not in self.last:
                continue
            self.last[job["id"]] = job
            if is_asking(job):
                self.since.setdefault(job["id"], now)
                self.longest[job["id"]] = max(self.longest.get(job["id"], timedelta()), now - self.since[job["id"]])
            else:
                self.since.pop(job["id"], None)
        for job in unfinished(workflow, jobs):
            raw = " ".join(f"{key}={job[key]!r}" for key in ("status", "created_at", "started_at", "runner_name"))
            print(f"{stamp(now)} {job['name']}: {raw}")
        late = over_limit(workflow, jobs, self.since, now, limit)
        for job in late:
            if job["id"] not in self.acted:
                self.acted[job["id"]] = now
                print(f"{stamp(now)} {job['name']}: past the limit of {minutes(limit)} minutes")
        return late

    def summary(self, limit, acting):
        lines = [f"### Runner wait: limit {minutes(limit)} minutes, {'acting' if acting else 'observing only'}", ""]
        if not self.last:
            return "\n".join([*lines, "No Mac job was seen waiting or running.", ""])
        lines += [f"| Mac job | Longest wait seen (min) | {'Marked' if acting else 'Would have acted'} at | "
                  "Had a runner | Last state seen |", "|---|---|---|---|---|"]
        for key, job in self.last.items():
            name = job["name"].replace("|", "\\|")
            wait = minutes(self.longest[key]) if key in self.longest else "none"
            acted = stamp(self.acted[key]) if key in self.acted else "never"
            lines.append(f"| {name} | {wait} | {acted} | {'yes' if job['runner_name'] else 'no'} | "
                         f"{job['conclusion'] or job['status']} |")
        return "\n".join([
            *lines, "", "A wait starts at the first poll that saw the job ask, so the true one is up to "
            f"{minutes(IDLE_POLL + POLL)} minutes longer, and more if a call failed or the job asked before "
            "this log starts.", ""])


def append(variable, text):
    with open(os.environ[variable], "a", encoding="utf-8") as file:
        file.write(text)


def hand_over(job, attempt):
    """The marker for `job`, as a file and as the step's outputs."""
    name = retry_macos.MARKER.format(attempt=attempt, job=job["id"])
    path = Path(os.environ["RUNNER_TEMP"]) / f"{name}.json"
    path.write_text(json.dumps({"attempt": attempt, "job": job["id"], "name": job["name"]}), encoding="utf-8")
    append("GITHUB_OUTPUT", f"marker={name}\npath={path}\n")


def watch(api, now, sleep, limit, acting):
    """Poll, and end at finished(), at the end of WATCH, or, when acting, at the first job
    past the limit. A failed call costs one poll."""
    run_id, attempt = int(os.environ["GITHUB_RUN_ID"]), int(os.environ["GITHUB_RUN_ATTEMPT"])
    record, run, end = Record(), None, now() + WATCH
    try:
        while now() < end:
            wait = IDLE_POLL
            try:
                run = run or api("read the run", f"actions/runs/{run_id}")
                jobs = retry_macos.list_jobs(api, run_id, attempt)
            except SystemExit as error:
                print(f"{stamp(now())} {error}; the next poll asks again")
            else:
                workflow = retry_macos.workflow_of(run)
                late = record.poll(workflow, jobs, now(), limit)
                if late and acting:
                    hand_over(late[0], attempt)
                    return
                if finished(workflow, jobs):
                    return
                if any(is_asking(job) for job in unfinished(workflow, jobs)):
                    wait = POLL
            sleep(wait.total_seconds())
        print(f"Stopped after {minutes(WATCH)} minutes with the run still going.")
    finally:
        append("GITHUB_STEP_SUMMARY", record.summary(limit, acting))


def cancel(api, sleep, acting):
    """Cancel the run, if the marked job still asks for a runner. Then wait to be cancelled
    with it: a rerun of the failed jobs leaves out a watcher that passed, and the next
    attempt would have none."""
    run_id, attempt = int(os.environ["GITHUB_RUN_ID"]), int(os.environ["GITHUB_RUN_ATTEMPT"])
    mark = retry_macos.MARKER_NAME.fullmatch(os.environ["MARKER"])
    if not acting or not mark or int(mark[1]) != attempt:
        raise SystemExit("error: the switch is off, or the marker is not this attempt's")
    jobs = retry_macos.list_jobs(api, run_id, attempt)
    if not any(job["id"] == int(mark[2]) and is_asking(job) for job in jobs):
        print("Not cancelled: the job no longer asks for a runner.")
        return
    api("cancel the run", f"actions/runs/{run_id}/cancel", "--method", "POST")
    print("GitHub accepted the cancel.")
    sleep(CANCEL_GRACE.total_seconds())
    raise SystemExit("error: GitHub accepted the cancel and did not stop this job")


def main(argv, api=retry_macos.gh_api, now=lambda: datetime.now(timezone.utc), sleep=time.sleep):
    """The exit code. Only a switch that was read and is 1 can make it anything but 0."""
    acting = False
    try:
        settings = ci_workflow.env_file(ROOT / ".github" / "macos.env")
        switch = settings["MACOS_RUNNER_WAIT_ACT"]
        if switch not in ("0", "1"):
            raise SystemExit("error: MACOS_RUNNER_WAIT_ACT in .github/macos.env is not 0 or 1")
        acting = switch == "1"
        if argv == ["watch"]:
            watch(api, now, sleep, timedelta(minutes=int(settings["MACOS_RUNNER_WAIT"])), acting)
        elif argv == ["cancel"]:
            cancel(api, sleep, acting)
        else:
            raise SystemExit("usage: runner_wait.py watch|cancel")
    except (Exception, SystemExit):
        traceback.print_exc()
        return 1 if acting else 0
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
