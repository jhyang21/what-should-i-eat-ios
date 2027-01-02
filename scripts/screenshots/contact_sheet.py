"""Contact sheets and a summary for the screenshot tour.

    python3 scripts/screenshots/contact_sheet.py SHOTS OUT [PLAN]

PLAN is the tour job's matrix as JSON (`{"include": rows}`), the rows the
workflow's scope job chose (tour_scope.py): a part tour runs each
configuration as one job, so it is judged against those rows, not
UITests/TourMatrix.json. Without PLAN the sheet reads TourMatrix.json.

SHOTS holds one folder per configuration (large-light, large-dark,
small-default, small-ax3), each with the tour's `<state>-NN.png` (and
`<state>-NN-moved.png` where it moved a page for a second audit call),
`<state>.tree.txt`, `<state>.audit.txt`, `<state>.reported.txt`,
`<state>.calls.tsv` and `baseline.json`. OUT gets one `contact-<state>.png`
per state (rows are screens, columns are configurations, so the same screen
sits side by side); `summary.md`, a table of screens and audit results and
a table of audit calls per type (slowest call, calls that did not run
or were retried) and the audit calls the tour retried,
which the workflow adds to the run page; and `AuditBaseline.json`, the
run's ratcheted findings merged across configurations in the shape of
UITests/AuditBaseline.json, with the reasons that file gives, to diff
against it.

A configuration that ran as shards (TourAudit/TourShard.swift) arrives as
one folder whose whole-configuration files carry the shard,
`baseline.1-of-2.json` and so on; the shards' artifacts merge into it.

Each job's `components.txt` gives, per UITests/AuditComponents.json
rule that applies to its configuration, the findings the rule accepted;
the summary sums them and warns on a rule that accepted none.

Each job's `timing.json` (watch_tour.py) gives its tour's seconds, in all
and per state. The summary lists them and warns (DesignDoc.md, section 10,
Workflow) when a job passes the 30-minute rule, spends more than the
overhead allowance outside its states, or measures a state far from its
weight in UITests/TourWeights.json. OUT also gets
`TourWeights.proposed.json`, that file with this run's seconds;
DesignDoc.md says which configurations to copy from it (*When a run may
stamp*). A job whose simulator had to be booted again before its tour
leaves `rebooted.txt` (or `rebooted.<k>-of-<n>.txt`; stall_capture.py
--note); the summary lists those jobs and warns, and their seconds stay out
of the proposed weights and the run does not count toward removing a
timeout or a known non-run: the quiet step does not run again after a
second boot, so that job did not run under the same conditions as the
others.

Needs Pillow. Exits 1 when what the jobs uploaded falls short: a
configuration or shard of the tour's rows (PLAN) sent no folder or no
baseline, a configuration is missing a state another one has, or an audit
log is missing; when an audit log reports issues (findings the ledger
fails, calls that did not run and no timeout allows, a tree that could
not be read, the first screen's check that only the status bar sits
above the clear top, and what `AuditLedger.finish` fails at the end of a
state); when a configuration retried more audit calls after the audit's
time limit than AUDIT_RETRY_CEILING (the `retried` lines of the audit
logs, which are not issues); when a screen of a state an AuditPolicy
timeout names ran that timeout's audit type in no configuration (the
floor; every call that did not run is listed with the host's load); or
when a shard visited a state the design lint's predicted split gives
another shard. The count of findings measured outside the clear part is
reported and fails nothing. Time only warns: runner speed varies run to
run, and the design lint already holds the weights to the rule.

The tour jobs, not this sheet, are the gate for every failure the tour
reports only to XCTest (UITests/ScreenshotTour.swift and the state checks
in UITests/TourRegistry.swift). The full list, by the tag each site
carries in the Swift (`// tour-failure: <tag>`):
- setup, the run's setup: the output folder could not be made or the
  waivers or baseline file could not be read (thrown), WSIE_TOUR_ONLY matched no state, two states share a
  name, a TourShard or TourWeights error, WSIE_TOUR_XCODE empty or an
  Xcode other than the one the audit policy was probed on, and
  AuditTypes.byName missing an AuditPolicy type;
- clear-top: the gallery index heading never appeared at the start or
  the end of the run, the clear top moved, the launch check of what sits
  above it, or a tree that could not be read for that check;
- state, each state: its ready element never appeared, its own check failed (the
  fonts' status line; on the places pages a Yelp part missing, unreadable
  or of the wrong element type; on the chips page a toggle chip that is not
  one toggle saying On or Off; on the fields page a field that is not one
  text field or does not read its message; or a feature state with no
  enabled button, the way
  forward of docs/app-spec.md section 5), a step stuck, still moving or
  past the overlap, a row that scrolls sideways and did not step to its
  end or was never dragged, no end line, an end line off screen or under the pinned bar, the covered
  fixture's check not reporting its covered end line, and a page that
  never reached its bottom;
- file: a file the tour could not write, or the observed baseline could
  not be encoded (thrown).
A site whose failure is also a line of the audit log carries `logged`,
and the line before it appends to `failed` or `fails`. test_screenshots.py
fails on an assertion site in any UITests file but LaunchTests.swift,
NavigationTests.swift and StoreShotCapture.swift without a tag from this
list, so a new one comes here or into the audit log. Each `try` in ScreenshotTour.swift
carries `setup` or `file` when its error ends testTour, or `caught` when a
`catch` around it reports the failure (the test reads the tag, not the
catch).
"""

