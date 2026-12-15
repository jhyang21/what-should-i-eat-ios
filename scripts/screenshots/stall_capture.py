"""Records the host's and the simulator's state while the tour is hung,
before watch_tour.py stops xcodebuild (why: DesignDoc.md, section 9).

The records run in four phases, each in its own file under --out: the
cheap host and simulator lists first, so the process list shows the
machine as the hang left it, then a sample of CoreSimulatorService, then
the simulator's log of the processes that launch an app, then the host's
log of CoreSimulatorService and simdiskimaged: over the capture's own
window, and in its own record back to the simulator's boot. Each phase
is stopped after its own limit: a simctl call that hangs too is itself a
finding, and the file says so.

    python3 stall_capture.py --udid <udid> --out build/logs/stall-large-light --last 360
    python3 stall_capture.py --udid <udid> --out build/logs/stall-check --last 360 --check [--no-sim-log]
    python3 stall_capture.py --udid <udid> --out build/logs/not-booted --last 360 --require-booted \
        [--note build/tour/large-light/rebooted.txt]

With --check it reports a command that fails or runs out of time as a
warning and in the job summary, and prints each record's time and size;
the tour runs it before every tour so a broken capture shows before a
stall needs it, and so the logs' time is measured. The check reads the
host log over the --last window only, and with --no-sim-log skips the
simulator's log. A broken command does not fail the job; only this script
failing to run does.

With --require-booted it reads the simulator's state; unless it is
Booted, it runs the capture without the simulator's log, then boots the
simulator again. When that leaves it Booted, the tour goes on: a warning
says so, and --note gets one line for the contact sheet to count. When
it does not, the script fails.
"""

import argparse
import json
import os
import re
import subprocess
import sys
import threading
import time
from pathlib import Path

# Seconds the host and simulator lists get together. The slowest took
# 1.1 s (simctl launchctl list, run 49195618368). Owner: design module;
# raise it when a pre-tour check's list record ran out of time.
LISTS_LIMIT = 20.0

# Seconds the second boot gets (`simctl bootstatus -b`, as in the
# workflow's boot step). Owner: design module. Raise it when a reboot line
# in a contact sheet shows a boot that took more than half of it; remove
# the second boot when no contact sheet has shown one in 20 runs.
REBOOT_LIMIT = 300.0

# Seconds `sample` watches CoreSimulatorService; its report goes to stdout,
# so to the record. Owner: design module; lengthen it when a stall's
# sample shows no thread waiting on the launch.
SAMPLE_SECONDS = 5

# Seconds the sample gets: 5 s of sampling took 10.1 s with its symbols
# (run 49195618368). Owner: design module; raise it when a pre-tour
# check's sample record ran out of time.
SAMPLE_LIMIT = 30.0

# Seconds the simulator log gets. The pre-tour check reads the same window
# as a stall, so its simulator-log record shows the time this needs.
# Owner: design module; keep it at least twice the slowest check's
# simulator-log time, and set it from the first run of the filtered log.
LOG_LIMIT = 120.0

# Seconds a command that ran out of time gets to stop after SIGTERM before
# SIGKILL. SIGKILL on simctl cannot reach the `log show` it spawned in the
# simulator, which would keep loading the host. Owner: design module;
# raise it if a record that was stopped keeps growing after its "stopped"
# line.
STOP_GRACE = 5.0

# The processes whose simulator log the capture keeps: those that take part
# in launching an app (FrontBoard runs inside SpringBoard; testmanagerd
# carries the runner's launch request), and the app and its UI test
# runner. CoreSimulatorService runs on the host and logs there, so the
# sample covers it. Unfiltered, 10 s of log came to 4.9 MB, 99% from other daemons
# (run 49195618368). Owner: design module; widen it when a stall's log
# shows the launch waiting on a process not named here.
LAUNCH_PROCESSES = ("launchd_sim", "runningboardd", "SpringBoard", "backboardd", "testmanagerd",
                    "WhatShouldIEat", "WhatShouldIEatUITests-Runner")

# Seconds the host's CoreSimulator log reads get. `log show` prints the
# oldest line first, so a read stopped at this limit loses its newest
# lines; the read over the capture's own window is separate from the one
# back to the boot for that reason. Owner: design module; keep it at least
# twice the slowest coresimulator-log time in a pre-tour check, and raise it
# when a stall's coresimulator-log-since-boot record ran out of time.
HOST_LOG_LIMIT = 120.0

