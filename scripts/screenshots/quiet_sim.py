"""Stops the simulator services the tour never uses, before the tour (why:
DesignDoc.md, section 9).

    python3 quiet_sim.py --udid <udid> --out build/logs/quiet-sim-large-light.txt

The services and the reason for each are in quiet_services.txt. The script
waits for the simulator's launchd to answer, then for each service runs
`launchctl disable`, which keeps launchd from starting it again, and
`launchctl bootout`, which stops the copy that runs now. Then it reads the
job list and the disabled list back. A service that will not stop, or comes
back, is a warning and a job-summary line, never a failure: the tour runs
either way. A simulator that is not Booted is left alone; the tour's own
booted check then fails the job with a record of why. A services file that
breaks its own rules, or any error this script did not expect, marks the
step failed, and the workflow lets the tour run after it
(continue-on-error); the script tests refuse such a file first.
"""

import argparse
import re
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.path.append(str(Path(__file__).resolve().parent))
import stall_capture  # noqa: E402

SERVICES = Path(__file__).with_name("quiet_services.txt")

# Seconds to wait for the simulator's launchd to answer `launchctl list`.
# Another project's hosted runners answered 135 to 406 s into boot; ours
# reach this step after the build, minutes after the boot. Owner: design
# module; raise it if a run's summary says the wait ran out and the tour
# then ran, lower it if no run comes near it.
READY_CAP = 300.0

# Seconds between tries while launchd does not answer. Owner: design
# module; each try spawns a process in a loaded simulator, so keep it well
# above a try's own time.
READY_POLL = 15.0

# Seconds one launchctl call gets. The slowest `launchctl list` finished in
# 1.1 s (run 49195618368), and one ran out at 20 s on a loaded host (run
# 49232062527, small-ax3 2-of-2). Owner: design module; raise it if a run's
# record shows calls stopped at this limit that the next try finished.
CALL_LIMIT = 20.0

# launchctl calls at once. Another project stopped 23 services in 33 s one
# by one and in 2.4 s together. Owner: design module; lower it if calls run
# out of time together but not alone.
WORKERS = 4

# Seconds after the stops before the job list is read back, so a service
# that launchd starts again shows as running. Owner: design module; the
# per-state host lines catch a later return, so raise it only if they name
# a stopped service this check passed.
SETTLE = 10.0

# launchctl bootout's exit status for a service that is not loaded: already
# stopped, so not a problem (docs/compile-risk.md until a run shows it).
NOT_LOADED = 3

# Characters of a failed call's output a record or warning keeps: the end,
# where launchctl puts its reason. Owner: design module; raise it if a
# warning cuts a reason short.
OUTPUT_TAIL = 200


class ServicesError(ValueError):
    pass


def read_services(path=SERVICES):
    """(stop, keep) from the services file: stop is [(label, reason)], keep
    is [pattern]. Raises ServicesError when an entry breaks the file's
    rules."""
    stop, keep, errors = [], [], []
    for number, line in enumerate(Path(path).read_text(encoding="utf-8").splitlines(), 1):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        parts = line.split(None, 2)
        if len(parts) < 3 or parts[0] not in ("stop", "keep"):
            errors.append(f"line {number}: want 'stop' or 'keep', a label and a reason")
            continue
        kind, label, reason = parts
        if kind == "keep":
            keep.append(label)
        elif any(label == entry for entry, _ in stop):
            errors.append(f"line {number}: {label} is listed twice")
        else:
            stop.append((label, reason.strip()))
    for label, _ in stop:
        if "*" in label or "[" in label:
            errors.append(f"{label}: a stop entry names one label")
        matched = [pattern for pattern in keep if kept(label, pattern)]
        if matched:
            errors.append(f"{label}: the tour needs it (keep {matched[0]})")
    if errors:
        raise ServicesError("; ".join(errors))
    return stop, keep


def kept(label, pattern):
    return label.startswith(pattern[:-1]) if pattern.endswith("*") else label == pattern


def launchctl(udid, *args):
    return ["xcrun", "simctl", "spawn", udid, "launchctl", *args]


def call(command, run=subprocess.run):
    """(status, output) of one command; status is None when it ran out of
    time or could not start."""
    try:
        done = run(command, capture_output=True, text=True, timeout=CALL_LIMIT)
    except subprocess.TimeoutExpired:
        return None, f"did not finish in {CALL_LIMIT:g} s"
    except OSError as error:
        return None, f"could not start ({error})"
    return done.returncode, (done.stdout + done.stderr).strip()


def jobs(output):
    """{label: pid or "-"} from `launchctl list`."""
    found = {}
    for line in output.splitlines():
        parts = line.split("\t")
        if len(parts) == 3 and parts[0] != "PID":
            found[parts[2].strip()] = parts[0].strip()
    return found