import json
import os
import re
import sys
from pathlib import Path
from typing import NamedTuple

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(SCRIPTS / "screenshots"), str(SCRIPTS)]

import strict_json  # noqa: E402
from tour_plan import (  # noqa: E402
    AUDIT_RETRY_CEILING, MAY_STAMP, STALE_WEIGHT_FACTOR, TOUR_OVERHEAD, TOUR_STEP_BUDGET, TOUR_WEIGHTS,
    audit_timeouts, estimated_states, known_non_runs, live_map, minutes, split_tour,
    check_tour_matrix, tour_appearances, tour_configs, tour_shards, tour_state_order,
)

COMMITTED_BASELINE = Path(__file__).resolve().parents[2] / "UITests" / "AuditBaseline.json"

CONFIG_ORDER = ["large-light", "large-dark", "small-default", "small-ax3"]
SHOT = re.compile(r"^(?P<state>.+)-(?P<screen>\d{2})\.png$")
# `<stem>.json` from a whole run, `<stem>.<k>-of-<n>.json` from shard k of n.
BASELINE_FILE = re.compile(r"^baseline(?:\.(?P<index>\d+)-of-(?P<count>\d+))?\.json$")
# The line AuditLedger.retry writes to `<state>.audit.txt`. A line that drifts
# from it counts as an issue, so a change to either side fails the run.
RETRIED = re.compile(r"^(?P<screen>(?P<state>\S+)-\d{2}): \[(?P<type>\w+)\] retried after the audit's time limit; "
                     r"first call \d+\.\d s"
                     r"(; second call on \S+-moved\.png)?$")
TIMING_FILE = re.compile(r"^timing(?:\.(?P<tag>\d+-of-\d+))?\.json$")
COMPONENTS_FILE = re.compile(r"^components(?:\.\d+-of-\d+)?\.txt$")
# The line ScreenshotTour writes per AuditLedger.componentHits entry.
COMPONENT_LINE = re.compile(r"^(?P<name>.+): (?P<count>\d+)$")
CELL_WIDTH = 280
GAP = 12
LABEL_HEIGHT = 22
SHEET_BACKGROUND = (245, 242, 236)
LABEL_COLOR = (40, 36, 32)
MISSING_COLOR = (220, 214, 204)


def config_rank(config):
    """Sort key: the configurations of CONFIG_ORDER in that order, then any
    other by name."""
    return (CONFIG_ORDER.index(config) if config in CONFIG_ORDER else len(CONFIG_ORDER), config)


def scan(shots):
    """{config: {state: [png paths in screen order]}}, the failing audit logs,
    the baseline and waived audit findings (TourAudit/AuditPolicy.swift) and
    the audit call logs."""
    configs = sorted((p for p in shots.iterdir() if p.is_dir()), key=lambda p: config_rank(p.name))
    table, audits, reported, calls = {}, {}, {}, {}
    for folder in configs:
        states = {}
        for png in sorted(folder.glob("*.png")):
            match = SHOT.match(png.name)
            if match:
                states.setdefault(match["state"], []).append(png)
        table[folder.name] = states
        audits[folder.name] = {
            log.name[: -len(".audit.txt")]: log.read_text(encoding="utf-8").strip()
            for log in folder.glob("*.audit.txt")
        }
        reported[folder.name] = {
            log.name[: -len(".reported.txt")]: log.read_text(encoding="utf-8").strip()
            for log in folder.glob("*.reported.txt")
        }
        calls[folder.name] = {}
        for log in folder.glob("*.calls.tsv"):
            try:
                calls[folder.name][log.name[: -len(".calls.tsv")]] = read_calls(log.read_text(encoding="utf-8"))
            except ValueError as error:
                raise ValueError(f"{log}: {error}") from None
    return table, audits, reported, calls


class Call(NamedTuple):
    """One row of a `<state>.calls.tsv`."""
    screen: str
    type: str
    seconds: float
    result: str
    load: str


CALL_RESULTS = ("ran", "did not run", "retried")


def read_calls(text):
    """[Call] from a `<state>.calls.tsv`: a header line, then screen (the
    PNG's stem), type, seconds, "ran", "did not run" or "retried", and the
    host's one-minute load when the call ended, tab-separated. A row in
    another shape raises ValueError: dropping it could hide a call that did
    not run from the floor."""
    rows = []
    for number, line in enumerate(text.splitlines()[1:], start=2):
        fields = line.split("\t")
        if len(fields) != len(Call._fields) or fields[3] not in CALL_RESULTS:
            raise ValueError(f"line {number} is not screen, type, seconds, result, load: {line!r}")
        rows.append(Call(fields[0], fields[1], float(fields[2]), fields[3], fields[4]))
    return rows


def audit_result(text, clean="no issues"):
    """'ok', or the number of issue lines, which are all but `retried`
    lines; None when there is no log."""
    if text is None:
        return None
    issues = [line for line in text.splitlines() if line.strip() and line != clean and not RETRIED.match(line)]
    return str(len(issues)) if issues else "ok"


def retried_calls(audits):
    """{config: [retried lines, by state]} for each configuration that
    retried a call."""
    found = {}
    for config, per_state in audits.items():
        lines = [line for _, text in sorted(per_state.items()) for line in text.splitlines() if RETRIED.match(line)]
        if lines:
            found[config] = lines
    return found


