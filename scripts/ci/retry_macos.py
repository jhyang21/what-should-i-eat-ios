#!/usr/bin/env python3
"""Count the Mac jobs of a run that GitHub cancelled in the runner queue, and rerun
them if nothing else went wrong (.github/workflows/macos-retry.yml; docs/app-spec.md, 7.1).

  RUN_ID=1 RUN_ATTEMPT=1 GITHUB_REPOSITORY=o/r GH_TOKEN=... python3 -I -B scripts/ci/retry_macos.py

decide() holds the rule, and every doubt means no rerun. WORKFLOWS names, for each
workflow it covers, the jobs that run on a Mac and the others that need one, each with
the ways it ends when the run was not cancelled. Those fail or are skipped because a Mac
job did not pass, so they do not count as failures.
"""

import json
import os
import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import quote, urlencode

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import ci_workflow  # noqa: E402

WORKFLOWS = {
    "screenshots.yml": {"mac": ("build", "tour"), "reports": {"contact-sheet": {"success", "failure", "skipped"},
                                                              "tour-complete": {"success", "failure", "skipped"}}},
    "ci.yml": {"mac": ("macos",), "reports": {"vouch": {"success", "failure", "skipped"}}},
}
NO_RUNNER = "The job was not acquired by Runner of type hosted"


def never_started(job):
    return (job["conclusion"] == "cancelled" and not job["runner_name"]
            and not any(step["started_at"] for step in job["steps"]))


def workflow_of(run):
    """The run's key in WORKFLOWS. Any other run ends the script."""
    for name in WORKFLOWS:
        if run["path"].split("@")[0] == f".github/workflows/{name}":
            return name
    raise SystemExit(f"error: the run is not one of {', '.join(WORKFLOWS)}")


def mac_jobs(workflow, jobs):
    """A matrix job's name is its key and then its values in brackets."""
    return [job for job in jobs if job["name"].split(" (")[0] in WORKFLOWS[workflow]["mac"]]


def lost_jobs(workflow, jobs, messages):
    """The Mac jobs GitHub found no machine for. `messages(job)` gives a job's annotations:
    a job that a person or a newer push cancelled in the queue differs in nothing else."""
    return [job for job in mac_jobs(workflow, jobs)
            if never_started(job) and any(text.startswith(NO_RUNNER) for text in messages(job))]


def asked(workflow, jobs, lost):
    """How many Mac jobs asked for a machine in this attempt and got one or were lost. A
    rerun lists the jobs that had passed again, with a start before their creation."""
    return len(lost) + sum(bool(job["runner_name"]) and job["started_at"] >= job["created_at"]
                           for job in mac_jobs(workflow, jobs))


def decide(attempt, limit, run, jobs, lost, pulls, head, latest):
    """(rerun, reason). `attempt` is the one the event named, `lost` the jobs from
    lost_jobs(), `pulls` the states of the pull requests at the run's commit, `head` the
    commit the run's branch points at now (None if it is gone), `latest` the number of the
    newest run of the same event on that branch. The reason names no job: a pull request
    picks those names."""
    reports = WORKFLOWS[workflow_of(run)]["reports"]
    if (run["head_repository"] or {}).get("id") != run["repository"]["id"]:
        return False, "the run is a fork's"
    if run["run_attempt"] != attempt:
        return False, "someone has rerun it already"
    if run["status"] != "completed":
        return False, "the API does not say yet that the run has ended"
    if run["conclusion"] != "failure":
        return False, "the run did not end as a failure"
    if attempt >= limit:
        return False, f"attempt {attempt} of at most {limit} (MACOS_ATTEMPTS in .github/macos.env)"
    ended = {job["name"]: job["conclusion"] for job in jobs if job["name"] in reports}
    if any(ended.get(name) not in ways for name, ways in reports.items()):
        return False, "the whole run was cancelled: a job that needs a Mac job did not end as it would have"
    if pulls and "open" not in pulls:
        return False, "its pull request is closed"
    if not pulls and run["event"] == "pull_request":
        return False, "the API lists no pull request at its commit"
    if head != run["head_sha"] or latest != run["run_number"]:
        return False, "a newer push or run replaced it"
    failed = sum(job["name"] not in reports and job["conclusion"] not in ("success", "skipped")
                 for job in jobs) - len(lost)
    if failed:
        return False, f"{failed} job(s) failed, or stopped for another reason"
    if not lost:
        return False, "the queue cancelled no job"
    return True, f"the queue cancelled {len(lost)} job(s) before they had a runner, and no other job failed"


