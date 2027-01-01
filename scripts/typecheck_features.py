#!/usr/bin/env python3
"""Compile WSIEFeatures and its tests, and run them, without Xcode, on Windows or Linux.

    python -I -B scripts/typecheck_features.py --fetch  clone GRDB at Package.swift's version, once
    python -I -B scripts/typecheck_features.py          write the package, then build it
    python -I -B scripts/typecheck_features.py --test   the same, then run the feature tests

It writes a copy of the package under Packages/WSIEKit/.build/typecheck/: the real
sources of every layer, less what scripts/typecheck/cuts.json lists, with the stand-ins
in scripts/typecheck/stand-ins/ in place of Apple's modules, under the kit's own
Package.swift, changed only where it cannot build here. `swift build --build-tests` then
compiles it, and a release build compiles WSIEFeatures again, for its `#else` of `#if DEBUG`.
TourAudit and its tests are built too, on a CGRect with no CoreGraphics additions.

A pass proves that the feature code and its tests agree with the declarations in
WSIEData, WSIEServices and WSIEDesign (names, types, isolation, missing imports). It
proves nothing about an Apple API: the stand-ins are written from memory. Only a Mac
build retires an entry in docs/compile-risk.md. The tests run on the same stand-ins, so
a green run proves the models' own logic and no Apple call. See docs/app-spec.md, 7.4.

Every cut is an entry in cuts.json with its reason. An entry that names a file that is
gone, or that finds nothing to cut, fails the run. GRDB's files are built only if their
bytes match the hash in GRDB_PINS. One run at a time in a worktree. Standard library only;
only --fetch uses the network, and only it runs git.
"""

import argparse
import contextlib
import ctypes
import hashlib
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import strict_json  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
KIT = ROOT / "Packages" / "WSIEKit"
STAND_INS = ROOT / "scripts" / "typecheck" / "stand-ins"
CUTS = ROOT / "scripts" / "typecheck" / "cuts.json"
WORK = KIT / ".build" / "typecheck"
# Short names here and in manifest(): Windows cannot link a path over 260 characters.
PACKAGE = WORK / "p"
GRDB_URL = "https://github.com/groue/GRDB.swift.git"

# For each release, the commit of its tag, since a tag can be moved, and the hash
# (digest) of the files that are built, checked on every use. A new version in Package.swift
# needs both: the commit from `git ls-remote <GRDB_URL> "refs/tags/v<version>*"`, the line
# ending in ^{} if there is one; the hash from the error --fetch then gives.
GRDB_PINS = {"7.11.1": ("b83108d10f42680d78f23fe4d4d80fc88dab3212", "a311c1900c713eeeba79cf886d69f6f5f6cb0cbb964554fe9b68e633d137a7e1")}

LAYERS = ("StrictJSON", "DishCatalogue", "DishEngine", "WSIEData", "WSIEServices", "WSIEDesign", "WSIEFeatures")
# Outside the layers; built, with its tests, on the narrow CGRect in its stand-ins.
AUDIT = "TourAudit"
TESTS = ("WSIEFeaturesTests", "TourAuditTests")
TARGETS = (*LAYERS, AUDIT, *TESTS)
# These import Foundation only (CLAUDE.md), so they get no stand-in for an Apple module.
FOUNDATION_ONLY = ("StrictJSON", "DishCatalogue", "DishEngine", AUDIT, "TourAuditTests")
# The time budget of one test run, without the build. Measured 2026-12-25 with 39 tests: 3 s
# for the whole step in CI's Linux job, 1.6 s of it in the tests; 3 s in the tests on the
# build PC. A run over it is a hang: it is stopped and fails, and nothing runs it again. If
# tests that all pass come near it, find the slow one before raising it. Owner: whoever
# maintains this script; they measure again once the tests of all four features are on main,
# several hundred in place of 39.
TEST_SECONDS = 120
# How long to wait for a killed run to end, which takes milliseconds unless the system holds
# a process. Owner: whoever maintains this script.
STOP_SECONDS = 5
# The second build, for what `#if DEBUG` leaves to its `#else`. Unoptimized, since it is only
# compiled; its warnings are the first build's, already printed. The tests need DEBUG.
RELEASE = ["build", "-c", "release", "-Xswiftc", "-Onone", "-Xswiftc", "-suppress-warnings", "--target", "WSIEFeatures"]
# Asset catalogs need Xcode's actool; the generated manifest does not declare them.
SKIPPED_SUFFIX = ".xcassets"

