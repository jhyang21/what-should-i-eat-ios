"""Which tour states and jobs a screenshots.yml run takes (docs/app-spec.md,
7.1, decision D2).

    python3 scripts/screenshots/tour_scope.py >> "$GITHUB_OUTPUT"

Reads from the environment EVENT (github.event_name), BRANCH (the pull
request's head branch), DRAFT ("true" on a draft pull request) and ONLY
(a manual run's comma-separated states), and prints three outputs:

    only=<states for WSIE_TOUR_ONLY, comma-separated; empty for all>
    matrix=<the tour job's matrix, as JSON>
    scope=<one line for the run page>

- A draft pull request from a branch named for an area (TOUR_AREAS in
  scripts/lint_design.py: `decide`, or `decide/<anything>`) tours that
  area's registered states and gallery-index.
- A manual run with states tours those; a name the registry lacks fails
  here, not an hour later on a macOS runner.
- Both run one job per configuration, unsharded: a part tour is short.
- Everything else, a ready pull request included, tours every state on
  every row of UITests/TourMatrix.json.

Exits 1, printing nothing to the outputs, when the rows it picked could
not be the tour's matrix (matrix_problems): none, a configuration the file
lacks, a full tour short of the file's rows, or a part tour that is not one
unsharded row per configuration. The scope job then fails, so the run is
never green without a tour.

The `tour-complete` job passes only a tour that covered every state in
every configuration, so a scoped run never stands in for a full one.
"""

import json
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from lint_design import TOUR_AREAS, tour_matrix, tour_state_order  # noqa: E402


def area_of(branch):
    """The area a branch is named for, or None."""
    for area in TOUR_AREAS:
        if branch == area or branch.startswith(f"{area}/"):
            return area
    return None


def one_job_each(rows):
    """The first row of each configuration, without its shard."""
    jobs = {}
    for row in rows:
        jobs.setdefault(row["config"], {field: value for field, value in row.items() if field != "shard"})
    return list(jobs.values())


def scope(event, branch, draft, only, rows, order):
    """(states, rows, line): the states to visit (empty for all), the
    matrix rows to run and a line for the run page. Raises ValueError for
    a manual run that names a state the registry lacks."""
    asked = [name.strip() for name in only.split(",") if name.strip()]
    if event == "workflow_dispatch" and asked:
        unknown = sorted(set(asked) - set(order))
        if unknown:
            raise ValueError(f"TourRegistry.swift has no state {', '.join(unknown)}")
        return asked, one_job_each(rows), f"Part tour: {len(asked)} state(s) asked for, one job per configuration"
    area = area_of(branch) if event == "pull_request" and draft else None
    if area:
        states = [name for name in order if name == "gallery-index" or name.startswith(TOUR_AREAS[area])]
        return states, one_job_each(rows), (
            f"Part tour: draft pull request from `{branch}`, the {area} states and gallery-index "
            f"({len(states)}), one job per configuration; marking it ready runs the full tour")
    return [], rows, "Full tour: every state in every configuration"


def matrix_problems(states, rows, file_rows):
    """Why the picked rows cannot be the tour job's matrix: the job reads it
    with fromJSON, so a bad one would give a green run with no tour, or a
    full tour that skips jobs. A full tour runs every row of the file; a
    part tour runs one row per configuration of the file, none other."""
    configs = list(dict.fromkeys(row["config"] for row in file_rows))
    if not rows:
        return ["the matrix has no rows, so no tour would run"]
    unknown = sorted({row.get("config") for row in rows} - set(configs), key=str)
    if unknown:
        return [f"the matrix names configuration(s) TourMatrix.json lacks: {', '.join(map(str, unknown))}"]
    if not states and rows != file_rows:
        return [f"a full tour must run all {len(file_rows)} rows of TourMatrix.json, not {len(rows)}"]
    if states and ([row["config"] for row in rows] != configs or any("shard" in row for row in rows)):
        return [f"a part tour must run one unsharded row for each of {', '.join(configs)}"]
    return []


def main():
    env = os.environ
    file_rows = tour_matrix()
    try:
        states, rows, line = scope(env.get("EVENT", ""), env.get("BRANCH", ""), env.get("DRAFT") == "true",
                                   env.get("ONLY", ""), file_rows, tour_state_order())
    except ValueError as error:
        print(f"::error::{error}", file=sys.stderr)
        return 1
    problems = matrix_problems(states, rows, file_rows)
    if problems:
        for problem in problems:
            print(f"::error::tour_scope.py: {problem}", file=sys.stderr)
        return 1
    print(f"only={','.join(states)}")
    print(f"matrix={json.dumps({'include': rows}, separators=(',', ':'))}")
    print(f"scope={line}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
