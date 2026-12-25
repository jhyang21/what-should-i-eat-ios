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

A pass proves that the feature code and its tests agree with the declarations in
WSIEData, WSIEServices and WSIEDesign (names, types, isolation, missing imports). It
proves nothing about an Apple API: the stand-ins are written from memory. Only a Mac
build retires an entry in docs/compile-risk.md. The tests run on the same stand-ins, so
a green run proves the models' own logic and no Apple call. See docs/app-spec.md, 7.4.

Every cut is an entry in cuts.json with its reason. An entry that names a file that is
gone, or that finds nothing to cut, fails the run. Standard library only; only --fetch
uses the network.
"""

import argparse
import contextlib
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

ROOT = Path(__file__).resolve().parent.parent
KIT = ROOT / "Packages" / "WSIEKit"
STAND_INS = ROOT / "scripts" / "typecheck" / "stand-ins"
CUTS = ROOT / "scripts" / "typecheck" / "cuts.json"
WORK = KIT / ".build" / "typecheck"
# Short names here and in manifest(): Windows cannot link a path over 260 characters.
PACKAGE = WORK / "p"
GRDB_URL = "https://github.com/groue/GRDB.swift.git"

# The commit of each release's tag, beside its version: a tag can be moved, a commit cannot.
# A new version in Package.swift needs its commit here: `git ls-remote <GRDB_URL>
# "refs/tags/v<version>*"`, the line ending in ^{} if there is one.
GRDB_COMMITS = {"7.11.1": "b83108d10f42680d78f23fe4d4d80fc88dab3212"}

LAYERS = ("DishCatalogue", "DishEngine", "WSIEData", "WSIEServices", "WSIEDesign", "WSIEFeatures")
# These import Foundation only (CLAUDE.md), so they get no stand-in.
FOUNDATION_ONLY = ("DishCatalogue", "DishEngine")
TESTS = "WSIEFeaturesTests"
# The time budget of one test run, without the build: main's 39 tests take 3 s on the build
# PC, and a CI runner is several times slower. A run over it is a hang: it is stopped and
# fails, and nothing runs it again. If tests that all pass come near it, find the slow one
# before raising it. Owner: whoever maintains this script.
TEST_SECONDS = 120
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
  - It says a Foundation symbol is missing: this platform's Foundation may lack it. Check
    Apple's documentation, then add it to stand-ins/SwiftUI/, or add a cut with its reason.
  - No error is listed at all: the toolchain stopped (low memory, or another build running).
    Run it again on its own.
A new Apple call still needs its entry in docs/compile-risk.md; a pass here does not retire one."""


TEST_GUIDANCE = """\
typecheck: the feature tests failed; the compile is its own check. A failure is real unless
the test reaches an Apple call: a stand-in answers that one, so read it in
scripts/typecheck/stand-ins/ first. Never skip a test to pass this check."""


class CutError(Exception):
    pass


# What grdb_files copies out of the clone, beside its Package.swift.
GRDB_FOLDERS = ("GRDB", "Sources/GRDBSQLite")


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


def check_grdb(folder):
    """Fails unless `folder` is a clone at the pinned commit, with the files that are built as
    that commit has them."""
    version = grdb_version()
    if version not in GRDB_COMMITS:
        raise CutError(f"no commit for GRDB {version}; add it to GRDB_COMMITS")

    def git(*args):
        run = subprocess.run(["git", "-C", str(folder), *args], capture_output=True, text=True)
        if run.returncode:
            raise CutError(f"git {args[0]} failed in {folder.name}; delete it and run --fetch again:\n{run.stderr.strip()}")
        return run.stdout.strip()
    head = git("rev-parse", "HEAD")
    if head != GRDB_COMMITS[version]:
        raise CutError(f"{folder.name} is at commit {head}, not {GRDB_COMMITS[version]}, the one pinned "
                       "for the version; if the pin is right, delete the folder and run --fetch again")
    if changed := git("status", "--porcelain", "--", *GRDB_FOLDERS, "Package.swift"):
        raise CutError(f"{folder.name} holds changed files; delete it and run --fetch again:\n{changed}")


def fetch():
    folder = grdb_checkout()
    if folder.is_dir():
        check_grdb(folder)
        return 0
    # Under another name until the clone is whole, so a broken one is never used.
    partial = folder.with_name(folder.name + ".partial")
    remove(partial)
    partial.parent.mkdir(parents=True, exist_ok=True)
    code = subprocess.run(["git", "-c", "advice.detachedHead=false", "-c", "core.longpaths=true", "clone", "--quiet",
                           "--depth", "1", "--branch", f"v{grdb_version()}", GRDB_URL, str(partial)]).returncode
    if code == 0:
        check_grdb(partial)
        partial.rename(folder)
    return code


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
    entries = json.loads(path.read_text(encoding="utf-8"))["cuts"]
    for entry in entries:
        if not entry.get("reason", "").strip():
            raise CutError(f"{entry.get('file')}: no reason given")
    return entries


