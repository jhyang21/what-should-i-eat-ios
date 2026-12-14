"""The full-tour gate (docs/app-spec.md, 7.1, decision D2).

    python3 scripts/screenshots/check_full_tour.py SHOTS --event EVENT --tour-result RESULT

SHOTS holds the tour's output, one folder per configuration, as the
`tour-complete` job in screenshots.yml downloads it. EVENT is the
workflow's event and RESULT the tour jobs' result. The job runs even when
the tour failed or was skipped, so it never reads as skipped on a ready
pull request. On a `pull_request` event it exits 1 unless:

- the tour jobs succeeded: a skipped, failed or cancelled tour is not a
  full tour;
- every configuration of UITests/TourMatrix.json has a folder, and every
  state in TourRegistry.swift has at least one screen and an audit log in
  each, so a scoped or broken run cannot pass;
- UITests/TourWeights.json lists no estimates, so no merge splits the tour
  by a guess (the measured seconds are in the run's
  TourWeights.proposed.json);
- UITests/TourPending.json lists no state, so a tour that skips a planned
  state is not called full.

Any other event (a manual run) is not gated: it prints the same problems
as notices and exits 0.

CLAUDE.md, Definition of done, item 4: a pull request merges only after
this passed on its final head commit.
"""

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from lint_design import TOUR_WEIGHTS, estimated_states, tour_configs, tour_pending, tour_state_names  # noqa: E402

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


def ledger_problems(weights, pending):
    """A problem when a weight is stamped "estimate" or a state is pending."""
    problems = []
    stamped = estimated_states(weights)
    if stamped:
        listed = ", ".join(f"{config} ({len(names)})" for config, names in sorted(stamped.items()))
        problems.append(f"TourWeights.json still has estimated weights ({listed}); copy this run's "
                        "TourWeights.proposed.json from the contact-sheets artifact over it")
    if pending:
        problems.append(f"TourPending.json lists {len(pending)} state(s) not yet on the tour: "
                        f"{', '.join(entry['name'] + ' (' + entry['gap'] + ')' for entry in pending)}")
    return problems


def main(argv=None):
    parser = argparse.ArgumentParser(description="The full-tour gate (docs/app-spec.md, 7.1).")
    parser.add_argument("shots", type=Path)
    parser.add_argument("--event", required=True, help="the workflow's event; only pull_request is gated")
    parser.add_argument("--tour-result", required=True, help="the tour jobs' result")
    args = parser.parse_args(sys.argv[1:] if argv is None else argv)
    names = tour_state_names()
    weights = json.loads(TOUR_WEIGHTS.read_text(encoding="utf-8"))
    configs = list(tour_configs())
    problems = [*tour_result_problems(args.tour_result), *coverage_problems(args.shots, configs, names),
                *ledger_problems(weights, tour_pending())]
    gated = args.event == GATED_EVENT
    for problem in problems:
        print(f"::{'error' if gated else 'notice'}::{problem}", file=sys.stderr)
    if not gated:
        print(f"Not gated: a {args.event} run reports only; {len(problems)} problem(s) a ready pull request "
              "would fail on")
        return 0
    if problems:
        return 1
    print(f"Full tour: {len(names)} states in each of {len(configs)} configurations; "
          "no estimated weights; no pending states")
    return 0


if __name__ == "__main__":
    sys.exit(main())