# Foundation splits its URL loading types into this module off Apple platforms. An import
# too many does no harm.
NETWORKING = re.compile(r"\b(URL(Request|Response|Session|Cache|Protocol|Credential|Authentication|ProtectionSpace)"
                        r"|HTTPURLResponse|HTTPCookie|CachedURLResponse)")

GUIDANCE = """\
typecheck: the build failed. Stand-in or real? For each error above:
  - It names a type or member of this repo (WSIEData, WSIEServices, WSIEDesign, the feature
    itself), a missing import of one of them, or main-actor isolation: real. Fix the code.
    One exception: the name is declared in a file or a passage cuts.json leaves out. Then add
    what the code calls to scripts/typecheck/stand-ins/<layer>/.
  - It says an Apple symbol is missing or takes other arguments: look the symbol up in Apple's
    documentation. If the call is right, add the symbol to scripts/typecheck/stand-ins/, no
    wider than the call needs. If the call is wrong, it is real. Never bend a correct call to
    suit a stand-in.
  - It names CGRect, CGPoint or CGSize in TourAudit or its tests: real. Apple's Foundation alone
    lacks CoreGraphics' additions (docs/compile-risk.md). Read or compare the fields; never
    widen that stand-in.
  - It says a Foundation symbol is missing: this platform's Foundation may lack it. Check
    Apple's documentation, then add it to stand-ins/SwiftUI/, or add a cut with its reason.
  - No error is listed at all: the compiler died (low memory, or another build running; on
    Windows, a known fault of Swift 6.2.4: docs/app-spec.md, 7.4). Run it again on its own.
A new Apple call still needs its entry in docs/compile-risk.md; a pass here does not retire one."""


TEST_GUIDANCE = """\
typecheck: the feature tests failed; the compile is its own check. A failure is real unless
the test reaches an Apple call: a stand-in answers that one, so read it in
scripts/typecheck/stand-ins/ first. Never skip a test to pass this check."""


class CutError(Exception):
    pass


def grdb_version(manifest=None):
    text = manifest if manifest is not None else (KIT / "Package.swift").read_text(encoding="utf-8")
    found = re.findall(r'GRDB\.swift\.git", exact: "([0-9.]+)"', text)
    if len(found) != 1:
        raise CutError(f"expected one exact GRDB version in Package.swift, found {found}")
    return found[0]


def grdb_checkout():
    return WORK / f"GRDB-{grdb_version()}"


def remove(folder):
    """Deletes a clone; git marks its objects read-only, which stops rmtree on Windows."""
    def retry(call, path, _):
        os.chmod(path, 0o700)
        call(path)
    if folder.exists():
        shutil.rmtree(folder, onerror=retry)


def grdb_pin():
    version = grdb_version()
    if version not in GRDB_PINS:
        raise CutError(f"no commit and hash for GRDB {version}; add them to GRDB_PINS")
    return GRDB_PINS[version]


def digest(files):
    """One SHA-256 over every path and its bytes, the same on every system."""
    total = hashlib.sha256()
    for name in sorted(files):
        total.update(f"{name}\0{len(files[name])}\0".encode("utf-8") + files[name])
    return total.hexdigest()


def grdb_sources(checkout):
    """{path in the clone: bytes} for GRDB's own sources and manifest, or an error unless they
    are the pinned ones. It reads the files itself: git would obey the clone's own config,
    index and exclude file, which can hide a change or name a program to run. The caller
    builds these bytes and does not read the files again."""
    paths = [checkout / "Package.swift", *(checkout / "GRDB").rglob("*"), *(checkout / "Sources/GRDBSQLite").rglob("*")]
    files = {p.relative_to(checkout).as_posix(): p.read_bytes() for p in paths if p.is_file()}
    if (found := digest(files)) != grdb_pin()[1]:
        raise CutError(f"{checkout.name} does not hold the files pinned for the version: their hash is {found}. "
                       "A file changed, or the clone is an older one with Windows line endings. "
                       f"Delete the folder {checkout} and run --fetch again")
    return files