def retry_problems(retried, known):
    """A problem for each configuration that retried more calls than
    AUDIT_RETRY_CEILING (DesignDoc.md, section 9). A retry on a known
    non-run (`known`, as summarize takes them) does not count: the ceiling
    keeps a slow host from hiding a screen that needs a timeout, and an
    AuditPolicy timeout names that screen."""
    counted = {config: [line for line in lines
                        if (config, *RETRIED.match(line).group("state", "type", "screen")) not in known]
               for config, lines in retried.items()}
    return [f"{config}: {len(lines)} audit calls retried after the audit's time limit, over the ceiling of "
            f"{AUDIT_RETRY_CEILING} per configuration; a slow host, or a screen that now needs an AuditPolicy timeout"
            for config, lines in counted.items() if len(lines) > AUDIT_RETRY_CEILING]


def retry_section(retried):
    """The summary's list of retried calls."""
    lines = ["### Audit calls retried", "",
             "Calls that hit the audit's time limit and got a second call, in place or, where the line names a "
             "`-moved.png`, after the tour moved the page "
             f"(ceiling {AUDIT_RETRY_CEILING} per configuration, known non-runs aside; "
             "removal rule: DesignDoc.md, section 9). Look at each PNG a line names: the contact sheet does not show it.", ""]
    if not retried:
        return lines + ["None in any configuration.", ""]
    return lines + [f"- {config}: {line}" for config, found in retried.items() for line in found] + [""]


LIVE_MAP_TAG = "(AuditPolicy.liveMap)"


def live_map_section(reported, state):
    """The summary's list of text the audit reported on Apple's map, the
    screens per configuration that toured `state`, the one state that shows
    it (AuditPolicy.liveMap). The count fails nothing; a configuration with
    none reads 0, since full tours with none remove the rule."""
    if state is None:
        return []
    lines = ["### Text on Apple's map", "",
             f"Findings with no element on {state}, reported and not failed (AuditPolicy.liveMap; removal rule: "
             "DesignDoc.md, section 9).", ""]
    counts = []
    for config, per_state in reported.items():
        if state in per_state:
            found = [line.split(":", 1)[0] for line in per_state[state].splitlines() if line.endswith(LIVE_MAP_TAG)]
            counts.append(f"- {config}: {len(found)}" + (f" ({', '.join(found)})" if found else ""))
    return lines + (counts or [f"No configuration toured {state}."]) + [""]


def shard_problems(shots):
    """A configuration's baseline files must be one `baseline.json` or
    exactly shards 1 to n of one n, so a lost shard fails here instead of
    leaving a short proposed baseline."""
    problems = []
    for folder in sorted(p for p in shots.iterdir() if p.is_dir()):
        config = folder.name
        found = [m for m in map(BASELINE_FILE.match, (p.name for p in folder.iterdir())) if m]
        whole = [m for m in found if m["count"] is None]
        shards = {(int(m["index"]), int(m["count"])) for m in found if m["count"] is not None}
        counts = {n for _, n in shards}
        if not found:
            problems.append(f"{config}: no baseline file, so the tour or one of its shards did not finish")
        elif whole and shards:
            problems.append(f"{config}: both baseline.json and shard baselines")
        elif len(counts) > 1:
            problems.append(f"{config}: shard baselines of different counts {sorted(counts)}")
        elif counts:
            n = counts.pop()
            missing = sorted(set(range(1, n + 1)) - {k for k, _ in shards})
            if missing:
                problems.append(f"{config}: no baseline from shard(s) {', '.join(f'{k}-of-{n}' for k in missing)}")
    return problems


def matrix_problems(shots, configs, shard_counts):
    """Every configuration in `configs` (the tour job's rows) must
    arrive as a folder, with the baselines its rows run: `baseline.json`, or
    one per shard of the `shard_counts[config]` the matrix gives. A job
    that stopped before its tour uploads nothing, and the other checks here
    only read folders that arrived. A shard missing within the right count is
    `shard_problems`'s to report."""
    problems = []
    for config in sorted(configs, key=config_rank):
        folder = shots / config
        if not folder.is_dir():
            problems.append(f"{config}: no folder, so no job of this configuration uploaded its tour")
            continue
        counts = {int(m["count"]) if m["count"] else None
                  for m in map(BASELINE_FILE.match, (p.name for p in folder.iterdir())) if m}
        expected = shard_counts.get(config)
        # Mixed baselines are shard_problems's to report.
        if len(counts) == 1 and counts != {expected}:
            (found,) = counts
            problems.append(f"{config}: baselines from {layout(found)}, but the matrix runs it {layout(expected)}")
    return problems


def layout(count):
    """How a configuration ran: whole, or as `count` shards."""
    return "whole" if count is None else f"{count} shards"