# The host processes whose log the capture keeps: the service that boots,
# runs and shuts down simulators, and the one that mounts their runtime
# volumes. Another project found its simulator shut down mid-job "because
# a path is on an unmounting volume" on the same runner image. Owner:
# design module; widen it when a not-booted capture names another process.
HOST_LOG_PROCESSES = ("CoreSimulatorService", "simdiskimaged")

# Seconds the host log reaches back before the boot step's start
# (SIM_BOOTED_AT), so the boot itself is in it. Owner: design module; raise
# it if a since-boot record starts after the boot's first lines.
BOOT_LEAD = 60.0

# Host log lines that say why a simulator stopped, after another project's
# findings on the same runner image. The not-booted error quotes the last
# MAX_SIGNS of them, each cut to SIGN_WIDTH characters, so the job summary
# stays readable. Owner: design module; add a pattern when a not-booted
# record shows a shutdown line these miss.
SHUTDOWN_SIGNS = re.compile(r"Shutting down .* because|Unmounting .*attempt=0|duplicate of existing image")
MAX_SIGNS = 5
SIGN_WIDTH = 240

# Seconds `host_now` waits for each of sysctl and ps. At 2 s, ps ran out of
# time in 10 of large-dark's 15 host lines in screenshots run 49211540598,
# at load 450 to 600. Owner: design module; raise it if a tour log's host
# lines say either ran out of time.
HOST_NOW_LIMIT = 5.0
# Processes `host_now` names, busiest first. Five covered every process over
# 10% CPU in the pre-tour checks of screenshots run 49195618368. Owner:
# design module; drop the list once the runners' load is explained.
HOST_TOP = 5


def log_predicate(names=LAUNCH_PROCESSES):
    names = ", ".join(f'"{name}"' for name in names)
    return f"process IN {{{names}}}"


def boot_reach(environ, now):
    """Seconds back to just before the boot step began (SIM_BOOTED_AT, Unix
    seconds), or None when it is not set or not a time."""
    try:
        booted = float(environ["SIM_BOOTED_AT"])
    except (KeyError, ValueError):
        return None
    return now - booted + BOOT_LEAD if booted <= now else None


def phases(udid, last, sim_log=True, host_reach=None):
    """(seconds, [(file name, command)]) for each phase, in the order they
    run. `last` is the seconds of log to keep, counted from when the
    capture starts: each log runs after the phases before it, so it
    reaches back past their limits too. With `host_reach`, a second host
    log record reaches that many seconds back from the capture's start."""
    window = int(last + LISTS_LIMIT + SAMPLE_LIMIT + 2 * STOP_GRACE)
    before_host = window - int(last) + (int(LOG_LIMIT + STOP_GRACE) if sim_log else 0)
    sim = [(LOG_LIMIT, [("simulator-log", ["xcrun", "simctl", "spawn", udid, "log", "show", "--last", f"{window}s",
                                           "--style", "compact", "--info", "--predicate", log_predicate()])])]
    host = [("coresimulator-log", host_log(int(last) + before_host))]
    if host_reach:
        host.append(("coresimulator-log-since-boot", host_log(int(host_reach) + before_host)))
    return [
        (LISTS_LIMIT, [
            ("host-processes", ["ps", "-axo", "pid,ppid,stat,pcpu,pmem,etime,command"]),
            ("host-memory", ["vm_stat"]),
            ("host-load", ["sysctl", "vm.loadavg", "hw.memsize", "hw.ncpu"]),
            ("host-disk", ["df", "-h"]),
            ("simulators", ["xcrun", "simctl", "list", "devices"]),
            ("simulator-jobs", ["xcrun", "simctl", "spawn", udid, "launchctl", "list"]),
        ]),
        (SAMPLE_LIMIT, [("coresimulator-sample", ["sample", "CoreSimulatorService", str(SAMPLE_SECONDS)])]),
    ] + (sim if sim_log else []) + [(HOST_LOG_LIMIT, host)]


def host_log(seconds):
    return ["/usr/bin/log", "show", "--last", f"{seconds}s", "--style", "compact", "--info", "--predicate",
            log_predicate(HOST_LOG_PROCESSES)]


def worst():
    """The longest a capture can take."""
    return sum(limit + STOP_GRACE for limit, _ in phases("", 0))


def run_one(name, command, out, limit, problems):
    try:
        record(name, command, out, limit, problems)
    except Exception as error:  # a record that could not be written still counts
        problems.append(f"{name}: {error}")