def fetch():
    folder = grdb_checkout()
    if folder.is_dir():
        grdb_sources(folder)
        return 0
    commit, _ = grdb_pin()
    # Under another name until the clone is whole, so a broken one is never used.
    partial = folder.with_name(folder.name + ".partial")
    remove(partial)
    # The bytes of the commit, whatever line endings this PC's git is set to write.
    code = subprocess.run(["git", "-c", "advice.detachedHead=false", "-c", "core.longpaths=true",
                           "-c", "core.autocrlf=false", "-c", "core.eol=lf", "clone", "--quiet",
                           "--depth", "1", "--branch", f"v{grdb_version()}", GRDB_URL, str(partial)]).returncode
    if code == 0:
        head = subprocess.run(["git", "-C", str(partial), "rev-parse", "HEAD"],
                              capture_output=True, text=True, check=True).stdout.strip()
        if head != commit:
            raise CutError(f"the tag of GRDB {grdb_version()} is at commit {head}, not {commit}, the one pinned")
        grdb_sources(partial)
        partial.rename(folder)
    return code


@contextlib.contextmanager
def only_run():
    """Holds this worktree's typecheck folder. A second run would change the sources under the
    first one's build, and its tests would meet a program half built or no longer there. The
    system lets go of the lock when the process ends, however it ends."""
    WORK.mkdir(parents=True, exist_ok=True)
    with open(WORK / "lock", "a+b") as file:
        try:
            if os.name == "nt":
                import msvcrt
                msvcrt.locking(file.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl
                fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            raise CutError("another run is using this worktree's typecheck folder; run this again when it ends") from None
        yield


def closing_brace(text, start):
    """The index of the brace that closes the one at `start`, past strings and // comments.
    Forms it cannot read are refused, since a brace inside one would end the cut early."""
    def refuse(form, at):
        raise CutError(f"has {form} in a view body, on line {text.count(chr(10), 0, at) + 1}, "
                       "which closing_brace does not read; write it another way or teach closing_brace")

    depth, i = 0, start
    while i < len(text):
        if text.startswith("//", i):
            i = text.find("\n", i)
            if i < 0:
                break
            continue
        if text.startswith("/*", i):
            refuse("a block comment", i)
        if text.startswith('"""', i):
            refuse("a multi-line string", i)
        if text.startswith(('#"', "#/", "##"), i):
            refuse("a raw string or an extended regex", i)
        if text[i] == "/" and text[i - 1:i + 2] != " / ":
            refuse("a slash that may begin a regex", i)
        c = text[i]
        if c == '"':
            i = closing_quote(text, i, refuse)
        elif c == "{":
            depth += 1
        elif c == "}":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    raise CutError("no closing brace")


def closing_quote(text, start, refuse):
    """The index of the quote that closes the one-line string at `start`."""
    i, parens = start + 1, 0
    while i < len(text) and text[i] != "\n":
        if text[i] == '"':
            if parens:
                refuse("a string inside a string's interpolation", i)
            return i
        if text.startswith("\\(", i) and not parens:
            parens, i = 1, i + 2
            continue
        if text[i] == "\\":
            i += 1
        elif parens:
            parens += {"(": 1, ")": -1}.get(text[i], 0)
        i += 1
    refuse("a string that does not end on its line", start)


VIEW_BODY = re.compile(r"some View( where [^{]*)? \{")


def blank_view_bodies(text):
    out, at = "", 0
    while found := VIEW_BODY.search(text, at):
        end = closing_brace(text, found.end() - 1)
        # Line breaks stay, so an error's line number is the real file's.
        out += text[at:found.end()] + " EmptyView() " + "\n" * text.count("\n", found.end(), end) + "}"
        at = end + 1
    if not at:
        raise CutError("has no view body to blank")
    return out + text[at:]


def apply_cut(entry, text):
    """`text` after `entry`, or None when the file is left out."""
    if entry["cut"] == "file":
        return None
    if entry["cut"] == "view-bodies":
        return blank_view_bodies(text)
    if entry["cut"] == "text":
        start, end = entry["from"], entry.get("upTo")
        if text.count(start) != 1:
            raise CutError(f"holds {start!r} {text.count(start)} times, not once")
        i = text.index(start)
        j = i + len(start) if end is None else text.find(end, i)
        if j < 0:
            raise CutError(f"has no {end!r} after {start!r}")
        return text[:i] + "\n" * text.count("\n", i, j) + text[j:]
    raise CutError(f"has an unknown cut {entry['cut']!r}")


def read_cuts(path=CUTS):
    entries = strict_json.read(path)["cuts"]
    for entry in entries:
        if not entry.get("reason", "").strip():
            raise CutError(f"{entry.get('file')}: no reason given")
    return entries


def folder_of(name):
    return f"Tests/{name}" if name in TESTS else f"Sources/{name}"


def sources(kit=KIT, cuts=None):
    """{path in the generated package: bytes} for the kit's files after the cuts."""
    files, problems = {}, []
    for target in TARGETS:
        for path in sorted((kit / folder_of(target)).rglob("*")):
            if path.is_file() and not any(p.endswith(SKIPPED_SUFFIX) for p in path.parts):
                files[path.relative_to(kit).as_posix()] = path.read_bytes()
    for entry in read_cuts() if cuts is None else cuts:
        name = entry["file"]
        if name not in files:
            problems.append(f"cuts.json names {name}, which " +
                            ("an earlier entry left out" if (kit / name).is_file() else "does not exist"))
            continue
        try:
            text = apply_cut(entry, files[name].decode("utf-8").replace("\r\n", "\n"))
        except CutError as ex:
            problems.append(f"cuts.json: {name} {ex}")
            continue
        if text is None:
            del files[name]
        else:
            files[name] = text.encode("utf-8")
    if problems:
        raise CutError("\n".join(problems) + "\nEach entry in scripts/typecheck/cuts.json must match the source; "
                       "update it, or delete it if the cut is no longer needed.")
    for name, data in files.items():
        if name.endswith(".swift"):
            text = data.decode("utf-8")
            if NETWORKING.search(text):
                # On the first line, so line numbers stay the real file's.
                files[name] = ("import FoundationNetworking; " + text).encode("utf-8")
    return files


def at_real_paths(files, kit=KIT):
    """Each source compiled as the file it was copied from, so an error names that file and
    a test that reads a file next to `#filePath` reads the repo's, not the copy's."""
    return {name: f'#sourceLocation(file: "{(kit / name).as_posix()}", line: 1)\n'.encode("utf-8") + data
            if name.endswith(".swift") else data for name, data in files.items()}


def stand_ins():
    """A folder named like one of TARGETS adds its files to that target; any other is a module."""
    return {f"{folder_of(folder.name)}/{p.relative_to(folder).as_posix()}": p.read_bytes()
            for folder in sorted(STAND_INS.iterdir()) for p in sorted(folder.rglob("*.swift"))}


def manifest(text=None):
    """The kit's own Package.swift, read as on macOS, so each layer's dependencies and
    settings are the real ones. Only what cannot build here is changed: GRDB comes from the
    checkout, asset catalogs go, Apple's modules are the stand-ins, and only TARGETS stay."""
    if text is None:
        text = (KIT / "Package.swift").read_text(encoding="utf-8")
    if text.count("#if ") != 1 or "\n#if os(macOS)\n" not in text:
        raise CutError("Package.swift no longer holds one `#if os(macOS)` and no other `#if`; see manifest")
    text = text.replace("\n#if os(macOS)\n", "\n#if true\n")
    text, found = re.subn(r'\.package\(url: "[^"]*/GRDB\.swift\.git", exact: "[^"]*"\)', '.package(path: "GRDB")', text)
    if found != 1:
        raise CutError(f"Package.swift names the GRDB package {found} times, not once; see manifest")
    # A package on disk goes by its folder's name.
    text = text.replace('package: "GRDB.swift"', 'package: "GRDB"')
    text = re.sub(r'\.process\("[^"]*' + re.escape(SKIPPED_SUFFIX) + r'"\),?', "", text)
    modules = sorted(p.name for p in STAND_INS.iterdir() if p.is_dir() and p.name not in TARGETS)
    # The stand-ins that import another stand-in.
    needs = {"SwiftUI": ["UIKit"], "MapKit": ["SwiftUI"]}
    targets = "\n".join(f"  .target(name: {json.dumps(m)}, dependencies: {json.dumps(needs.get(m, []))})," for m in modules)
    return f"""{text}
// Added by scripts/typecheck_features.py.
package.name = "TC"
package.products = []
package.targets.removeAll {{ !{json.dumps(TARGETS)}.contains($0.name) }}
for target in package.targets where !{json.dumps(FOUNDATION_ONLY)}.contains(target.name) {{
  target.dependencies += {json.dumps(modules)}
}}
package.targets += [
{targets}
]
"""


def grdb_files(clone, windows):
    """The GRDB package to build from grdb_sources' files, less its tests. Windows has no system
    SQLite package, so there GRDB builds against the winsqlite3 in the Windows SDK."""
    files = {f"GRDB/{name}": data for name, data in clone.items()}
    text = clone["Package.swift"].decode("utf-8")
    start, end = text.index("        .testTarget("), text.index("    ],\n    swiftLanguageModes")
    text = text[:start] + text[end:]
    if windows:
        linux = ".when(platforms: [.linux])"
        if linux not in text:
            raise CutError("GRDB's manifest no longer turns WAL snapshots off for Linux; see grdb_files")
        text = text.replace(linux, ".when(platforms: [.linux, .windows])")
        module = "GRDB/Sources/GRDBSQLite/module.modulemap"
        files[module] = files[module].replace(b'link "sqlite3"', b'link "winsqlite3"')
        files["GRDB/Sources/GRDBSQLite/sqlite3.h"] = b"#include <winsqlite/winsqlite3.h>\n"
        shim = "GRDB/Sources/GRDBSQLite/shim.h"
        files[shim] = files[shim].replace(b"#include <sqlite3.h>", b'#include "sqlite3.h"')
    files["GRDB/Package.swift"] = text.encode("utf-8")
    return files


def write_tree(folder, files):
    """Makes `folder` hold exactly `files`, touching only what changed, so an unchanged
    module is not compiled again. SwiftPM's own .build stays."""
    for path in sorted(folder.rglob("*"), reverse=True) if folder.is_dir() else []:
        parts = path.relative_to(folder)
        if parts.parts[0] == ".build":
            continue
        if path.is_file() and parts.as_posix() not in files:
            path.unlink()
        elif path.is_dir() and not any(path.iterdir()):
            path.rmdir()
    for name, data in files.items():
        path = folder / name
        if not path.is_file() or path.read_bytes() != data:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)