def summarize(table, audits, reported, calls, outside, problems=(), timing=(), timeouts=None, appearances=None,
              jobs=None, tour_states=None, known=None, unfinished=(), not_counted=()):
    """Markdown summary and the list of problems, starting from `problems`
    (shard_problems, matrix_problems, tour_time), then retry_problems and the timeout floor; `outside` is
    measured_outside's counts, `timing` is tour_time's lines and then reboot_lines', `timeouts` the (state, type, configs) of
    AuditPolicy.swift's timeouts, `appearances` each configuration's colour scheme (UITests/TourMatrix.json) and `jobs`
    the shard jobs that toured each sharded (config, state) (shard_jobs), `tour_states` the states a full run
    logs (by default TourRegistry's), `known` the timeouts' known non-runs (known_non_runs), `unfinished` the
    matrix_problems and shard_problems, which also make the run not full, and `not_counted` other reasons the run
    counts toward no verdict without being a problem (reboot_reasons)."""
    timeouts = audit_timeouts() if timeouts is None else timeouts
    appearances = tour_appearances() if appearances is None else appearances
    known = known_non_runs() if known is None else known
    configs = list(table)
    states = sorted({state for per_config in table.values() for state in per_config})
    problems = list(problems)
    lines = [
        "## Screenshot tour",
        "",
        "Screens per state, failing accessibility audit issues (ok = none) and findings the baseline "
        "or a waiver accepts (DesignDoc.md, section 9). Contact sheets are in the `contact-sheets` artifact.",
        "",
        "| State | " + " | ".join(configs) + " |",
        "|---|" + "---|" * len(configs),
    ]
    for state in states:
        cells = []
        for config in configs:
            screens = len(table[config].get(state, []))
            result = audit_result(audits[config].get(state))
            if screens == 0:
                problems.append(f"{config}: no screenshots for {state}")
            if result is None:
                problems.append(f"{config}: no audit log for {state}")
            elif result != "ok":
                problems.append(f"{config}: {result} audit issue(s) on {state}")
            cell = f"{screens} screens, audit {result or 'missing'}"
            noted = audit_result(reported[config].get(state), clean="none")
            if noted not in (None, "ok"):
                cell += f", {noted} reported"
            cells.append(cell)
        lines.append(f"| {state} | " + " | ".join(cells) + " |")
    lines.append("")
    lines += measured_outside_table(outside, configs)
    retried = retried_calls(audits)
    problems += retry_problems(retried, known)
    lines += retry_section(retried)
    named = live_map()
    lines += live_map_section(reported, named and named[0])
    lines += call_table(states, calls)
    floor_lines, floor_problems = timeout_floor(table, calls, timeouts, appearances, jobs, tour_states, known,
                                                unfinished, not_counted)
    lines += floor_lines
    problems += floor_problems
    lines += timing
    if problems:
        lines += ["### Problems", "", *[f"- {p}" for p in problems], ""]
    return "\n".join(lines), problems


MEASURED_OUTSIDE = re.compile(r"\[(\w+)\][^\n]*\bmeasured=outside\b")


def measured_outside(audits, reported):
    """{type: {config: count}} of findings tagged `measured=outside`: their
    frame in the audit's handler lay outside the clear part (AuditPolicy,
    judgedWhereMeasured)."""
    counts = {}
    for logs in (audits, reported):
        for config, per_state in logs.items():
            for text in per_state.values():
                for match in MEASURED_OUTSIDE.finditer(text):
                    row = counts.setdefault(match[1], {})
                    row[config] = row.get(config, 0) + 1
    return counts


def measured_outside_table(counts, configs):
    """The summary's table of `measured_outside` counts."""
    lines = ["### Measured outside the clear part", "",
             "Contrast findings whose frame in the audit's handler lay outside the clear part. This count fails "
             "nothing. The ledger judges a finding when its screen shows the element whole; otherwise another screen "
             "that does, and flags nothing, lets it pass, and if no screen does, the ledger judges it at the state's "
             "end (DesignDoc.md, section 9).", ""]
    if not counts:
        return lines + ["None in any configuration.", ""]
    lines += ["| Type | " + " | ".join(configs) + " |", "|---|" + "---|" * len(configs)]
    for type_name in sorted(counts):
        lines.append(f"| {type_name} | " + " | ".join(str(counts[type_name].get(c, 0)) for c in configs) + " |")
    return lines + [""]


def call_table(states, calls):
    """Markdown lines: per state and audit type, the slowest call over every
    screen and configuration, and how many calls did not run or were
    retried."""
    types = []
    for per_config in calls.values():
        for rows in per_config.values():
            for row in rows:
                if row.type not in types:
                    types.append(row.type)
    if not types:
        return []
    lines = [
        "### Audit calls",
        "",
        "Slowest call per type over every screen and configuration, calls that did not run "
        "(each needs an AuditPolicy timeout, or it fails the tour) and calls retried after the time limit.",
        "",
        "| State | " + " | ".join(types) + " |",
        "|---|" + "---|" * len(types),
    ]
    for state in states:
        rows = [row for per_config in calls.values() for row in per_config.get(state, [])]
        cells = []
        for type_name in types:
            mine = [row for row in rows if row.type == type_name]
            if not mine:
                cells.append("-")
                continue
            cell = f"{max(row.seconds for row in mine):.1f} s"
            for result in ("did not run", "retried"):
                count = sum(1 for row in mine if row.result == result)
                if count:
                    cell += f", {count} {result}"
            cells.append(cell)
        lines.append(f"| {state} | " + " | ".join(cells) + " |")
    lines.append("")
    return lines


def shard_jobs(timings, counts):
    """{(config, state): ["config k-of-n", ...]} for each state a shard job
    toured (read_timings), so a message can name the jobs to rerun; and
    {(config, None): every shard job} for each configuration the matrix
    runs as shards (`counts`, matrix_shard_counts), for a state no timing
    file names, as when a job was stopped before it wrote one."""
    jobs = {(config, None): [f"{config} {k}-of-{n}" for k in range(1, n + 1)] for config, n in counts.items()}
    for config, _, tag in sorted((config, int(tag.split("-of-")[0]), tag) for config, tag in timings if tag):
        for state in timings[(config, tag)].get("states", {}):
            jobs.setdefault((config, state), []).append(f"{config} {tag}")
    return jobs


