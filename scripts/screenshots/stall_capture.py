"""Records the host's and the simulator's state while the tour is hung,
before watch_tour.py stops xcodebuild (why: DesignDoc.md, section 9).

The records run in three phases, each in its own file under --out: the
cheap host and simulator lists first, so the process list shows the
machine as the hang left it, then a sample of CoreSimulatorService, then
the simulator's log of the processes that launch an app. Each phase is
stopped after its own limit: a simctl call that hangs too is itself a
finding, and the file says so.

    python3 stall_capture.py --udid <udid> --out build/logs/stall-large-light --last 360
    python3 stall_capture.py --udid <udid> --out build/logs/stall-check --last 360 --check

With --check it reports a command that fails or runs out of time as a
warning and in the job summary, and prints each record's time and size;
the tour runs it before every tour so a broken capture shows before a
stall needs it, and so the log's time is measured on the window a stall
reads. A broken command does not fail the job; only this script failing
to run does.
"""

import argparse
import os
import subprocess
import sys
import threading
import time
from pathlib import Path

# Seconds the host and simulator lists get together. The slowest took
# 1.1 s (simctl launchctl list, run 49195618368). Owner: design module;
# raise it when a pre-tour check's list record ran out of time.
LISTS_LIMIT = 20.0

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

# Seconds `host_now` waits for each of sysctl and ps. At 2 s, ps ran out of
# time in 10 of large-dark's 15 host lines in screenshots run 49211540598,
# at load 450 to 600. Owner: design module; raise it if a tour log's host
# lines say either ran out of time.
HOST_NOW_LIMIT = 5.0
# Processes `host_now` names, busiest first. Five covered every process over
# 10% CPU in the pre-tour checks of screenshots run 49195618368. Owner:
# design module; drop the list once the runners' load is explained.
HOST_TOP = 5


def log_predicate():
    names = ", ".join(f'"{name}"' for name in LAUNCH_PROCESSES)
    return f"process IN {{{names}}}"


def phases(udid, last):
    """(seconds, [(file name, command)]) for each phase, in the order they
    run. `last` is the seconds of simulator log to keep, counted from when
    the capture starts: the log runs after the first two phases, so it
    reaches back past their limits too."""
    window = int(last + LISTS_LIMIT + SAMPLE_LIMIT + 2 * STOP_GRACE)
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
        (LOG_LIMIT, [("simulator-log", ["xcrun", "simctl", "spawn", udid, "log", "show", "--last", f"{window}s",
                                        "--style", "compact", "--info", "--predicate", log_predicate()])]),
    ]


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


def capture(udid, out, last, phase_list=None):
    """Runs each phase in turn, its records at once, and returns the
    problems, empty when each exited 0 in time."""
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    problems = []
    for limit, records in (phase_list or phases(udid, last)):
        threads = [threading.Thread(target=run_one, args=(name, command, out, limit, problems))
                   for name, command in records]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
    return sorted(problems)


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
    parser.add_argument("--check", action="store_true",
                        help="report a failed record as a warning and in the job summary")
    args = parser.parse_args(argv)
    try:
        problems = capture(args.udid, args.out, args.last)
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
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if args.check and lines and summary:
        try:
            with open(summary, "a", encoding="utf-8") as sink:
                sink.writelines(f"- {line}\n" for line in lines)
        except OSError as error:
            print(f"::warning::stall capture: could not write the job summary: {error}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