class Started:
    """What a test run started, whatever became of the process that started it."""

    def stop(self):
        """Ends all of it. Returns the ids of what is still alive after STOP_SECONDS."""
        deadline = time.monotonic() + STOP_SECONDS
        while (pids := self.alive()) and time.monotonic() < deadline:
            self.kill(pids)
            time.sleep(0.05)
        return pids


class Job(Started):
    """A Windows job object: it holds every process the run starts, also one whose parent has
    ended, which `taskkill /T` misses. Windows kills them all when this script's handle to it
    closes, so also when the script itself is killed."""

    class Limits(ctypes.Structure):  # JOBOBJECT_EXTENDED_LIMIT_INFORMATION
        _fields_ = [("times", ctypes.c_int64 * 2), ("flags", ctypes.c_uint32), ("working_set", ctypes.c_size_t * 2),
                    ("active_processes", ctypes.c_uint32), ("affinity", ctypes.c_size_t),
                    ("priority_and_scheduling", ctypes.c_uint32 * 2), ("io_counters", ctypes.c_uint64 * 6),
                    ("memory", ctypes.c_size_t * 4)]

    class Processes(ctypes.Structure):  # JOBOBJECT_BASIC_PROCESS_ID_LIST
        _fields_ = [("assigned", ctypes.c_uint32), ("listed", ctypes.c_uint32), ("ids", ctypes.c_size_t * 256)]

    PROCESS_LIST, EXTENDED_LIMITS, KILL_ON_CLOSE = 3, 9, 0x2000

    def __init__(self):
        self.windows = ctypes.WinDLL("kernel32", use_last_error=True)
        self.windows.CreateJobObjectW.restype = ctypes.c_void_p
        self.handle = ctypes.c_void_p(self.windows.CreateJobObjectW(None, None))
        limits = self.Limits(flags=self.KILL_ON_CLOSE)
        self.check(self.handle.value)
        self.check(self.windows.SetInformationJobObject(self.handle, self.EXTENDED_LIMITS, ctypes.byref(limits),
                                                        ctypes.sizeof(limits)))

    @staticmethod
    def check(done):
        if not done:
            raise ctypes.WinError(ctypes.get_last_error())

    def start(self, command, **options):
        """Starts `command` suspended, so it is in the job before it can start anything."""
        process = subprocess.Popen(command, creationflags=0x4, **options)  # CREATE_SUSPENDED
        handle = ctypes.c_void_p(int(process._handle))
        try:
            self.check(self.windows.AssignProcessToJobObject(self.handle, handle))
            if ctypes.WinDLL("ntdll").NtResumeProcess(handle):
                raise OSError("Windows did not resume the test run")
        except BaseException:
            process.kill()
            raise
        return process

    def alive(self):
        found = self.Processes()
        self.check(self.windows.QueryInformationJobObject(self.handle, self.PROCESS_LIST, ctypes.byref(found),
                                                          ctypes.sizeof(found), None))
        return list(found.ids[:found.listed])

    def kill(self, _):
        self.check(self.windows.TerminateJobObject(self.handle, 1))

    def close(self):
        self.windows.CloseHandle(self.handle)