def timeout_floor(table, calls, timeouts, appearances, jobs=None, tour_states=None, known=None, unfinished=(),
                  not_counted=()):
    """Markdown lines listing every audit call that did not run, with the
    host's one-minute load when it ended, each marked when no configuration
    of its colour scheme (`appearances`) ran that screen; and a problem for
    each screen of a state an AuditPolicy timeout names that ran the
    timeout's type in no configuration, naming the jobs to rerun (`jobs`,
    from shard_jobs). A screen is a PNG stem; one only some configurations
    have is covered only by them. A configuration the matrix does not name
    is its own scheme. A known non-run (`known`, by default
    AuditPolicy.swift's) is listed as measured by hand, and the floor does
    not count a screen whose call did not run in every configuration that
    has it, each naming it as one; one whose first call ran, or that is not
    on the page, is listed so the entry can shrink, and one whose call ran
    only after a retry is listed as staying, which keeps its timeout too.
    Then, for each timeout, whether every screen of its state ran its type
    in every configuration, which its removal condition reads; only in a
    full run, where every configuration in `appearances` logged calls for
    every tour state (`tour_states`, by default TourRegistry's) and no job
    stopped short (`unfinished`, the matrix_problems and shard_problems of
    the run: a shard that stopped mid-state logged only the screens it
    reached), and nothing in `not_counted` holds it back (a job booted a
    second time) (DesignDoc.md, section 9)."""
    jobs = jobs or {}
    tour_states = tour_state_order() if tour_states is None else tour_states
    known = known_non_runs() if known is None else known
    problems = []
    for state, type_name, _ in timeouts:
        screens = {png.stem for per_config in table.values() for png in per_config.get(state, [])}
        ran = {row.screen for per_config in calls.values() for row in per_config.get(state, [])
               if row.type == type_name and row.result == "ran"}
        for screen in sorted(screens - ran):
            having = [config for config, per_config in table.items()
                      if any(png.stem == screen for png in per_config.get(state, []))]
            # Only a call that ran out of time is known: a screen with no
            # row never logged its call, which no timeout allows.
            if all((config, state, type_name, screen) in known
                   and any(row.screen == screen and row.type == type_name and row.result == "did not run"
                           for row in calls.get(config, {}).get(state, []))
                   for config in having):
                continue
            where = ", ".join(job for config in having
                              for job in jobs.get((config, state)) or jobs.get((config, None)) or [config])
            problems.append(f"{screen}: the [{type_name}] audit call ran in no configuration ({where}); the "
                            f"AuditPolicy timeout on {state} allows a call that did not run only where another "
                            "configuration ran it. Rerun each of those tour jobs once with its own \"Re-run this "
                            "job\" (GitHub then reruns this sheet; \"Re-run failed jobs\" reruns only the sheet). "
                            "A screen that fails again at a low load suggests the page (DesignDoc.md, section 9)")

    def scheme(config):
        return appearances.get(config, config)

    ran_by_scheme = {(scheme(config), state, row.screen, row.type)
                     for config, per_config in calls.items() for state, rows in per_config.items()
                     for row in rows if row.result == "ran"}
    missed = []
    for config, per_config in calls.items():
        for state, rows in sorted(per_config.items()):
            for row in rows:
                if row.result != "did not run":
                    continue
                line = f"- {config}: {row.screen} [{row.type}] did not run after {row.seconds:.1f} s, load {row.load}"
                if (config, state, row.type, row.screen) in known:
                    run, measured = known[(config, state, row.type, row.screen)]
                    line += f"; a known non-run, not judged by the audit; measured by hand in run {run}: {measured}"
                elif (scheme(config), state, row.screen, row.type) not in ran_by_scheme:
                    line += f"; not judged in {scheme(config)} this run"
                missed.append(line)
    shrink, kept = [], {}
    for config, state, type_name, screen in sorted(known):
        if state not in calls.get(config, {}):
            continue
        rows = [row for row in calls[config][state] if row.screen == screen and row.type == type_name]
        if not any(png.stem == screen for png in table.get(config, {}).get(state, [])):
            shrink.append(f"- {config}: {screen} is not on the page this run")
        elif {"retried", "ran"} <= {row.result for row in rows}:
            kept.setdefault((state, type_name), []).append(f"{config} {screen}")
        elif any(row.result == "ran" for row in rows):
            seconds = max(row.seconds for row in rows if row.result == "ran")
            shrink.append(f"- {config}: {screen} [{type_name}] ran in {seconds:.1f} s")
    lines = ["### Audit calls that did not run", "",
             "Each with the host's one-minute load when it ended. Allowed only where an "
             "AuditPolicy timeout names the state and type, and only if another configuration ran the screen.", ""]
    lines += (missed or ["None in any configuration."]) + [""]
    unlogged = []
    for config in appearances:
        gaps = [state for state in tour_states if state not in calls.get(config, {})]
        if gaps:
            unlogged.append(f"{config} (every state)" if len(gaps) == len(tour_states)
                            else ", ".join(f"{config} {state}" for state in gaps))
    not_full = ([f"no calls were logged for {', '.join(unlogged)}"] if unlogged else []) + list(unfinished)
    held = ([f"- Not a full run, so it counts toward none: {'; '.join(not_full)}."] if not_full else []) \
        + ([f"- Counts toward none: {'; '.join(not_counted)}."] if not_counted else [])
    if shrink:
        lines += ["Known non-runs (AuditPolicy.swift) whose first call ran, or that are gone, this run; after two "
                  "full runs in a row that show it, the design module maintainer takes the entry out:", "", *shrink, *held, ""]
    if kept:
        lines += ["Known non-runs that stay: the first call ran out of time and only a second one ran. Such an entry "
                  "goes when the first call runs on its screen in two full runs in a row:", "",
                  *[f"- {where} [{type_name}]" for (_, type_name), screens in kept.items() for where in screens], ""]
    if not timeouts:
        return lines, problems
    lines += ["Toward removing each timeout (its `removeWhen` in AuditPolicy.swift; the design module maintainer "
              "removes it after two full runs in a row meet that):", ""]
    if held:
        return lines + [*held, ""], problems
    for state, type_name, _ in timeouts:
        unran = [f"{config} {png.stem}" for config, per_config in table.items() for png in per_config.get(state, [])
                 if not any(row.screen == png.stem and row.type == type_name and row.result == "ran"
                            for row in calls.get(config, {}).get(state, []))]
        stays = kept.get((state, type_name))
        lines.append(f"- {state} [{type_name}]: " + (f"no call ran for {', '.join(unran)}." if unran else
                                                      "every screen ran it in every configuration.")
                     + (f" It stays: known non-runs needed a second call ({', '.join(stays)})." if stays else ""))
    return lines + [""], problems


