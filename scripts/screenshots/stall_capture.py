"""Records the host's and the simulator's state while the tour is hung,
before watch_tour.py stops xcodebuild (why: DesignDoc.md, section 9).

Every command runs at once, each in its own file under --out, and each is
stopped after LIMIT seconds: a simctl call that hangs too is itself a
finding, and the file says so.

    python3 stall_capture.py --udid <udid> --out build/logs/stall-large-light --last 360
    python3 stall_capture.py --udid <udid> --out build/logs/stall-check --last 10 --check

With --check it reports a command that fails or runs out of time as a
warning and in the job summary; the tour runs it before every tour so a
broken capture shows before a stall needs it. A broken command does not
fail the job; only this script failing to run does.
"""

import argparse
import os
import subprocess
import sys
import threading
import time
from pathlib import Path

# Seconds every command together gets. The simulator log of six minutes is
# the slow one. Owner: design module; raise it when a stall's
# simulator-log file (stall-<config>, not stall-check-<config>, whose log
# is 10 s) says it ran out of time.
LIMIT = 120.0

# Seconds `sample` watches CoreSimulatorService; its report goes to stdout,
# so to the record. Owner: design module; lengthen it when a stall's
# sample shows no thread waiting on the launch.
SAMPLE_SECONDS = 5


def commands(udid, last):
    """(file name, command) for each record. `last` is the seconds of
    simulator log to keep."""
    return [
        ("host-processes", ["ps", "-axo", "pid,ppid,stat,pcpu,pmem,etime,command"]),
        ("host-memory", ["vm_stat"]),
        ("host-load", ["sysctl", "vm.loadavg", "hw.memsize", "hw.ncpu"]),
        ("host-disk", ["df", "-h"]),
        ("simulators", ["xcrun", "simctl", "list", "devices"]),
        ("simulator-jobs", ["xcrun", "simctl", "spawn", udid, "launchctl", "list"]),
        ("simulator-log", ["xcrun", "simctl", "spawn", udid, "log", "show", "--last", f"{int(last)}s",
                           "--style", "compact", "--info"]),
        ("coresimulator-sample", ["sample", "CoreSimulatorService", str(SAMPLE_SECONDS)]),
    ]


def run_one(name, command, out, deadline, problems):
    try:
        record(name, command, out, deadline, problems)
    except Exception as error:  # a record that could not be written still counts
        problems.append(f"{name}: {error}")


def record(name, command, out, deadline, problems):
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
            status = proc.wait(timeout=max(0.0, deadline - time.monotonic()))
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
            sink.write(f"\ndid not finish in {LIMIT:g} s; stopped\n")
            problems.append(f"{name}: did not finish in {LIMIT:g} s")
            return
        sink.write(f"\nexit {status} after {time.monotonic() - began:.1f} s\n")
        if status != 0:
            problems.append(f"{name}: exited {status}")


def capture(udid, out, last, command_list=None):
    """Runs every command at once and returns the problems, empty when each
    exited 0 in time."""
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    deadline = time.monotonic() + LIMIT
    problems = []
    threads = [threading.Thread(target=run_one, args=(name, command, out, deadline, problems))
               for name, command in (command_list or commands(udid, last))]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    return sorted(problems)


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