def gh_api(label, path, *options):
    """The answer to one API call. A failed call ends the script with `label` and the HTTP
    status alone: the path can hold a branch name, and gh's own message and a traceback
    both show it."""
    try:
        out = subprocess.run(["gh", "api", f"repos/{os.environ['GITHUB_REPOSITORY']}/{path}", *options],
                             check=True, capture_output=True, timeout=60).stdout
    except subprocess.TimeoutExpired:
        raise SystemExit(f"error: the API call timed out: {label}") from None
    except subprocess.CalledProcessError as error:
        status = re.search(rb"\bHTTP (\d{3})\b", error.stderr)
        said = f"HTTP {status[1].decode()}" if status else "no HTTP status"
        raise SystemExit(f"error: the API call failed ({said}): {label}") from None
    return json.loads(out) if out.strip() else None


def pull_states(api, run):
    """The states of the pull requests from the run's branch at the run's commit. The run's
    own `pull_requests` cannot say: it was empty in all five run attempts read on
    2026-12-25, and the list by commit leaves out one closed without a merge."""
    owner = os.environ["GITHUB_REPOSITORY"].split("/")[0]
    query = urlencode({"head": f"{owner}:{run['head_branch']}", "state": "all", "per_page": 100})
    return [pull["state"] for pull in api("list the pull requests", f"pulls?{query}")
            if pull["head"]["sha"] == run["head_sha"]]


def branch_head(api, branch):
    """The branch's commit, or None. matching-refs lists every ref that starts so."""
    refs = api("read the branch", f"git/matching-refs/heads/{quote(branch)}")
    return next((ref["object"]["sha"] for ref in refs if ref["ref"] == f"refs/heads/{branch}"), None)


def standing(api, run, workflow):
    """decide()'s `pulls`, `head` and `latest`. The two that show a newer push come last."""
    pulls = pull_states(api, run)
    query = urlencode({"branch": run["head_branch"], "event": run["event"], "per_page": 100})
    newest_runs = api("list the newer runs", f"actions/workflows/{workflow}/runs?{query}")["workflow_runs"]
    latest = max((other["run_number"] for other in newest_runs
                  if (other["head_repository"] or {}).get("id") == run["repository"]["id"]), default=None)
    return {"pulls": pulls, "head": branch_head(api, run["head_branch"]), "latest": latest}


def main(api=gh_api):
    """Print the count before the calls that only a rerun needs: a failure of one must not
    lose it, and a run that passed makes none of them."""
    run_id, attempt = int(os.environ["RUN_ID"]), int(os.environ["RUN_ATTEMPT"])
    limit = int(ci_workflow.env_file(ROOT / ".github" / "macos.env")["MACOS_ATTEMPTS"])
    listed = api("list the jobs", f"actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100")
    if listed["total_count"] != len(listed["jobs"]):
        raise SystemExit(f"error: read {len(listed['jobs'])} of {listed['total_count']} jobs")
    run = api("read the run", f"actions/runs/{run_id}")
    workflow = workflow_of(run)
    lost = lost_jobs(workflow, listed["jobs"], lambda job: [note["message"] for note in api(
        "read a job's annotations", f"check-runs/{job['id']}/annotations?per_page=100")])
    print(f"Mac jobs lost to the queue: {len(lost)} of {asked(workflow, listed['jobs'], lost)} "
          f"({workflow}, run {run_id}, attempt {attempt}).\n")
    place = {"pulls": [], "head": None, "latest": None}
    if run["conclusion"] == "failure":
        place = standing(api, run, workflow)
    rerun, reason = decide(attempt, limit, run, listed["jobs"], lost, **place)
    print(f"{'Asking for a rerun' if rerun else 'Not rerun'}, because {reason}.")
    if rerun:
        api("rerun the failed jobs", f"actions/runs/{run_id}/rerun-failed-jobs", "--method", "POST")
        print(f"\nGitHub accepted the rerun: attempt {attempt + 1} follows.")


if __name__ == "__main__":
    main()