REBOOT_FILE = re.compile(r"^rebooted(?:\.(?P<shard>\d+-of-\d+))?\.txt$")


def rebooted_jobs(shots):
    """{(config, shard tag or None): the note} for each job whose
    simulator was not Booted before its tour and was booted again
    (stall_capture.py --require-booted --note), keyed as read_timings
    keys its jobs, in the sheet's configuration order."""
    found = {}
    for folder in sorted((p for p in shots.iterdir() if p.is_dir()), key=lambda p: config_rank(p.name)):
        for path in sorted(folder.iterdir()):
            match = REBOOT_FILE.match(path.name)
            if match:
                found[(folder.name, match["shard"])] = path.read_text(encoding="utf-8", errors="replace").strip()
    return found


def job_name(config, tag):
    return f"{config} {tag}" if tag else config


def reboot_lines(rebooted):
    """(summary lines, warnings) for each job in `rebooted`
    (rebooted_jobs). Not a problem: the tour ran; the count shows how
    often it happens."""
    found = [f"{job_name(*key)}: {note}" for key, note in rebooted.items()]
    if not found:
        return [], []
    lines = ["### Simulator booted again before the tour", "", f"{len(found)} job(s), left out of "
             "TourWeights.proposed.json. This run does not count toward removing a timeout or a known "
             "non-run, but a call that ran out of time in it still breaks a row:", "",
             *[f"- {line}" for line in found], ""]
    return lines, [f"simulator booted again before the tour: {line}" for line in found]


def reboot_reasons(rebooted):
    """Why a run with a job in `rebooted` does not count toward removing a
    timeout or a known non-run: the quiet step did not run again after the second
    boot, so that job did not run under the same conditions as the others."""
    return [f"{job_name(*key)} booted its simulator a second time" for key in rebooted]


def component_hits(shots):
    """{rule name: {config: findings accepted}} from each job's
    components file, shards summed. A line in another shape raises
    ValueError, so a change to either side fails the run."""
    found = {}
    for path in sorted(shots.glob("*/components*.txt"), key=lambda p: (config_rank(p.parent.name), p.name)):
        if not COMPONENTS_FILE.match(path.name):
            continue
        for line in path.read_text(encoding="utf-8").splitlines():
            match = COMPONENT_LINE.match(line)
            if not match:
                raise ValueError(f"{path.parent.name}/{path.name}: unreadable line {line!r}")
            per_config = found.setdefault(match["name"], {})
            per_config[path.parent.name] = per_config.get(path.parent.name, 0) + int(match["count"])
    return found


def component_lines(hits):
    """(summary lines, warnings) for `hits` (component_hits). A rule that
    accepted no finding in a configuration warns rather than fails: a
    part tour may not show the component. On a full tour
    it means the finding is gone there or the rule no longer sees the
    element; either way that configuration, or the rule, is due for removal
    (DesignDoc.md, section 9)."""
    if not hits:
        return [], []
    lines = ["### Findings accepted on every state", "",
             "UITests/AuditComponents.json; no baseline entry lists them:", ""]
    warnings = []
    for name, per_config in sorted(hits.items()):
        counts = ", ".join(f"{config} {count}" for config, count in per_config.items())
        lines.append(f"- {name}: {sum(per_config.values())} ({counts})")
        none = [config for config, count in per_config.items() if not count]
        if none:
            warnings.append(f"AuditComponents.json '{name}' accepted no finding in {', '.join(none)}; "
                            "on a full tour, remove those configurations from the rule (DesignDoc.md, section 9)")
    return lines + [""], warnings


