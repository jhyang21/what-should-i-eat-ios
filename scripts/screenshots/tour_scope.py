"""Which tour states and jobs a screenshots.yml run takes (docs/app-spec.md,
7.1, decision D2).

    python3 scripts/screenshots/tour_scope.py >> "$GITHUB_OUTPUT"

Reads from the environment EVENT (github.event_name), BRANCH (the pull
request's head branch), DRAFT ("true" on a draft pull request) and ONLY
(a manual run's comma-separated states), and prints three outputs:

    only=<states for WSIE_TOUR_ONLY, comma-separated; empty for all>
    matrix=<the tour job's matrix, as JSON>
    scope=<one line for the run page>

- A draft pull request tours the areas it changes: the area its branch is
  named for (TOUR_AREAS in tour_plan.py: `decide`, or `decide/<anything>`)
  and each area with a changed file in its WSIEFeatures folder or its
  UITests/Areas file, plus gallery-index. A changed file on the workflow's
  own trigger paths and in no area is shared; it picks nothing, and the
  scope line says the gallery it can change was not toured. It takes the
  full tour instead when the changed files cannot be read, when no area is
  picked, when a picked area has no state in the registry, or when the
  picked states would break the time rule (TOUR_STEP_BUDGET) in one job.
  Its scope line says what it left out.
- A manual run with states tours those; a name the registry lacks fails
  here, not an hour later on a macOS runner.
- A part tour of either kind runs one job per configuration, unsharded.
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
import subprocess
import sys
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(SCRIPTS / "screenshots"), str(SCRIPTS), str(SCRIPTS / "ci")]

import ci_workflow  # noqa: E402
import strict_json  # noqa: E402
from engine_only import changed_files  # noqa: E402
from tour_plan import (  # noqa: E402
    AREA_FOLDERS, ROOT, TOUR_AREAS, TOUR_OVERHEAD, TOUR_STEP_BUDGET, TOUR_WEIGHTS, minutes, tour_matrix,
    tour_state_order,
)

WORKFLOW = ROOT / ".github" / "workflows" / "screenshots.yml"
FEATURES = "Packages/WSIEKit/Sources/WSIEFeatures"
FULL = "Full tour: every state in every configuration"
NO_PROOF = ("This is a draft's run, so it does not count for the Definition of done; only the full tour of the "
            "ready pull request does")


def trigger_paths(text=None):
    """The `pull_request.paths` of screenshots.yml. Each is `<folder>/**` or
    one file, the two shapes on_trigger reads; ValueError on any other."""
    text = WORKFLOW.read_text(encoding="utf-8") if text is None else text
    patterns = ci_workflow.load(text, WORKFLOW.name)["on"]["pull_request"]["paths"]
    odd = [p for p in patterns if p.startswith("!") or set("*?[") & set(p.removesuffix("/**"))]
    if odd:
        raise ValueError(f"{WORKFLOW.name}: tour_scope.py cannot read the trigger path(s) {', '.join(odd)}; "
                         "write `<folder>/**` or one file")
    return patterns


def on_trigger(path, patterns):
    return any(path.startswith(p[:-2]) if p.endswith("/**") else path == p for p in patterns)


def file_area(path):
    """The area a file belongs to, or None."""
    for folder, area in AREA_FOLDERS.items():
        if path.startswith(f"{FEATURES}/{folder}/") or path == f"UITests/Areas/{folder}Tour.swift":
            return area
    return None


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


def draft_pick(branch, files, patterns):
    """(areas, shared files): what a draft pull request changes. A file on
    the trigger paths that no area holds is shared, never nothing."""
    touched = {area_of(branch), *map(file_area, files)}
    shared = [path for path in files if on_trigger(path, patterns) and not file_area(path)]
    return [area for area in TOUR_AREAS if area in touched], shared


def over_budget(states, configs, weights):
    """Why one job per configuration cannot tour `states` inside the time
    rule, or None."""
    predicted = {}
    for config in configs:
        seconds = weights["configs"].get(config, {}).get("seconds", {})
        unweighed = [state for state in states if state not in seconds]
        if unweighed:
            return f"{', '.join(unweighed)} has no weight in {config}"
        predicted[config] = sum(seconds[state] for state in states) + TOUR_OVERHEAD
    worst = max(predicted, key=predicted.get)
    if predicted[worst] <= TOUR_STEP_BUDGET:
        return None
    return (f"one {worst} job would take {minutes(predicted[worst])} minutes, over the "
            f"{TOUR_STEP_BUDGET // 60}-minute rule")


def draft_scope(branch, files, patterns, rows, order, weights):
    """`scope` for a draft pull request. `files` is None when the changed
    files could not be read."""
    def full(why):
        return [], rows, f"{FULL}, because {why}. {NO_PROOF}"

    if files is None:
        return full("the changed files could not be read")
    areas, shared = draft_pick(branch, files, patterns)
    if not areas:
        return full("the draft names no area and changes no area's files")
    empty = [area for area in areas if not any(name.startswith(TOUR_AREAS[area]) for name in order)]
    if empty:
        return full(f"TourRegistry.swift has no state for an area the draft picks: {', '.join(empty)}")
    prefixes = tuple(prefix for area in areas for prefix in TOUR_AREAS[area])
    states = [name for name in order if name.startswith(prefixes) or name == "gallery-index"]
    toured = [f"{area} states" for area in areas] + ["gallery-index"]
    jobs = one_job_each(rows)
    long = over_budget(states, [job["config"] for job in jobs], weights)
    if long:
        return full(f"the draft's changes pick {', '.join(toured)} and {long}")
    left = [f"{area} states" for area in TOUR_AREAS if area not in areas] + [
        "the gallery (a shared file changed)" if shared else "the gallery past gallery-index"]
    return states, jobs, (f"Part tour of a draft, one job per configuration. Toured: {', '.join(toured)} "
                          f"({len(states)} in all). NOT toured: {', '.join(left)}. {NO_PROOF}")


def scope(event, branch, draft, only, rows, order, files=None, patterns=(), weights=None):
    """(states, rows, line): the states to visit (empty for all), the
    matrix rows to run and a line for the run page. Raises ValueError for
    a manual run that names a state the registry lacks. Only a draft pull
    request reads `files`, `patterns` and `weights`."""
    asked = [name.strip() for name in only.split(",") if name.strip()]
    if event == "workflow_dispatch" and asked:
        unknown = sorted(set(asked) - set(order))
        if unknown:
            raise ValueError(f"TourRegistry.swift has no state {', '.join(unknown)}")
        return asked, one_job_each(rows), f"Part tour: {len(asked)} state(s) asked for, one job per configuration"
    if event == "pull_request" and draft:
        return draft_scope(branch, files, patterns, rows, order, weights)
    return [], rows, FULL


def draft_inputs():
    """What `scope` needs of a draft: its changed files (None when git
    cannot give them), the trigger paths and the weights."""
    try:
        files = changed_files()
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"::warning::tour_scope.py: cannot read the changed files: {error}", file=sys.stderr)
        files = None
    return files, trigger_paths(), strict_json.read(TOUR_WEIGHTS)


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
    event = env.get("EVENT", "")
    draft = event == "pull_request" and env.get("DRAFT") == "true"
    try:
        states, rows, line = scope(event, env.get("BRANCH", ""), draft, env.get("ONLY", ""), file_rows,
                                   tour_state_order(), *(draft_inputs() if draft else ()))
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
