#!/usr/bin/env python3
"""Rerun a Screenshots run whose only fault is that GitHub cancelled tour jobs
in the runner queue (.github/workflows/tour-retry.yml; docs/app-spec.md, 7.1).

  RUN_ID=1 RUN_ATTEMPT=1 GITHUB_REPOSITORY=o/r GH_TOKEN=... python3 -I -B scripts/ci/retry_tour.py

decide() holds the rule. Every doubt means no rerun:
- The run is this repo's screenshots.yml, not a fork's, has ended as
  `failure`, and is still on the attempt the event named.
- The attempt is below TOUR_ATTEMPTS (.github/macos.env).
- The run as a whole was not cancelled, by a person or by a newer push. Both
  end the run as `cancelled`, and the REPORTS jobs, which run on
  `!cancelled()`, never start. The queue cancels single jobs: the REPORTS
  jobs then run, fail, and end the run as `failure`. The tour jobs look the
  same in both. (Recorded runs: scripts/tests/fixtures/tour-runs.json.)
- Nothing newer took its place: the branch still points at the run's commit,
  and no later run of the same event exists on it. Screenshots cancels the
  older run on a branch, so a rerun of an old run would cancel the new one.
- Its pull request is still open. A commit with no pull request has none to
  close, so the other rules decide.
- Every other job passed or was cancelled before it had a runner, and at
  least one was. A job that failed, or was cancelled after it started, needs
  a person.

A REPORTS job fails because the tour is not whole, so its failure is not a
fault of its own.

Known limit: a push or a new run between the last checks and the rerun is not
seen (its cost and owner: docs/app-spec.md, 7.1). So main() reads the newest
run and the branch's commit last.
"""

import json
import os
import subprocess
import sys
from pathlib import Path
from urllib.parse import quote, urlencode

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import ci_workflow  # noqa: E402

WORKFLOW = "screenshots.yml"
# The jobs of screenshots.yml that need `tour`, each with the ways it ends when
# the run was not cancelled. tour-complete skips on a draft.
REPORTS = {"contact-sheet": {"success", "failure"}, "tour-complete": {"success", "failure", "skipped"}}


def never_started(job):
    return (job["conclusion"] == "cancelled" and not job["runner_name"]
            and not any(step["started_at"] for step in job["steps"]))


def decide(attempt, limit, run, jobs, pulls, head, latest):
    """(rerun, reason). `attempt` is the one the event named, `pulls` the
    states of the pull requests at the run's commit, `head` the commit the run's branch
    points at now (None if it is gone), `latest` the number of the newest run of the
    same event on that branch. The reason names no job: a pull request
    picks those names."""
    if run["path"].split("@")[0] != f".github/workflows/{WORKFLOW}":
        return False, f"the run is not one of {WORKFLOW}"
    if (run["head_repository"] or {}).get("id") != run["repository"]["id"]:
        return False, "the run is a fork's"
    if run["status"] != "completed" or run["run_attempt"] != attempt:
        return False, "someone has rerun it already"
    if run["conclusion"] != "failure":
        return False, "the run did not end as a failure"
    if attempt >= limit:
        return False, f"attempt {attempt} of at most {limit} (TOUR_ATTEMPTS in .github/macos.env)"
    ended = {job["name"]: job["conclusion"] for job in jobs if job["name"] in REPORTS}
    if any(ended.get(name) not in ways for name, ways in REPORTS.items()):
        return False, "the whole run was cancelled: a job that reports on the tour did not run to its end"
    if pulls and "open" not in pulls:
        return False, "its pull request is closed"
    if head != run["head_sha"] or latest != run["run_number"]:
        return False, "a newer push or run replaced it"
    rest = [job for job in jobs if job["name"] not in REPORTS and job["conclusion"] != "success"]
    waited = sum(map(never_started, rest))
    if waited < len(rest):
        return False, f"{len(rest) - waited} job(s) failed, or stopped after they started"
    if not waited:
        return False, "the queue cancelled no job"
    return True, f"the queue cancelled {waited} job(s) before they had a runner, and no other job failed"


def gh_api(label, path, *options):
    """The answer to one API call. A failed call ends the script with `label` alone: the
    path can hold a branch name, and gh's own message and a traceback both show it."""
    try:
        out = subprocess.run(["gh", "api", f"repos/{os.environ['GITHUB_REPOSITORY']}/{path}", *options],
                             check=True, capture_output=True, timeout=60).stdout
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
        raise SystemExit(f"error: the API call failed or timed out: {label}") from None
    return json.loads(out) if out.strip() else None


def pull_states(api, run):
    """The states of the pull requests from the run's branch at the run's commit. The run's
    own `pull_requests` cannot say: it was empty in all five run attempts read on
    2026-12-25, and the list by commit leaves out one closed without a merge. A public
    repo's list needs no permission."""
    owner = os.environ["GITHUB_REPOSITORY"].split("/")[0]
    query = urlencode({"head": f"{owner}:{run['head_branch']}", "state": "all", "per_page": 100})
    return [pull["state"] for pull in api("list the pull requests", f"pulls?{query}")
            if pull["head"]["sha"] == run["head_sha"]]


def branch_head(api, branch):
    """The branch's commit, or None. matching-refs lists every ref that starts so."""
    refs = api("read the branch", f"git/matching-refs/heads/{quote(branch)}")
    return next((ref["object"]["sha"] for ref in refs if ref["ref"] == f"refs/heads/{branch}"), None)


def main(api=gh_api):
    run_id, attempt = int(os.environ["RUN_ID"]), int(os.environ["RUN_ATTEMPT"])
    limit = int(ci_workflow.env_file(ROOT / ".github" / "macos.env")["TOUR_ATTEMPTS"])
    listed = api("list the jobs", f"actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100")
    if listed["total_count"] != len(listed["jobs"]):
        raise SystemExit(f"error: read {len(listed['jobs'])} of {listed['total_count']} jobs")
    run = api("read the run", f"actions/runs/{run_id}")
    pulls = pull_states(api, run)
    # Newest first, so one page holds the newest.
    query = urlencode({"branch": run["head_branch"], "event": run["event"], "per_page": 100})
    runs = api("list the newer runs", f"actions/workflows/{WORKFLOW}/runs?{query}")["workflow_runs"]
    latest = max((other["run_number"] for other in runs
                  if (other["head_repository"] or {}).get("id") == run["repository"]["id"]), default=None)
    head = branch_head(api, run["head_branch"])
    rerun, reason = decide(attempt, limit, run, listed["jobs"], pulls, head, latest)
    if rerun:
        api("rerun the failed jobs", f"actions/runs/{run_id}/rerun-failed-jobs", "--method", "POST")
    print(f"Run {run_id}, attempt {attempt}: {'rerun' if rerun else 'not rerun'}, because {reason}.")


if __name__ == "__main__":
    main()
