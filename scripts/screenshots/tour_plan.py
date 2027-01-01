"""What the screenshot tour covers: its jobs, states, areas, weights, pending
states, time rule and retry ceiling, and the functions that read them.

The scripts in this folder and scripts/lint_design.py, which checks these
files, import them from here. No script in this folder imports lint_design,
so a design rule can change without changing what the tour reads
(docs/app-spec.md, 7.1).

Standard library only.
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import strict_json  # noqa: E402

TOUR_REGISTRY = ROOT / "UITests" / "TourRegistry.swift"
AUDIT_POLICY = ROOT / "Packages" / "WSIEKit" / "Sources" / "TourAudit" / "AuditPolicy.swift"
TOUR_WEIGHTS = ROOT / "UITests" / "TourWeights.json"
# The full tour's jobs, one row each, in the shape of a workflow matrix:
# screenshots.yml's scope job hands them to its tour job
# (scripts/screenshots/tour_scope.py), and check_tour_matrix holds them to
# one shape.
TOUR_MATRIX = ROOT / "UITests" / "TourMatrix.json"
MATRIX_FIELDS = {"device": ("large", "small"), "config": None, "appearance": ("light", "dark"), "text_size": None}
# Planned tour states that wait on a lower-layer change, each with its gap
# (docs/app-spec.md, Gaps). check_full_tour.py fails a ready pull request
# while any is listed.
TOUR_PENDING = ROOT / "UITests" / "TourPending.json"
# Area: the prefixes of its tour state names (docs/app-spec.md, 3.3 and 7.1).
# The shell's own screens (the launch failure screen, D7) are an area too.
# tour_scope.py picks a draft pull request's areas.
TOUR_AREAS = {
    "shell": ("shell-",),
    "decide": ("decide-", "reveal-"),
    "nearby": ("nearby-",),
    "meals": ("meals-",),
    "settings": ("settings-",),
}
# An area's folder in WSIEFeatures is its name capitalised; its ids are the
# enum `<Folder>ID` in `<Folder>/<Folder>IDs.swift`, mirrored by
# `TourID.<Folder>` in UITests/Areas/<Folder>Tour.swift (app-spec 3.3).
AREA_FOLDERS = {area.capitalize(): area for area in TOUR_AREAS}
# A registry line for a feature state.
FIXTURE_LINE = r"\.fixture\(\s*\"([\w-]+)\""
# The longest a tour step may run before its configuration needs another
# shard: the 30-minute rule (DesignDoc.md, section 10, Workflow), well
# inside the step's 55-minute limit in screenshots.yml. contact_sheet.py
# warns when a run passes it.
TOUR_STEP_BUDGET = 30 * 60
# Seconds a tour step spends outside its states: starting xcodebuild and the
# app, the second clear-top read and writing the result bundle. The evidence,
# owner and change condition are in DesignDoc.md, section 10, Workflow.
TOUR_OVERHEAD = 420
# The share of a step's room for states (the budget less the overhead) that
# every configuration's heaviest predicted shard must leave free, in percent,
# since a run's seconds stray from the weights. check_tour_time holds each
# split to TOUR_SHARD_LIMIT. The evidence, owner and change condition are in
# DesignDoc.md, section 10, Workflow.
TOUR_MARGIN_PERCENT = 5
TOUR_SHARD_LIMIT = (TOUR_STEP_BUDGET - TOUR_OVERHEAD) * (100 - TOUR_MARGIN_PERCENT) // 100
# The most audit calls, per configuration in one screenshots run, that
# AuditLedger.retry may give a second call after the audit's time limit,
# known non-runs aside; contact_sheet.py fails a run over it. The evidence,
# owner and removal condition are in DesignDoc.md, section 9.
AUDIT_RETRY_CEILING = 1
# contact_sheet.py warns when a state's measured seconds and its weight
# differ by more than this factor either way, so stale weights are seen.
# The evidence, owner and change condition are in DesignDoc.md, section 10.
STALE_WEIGHT_FACTOR = 2
SHARD = re.compile(r"^(\d+)-of-(\d+)$")


def toured_pages(registry):
    """The gallery pages in TourRegistry.swift, one per `.gallery("<page>")`
    line, in order (a repeat stays, so check_tour can report it)."""
    return re.findall(r"\.gallery\(\s*\"(\w+)\"", registry)


def tour_matrix():
    """The rows of UITests/TourMatrix.json, one per full-tour job."""
    return strict_json.read(TOUR_MATRIX)["include"]


def tour_configs(rows=None):
    """{config: True when it runs at an accessibility text size} from the
    tour matrix."""
    rows = tour_matrix() if rows is None else rows
    return {row["config"]: "Accessibility" in row["text_size"] for row in rows}


def tour_appearances(rows=None):
    """{config: "light" or "dark"} from the tour matrix; check_tour_matrix
    keeps one appearance per configuration. The run summary reads it to say
    which colour scheme judged a screen (DesignDoc.md, section 9)."""
    rows = tour_matrix() if rows is None else rows
    return {row["config"]: row["appearance"] for row in rows}


def tour_shards(rows=None):
    """{config: [k for each `shard: k-of-n` row]} and {config: {n}} from the
    tour matrix; a configuration with no shard rows runs whole and is in
    neither."""
    rows = tour_matrix() if rows is None else rows
    indexes, counts = {}, {}
    for row in rows:
        shard = SHARD.match(str(row.get("shard", "")))
        if shard:
            indexes.setdefault(row["config"], []).append(int(shard.group(1)))
            counts.setdefault(row["config"], set()).add(int(shard.group(2)))
    return indexes, counts


def check_tour_matrix(matrix, where="TourMatrix.json"):
    """UITests/TourMatrix.json is {"include": rows}, the shape a workflow
    matrix takes. Each row names a device, a configuration, an appearance
    and a text size, and a shard (`k-of-n`) when its configuration runs as
    shards; every row of a configuration agrees on the rest, so a shard
    tours the same screens as its siblings. `where` names the source in
    each problem."""
    if not isinstance(matrix, dict) or set(matrix) != {"include"} or not isinstance(matrix["include"], list) \
            or not matrix["include"]:
        return [f"{where}: must be {{\"include\": [rows]}} with at least one row"]
    problems, seen, sharded = [], {}, {}
    for number, row in enumerate(matrix["include"], 1):
        if not isinstance(row, dict):
            problems.append(f"{where}: row {number} must be an object")
            continue
        missing = [field for field in MATRIX_FIELDS if not isinstance(row.get(field), str)]
        unknown = sorted(set(row) - set(MATRIX_FIELDS) - {"shard"})
        if missing or unknown:
            problems += [f"{where}: row {number} needs {field} (a string)" for field in missing]
            problems += [f"{where}: row {number} has unknown field {field}" for field in unknown]
            continue
        problems += [f"{where}: row {number} {field} must be one of {', '.join(allowed)}"
                     for field, allowed in MATRIX_FIELDS.items() if allowed and row[field] not in allowed]
        if not re.fullmatch(r"[a-z]+(-[a-z0-9]+)*", row["config"]):
            problems.append(f"{where}: row {number} config '{row['config']}' must be lower-case words and hyphens")
        if "shard" in row and not SHARD.match(str(row["shard"])):
            problems.append(f"{where}: row {number} shard must read k-of-n")
        rest = {field: row[field] for field in MATRIX_FIELDS}
        if seen.setdefault(row["config"], rest) != rest:
            problems.append(f"{where}: the rows of {row['config']} differ in more than their shard")
        sharded.setdefault(row["config"], set()).add("shard" in row)
    problems += [f"{where}: {config} runs both whole and as shards"
                 for config, kinds in sharded.items() if len(kinds) > 1]
    return problems


def tour_pending(data=None):
    """The planned states of UITests/TourPending.json."""
    data = strict_json.read(TOUR_PENDING) if data is None else data
    return data["states"]


def tour_state_order(registry=None):
    """The TourRegistry.states names in array order, which the shard split
    breaks ties by."""
    registry = TOUR_REGISTRY.read_text(encoding="utf-8") if registry is None else registry
    array = re.search(r"static let states:\s*\[TourState\]\s*=\s*\[\n(.*?)^\s*\]\s*$", registry, re.S | re.M)
    if not array:
        return []
    found = re.findall(r"\bname:\s*\"([\w-]+)\"|\.gallery\(\s*\"(\w+)\"|" + FIXTURE_LINE, array.group(1))
    return [name or fixture or f"gallery-{page}" for name, page, fixture in found]


def split_tour(weights, count):
    """For each of `count` shards, the positions in `weights` it gets, in
    ascending order: TourShard.split in TourAudit, which the tour runs.
    Heaviest first, ties in position order, each goes to the shard with the
    least weight so far, ties to the lower shard. Both test against
    Packages/WSIEKit/Tests/TourAuditTests/tour-shard-cases.json."""
    loads, shards = [0] * count, [[] for _ in range(count)]
    for position in sorted(range(len(weights)), key=lambda p: (-weights[p], p)):
        lightest = min(range(count), key=lambda k: (loads[k], k))
        shards[lightest].append(position)
        loads[lightest] += weights[position]
    return [sorted(shard) for shard in shards]


# The stamp of seconds no run has measured yet.
ESTIMATE = "estimate"
# How the messages that say to copy a run's seconds name the condition: seconds
# from a host too slow or too fast must not become weights (DesignDoc.md,
# section 10, Workflow).
MAY_STAMP = "may stamp (DesignDoc.md, section 10, When a run may stamp)"


def estimated_states(weights):
    """{config: [states stamped "estimate"]}, configurations with none left
    out. check_full_tour.py fails a ready pull request while any is left."""
    found = {}
    for config, entry in (weights.get("configs") or {}).items():
        runs = entry.get("runs") if isinstance(entry, dict) else None
        if not isinstance(runs, dict):
            continue
        listed = sorted(state for state, run in runs.items() if run == ESTIMATE)
        if listed:
            found[config] = listed
    return found


def minutes(seconds):
    return f"{seconds / 60:.1f}"


def tour_state_names(registry=None):
    """The TourState names in TourRegistry.swift: `name: "..."` lines,
    `.gallery("<page>")` lines, which name gallery-<page>, and
    `.fixture("<name>"` lines."""
    registry = TOUR_REGISTRY.read_text(encoding="utf-8") if registry is None else registry
    named = re.findall(r"^\s*name:\s*\"([\w-]+)\"", registry, re.M)
    fixtures = re.findall(r"^\s*" + FIXTURE_LINE, registry, re.M)
    return set(named) | set(fixtures) | {f"gallery-{page}" for page in toured_pages(registry)}


AUDIT_TIMEOUT = re.compile(r"AuditTimeout\(\s*state:\s*\"([^\"]*)\",\s*type:\s*\"([^\"]*)\",\s*configs:\s*\[([^\]]*)\],")


def audit_timeouts(policy=None):
    """[(state, type, [configs])] for each AuditTimeout in AuditPolicy.swift
    written in the shape check_audit_policy holds them to. contact_sheet.py
    reads it for the floor on calls that did not run (DesignDoc.md, section 9)."""
    policy = AUDIT_POLICY.read_text(encoding="utf-8") if policy is None else policy
    return [(state, type_name, re.findall(r"\"([^\"]*)\"", listed))
            for state, type_name, listed in AUDIT_TIMEOUT.findall(policy)]


KNOWN_NON_RUN = re.compile(r"KnownNonRun\(\s*config:\s*\"([^\"]*)\",\s*screen:\s*\"([^\"]*)\",\s*"
                           r"measuredInRun:\s*\"([^\"]*)\",\s*measured:\s*\"([^\"]*)\"\s*\)")


def known_non_runs(policy=None):
    """{(config, state, type, screen): (run, measured)} for each KnownNonRun
    of an AuditTimeout in AuditPolicy.swift: a screen whose call kept
    running out of time when it was listed, which contact_sheet.py's floor
    does not count (DesignDoc.md, section 9)."""
    policy = AUDIT_POLICY.read_text(encoding="utf-8") if policy is None else policy
    known = {}
    for block in re.split(r"(?=\bAuditTimeout\()", policy):
        header = AUDIT_TIMEOUT.match(block)
        if header:
            for config, screen, run, measured in KNOWN_NON_RUN.findall(block):
                known[(config, header[1], header[2], screen)] = (run, measured)
    return known


LIVE_MAP = re.compile(r"\bAcceptedMapText\(\s*state:\s*\"([^\"]*)\",\s*twin:\s*\"([^\"]*)\",\s*type:\s*\"([^\"]*)\",")


def live_map(policy=None):
    """(state, twin, type) of the AcceptedMapText in AuditPolicy.swift, None
    when there is none in the shape check_live_map holds it to.
    contact_sheet.py lists what the tour reports under it."""
    policy = AUDIT_POLICY.read_text(encoding="utf-8") if policy is None else policy
    found = LIVE_MAP.search(policy)
    return found.groups() if found else None