def read_timings(shots):
    """{(config, shard tag or None): {"seconds": the tour in all, "states":
    {state: seconds}}} from each job's timing file (watch_tour.py)."""
    found = {}
    for path in sorted(shots.glob("*/timing*.json")):
        match = TIMING_FILE.match(path.name)
        if match:
            found[(path.parent.name, match["tag"])] = json.loads(path.read_text(encoding="utf-8"))
    return found


def tour_time(timings, weights, order):
    """Markdown lines with each job's time, the warnings, and the problems.
    Warnings: a job past TOUR_STEP_BUDGET or with more than TOUR_OVERHEAD
    outside its states, and a state measured more than STALE_WEIGHT_FACTOR
    from its weight in the job's configuration. A problem: a shard that
    visited a state split_tour gives another shard under its
    configuration's weights, since the design lint would then check a split
    the tour does not take."""
    lines = ["### Tour time", "",
             f"Each job's tour step, its states and the time outside them (DesignDoc.md, section 10, Workflow). "
             f"Rule: under {TOUR_STEP_BUDGET // 60} min; outside allowance: {TOUR_OVERHEAD} s.", "",
             "| Job | Tour | States | Outside |", "|---|---|---|---|"]
    warnings, problems = [], []
    for (config, tag), timing in sorted(timings.items(), key=lambda i: (*config_rank(i[0][0]), i[0][1] or "")):
        job = job_name(config, tag)
        inside = sum(timing["states"].values())
        outside = timing["seconds"] - inside
        lines.append(f"| {job} | {minutes(timing['seconds'])} min | {minutes(inside)} min | {outside:.0f} s |")
        if timing["seconds"] > TOUR_STEP_BUDGET:
            warnings.append(f"{job}: the tour took {minutes(timing['seconds'])} min, over the "
                            f"{TOUR_STEP_BUDGET // 60}-minute rule; copy into UITests/TourWeights.json the "
                            f"configurations of TourWeights.proposed.json that {MAY_STAMP}, and the design lint then "
                            "says whether to add a shard")
        if outside > TOUR_OVERHEAD:
            warnings.append(f"{job}: {outside:.0f} s outside the tour states, over the {TOUR_OVERHEAD} s "
                            "allowance (TOUR_OVERHEAD in scripts/screenshots/tour_plan.py); raise it if this repeats")
        if config not in weights["configs"]:
            continue
        seconds = weights["configs"][config]["seconds"]
        for state, measured in timing["states"].items():
            weight = seconds.get(state)
            if weight and not weight / STALE_WEIGHT_FACTOR <= measured <= weight * STALE_WEIGHT_FACTOR:
                warnings.append(f"{job}: {state} took {measured:.0f} s against a weight of {weight} s, more than "
                                f"{STALE_WEIGHT_FACTOR}x apart; if that holds, copy it from "
                                f"TourWeights.proposed.json where the configuration {MAY_STAMP}")
        if tag and all(state in seconds for state in order):
            index, count = map(int, tag.split("-of-"))
            given = {order[p] for p in split_tour([seconds[state] for state in order], count)[index - 1]}
            stray = sorted(set(timing["states"]) - given)
            if stray:
                problems.append(f"{job} visited {', '.join(stray)}, which split_tour in scripts/screenshots/tour_plan.py "
                                "gives another shard; make it and TourShard.split agree")
    if not timings:
        lines.append("| (no timing files) | | | |")
    lines.append("")
    if warnings:
        lines += ["Warnings:", "", *[f"- {w}" for w in warnings], ""]
    return lines, warnings, problems


def proposed_weights(timings, weights, run, rebooted=()):
    """UITests/TourWeights.json with the seconds this run measured, per
    configuration, to whole seconds. Only a state the run measured gets its
    seconds and this run's id; every other state keeps its seconds and its
    stamp (an older run's id, or "estimate"), so a scoped run claims only
    what it measured. A job in `rebooted` (rebooted_jobs) measured a cold
    simulator, so its states keep theirs too. The estimates note goes once
    no state is stamped "estimate". `run` is this run's id, None outside
    Actions (the design lint refuses that, so a local run cannot be copied
    in)."""
    configs = {config: {"runs": dict(entry["runs"]), "seconds": dict(entry["seconds"])}
               for config, entry in weights["configs"].items()}
    for (config, tag), timing in sorted(timings.items(), key=lambda i: (i[0][0], i[0][1] or "")):
        if config not in configs or (config, tag) in rebooted:
            continue
        for state, measured in timing["states"].items():
            configs[config]["seconds"][state] = max(1, round(measured))
            configs[config]["runs"][state] = run
    proposed = {"configs": configs}
    proposed["estimates"] = dict(weights.get("estimates") or {}) if estimated_states(proposed) else {}
    return proposed


BASELINE_KEY = ("state", "type", "element", "identifier", "label")


def proposed_baseline(shots, committed):
    """Every configuration's `baseline.json`, or its shards'
    `baseline.<k>-of-<n>.json`, merged into one list in the shape of
    UITests/AuditBaseline.json: one entry per state, type and element,
    listing the configurations that saw it. An entry `committed` (the
    findings of UITests/AuditBaseline.json) already has keeps its reason;
    a new one gets an empty reason, which the lint refuses until a
    reviewer writes one."""
    reasons = {tuple(e[k] for k in BASELINE_KEY): e["reason"] for e in committed}
    merged = {}
    for path in sorted(p for p in shots.glob("*/baseline*.json") if BASELINE_FILE.match(p.name)):
        for entry in json.loads(path.read_text(encoding="utf-8"))["findings"]:
            key = tuple(entry[k] for k in BASELINE_KEY)
            merged.setdefault(key, set()).update(entry["configs"])
    findings = [
        {**dict(zip(BASELINE_KEY, key)),
         "configs": sorted(configs, key=config_rank),
         "reason": reasons.get(key, "")}
        for key, configs in sorted(merged.items())
    ]
    return {"findings": findings}