def sources(kit=KIT, cuts=None):
    """{path in the generated package: bytes} for the kit's files after the cuts."""
    files, problems = {}, []
    for folder in [f"Sources/{n}" for n in LAYERS] + [f"Tests/{TESTS}"]:
        for path in sorted((kit / folder).rglob("*")):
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
    """A folder named like a layer adds its files to that layer; any other is a module."""
    return {f"Sources/{p.relative_to(STAND_INS).as_posix()}": p.read_bytes()
            for p in sorted(STAND_INS.rglob("*.swift"))}


def manifest(text=None):
    """The kit's own Package.swift, read as on macOS, so each layer's dependencies and
    settings are the real ones. Only what cannot build here is changed: GRDB comes from the
    checkout, asset catalogs go, Apple's modules are the stand-ins, and only the layers and
    the feature tests stay."""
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
    modules = sorted(p.name for p in STAND_INS.iterdir() if p.is_dir() and p.name not in LAYERS)
    # The stand-ins that import another stand-in.
    needs = {"SwiftUI": ["UIKit"], "MapKit": ["SwiftUI"]}
    targets = "\n".join(f"  .target(name: {json.dumps(m)}, dependencies: {json.dumps(needs.get(m, []))})," for m in modules)
    return f"""{text}
// Added by scripts/typecheck_features.py.
package.name = "TC"
package.products = []
package.targets.removeAll {{ !{json.dumps([*LAYERS, TESTS])}.contains($0.name) }}
for target in package.targets where !{json.dumps(FOUNDATION_ONLY)}.contains(target.name) {{
  target.dependencies += {json.dumps(modules)}
}}
package.targets += [
{targets}
]
"""


def grdb_files(checkout, windows):
    """GRDB's own sources and manifest, less its tests. Windows has no system SQLite
    package, so there GRDB builds against the winsqlite3 in the Windows SDK."""
    files = {}
    for folder in GRDB_FOLDERS:
        for path in sorted((checkout / folder).rglob("*")):
            if path.is_file():
                files[f"GRDB/{path.relative_to(checkout).as_posix()}"] = path.read_bytes()
    text = (checkout / "Package.swift").read_text(encoding="utf-8")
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


def stop(process):
    """Ends the run and everything it started; the test program is a child of `swift`."""
    if os.name == "nt":
        subprocess.run(["taskkill", "/T", "/F", "/PID", str(process.pid)], capture_output=True)
    else:
        # By session, not by process group: SwiftPM may give the test program its own group.
        while pids := session(process.pid):
            for pid in pids:
                with contextlib.suppress(ProcessLookupError):
                    os.kill(pid, signal.SIGKILL)
            time.sleep(0.05)
    process.wait()


def session(leader):
    """The live processes of the session `leader` began, from Linux's /proc."""
    pids = []
    for stat in Path("/proc").glob("[0-9]*/stat"):
        with contextlib.suppress(FileNotFoundError, ProcessLookupError):
            # The name, in parentheses, may hold spaces: state, parent, group, session follow.
            state, _, _, sid = stat.read_text(errors="replace").rpartition(")")[2].split()[:4]
            if int(sid) == leader and state != "Z":
                pids.append(int(stat.parent.name))
    return pids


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
        process = subprocess.Popen([*command, "--event-stream-output-path", str(events), "--event-stream-version", "0"],
                                   cwd=folder, stdout=log, stderr=subprocess.STDOUT, start_new_session=os.name != "nt")
        try:
            code = process.wait(timeout=seconds)
        except subprocess.TimeoutExpired:
            code = None
            stop(process)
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


def main(argv):
    parser = argparse.ArgumentParser(description="Compile WSIEFeatures and its tests without Xcode.")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--fetch", action="store_true", help="clone GRDB at Package.swift's version; build nothing")
    mode.add_argument("--test", action="store_true", help="run the feature tests after the build")
    args = parser.parse_args(argv)
    try:
        if args.fetch:
            return fetch()
        checkout = grdb_checkout()
        if not checkout.is_dir():
            print("typecheck: no GRDB checkout; run python -I -B scripts/typecheck_features.py --fetch")
            return 1
        check_grdb(checkout)
        write_tree(PACKAGE, {**at_real_paths(sources()), **stand_ins(), **grdb_files(checkout, os.name == "nt"),
                             "Package.swift": manifest().encode("utf-8")})
    except CutError as ex:
        print(f"typecheck: {ex}")
        return 1
    swift = [str(ROOT / "scripts" / "swiftw.cmd")] if os.name == "nt" else ["swift"]
    builds = [["build", "--build-tests"]]
    if not args.test:
        builds.append(RELEASE)
    if any(subprocess.run([*swift, *build], cwd=PACKAGE).returncode for build in builds):
        if args.test:
            print("typecheck: the tests did not run, since the build before them failed.")
        print(GUIDANCE)
        return 1
    if args.test and (why := run_tests([*swift, "test", "--skip-build"], PACKAGE, TEST_SECONDS)):
        print(f"typecheck: {why}\n{TEST_GUIDANCE}")
        return 1
    return 0


if __name__ == "__main__":
    # The test run prints symbols a Windows console code page lacks.
    sys.stdout.reconfigure(encoding="utf-8")
    sys.exit(main(sys.argv[1:]))