class Descendants(Started):
    """The same on Linux: this script takes in every orphan below it, so all that the run
    started stays below this script in the process tree, whatever group or session it began."""

    def __init__(self):
        if ctypes.CDLL(None, use_errno=True).prctl(36, 1, 0, 0, 0):  # PR_SET_CHILD_SUBREAPER
            raise OSError(ctypes.get_errno(), "prctl")

    def start(self, command, **options):
        return subprocess.Popen(command, **options)

    def alive(self):
        # Twice: one reading of /proc can miss a child whose parent ends while it is read.
        return self.below() or self.below()

    def kill(self, pids):
        for pid in pids:
            with contextlib.suppress(ProcessLookupError):
                os.kill(pid, signal.SIGKILL)

    def close(self):
        pass

    @staticmethod
    def below():
        """The processes below this one, from /proc, less those that only wait to be reaped."""
        children = {}
        for stat in Path("/proc").glob("[0-9]*/stat"):
            with contextlib.suppress(FileNotFoundError, ProcessLookupError):
                # The name, in parentheses, may hold spaces: state and parent follow it.
                state, parent = stat.read_text(errors="replace").rpartition(")")[2].split()[:2]
                children.setdefault(int(parent), []).append((int(stat.parent.name), state))
        found, parents = [], [os.getpid()]
        while parents:
            for pid, state in children.get(parents.pop(), []):
                parents.append(pid)
                if state != "Z":
                    found.append(pid)
        return found