def record(name, command, out, limit, problems):
    began = time.monotonic()
    path = out / f"{name}.txt"
    with open(path, "w", encoding="utf-8", errors="replace") as sink:
        sink.write(f"$ {' '.join(command)}\n\n")
        sink.flush()
        try:
            proc = subprocess.Popen(command, stdout=sink, stderr=subprocess.STDOUT)
        except OSError as error:
            sink.write(f"\ncould not start: {error}\n")
            problems.append(f"{name}: could not start ({error})")
            return
        try:
            status = proc.wait(timeout=max(0.0, began + limit - time.monotonic()))
        except subprocess.TimeoutExpired:
            proc.terminate()
            try:
                proc.wait(timeout=STOP_GRACE)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
            sink.write(f"\ndid not finish in {limit:g} s; stopped\n")
            problems.append(f"{name}: did not finish in {limit:g} s")
            return
        sink.write(f"\nexit {status} after {time.monotonic() - began:.1f} s\n")
        if status != 0:
            problems.append(f"{name}: exited {status}")


def capture(udid, out, last, phase_list=None, sim_log=True, since_boot=True):
    """Runs each phase in turn, its records at once, and returns the
    problems, empty when each exited 0 in time. With `since_boot` the host
    log reaches back to the simulator's boot."""
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    reach = boot_reach(os.environ, time.time()) if since_boot else None
    problems = []
    for limit, records in (phase_list or phases(udid, last, sim_log, reach)):
        threads = [threading.Thread(target=run_one, args=(name, command, out, limit, problems))
                   for name, command in records]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
    return sorted(problems)


def device_state(udid, run=subprocess.run):
    """(state, None) for the simulator, such as "Booted" or "Shutdown", or
    (None, why not)."""
    try:
        listing = json.loads(run(["xcrun", "simctl", "list", "devices", "-j"], capture_output=True, text=True,
                                 timeout=LISTS_LIMIT, check=True).stdout)
        for devices in listing["devices"].values():
            for device in devices:
                if device.get("udid") == udid:
                    return device.get("state", "in no state"), None
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, AttributeError, TypeError) as error:
        return None, repr(error)
    return None, "not in the simulator list"


def signs(out):
    """The last MAX_SIGNS lines of the host logs that say why a simulator
    stopped, each once."""
    found = []
    for name in ("coresimulator-log-since-boot", "coresimulator-log"):
        try:
            text = (Path(out) / f"{name}.txt").read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        found += [line.strip()[:SIGN_WIDTH] for line in text.splitlines() if SHUTDOWN_SIGNS.search(line)]
    return list(dict.fromkeys(found))[-MAX_SIGNS:]


def boot_again(udid, run, clock):
    """(seconds, None) when `simctl bootstatus -b` left the simulator
    Booted, else (None, why not)."""
    start = clock()
    try:
        run(["xcrun", "simctl", "bootstatus", udid, "-b"], capture_output=True, text=True,
            timeout=REBOOT_LIMIT, check=True)
    except (OSError, subprocess.SubprocessError) as error:
        return None, repr(error)
    state, why = device_state(udid, run)
    if state != "Booted":
        return None, why or f"it is {state} after the boot"
    return clock() - start, None


def require_booted(udid, out, last, run=subprocess.run, note=None, clock=time.monotonic):
    """(status, lines): 0 when the simulator is Booted, its state cannot
    be read, or a second boot after a capture leaves it Booted (with a line
    in `note`); else 1."""
    state, why = device_state(udid, run)
    if state == "Booted":
        return 0, [f"simulator {udid} is Booted"]
    if state is None:
        return 0, [f"::warning::could not read simulator {udid}'s state ({why}); the tour goes on"]
    problems = capture(udid, out, last, sim_log=False)
    seconds, failed = boot_again(udid, run, clock)
    records = f"the host's CoreSimulator log and the other records are in {out} (DesignDoc.md, section 9)."
    if failed:
        lines = [f"::error::simulator {udid} is {state}, not Booted, before the tour, and booting it again "
                 f"failed: {failed}; {records}"]
        status = 1
    else:
        lines = [f"::warning::simulator {udid} was {state}, not Booted, before the tour; booted it again in "
                 f"{seconds:.0f} s; {records}"]
        status = 0
        if note:
            try:
                Path(note).parent.mkdir(parents=True, exist_ok=True)
                Path(note).write_text(f"was {state} before the tour; booted again in {seconds:.0f} s; "
                                      "the quiet step did not run again\n", encoding="utf-8")
            except OSError as error:
                lines.append(f"::warning::could not write the second boot's note {note}: {error!r}")
    lines += [f"host log: {line}" for line in signs(out)]
    lines += [f"stall capture: {problem}" for problem in problems]
    return status, lines


