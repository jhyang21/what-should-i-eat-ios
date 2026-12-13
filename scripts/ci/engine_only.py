#!/usr/bin/env python3
"""Decide whether a pull request may skip the `macos` job in ci.yml.

The fast path is for iteration, not for merging. Only a DRAFT pull request
whose changed files all match .github/engine-paths.txt (its header gives the
pattern rules) skips `macos`. A pull request marked ready for review, any
non-draft pull request, a push and a manual run take the full path, so
nothing reaches main without a full macOS run on its final code (GitHub does
not merge drafts). Any error or doubt also means the full path.

A pull request must not judge itself, so ci.yml runs the base commit's copy
of this script, which reads the base commit's list. A base without them
fails the step, and the full path runs. Even on a draft, these also take the
full path, so a draft's green tick still means what it says:
- a change under ALWAYS_FULL (the list, this script, the workflows);
- a changed path that, or whose folder, differs only by case from another
  tracked path: the macOS checkout folds case, so such a file can land in a
  folder that the list sends to the full path.

  python3 -I -B "$RUNNER_TEMP/engine_only.py" decide

The event's data can be old: a re-run reuses it, and a run can start after
a later event (the pull request marked ready, a new push). So the fast path
also needs the pull request, read live through `gh api`, to still be a
draft with the head SHA the event named. An API error is a full run.

`decide` reads GITHUB_EVENT_NAME, PR_DRAFT (`true` on a draft pull request),
PR_HEAD_SHA, PR_NUMBER, GITHUB_REPOSITORY and GH_TOKEN, runs git in
GITHUB_WORKSPACE, writes `engine_only=true|false` to
$GITHUB_OUTPUT and a note to $GITHUB_STEP_SUMMARY, and always exits 0. On a
pull request, actions/checkout puts HEAD on GitHub's merge commit, so
HEAD^1 is the base and HEAD^1..HEAD is exactly what the pull request
changes (fetch-depth: 2).

check_list() finds a fault if a target that Package.swift declares outside
every `#if` (the Foundation-only ones the `linux` job builds) is neither on
the list nor taken out by name (`!folder/**`, for one that the app or its
tests link), if the list reaches into a target declared inside an `#if`, or
if it names a folder that does not exist. scripts/ci/test_engine_only.py
runs it on the real list and Package.swift.
"""

import os
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

# CI runs a copy of this script from outside the checkout (ci.yml).
REPO = Path(os.environ.get("GITHUB_WORKSPACE") or Path(__file__).resolve().parents[2])
LIST_FILE = ".github/engine-paths.txt"
PACKAGE_DIR = "Packages/WSIEKit"
# Files listed in the job summary; the rest are counted. It only trims the
# summary. Owner: this script.
SHOWN_FILES = 30
# Changes here always take the full path, whatever the list says.
ALWAYS_FULL = (".github/", "scripts/ci/")
SKIPPED = "macOS skipped: draft, engine-only. The full run happens when the PR is marked ready."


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


def base_list() -> str:
    return git("show", f"HEAD^1:{LIST_FILE}")


def tracked_files() -> list[str]:
    out = git("ls-tree", "-r", "-z", "--name-only", "HEAD")
    return [p for p in out.split("\0") if p]


def case_clashes(changed: list[str], tracked: list[str]) -> list[str]:
    """Changed paths that, or whose folders, differ only by case from another
    tracked path or folder."""
    spellings: dict[str, set[str]] = {}
    for path in tracked:
        parts = path.split("/")
        for n in range(1, len(parts) + 1):
            prefix = "/".join(parts[:n])
            spellings.setdefault(prefix.lower(), set()).add(prefix)
    clashes = []
    for path in changed:
        parts = path.split("/")
        if any(len(spellings.get("/".join(parts[:n]).lower(), ())) > 1
               for n in range(1, len(parts) + 1)):
            clashes.append(path)
    return clashes


def live_pull_request() -> tuple[str, str]:
    """(draft, head SHA) of the pull request now, not when the event fired."""
    # Anything but two words raises, and the full path runs.
    draft, sha = subprocess.run(
        ["gh", "api", f"repos/{os.environ['GITHUB_REPOSITORY']}/pulls/{os.environ['PR_NUMBER']}",
         "--jq", ".draft,.head.sha"],
        check=True, capture_output=True, text=True, timeout=60).stdout.split()
    return draft, sha


def decide(event: str, draft: str, head_sha: str, read_live, read_files, read_list,
           read_tracked) -> tuple[bool, str]:
    """(engine_only, Markdown note). Never raises."""
    try:
        if event != "pull_request":
            return False, f"Full run: `{event}` always runs everything."
        if draft != "true":
            return False, ("Full run: the pull request is ready for review. Only a "
                           "draft that changes engine paths alone skips macOS.")
        live_draft, live_sha = read_live()
        if live_draft != "true":
            return False, "Full run: the pull request is no longer a draft."
        if not head_sha or live_sha != head_sha:
            return False, ("Full run: the pull request's head is not the commit this "
                           "run was started for (a re-run, or a later push).")
        patterns = parse_list(read_list())
        files = read_files()
        if not files:
            return False, "Full run: the diff lists no changed file."
        if any(ord(c) < 32 or ord(c) == 127 for f in files for c in f):
            return False, "Full run: a changed path holds a control character."
        own = [f for f in files if f.startswith(ALWAYS_FULL)]
        if own:
            return False, (
                "Full run: a change to the CI files that decide this run never takes "
                "the fast path.\n\n" + bullet_list(own))
        outside = [f for f in files if not is_engine_path(f, patterns)]
        if outside:
            return False, (
                f"Full run: {len(outside)} of {len(files)} changed files "
                f"{'is' if len(outside) == 1 else 'are'} not on `{LIST_FILE}`.\n\n"
                + bullet_list(outside))
        clashes = case_clashes(files, read_tracked())
        if clashes:
            return False, (
                "Full run: a changed path differs only by case from another tracked "
                "path, and the macOS checkout folds case.\n\n" + bullet_list(clashes))
        return True, (
            f"**{SKIPPED}**\n\nEvery changed file matches `{LIST_FILE}`. The other "
            "jobs ran as usual. GitHub counts a job skipped by its `if` as passed."
            "\n\n" + bullet_list(files))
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
    engine_only, note = decide(os.environ.get("GITHUB_EVENT_NAME", ""),
                               os.environ.get("PR_DRAFT", ""),
                               os.environ.get("PR_HEAD_SHA", ""), live_pull_request,
                               changed_files, base_list, tracked_files)
    write("GITHUB_OUTPUT", f"engine_only={'true' if engine_only else 'false'}\n")
    write("GITHUB_STEP_SUMMARY", "## macOS job\n\n" + note + "\n")
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        print(note.split("\n", 1)[0])  # no file names: they could hold `::` commands
    if engine_only:
        print(f"::notice title=macos skipped::{SKIPPED}")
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
