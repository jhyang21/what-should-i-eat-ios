"""The full-tour gate (docs/app-spec.md, 7.1, decision D2).

    python3 scripts/screenshots/check_full_tour.py SHOTS --event EVENT --tour-result RESULT \
        [--vouched RUN --pull-request NUMBER]

SHOTS holds the tour's output, one folder per configuration, as the
`tour-complete` job in screenshots.yml downloads it. EVENT is the
workflow's event and RESULT the tour jobs' result. The job runs even when
the tour failed or was skipped, so it never reads as skipped on a ready
pull request. On a `pull_request` event it exits 1 unless:

- the tour jobs succeeded, or were skipped for an earlier run (below): a
  tour that failed, was cancelled or was skipped for no such run is not a
  full tour;
- every configuration of UITests/TourMatrix.json has a folder, and every
  state in TourRegistry.swift has at least one screen and an audit log in
  each, so a scoped or broken run cannot pass;
- UITests/TourWeights.json stamps no weight "estimate", so no merge splits the tour
  by a guess (the measured seconds are in the run's
  TourWeights.proposed.json);
- UITests/TourPending.json lists no state, so a tour that skips a planned
  state is not called full.

The tour is also skipped when an earlier run's full tour passed on the same
inputs (scripts/ci/tour_record.py). RUN is then that run, as the JSON the
`scope` job hands on, and empty otherwise; NUMBER is this pull request. A
skipped tour passes with such a run and only with one: there is no output to
check, and the summary names the run and says whether the screenshot
inspection carries over. The oldest `build` or `tour` job of that run must
have ended in the last MAX_AGE (engine_only.py): a rerun of `tour-complete`
alone reads what `scope` found in an earlier attempt.

Any other event (a manual run) is not gated: it prints the same problems
as notices and exits 0.

CLAUDE.md, Definition of done, item 4: a pull request merges only after
this passed on its final head commit.
"""

import argparse
import json
import sys
from datetime import datetime, timezone
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(SCRIPTS / "screenshots"), str(SCRIPTS), str(SCRIPTS / "ci")]

import strict_json  # noqa: E402
from engine_only import MAX_AGE, parse_time  # noqa: E402
from tour_plan import MAY_STAMP, TOUR_WEIGHTS, estimated_states, tour_configs, tour_pending, tour_state_names  # noqa: E402

SHOT_SUFFIX = "-01.png"
AUDIT_SUFFIX = ".audit.txt"


def coverage_problems(shots, configs, names):
    """A problem per configuration that sent no folder, and per state a
    configuration has no first screen or no audit log for."""
    problems = []
    for config in configs:
        folder = shots / config
        if not folder.is_dir():
            problems.append(f"{config}: no tour output")
            continue
        files = {path.name for path in folder.iterdir()}
        missing = sorted(name for name in names
                         if f"{name}{SHOT_SUFFIX}" not in files or f"{name}{AUDIT_SUFFIX}" not in files)
        if missing:
            problems.append(f"{config}: no screens or no audit log for {len(missing)} state(s): {', '.join(missing)}")
    return problems


# The event the gate holds; every other event only reports.
GATED_EVENT = "pull_request"


def tour_result_problems(result):
    """A problem unless the tour jobs succeeded."""
    if result == "success":
        return []
    return [f"the tour jobs ended '{result}'; a skipped, failed or cancelled tour is not a full tour"]


def age_problems(run, now):
    """A problem when the earlier run's tour is too old to stand for this
    one."""
    if now - parse_time(run["ended"]) <= MAX_AGE:
        return []
    return [f"the oldest job of the full tour in run {run['run']} ended {run['ended']}, over {MAX_AGE.days} days ago, "
            "so that tour no longer stands for this one; rerun all jobs"]


def carried_over(run, number):
    """The summary of a pass by an earlier run's full tour, on pull request
    `number`."""
    inspection = (
        "The screenshot inspection (CLAUDE.md, Definition of done, item 5) carries over too: that run was on this "
        "same pull request." if run["pull_request"] == number else
        "The screenshot inspection (CLAUDE.md, Definition of done, item 5) does NOT carry over: that run was on "
        "another pull request. Open that run's contact sheets and inspect them.")
    return (f"No tour in this run: the full tour of [run {run['run']}]({run['url']}) passed on the same inputs. Its "
            f"head commit is {run['head']}, on pull request #{run['pull_request']}. The pass carries over.\n\n"
            f"{inspection}")


def ledger_problems(weights, pending):
    """A problem when a weight is stamped "estimate" or a state is pending."""
    problems = []
    stamped = estimated_states(weights)
    if stamped:
        listed = ", ".join(f"{config} ({len(names)})" for config, names in sorted(stamped.items()))
        problems.append(f"TourWeights.json still has estimated weights ({listed}); copy them "
                        "from this run's TourWeights.proposed.json (contact-sheets artifact) for each configuration "
                        f"that {MAY_STAMP}")
    if pending:
        problems.append(f"TourPending.json lists {len(pending)} state(s) not yet on the tour: "
                        f"{', '.join(entry['name'] + ' (' + entry['gap'] + ')' for entry in pending)}")
    return problems


def main(argv=None):
    parser = argparse.ArgumentParser(description="The full-tour gate (docs/app-spec.md, 7.1).")
    parser.add_argument("shots", type=Path)
    parser.add_argument("--event", required=True, help="the workflow's event; only pull_request is gated")
    parser.add_argument("--tour-result", required=True, help="the tour jobs' result")
    parser.add_argument("--vouched", default="", help="the run whose full tour stands for this one, as JSON")
    parser.add_argument("--pull-request", default="", help="this pull request's number")
    args = parser.parse_args(argv)
    names = tour_state_names()
    weights = strict_json.read(TOUR_WEIGHTS)
    configs = list(tour_configs())
    gated = args.event == GATED_EVENT
    vouched = json.loads(args.vouched) if args.vouched and args.tour_result == "skipped" else None
    problems = ledger_problems(weights, tour_pending())
    if vouched:
        problems = [*age_problems(vouched, datetime.now(timezone.utc)), *problems]
    else:
        problems = [*tour_result_problems(args.tour_result), *coverage_problems(args.shots, configs, names), *problems]
    for problem in problems:
        print(f"::{'error' if gated else 'notice'}::{problem}", file=sys.stderr)
    if not gated:
        print(f"Not gated: a {args.event} run reports only; {len(problems)} problem(s) a ready pull request "
              "would fail on")
        return 0
    if problems:
        return 1
    if vouched:
        print(carried_over(vouched, int(args.pull_request)))
        return 0
    print(f"Full tour: {len(names)} states in each of {len(configs)} configurations; "
          "no estimated weights; no pending states")
    return 0


if __name__ == "__main__":
    sys.exit(main())
