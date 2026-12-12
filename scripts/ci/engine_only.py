#!/usr/bin/env python3
"""Decide whether a pull request touches only engine paths.

The list of engine paths is .github/engine-paths.txt (its header gives the
pattern rules). A pull request whose changed files all match it skips the
`macos` job in ci.yml. Anything else takes the full path: a push, a manual
run, a file off the list, an empty diff, or any error at all.

  python3 -I -B scripts/ci/engine_only.py decide

`decide` writes `engine_only=true|false` to $GITHUB_OUTPUT and a note to
$GITHUB_STEP_SUMMARY (stdout when they are unset) and always exits 0. On a
pull request, actions/checkout puts HEAD on GitHub's merge commit, so
HEAD^1..HEAD is exactly what the pull request changes (fetch-depth: 2).

check_list() finds a fault if a target that Package.swift declares outside every `#if`
(the Foundation-only ones the `linux` job builds) is neither on the list
nor taken out by name (`!folder/**`, for one that the app or its tests
link), if the list reaches into a target declared inside an `#if`, or if it
names a folder that does not exist. scripts/ci/test_engine_only.py runs it
on the real list and Package.swift.
"""

import os
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
LIST_FILE = ".github/engine-paths.txt"
PACKAGE_DIR = "Packages/WSIEKit"
SHOWN_FILES = 30  # files listed in the job summary; the rest are counted


# --- Patterns ---------------------------------------------------------------

@dataclass(frozen=True)
class Pattern:
    text: str
    negated: bool
    regex: re.Pattern


def compile_pattern(line: str) -> Pattern:
    negated = line.startswith("!")
    body = line[1:] if negated else line
    if not body or body.startswith("/") or body.endswith("/"):
        raise ValueError(f"bad pattern {line!r}")
    out = []
    i = 0
    while i < len(body):
        if body.startswith("**", i):
            out.append(".*")
            i += 2
        elif body[i] == "*":
            out.append("[^/]*")
            i += 1
        elif body[i] == "?":
            out.append("[^/]")
            i += 1
        else:
            out.append(re.escape(body[i]))
            i += 1
    core = "".join(out)
    # No slash: a file name at any depth.
    regex = f"(?:.*/)?{core}" if "/" not in body else core
    return Pattern(line, negated, re.compile(regex + r"\Z"))


def parse_list(text: str) -> list[Pattern]:
    patterns = [compile_pattern(line.strip()) for line in text.splitlines()
                if line.strip() and not line.strip().startswith("#")]
    if not any(not p.negated for p in patterns):
        raise ValueError("the engine path list has no pattern")
    return patterns


def is_engine_path(path: str, patterns: list[Pattern]) -> bool:
    result = False
    for p in patterns:
        if p.regex.match(path):
            result = not p.negated
    return result


def literal_prefix(pattern: Pattern) -> str | None:
    """The folder a pattern starts in, or None for a file-name pattern."""
    body = pattern.text.lstrip("!")
    if "/" not in body:
        return None
    head = re.split(r"[*?]", body, maxsplit=1)[0]
    return head.rsplit("/", 1)[0] if "/" in head else ""


# --- Deciding ---------------------------------------------------------------

def git(*args: str) -> str:
    return subprocess.run(["git", *args], cwd=REPO, check=True,
                          capture_output=True, text=True).stdout


def changed_files() -> list[str]:
    git("rev-parse", "--verify", "--quiet", "HEAD^2")  # fails unless a merge commit
    out = git("diff", "--no-renames", "--name-only", "-z", "HEAD^1", "HEAD")
    return [p for p in out.split("\0") if p]


def decide(event: str, read_files, list_text: str) -> tuple[bool, str]:
    """(engine_only, Markdown note). Never raises."""
    try:
        if event != "pull_request":
            return False, f"Full run: `{event}` always runs everything."
        patterns = parse_list(list_text)
        files = read_files()
        if not files:
            return False, "Full run: the diff lists no changed file."
        outside = [f for f in files if not is_engine_path(f, patterns)]
        if not outside:
            return True, (
                f"**Engine-only pull request.** All {len(files)} changed files "
                f"match `{LIST_FILE}`, so the `macos` job is skipped (GitHub "
                "counts a job skipped by its `if` as passed). The other jobs "
                "ran as usual; the push to main runs everything.\n\n"
                + bullet_list(files))
        return False, (
            f"Full run: {len(outside)} of {len(files)} changed files are not "
            f"on `{LIST_FILE}`.\n\n" + bullet_list(outside))
    except Exception as error:  # noqa: BLE001 — any doubt means the full path
        return False, f"Full run: could not decide ({type(error).__name__}: {error})."


def bullet_list(files: list[str]) -> str:
    lines = [f"- `{f}`" for f in files[:SHOWN_FILES]]
    if len(files) > SHOWN_FILES:
        lines.append(f"- and {len(files) - SHOWN_FILES} more")
    return "\n".join(lines) + "\n"


def write(env_name: str, text: str) -> None:
    target = os.environ.get(env_name)
    if target:
        with open(target, "a", encoding="utf-8") as fh:
            fh.write(text)
    else:
        sys.stdout.write(text)


