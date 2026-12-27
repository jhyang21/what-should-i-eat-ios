#!/usr/bin/env python3
"""Decide whether a screenshots.yml run may skip its tour, because a full tour
already passed on the same inputs (docs/app-spec.md, 7.1).

  python3 -I -B "$RUNNER_TEMP/tour_record.py" decide   # the `scope` job
  python3 -I -B scripts/ci/tour_record.py vouch        # the `vouch` job

The records work as they do for the `macos` job, and the rules are the same
code: scripts/ci/engine_only.py, whose docstring gives the reasons. This
script adds what differs for the tour:

- The key covers every Apple build input and the paths on
  .github/tour-inputs.txt, under a version of its own.
- A record counts only if its run was a screenshots.yml run on a
  pull_request event whose `tour-complete` job passed, and which toured the
  full matrix: one `build` job, and as many `tour` jobs as
  UITests/TourMatrix.json has rows. Every one succeeded, none longer ago
  than MAX_AGE (a rerun of `tour-complete` alone gives that job a new time,
  not the tour or the app it toured). GitHub's list of the run's jobs shows
  that, not the record. A draft's part tour and a run that itself skipped
  its tour have fewer `tour` jobs.
- That run's `contact-sheet` job passed too: it fails on audit findings that
  `tour-complete` does not read, and a skipped one would hide them.
- The record names its pull request, and GitHub must say that the pull
  request's branch is the run's. The full-tour gate uses it to say whether
  the screenshot inspection carries over.

`decide` looks for a record only on a pull request into the repository's
default branch. It runs from the base commit's copies of this script and
engine_only.py, side by side, so a pull request that edits these rules does
not judge itself by accident; on any other base, whoever writes that branch
writes the rules too. This is no wall: someone who can push to this
repository can edit the workflow. It reads GITHUB_EVENT_NAME,
GITHUB_EVENT_PATH (the base and the default branch, in GitHub's event),
GITHUB_REPOSITORY and GH_TOKEN, needs full history, and writes `vouched=` to $GITHUB_OUTPUT: empty, or one line of
JSON with the vouching run's `run`, `url`, `head`, `pull_request` and
`ended`, the end of the oldest job its pass rests on: check_full_tour.py
holds that to MAX_AGE again, since a rerun reuses this output. Empty
means the tour runs; so does any error, and no output at all. It always
exits 0.

`vouch` also reads PR_NUMBER. screenshots.yml says when it may run; a run
that passed by a record must not write one, or a pass could renew itself past
MAX_AGE.
"""

import json
import os
import sys
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import engine_only as eo  # noqa: E402

TOUR_INPUT_FILE = ".github/tour-inputs.txt"
MATRIX_FILE = "UITests/TourMatrix.json"
WORKFLOW = ".github/workflows/screenshots.yml"
# Not `tour-`: the jobs that read the tour's output download `tour-*`.
RECORD_PREFIX = "full-tour-pass-"
# GitHub names a matrix job `<job> (<the row's values>)`.
LEG = "tour ("


def tour_gate(tour_inputs: str) -> eo.Gate:
    """The tour's gate, given the text of TOUR_INPUT_FILE."""
    return eo.Gate(WORKFLOW, "tour-complete", ("pull_request",), RECORD_PREFIX, "tour-inputs-v1",
                   tuple(eo.parse_list(tour_inputs)))


def full_tour_of_its_pull_request(rows: int, repo: str, api, now: datetime):
    """find_voucher's `accepts` for the tour, for a matrix of `rows` rows."""
    def accepts(run: dict, jobs: list[dict], record: dict) -> str | None:
        builds = [job for job in jobs if job["name"] == "build"]
        legs = [job for job in jobs if job["name"].startswith(LEG)]
        toured = [*builds, *legs]
        gate = [job for job in jobs if job["name"] == "tour-complete"]
        sheets = [job["conclusion"] for job in jobs if job["name"] == "contact-sheet"]
        number = record.get("pull_request")
        if (len(builds) != 1 or len(legs) != rows or any(job["conclusion"] != "success" for job in toured)
                or sheets != ["success"] or type(number) is not int):
            return None
        oldest = min((job["completed_at"] for job in [*toured, *gate]), key=eo.parse_time)
        if now - eo.parse_time(oldest) > eo.MAX_AGE:
            return None
        head = api(f"pulls/{number}")["head"]
        own = head["ref"] == run["head_branch"] and (head.get("repo") or {}).get("full_name") == repo
        return oldest if own else None
    return accepts


def passed_tour(repo: str, api, read_record, now: datetime) -> tuple[str, eo.Voucher | None]:
    """(this tree's key, the run whose full tour passed on it or None)."""
    patterns = eo.parse_list(eo.git("show", f"{eo.judge()}:{eo.NOT_INPUT_FILE}"))
    gate = tour_gate(eo.git("show", f"{eo.judge()}:{TOUR_INPUT_FILE}"))
    key = eo.input_key(eo.tree_entries("HEAD"), patterns, gate)
    # The matrix is in the key, so the vouching run had the same rows.
    rows = len(json.loads(eo.git("show", f"HEAD:{MATRIX_FILE}"))["include"])
    return key, eo.find_voucher(key, patterns, repo, api, read_record, eo.tested_tree,
                                eo.tree_entries, now, gate,
                                full_tour_of_its_pull_request(rows, repo, api, now))


def decide(event: str, read_payload, find) -> tuple[eo.Voucher | None, str]:
    """(voucher, Markdown note). `read_payload` gives GitHub's event. Never
    raises."""
    try:
        if event != "pull_request":
            return None, f"The tour runs: `{event or 'this event'}` never uses a record."
        payload = read_payload()
        base, default = payload["pull_request"]["base"]["ref"], payload["repository"]["default_branch"]
        if base != default:
            return None, (f"The tour runs: this pull request's base is `{base}`, and only one into "
                          f"`{default}` uses a record.")
        key, voucher = find()
    except Exception as error:  # noqa: BLE001 — any doubt means a tour
        return None, f"The tour runs: could not look for a record ({type(error).__name__}: {error})."
    if voucher is None:
        return None, (f"The tour runs: no full tour in the last {eo.MAX_AGE.days} days passed on "
                      f"these inputs (key `{key[:12]}`).")
    return voucher, (f"**Tour skipped: the full tour of {voucher.url} (pull request "
                     f"#{voucher.pull_request}) passed on the same inputs** (key `{key[:12]}`, "
                     f"its oldest job ended {voucher.ended}).")


def run_decide() -> int:
    voucher, note = decide(
        os.environ.get("GITHUB_EVENT_NAME", ""),
        lambda: json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text(encoding="utf-8")),
        lambda: passed_tour(os.environ["GITHUB_REPOSITORY"], eo.gh_api, eo.read_record,
                            datetime.now(timezone.utc)))
    vouched = "" if voucher is None else json.dumps(
        {"run": voucher.run, "url": voucher.url, "head": voucher.head,
         "pull_request": voucher.pull_request, "ended": voucher.ended}, separators=(",", ":"))
    eo.write("GITHUB_OUTPUT", f"vouched={vouched}\n")
    eo.write("GITHUB_STEP_SUMMARY", f"## Earlier tour\n\n{note}\n\n")
    return 0


def run_vouch() -> int:
    gate = tour_gate((eo.REPO / TOUR_INPUT_FILE).read_text(encoding="utf-8"))
    return eo.run_vouch(gate, pull_request=int(os.environ["PR_NUMBER"]))


def main() -> int:
    if sys.argv[1:] == ["decide"]:
        return run_decide()
    if sys.argv[1:] == ["vouch"]:
        return run_vouch()
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main())