def sheet(state, table):
    from PIL import Image, ImageDraw, ImageFont

    configs = list(table)
    rows = max(len(table[c].get(state, [])) for c in configs)
    cells = [[None] * len(configs) for _ in range(rows)]
    for col, config in enumerate(configs):
        for row, path in enumerate(table[config].get(state, [])):
            with Image.open(path) as image:
                height = round(image.height * CELL_WIDTH / image.width)
                cells[row][col] = image.convert("RGB").resize((CELL_WIDTH, height))
    row_heights = [max((c.height for c in row if c), default=CELL_WIDTH * 2) for row in cells]
    width = GAP + len(configs) * (CELL_WIDTH + GAP)
    height = LABEL_HEIGHT + GAP + sum(h + LABEL_HEIGHT + GAP for h in row_heights)
    canvas = Image.new("RGB", (width, height), SHEET_BACKGROUND)
    draw = ImageDraw.Draw(canvas)
    font = ImageFont.load_default()
    for col, config in enumerate(configs):
        draw.text((GAP + col * (CELL_WIDTH + GAP), GAP // 2), config, fill=LABEL_COLOR, font=font)
    y = LABEL_HEIGHT + GAP
    for row, row_height in enumerate(row_heights):
        draw.text((GAP, y), f"{state}  /  screen {row + 1:02d}", fill=LABEL_COLOR, font=font)
        y += LABEL_HEIGHT
        for col, cell in enumerate(cells[row]):
            x = GAP + col * (CELL_WIDTH + GAP)
            if cell is None:
                draw.rectangle((x, y, x + CELL_WIDTH, y + row_height), fill=MISSING_COLOR)
                draw.text((x + GAP, y + GAP), "missing", fill=LABEL_COLOR, font=font)
            else:
                canvas.paste(cell, (x, y))
        y += row_height + GAP
    return canvas


def matrix_shard_counts(rows=None):
    """{config: n} for each configuration the tour's rows (by default
    UITests/TourMatrix.json) run as n shards; the design lint holds each to
    one n."""
    return {config: max(counts) for config, counts in tour_shards(rows)[1].items()}


def main():
    if len(sys.argv) not in (3, 4):
        print("usage: contact_sheet.py SHOTS OUT [PLAN]", file=sys.stderr)
        return 2
    shots, out = Path(sys.argv[1]), Path(sys.argv[2])
    if not shots.is_dir():
        print(f"error: {shots} is not a folder", file=sys.stderr)
        return 1
    out.mkdir(parents=True, exist_ok=True)
    rows = None
    if len(sys.argv) == 4:
        try:
            plan = json.loads(sys.argv[3])
        except ValueError as error:
            problems = [repr(error)]
        else:
            problems = check_tour_matrix(plan, where="PLAN")
        if problems:
            print(f"error: PLAN is not the tour's matrix: {'; '.join(problems)}", file=sys.stderr)
            return 1
        rows = plan["include"]
    try:
        table, audits, reported, calls = scan(shots)
        appearances = tour_appearances(rows)
        components, component_warnings = component_lines(component_hits(shots))
    except ValueError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    if not table:
        print(f"error: no configuration folders in {shots}", file=sys.stderr)
        return 1
    weights = strict_json.read(TOUR_WEIGHTS)
    timings = read_timings(shots)
    timing, warnings, split_problems = tour_time(timings, weights, tour_state_order())
    shard_counts = matrix_shard_counts(rows)
    outside = measured_outside(audits, reported)
    unfinished = [*matrix_problems(shots, tour_configs(rows), shard_counts), *shard_problems(shots)]
    rebooted = rebooted_jobs(shots)
    reboots, reboot_warnings = reboot_lines(rebooted)
    warnings += reboot_warnings + component_warnings
    summary, problems = summarize(table, audits, reported, calls, outside,
                                  [*unfinished, *split_problems], timing + reboots + components,
                                  appearances=appearances, jobs=shard_jobs(timings, shard_counts),
                                  unfinished=unfinished, not_counted=reboot_reasons(rebooted))
    committed = strict_json.read(COMMITTED_BASELINE)["findings"]
    baseline = json.dumps(proposed_baseline(shots, committed), indent=2, ensure_ascii=False) + "\n"
    (out / "AuditBaseline.json").write_text(baseline, encoding="utf-8")
    run = int(os.environ["GITHUB_RUN_ID"]) if os.environ.get("GITHUB_RUN_ID") else None
    proposed = json.dumps(proposed_weights(timings, weights, run, rebooted), indent=2, sort_keys=True) + "\n"
    (out / "TourWeights.proposed.json").write_text(proposed, encoding="utf-8")
    states = sorted({state for per_config in table.values() for state in per_config})
    for state in states:
        sheet(state, table).save(out / f"contact-{state}.png", optimize=True)
    (out / "summary.md").write_text(summary, encoding="utf-8")
    print(summary)
    for warning in warnings:
        print(f"::warning::{warning}", file=sys.stderr)
    for problem in problems:
        print(f"::error::{problem}", file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