def unfinished(events):
    """What a stopped run's event stream says about the tests that had not finished."""
    names, started, ended = {}, [], set()
    for line in events.splitlines():
        try:
            record = json.loads(line)
        except ValueError:  # the line the run was stopped in
            continue
        kind, payload = record["kind"], record["payload"]
        if kind == "test" and payload["kind"] == "function":
            names[payload["id"]] = payload.get("displayName") or payload["name"]
        elif kind == "event" and payload["kind"] == "testStarted":
            started.append(payload["testID"])
        elif kind == "event" and payload["kind"] == "testEnded":
            ended.add(payload["testID"])
    started = [test for test in started if test in names]
    if not started:
        return "No test had started."
    if left := [names[test] for test in started if test not in ended]:
        return "Not finished: " + ", ".join(left)
    return "Every test that started had finished; the run hung after them or before the next."


def run_tests(command, folder, seconds):
    """Runs `command`, a `swift test`, once. Returns None when it passed, else why it did not."""
    # Files, not pipes: a test program that outlives its parent cannot hold a file open on us.
    with tempfile.TemporaryFile() as log, tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as scratch:
        # The test program writes each event here as it happens. What it prints goes through
        # `swift`, which holds it back, so a stopped run's log lacks its last lines.
        events = Path(scratch) / "events.jsonl"
        with contextlib.closing(Job() if os.name == "nt" else Descendants()) as started:
            try:
                process = started.start([*command, "--event-stream-output-path", str(events), "--event-stream-version", "0"],
                                        cwd=folder, stdout=log, stderr=subprocess.STDOUT)
                code = process.wait(timeout=seconds)
            except subprocess.TimeoutExpired:
                code = None
            finally:  # Also on Ctrl-C and SIGTERM, and after a run that ended but left a process.
                if alive := started.stop():
                    print(f"typecheck: the test run left processes that did not end: {', '.join(map(str, alive))}")
        if code is None:
            process.poll()
            left = unfinished(events.read_text(encoding="utf-8", errors="replace") if events.is_file() else "")
        log.seek(0)
        text = log.read().decode("utf-8", "replace")
    print(text)
    if code is None:
        return f"the tests ran past their budget of {seconds} s and were stopped. {left}"
    if code:
        return f"the test run exited {code}"
    if not re.search(r"Test run with [1-9]\d* tests?\b.* passed", text):
        return "the run says no test passed"
    return None


