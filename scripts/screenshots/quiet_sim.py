"""Stops the simulator services the tour never uses, before the tour (why:
DesignDoc.md, section 9), and before the store shots (run_store_shots.sh).

    python3 quiet_sim.py --udid <udid> --out build/logs/quiet-sim-large-light.txt

The services and the reason for each are in quiet_services.txt. The script
waits for the simulator's launchd to answer, then for each service runs
`launchctl disable`, which keeps launchd from starting it again, and
`launchctl bootout`, which stops the copy that runs now. Then it reads the
job list and the disabled list back, and gives each service that is not
stopped and disabled a second pass, if `worst` has the time left. A service
that still will not stop, or comes back, is a warning and a job-summary
line, never a failure: the tour runs either way. A simulator that is not
Booted is left alone; the tour's own booted check then records why and
boots it again. A services file that breaks its own rules, or any error
this script did not expect, marks the step failed, and the workflow lets
the tour run after it (continue-on-error), as run_store_shots.sh lets the
shots; the script tests refuse such a file first.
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
# reach this step as soon as `simctl bootstatus` returns. Owner: design
# module; raise it if a run's summary says the wait ran out and the tour
# then ran, lower it if no run comes near it.
READY_CAP = 300.0

# Seconds between tries while launchd does not answer. Owner: design
# module; each try spawns a process in a loaded simulator, so keep it well
# above a try's own time.
READY_POLL = 15.0

# Seconds one launchctl call gets. The slowest `launchctl list` finished in
# 1.1 s (run 49195618368), and one ran out at 20 s on a loaded host (run
# 49232062527, small-ax3 2-of-2). The second pass tries such calls again
# (docs/app-spec.md, 7.1). Owner: design module; raise it if a run's record
# shows calls stopped at this limit in both passes.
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


def stop_all(udid, labels, run):
    """{label: problems} from one try at each service."""
    with ThreadPoolExecutor(max_workers=WORKERS) as pool:
        return dict(zip(labels, pool.map(lambda label: stop_one(udid, label, run), labels)))


def read_back(udid, tried, run, sleep):
    """{label: problems} for every service in `tried`: its last try's, then
    what the two lists show."""
    sleep(SETTLE)
    status, output = call(launchctl(udid, "list"), run)
    after = jobs(output) if status == 0 else None
    status, output = call(launchctl(udid, "print-disabled", "system"), run)
    off = disabled(output) if status == 0 else None
    found = {label: list(problems) for label, problems in tried.items()}
    for label, problems in found.items():
        if after is None:
            problems.append("job list unreadable after the stops")
        elif after.get(label, "-") != "-":
            problems.append(f"running again (pid {after[label]})")
        if off is None:
            problems.append("disabled list unreadable")
        elif label not in off:
            problems.append("not in the disabled list")
    return found


def quiet(udid, stop, run=subprocess.run, clock=time.monotonic, sleep=time.sleep, record=print):
    """Summary lines: the first says what was done, each further one names
    a service that did not stop. The second pass uses time the step already
    allows (`worst`), mostly what the wait for launchd left."""
    began = clock()
    before = wait_ready(udid, run, clock, sleep, record)
    if before is None:
        return [f"quiet sim: the simulator's launchd did not answer in {READY_CAP:g} s; no service stopped"]
    waited = clock() - began
    tried = stop_all(udid, [label for label, _ in stop], run)
    found = read_back(udid, tried, run, sleep)
    missed = [label for label, problems in found.items() if problems]
    second = ""
    if missed:
        for label in missed:
            record(f"first pass: {label}: {'; '.join(found[label])}")
        if clock() - began + pass_worst(len(missed)) <= worst(len(stop)) - stall_capture.LISTS_LIMIT:
            tried.update(stop_all(udid, missed, run))
            found = read_back(udid, tried, run, sleep)
            second = f", with a second pass for {len(missed)}"
        else:
            second = f", no time for a second pass for {len(missed)}"
    bad = sum(1 for problems in found.values() if problems)
    running = sum(1 for label, _ in stop if before.get(label, "-") != "-")
    head = (f"quiet sim: {len(stop) - bad} of {len(stop)} services stopped and disabled "
            f"({running} were running) after {waited:.0f} s waiting for launchd, "
            f"{clock() - began:.0f} s in all{second}")
    return [head] + [f"quiet sim: {label}: {problem}" for label, problems in found.items() for problem in problems]


def pass_worst(count):
    """The longest one pass can take, for `count` services: the stops, the
    settle and the two reads back."""
    return -(-count // WORKERS) * 2 * CALL_LIMIT + SETTLE + 2 * CALL_LIMIT


def worst(count):
    """The longest a run can take, for `count` services: the simulator's
    state, the wait and the first pass. A second pass runs only inside
    this."""
    return stall_capture.LISTS_LIMIT + READY_CAP + CALL_LIMIT + pass_worst(count)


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
