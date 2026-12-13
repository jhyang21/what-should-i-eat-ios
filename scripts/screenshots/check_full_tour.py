"""The full-tour gate (docs/app-spec.md, 7.1, decision D2).

    python3 scripts/screenshots/check_full_tour.py SHOTS

SHOTS holds the tour's output, one folder per configuration, as the
`tour-complete` job in screenshots.yml downloads it. Exits 1 unless:

- every configuration of UITests/TourMatrix.json has a folder, and every
  state in TourRegistry.swift has at least one screen and an audit log in
  each, so a scoped or broken run cannot pass;
- UITests/TourWeights.json lists no estimates, so no merge splits the tour
  by a guess (the measured seconds are in the run's
  TourWeights.proposed.json);
- UITests/TourPending.json lists no state, so a tour that skips a planned
  state is not called full.

CLAUDE.md, Definition of done, item 4: a pull request merges only after
this passed on its final head commit.
"""

import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from lint_design import TOUR_WEIGHTS, tour_configs, tour_pending, tour_state_names  # noqa: E402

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


def ledger_problems(weights, pending):
    """A problem when the weights list estimates or a state is pending."""
    problems = []
    if weights.get("estimates"):
        states = weights["estimates"].get("states", {})
        listed = ", ".join(f"{config} ({len(names)})" for config, names in sorted(states.items()))
        problems.append(f"TourWeights.json still lists estimates ({listed}); copy this run's "
                        "TourWeights.proposed.json from the contact-sheets artifact over it")
    if pending:
        problems.append(f"TourPending.json lists {len(pending)} state(s) not yet on the tour: "
                        f"{', '.join(entry['name'] + ' (' + entry['gap'] + ')' for entry in pending)}")
    return problems


def main():
    if len(sys.argv) != 2:
        print("usage: check_full_tour.py SHOTS", file=sys.stderr)
        return 2
    shots = Path(sys.argv[1])
    names = tour_state_names()
    weights = json.loads(TOUR_WEIGHTS.read_text(encoding="utf-8"))
    configs = list(tour_configs())
    problems = [*coverage_problems(shots, configs, names), *ledger_problems(weights, tour_pending())]
    for problem in problems:
        print(f"::error::{problem}", file=sys.stderr)
    if problems:
        return 1
    print(f"Full tour: {len(names)} states in each of {len(configs)} configurations; "
          "no estimated weights; no pending states")
    return 0


if __name__ == "__main__":
    sys.exit(main())