def disabled(output):
    """Labels `launchctl print-disabled system` names as disabled; older
    systems print `=> true`."""
    return set(re.findall(r'"([^"]+)" => (?:disabled|true)\b', output))


def wait_ready(udid, run, clock, sleep, record):
    """The job list once launchd answers, or None after READY_CAP."""
    began = clock()
    while True:
        status, output = call(launchctl(udid, "list"), run)
        found = jobs(output) if status == 0 else {}
        record(f"launchctl list after {clock() - began:.0f} s: "
               + (f"{len(found)} jobs" if found else f"no answer ({output[-OUTPUT_TAIL:] or status})"))
        if found:
            return found
        if clock() - began + READY_POLL > READY_CAP:
            return None
        sleep(READY_POLL)


def stop_one(udid, label, run):
    """Problems from disabling, then booting out, one service."""
    problems = []
    for verb, fine in (("disable", (0,)), ("bootout", (0, NOT_LOADED))):
        status, output = call(launchctl(udid, verb, f"system/{label}"), run)
        if status is None:
            problems.append(f"{verb} {output}")
        elif status not in fine:
            problems.append(f"{verb} exited {status}: {output[-OUTPUT_TAIL:]}")
    return problems


def quiet(udid, stop, run=subprocess.run, clock=time.monotonic, sleep=time.sleep, record=print):
    """Summary lines: the first says what was done, each further one names
    a service that did not stop."""
    began = clock()
    before = wait_ready(udid, run, clock, sleep, record)
    if before is None:
        return [f"quiet sim: the simulator's launchd did not answer in {READY_CAP:g} s; no service stopped"]
    waited = clock() - began
    with ThreadPoolExecutor(max_workers=WORKERS) as pool:
        results = list(pool.map(lambda entry: (entry[0], stop_one(udid, entry[0], run)), stop))
    sleep(SETTLE)
    status, output = call(launchctl(udid, "list"), run)
    after = jobs(output) if status == 0 else None
    status, output = call(launchctl(udid, "print-disabled", "system"), run)
    off = disabled(output) if status == 0 else None
    problems, bad = [], 0
    for label, failed in results:
        if after is None:
            failed.append("job list unreadable after the stops")
        elif after.get(label, "-") != "-":
            failed.append(f"running again (pid {after[label]})")
        if off is None:
            failed.append("disabled list unreadable")
        elif label not in off:
            failed.append("not in the disabled list")
        bad += bool(failed)
        problems.extend(f"quiet sim: {label}: {problem}" for problem in failed)
    running = sum(1 for label, _ in stop if before.get(label, "-") != "-")
    head = (f"quiet sim: {len(stop) - bad} of {len(stop)} services stopped and disabled "
            f"({running} were running) after {waited:.0f} s waiting for launchd, {clock() - began:.0f} s in all")
    return [head] + problems


def worst(count):
    """The longest a run can take, for `count` services: the simulator's
    state, the wait, the stops, the settle and the two reads back."""
    stops = -(-count // WORKERS) * 2 * CALL_LIMIT
    return stall_capture.LISTS_LIMIT + READY_CAP + CALL_LIMIT + stops + SETTLE + 2 * CALL_LIMIT


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--udid", required=True)
    parser.add_argument("--out", required=True, help="file that gets each step")
    parser.add_argument("--services", default=str(SERVICES))
    args = parser.parse_args(argv)
    try:
        stop, _ = read_services(args.services)
    except (OSError, ServicesError) as error:
        print(f"::error::quiet sim: {args.services}: {error}")
        return 1
    try:
        lines = run_and_record(args.udid, stop, args.out)
    except Exception as error:  # the tour runs anyway; say what broke
        print(f"::error::quiet sim: stopped by {error!r}")
        return 1
    print(lines[0])
    for line in lines[1:]:
        print(f"::warning::{line}")
    stall_capture.summarise(lines, "quiet sim")
    return 0


def run_and_record(udid, stop, out):
    """quiet()'s lines, each step also in the file `out`. A simulator that
    is not Booted is left alone."""
    Path(out).parent.mkdir(parents=True, exist_ok=True)
    with open(out, "w", encoding="utf-8") as sink:
        def record(line):
            sink.write(line + "\n")
            sink.flush()
        state, _ = stall_capture.device_state(udid)
        if state in (None, "Booted"):
            lines = quiet(udid, stop, record=record)
        else:
            lines = [f"quiet sim: simulator {udid} is {state}; no service stopped"]
        for line in lines:
            record(line)
    return lines


if __name__ == "__main__":
    sys.exit(main())