def host_now(run=subprocess.run):
    """One line: the host's load averages, free memory and HOST_TOP busiest
    processes, or why not."""
    try:
        found = run(["sysctl", "-n", "vm.loadavg", "vm.page_free_count", "hw.pagesize"], capture_output=True,
                    text=True, timeout=HOST_NOW_LIMIT, check=True).stdout.split()
        # "{ 1.00 2.00 3.00 }", then the free pages, then the page size.
        load, free = found[1:4], int(found[5]) * int(found[6])
        state = f"load {' '.join(load)} (1, 5, 15 min), {free / 2**20:.0f} MB free"
    except (OSError, subprocess.SubprocessError, ValueError, IndexError) as error:
        state = f"host state unavailable ({error!r})"
    return f"{state}; busiest: {busiest(run)}"


def busiest(run):
    """The HOST_TOP processes by CPU, as "sim diagnosticd 66%", or why not.
    "sim" marks a process of the simulator's runtime, "host" one of the
    runner. A line it cannot read is skipped and counted, so one bad line
    does not cost the list."""
    try:
        # -r sorts by CPU; comm is the full executable path.
        lines = run(["ps", "-Ar", "-o", "pcpu=,comm="], capture_output=True, text=True,
                    timeout=HOST_NOW_LIMIT, check=True).stdout.splitlines()
    except (OSError, subprocess.SubprocessError) as error:
        return f"unavailable ({error!r})"
    top, unread = [], 0
    for line in lines:
        if len(top) == HOST_TOP:
            break
        try:
            cpu, path = line.split(None, 1)
            cpu = float(cpu)
        except ValueError:
            unread += 1
            continue
        side = "sim" if "RuntimeRoot" in path or "CoreSimulator/Devices" in path else "host"
        top.append(f"{side} {path.rstrip().rsplit('/', 1)[-1]} {cpu:.0f}%")
    found = ", ".join(top) if top else "none listed"
    return found + (f" ({unread} unread)" if unread else "")


def sizes(out):
    """One line per record: how it ended and its size."""
    lines = []
    for path in sorted(Path(out).glob("*.txt")):
        text = path.read_text(encoding="utf-8", errors="replace").rstrip()
        end = text.rsplit("\n", 1)[-1]
        lines.append(f"stall capture check: {path.stem}: {end}, "
                     f"{len(text.splitlines())} lines, {path.stat().st_size / 1024:.0f} KB")
    return lines


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--udid", required=True)
    parser.add_argument("--out", required=True, help="folder that gets one file per record")
    parser.add_argument("--last", type=float, required=True, help="seconds of simulator log to keep")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true",
                      help="report a failed record as a warning and in the job summary")
    mode.add_argument("--require-booted", action="store_true",
                      help="unless the simulator is Booted, capture, boot it again, and fail if that fails")
    parser.add_argument("--no-sim-log", action="store_true", help="with --check, skip the simulator's log")
    parser.add_argument("--note", help="with --require-booted, the file that records a second boot")
    args = parser.parse_args(argv)
    if args.no_sim_log and not args.check:
        parser.error("--no-sim-log goes with --check")
    if args.note and not args.require_booted:
        parser.error("--note goes with --require-booted")
    if args.require_booted:
        status, lines = require_booted(args.udid, args.out, args.last, note=args.note)
        for line in lines:
            print(line)
        summarise([line for line in lines if line.startswith(("::error::", "::warning::"))], "stall capture")
        return status
    try:
        problems = capture(args.udid, args.out, args.last, sim_log=not args.no_sim_log,
                           since_boot=not args.check)
    except OSError as error:
        problems = [f"could not write {args.out}: {error}"]
    if args.check:
        try:
            for line in sizes(args.out):
                print(line)
        except OSError as error:
            problems.append(f"could not read {args.out}: {error}")
    lines = [f"stall capture: {problem} (see {args.out})" for problem in problems]
    for line in lines:
        print(f"::warning::{line}" if args.check else line)
    if args.check:
        summarise(lines, "stall capture")
    return 0


def summarise(lines, name):
    """Adds each line to the job summary, if there is one; `name` heads the
    warning when it cannot."""
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if not (lines and summary):
        return
    try:
        with open(summary, "a", encoding="utf-8") as sink:
            sink.writelines(f"- {line.removeprefix('::error::').removeprefix('::warning::')}\n" for line in lines)
    except OSError as error:
        print(f"::warning::{name}: could not write the job summary: {error}")


if __name__ == "__main__":
    sys.exit(main())