def end_cleanly_on_signals():
    """By default these two end the script at once, and a test run would go on without it."""
    for name in ("SIGTERM", "SIGHUP"):
        if hasattr(signal, name):
            signal.signal(getattr(signal, name), lambda number, _: sys.exit(128 + number))


def main(argv):
    parser = argparse.ArgumentParser(description="Compile WSIEFeatures and its tests without Xcode.")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--fetch", action="store_true", help="clone GRDB at Package.swift's version; build nothing")
    mode.add_argument("--test", action="store_true", help="run the feature tests after the build")
    args = parser.parse_args(argv)
    try:
        with only_run():
            return fetch() if args.fetch else build(args.test)
    except CutError as ex:
        print(f"typecheck: {ex}")
        return 1


def build(test):
    """Writes the package and builds it, then runs its tests if `test`. Returns the exit code."""
    checkout = grdb_checkout()
    if not checkout.is_dir():
        print("typecheck: no GRDB checkout; run python -I -B scripts/typecheck_features.py --fetch")
        return 1
    write_tree(PACKAGE, {**at_real_paths(sources()), **stand_ins(),
                         **grdb_files(grdb_sources(checkout), os.name == "nt"),
                         "Package.swift": manifest().encode("utf-8")})
    swift = [str(ROOT / "scripts" / "swiftw.cmd")] if os.name == "nt" else ["swift"]
    builds = [["build", "--build-tests"]]
    if not test:
        builds.append(RELEASE)
    if any(subprocess.run([*swift, *build], cwd=PACKAGE).returncode for build in builds):
        if test:
            print("typecheck: the tests did not run, since the build before them failed.")
        print(GUIDANCE)
        return 1
    if test and (why := run_tests([*swift, "test", "--skip-build", "--filter", TESTS[0]], PACKAGE, TEST_SECONDS)):
        print(f"typecheck: {why}\n{TEST_GUIDANCE}")
        return 1
    return 0


if __name__ == "__main__":
    # The test run prints symbols a Windows console code page lacks.
    sys.stdout.reconfigure(encoding="utf-8")
    end_cleanly_on_signals()
    sys.exit(main(sys.argv[1:]))