def run_decide() -> int:
    try:
        list_text = (REPO / LIST_FILE).read_text(encoding="utf-8")
    except OSError as error:
        list_text = ""
        print(f"::warning::cannot read {LIST_FILE}: {error}")
    engine_only, note = decide(os.environ.get("GITHUB_EVENT_NAME", ""),
                               changed_files, list_text)
    write("GITHUB_OUTPUT", f"engine_only={'true' if engine_only else 'false'}\n")
    write("GITHUB_STEP_SUMMARY", "## macOS job\n\n" + note + "\n")
    if engine_only:
        print("::notice title=macos skipped::Engine-only pull request; see the job summary.")
    return 0


# --- Package.swift ----------------------------------------------------------

@dataclass(frozen=True)
class Target:
    name: str
    folder: str        # relative to the package folder
    conditional: bool  # declared inside an `#if`


TARGET_CALL = re.compile(
    r"\.(target|executableTarget|testTarget|macro|plugin|systemLibrary|binaryTarget)\s*\(")
DEFAULT_ROOT = {"testTarget": "Tests", "plugin": "Plugins"}


def strip_comments(src: str) -> str:
    """Blank out // and /* */ comments, keeping string literals and offsets."""
    out = []
    i = 0
    in_string = False
    while i < len(src):
        c = src[i]
        if in_string:
            out.append(c)
            if c == "\\" and i + 1 < len(src):
                out.append(src[i + 1])
                i += 2
                continue
            if c == '"':
                in_string = False
            i += 1
        elif c == '"':
            in_string = True
            out.append(c)
            i += 1
        elif src.startswith("//", i):
            end = src.find("\n", i)
            end = len(src) if end == -1 else end
            out.append(" " * (end - i))
            i = end
        elif src.startswith("/*", i):
            end = src.find("*/", i + 2)
            if end == -1:
                raise ValueError("unclosed /* comment in Package.swift")
            out.append(re.sub(r"[^\n]", " ", src[i:end + 2]))
            i = end + 2
        else:
            out.append(c)
            i += 1
    return "".join(out)


def top_level_args(src: str, open_paren: int) -> list[str]:
    """The arguments of the call whose `(` is at open_paren."""
    depth = 0
    in_string = False
    args, start = [], open_paren + 1
    for i in range(open_paren, len(src)):
        c = src[i]
        if in_string:
            if c == '"' and src[i - 1] != "\\":
                in_string = False
            continue
        if c == '"':
            in_string = True
        elif c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
            if depth == 0:
                args.append(src[start:i])
                return [a.strip() for a in args if a.strip()]
        elif c == "," and depth == 1:
            args.append(src[start:i])
            start = i + 1
    raise ValueError("unbalanced brackets in Package.swift")


def if_depth_at(src: str, pos: int) -> int:
    depth = 0
    for line in src[:pos].splitlines():
        word = line.strip().split(" ", 1)[0]
        if word == "#if":
            depth += 1
        elif word == "#endif":
            depth -= 1
    return depth


def parse_targets(package_swift: str) -> list[Target]:
    src = strip_comments(package_swift)
    targets = []
    for m in TARGET_CALL.finditer(src):
        kind = m.group(1)
        args = top_level_args(src, m.end() - 1)
        named = {}
        for arg in args:
            label = re.match(r'(name|path)\s*:\s*"([^"]*)"\s*\Z', arg)
            if label:
                named[label.group(1)] = label.group(2)
        if "name" not in named:
            raise ValueError(f"cannot read the name of .{kind}( at offset {m.start()}")
        folder = named.get("path") or f"{DEFAULT_ROOT.get(kind, 'Sources')}/{named['name']}"
        targets.append(Target(named["name"], folder.rstrip("/"), if_depth_at(src, m.start()) > 0))
    if not any(not t.conditional for t in targets):
        raise ValueError("Package.swift declares no target outside an #if")
    return targets


def inside(a: str, b: str) -> bool:
    """True when folder a is folder b or inside it ("" is the repo root)."""
    return b == "" or a == b or a.startswith(b + "/")


def check_list(patterns: list[Pattern], targets: list[Target], folder_exists) -> list[str]:
    """Faults in the list, given Package.swift's targets."""
    faults = []
    excluded = {literal_prefix(p) for p in patterns if p.negated}
    for t in targets:
        folder = f"{PACKAGE_DIR}/{t.folder}"
        listed = is_engine_path(f"{folder}/Probe.swift", patterns)
        if not t.conditional and not listed and folder not in excluded:
            faults.append(f"target {t.name} is declared outside every #if in Package.swift: "
                          f"add {folder}/** to {LIST_FILE}, or !{folder}/** with the "
                          "reason if something built on macOS uses it")
        if t.conditional and listed:
            faults.append(f"{LIST_FILE} lets {folder} skip the macos job, "
                          f"but target {t.name} is declared inside an #if")
    for p in patterns:
        prefix = literal_prefix(p)
        if prefix is None:
            continue
        if not folder_exists(prefix):
            faults.append(f"{LIST_FILE}: {p.text} names {prefix}, which does not exist")
        if p.negated:
            continue
        for t in targets:
            folder = f"{PACKAGE_DIR}/{t.folder}"
            if t.conditional and (inside(prefix, folder) or inside(folder, prefix)):
                faults.append(f"{LIST_FILE}: {p.text} reaches into {folder}, "
                              f"which belongs to target {t.name} (declared inside an #if)")
    return faults


def main() -> int:
    if sys.argv[1:] == ["decide"]:
        return run_decide()
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main())
