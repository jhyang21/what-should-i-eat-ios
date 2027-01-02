#!/usr/bin/env python3
"""Decide whether a CI run may skip the `macos` job in ci.yml.

`macos` runs only when it can tell us something new. Two paths skip it;
anything else, and any error or doubt, runs it.

1. Same Apple build inputs (pull requests and push to main). Every tracked
   path is an input of the Apple build or its tests unless
   .github/not-apple-inputs.txt lists it (its header gives the proof for
   each entry). The input key is a hash of the input paths and their
   contents. When `macos` passed on a tree with the same key, and ended in
   the last MAX_AGE, this run skips it, and the job summary links the run
   that vouched. So a docs-only or supabase-only change, a progress commit,
   and the push of a merged up-to-date pull request skip macOS, as long as
   the inputs passed once. The key compares content, not a diff, so a force push
   or a first push needs no special case.

   The `vouch` job writes the record: an artifact named RECORD_PREFIX + key,
   with the commits the run tested. A record counts only if all of these hold
   (find_voucher):
   - its run is a ci.yml run of this repo, not from a fork, and its head
     SHA (set by GitHub, not by the run) is the record's head;
   - that run's `macos` job succeeded, and finished before the record was
     made, so code the job ran cannot have written it;
   - that job finished no longer than MAX_AGE ago. The record's own age does
     not count: a rerun of `vouch` alone makes a new record of an old pass;
   - the tree rebuilt here from the record's commits is the tree the record
     names, and has the same input key under this run's list.
   ALWAYS_FULL (.github/, scripts/ci/) is always in the key, whatever the
   list says, so an equal key means the vouching run ran the same workflows,
   runner, Xcode and XcodeGen choice (.github/macos.env) and scripts as this
   tree holds. So are git's own files (.gitattributes, .gitmodules and the
   like, in any folder: git checkout reads them, and they decide how inputs
   land on disk) and paths with control or non-ASCII characters (the macOS
   checkout may fold or normalize them onto an input's path). A pull request
   that edits ci.yml can make its own run say anything, but its record then
   vouches only for trees that carry the same edit; main reaches such a tree
   only by merging the edit, and then runs that workflow anyway. A change to
   those files is a new key, so it runs macOS at least once.

2. The draft fast path (pull requests only). A DRAFT pull request whose
   changed files all match .github/engine-paths.txt skips `macos`, since the
   `linux` job builds and tests those targets. It is for iteration, not for
   merging: GitHub does not merge drafts, and marking the pull request ready
   starts a run where only path 1 can skip. Even on a draft, these take the
   full path, so a draft's green tick still means what it says:
   - a change under ALWAYS_FULL (the lists, this script, the workflows);
   - a changed path that, or whose folder, differs only by case from another
     tracked path: the macOS checkout folds case, so such a file can land in
     a folder that the list sends to the full path.
   The event's data can be old: a re-run reuses it, and a run can start
   after a later event (the pull request marked ready, a new push). So the
   fast path also needs the pull request, read live through `gh api`, to
   still be a draft with the head SHA the event named.

On a pull request ci.yml runs the base commit's copy of this script, which
reads the base's lists, so a change to these rules does not judge itself by
accident. This is no wall: someone who can push to this repository can edit
the workflow. On a push to main it runs the pushed commit's copy. A base
without them fails the step, and the full path runs. Manual runs always run
everything.

  python3 -I -B "$RUNNER_TEMP/engine_only.py" decide   # the `changes` job
  python3 -I -B scripts/ci/engine_only.py vouch        # the `vouch` job

`decide` reads GITHUB_EVENT_NAME, PR_DRAFT (`true` on a draft), PR_HEAD_SHA,
PR_NUMBER, GITHUB_REPOSITORY and GH_TOKEN, runs git in
GITHUB_WORKSPACE (full history), writes `skip_macos=true|false` to
$GITHUB_OUTPUT and a note to $GITHUB_STEP_SUMMARY, and always exits 0. On a
pull request, actions/checkout puts HEAD on GitHub's merge commit, so HEAD^1
is the base and HEAD^1..HEAD is exactly what the pull request changes.

scripts/ci/tour_record.py holds the screenshot tour to the same record rules,
through a Gate of its own; MACOS below is this script's.

check_list() and gate_faults() check the two lists against Package.swift,
project.yml, the macos job, the .xcconfig files and the Swift files that read
the source tree; scripts/ci/test_engine_only.py runs them on the real files.

Known limits (each costs a macOS run or bounds a risk; none skips on doubt):
- Not in the key: the runner image and the simulator runtime the job picks
  (the newest on the image). GitHub changes them about weekly, so a pass
  vouches for MAX_AGE at most.
- A fork's pull request runs its own ci.yml and can upload many artifacts
  named for main's key. find_voucher looks at the newest CANDIDATES only and
  turns down every fork record, so a flood makes the run full; it cannot
  make one skip.
"""

import hashlib
import io
import json
import os
import posixpath
import re
import subprocess
import sys
import zipfile
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path

# CI runs a copy of this script from outside the checkout (ci.yml).
REPO = Path(os.environ.get("GITHUB_WORKSPACE") or Path(__file__).resolve().parents[2])
LIST_FILE = ".github/engine-paths.txt"
NOT_INPUT_FILE = ".github/not-apple-inputs.txt"
PACKAGE_DIR = "Packages/WSIEKit"
WORKFLOW = ".github/workflows/ci.yml"
# Files listed in the job summary; the rest are counted. It only trims the
# summary. Owner: this script.
SHOWN_FILES = 30
# Changes here always take the full path, whatever the lists say.
ALWAYS_FULL = (".github/", "scripts/ci/")
SKIPPED = "macOS skipped: draft, engine-only. The full run happens when the PR is marked ready."
RECORD_PREFIX = "macos-pass-"
RECORD_FILE = "record.json"
# A pass vouches for this long; ci.yml keeps the record artifact as long.
# It bounds what the key leaves out: the runner image and its simulator
# runtimes, which GitHub changes about weekly. Owner: the repo owner. Shorten
# it if a skipped run ever hides an image break; drop it only if the key comes
# to hold the image version and the simulator runtime.
MAX_AGE = timedelta(days=7)
# Records checked per lookup, newest first; each costs four API calls.
CANDIDATES = 5
# Changing what goes into the key changes this, so old records stop matching.
KEY_VERSION = "apple-inputs-v2"
SHA = re.compile(r"[0-9a-f]{40}")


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
        raise ValueError("the path list has no pattern")
    return patterns


def on_list(path: str, patterns: list[Pattern]) -> bool:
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


def odd_path(path: str) -> bool:
    """A git file (a component starting `.git`, in any case, as the macOS
    checkout folds it: git checkout reads
    .gitattributes in every folder, and it decides how the files below land
    on disk), or a path with control or non-ASCII characters (the macOS
    checkout may fold or normalize it onto another path). Such a path is
    always an input and never takes the fast path."""
    return (not path.isascii() or any(ord(c) < 32 or ord(c) == 127 for c in path)
            or any(part.lower().startswith(".git") for part in path.split("/")))


# --- Git --------------------------------------------------------------------

def git(*args: str) -> str:
    return subprocess.run(["git", *args], cwd=REPO, check=True,
                          capture_output=True, text=True).stdout


def judge() -> str:
    """The commit whose lists decide: the base on a pull request."""
    return "HEAD^1" if os.environ.get("GITHUB_EVENT_NAME") == "pull_request" else "HEAD"


def changed_files() -> list[str]:
    git("rev-parse", "--verify", "--quiet", "HEAD^2")  # fails unless a merge commit
    out = git("diff", "--no-renames", "--name-only", "-z", "HEAD^1", "HEAD")
    return [p for p in out.split("\0") if p]


def tracked_files() -> list[str]:
    return [path for _, _, path in tree_entries("HEAD")]


def tree_entries(treeish: str) -> list[tuple[str, str, str]]:
    """(mode, object SHA, path) of every file in the tree."""
    entries = []
    for record in git("ls-tree", "-r", "-z", "--full-tree", treeish).split("\0"):
        if record:
            meta, path = record.split("\t", 1)
            mode, _kind, sha = meta.split()
            entries.append((mode, sha, path))
    return entries


def git_check(*args: str) -> str | None:
    """git's output, or None when it exits 1 (a plain no). Other errors raise."""
    done = subprocess.run(["git", *args], cwd=REPO, capture_output=True, text=True)
    if done.returncode == 1:
        return None
    if done.returncode != 0:
        raise subprocess.CalledProcessError(done.returncode, ["git", *args], done.stdout,
                                            done.stderr)
    return done.stdout


def need_commit(sha: str) -> None:
    """Fetch a commit (and its history) unless it is here already."""
    if not SHA.fullmatch(sha):
        raise ValueError(f"not a commit SHA: {sha!r}")
    if subprocess.run(["git", "cat-file", "-e", f"{sha}^{{commit}}"], cwd=REPO,
                      capture_output=True).returncode != 0:
        git("fetch", "--no-tags", "--quiet", "origin", sha)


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


# --- The input key ----------------------------------------------------------

@dataclass(frozen=True)
class Gate:
    """A job whose pass one run can carry to a later run, and what its key
    and its records need."""
    workflow: str
    job: str
    events: tuple[str, ...]        # the events whose runs may vouch
    prefix: str                    # of the record artifact's name
    key_version: str
    also: tuple[Pattern, ...] = ()  # inputs, even when the not-an-input list names them


MACOS = Gate(WORKFLOW, "macos", ("pull_request", "push", "workflow_dispatch"), RECORD_PREFIX,
             KEY_VERSION)


def is_input(path: str, patterns: list[Pattern], gate: Gate = MACOS) -> bool:
    return (path.startswith(ALWAYS_FULL) or odd_path(path) or not on_list(path, patterns)
            or on_list(path, gate.also))


def input_key(entries: list[tuple[str, str, str]], patterns: list[Pattern],
              gate: Gate = MACOS) -> str:
    """A hash of the tree's inputs: every path that the list does not name,
    and, whatever the list says, ALWAYS_FULL paths, odd paths (odd_path),
    the gate's own (`also`) and paths that differ only by case from another
    (the macOS checkout folds case)."""
    if any(mode == "120000" for mode, _, _ in entries):
        # A link could point an input at a listed file. None are tracked.
        raise ValueError("the tree holds a symbolic link")
    paths = [path for _, _, path in entries]
    clashes = set(case_clashes(paths, paths))
    digest = hashlib.sha256(f"{gate.key_version}\n".encode())
    for mode, sha, path in entries:
        if path in clashes or is_input(path, patterns, gate):
            digest.update(f"{mode} {sha} {path}\0".encode())
    return digest.hexdigest()


# --- Records ----------------------------------------------------------------

@dataclass(frozen=True)
class Voucher:
    url: str
    ended: str  # when the oldest job of the pass ended (ISO 8601)
    run: int
    head: str
    pull_request: int | None = None  # only a gate whose records name one


def parse_time(text: str) -> datetime:
    return datetime.fromisoformat(text.replace("Z", "+00:00"))


def trusted_run(run: dict, repo: str, gate: Gate = MACOS) -> bool:
    return (run.get("path") == gate.workflow
            and run.get("event") in gate.events
            and (run.get("repository") or {}).get("full_name") == repo
            and (run.get("head_repository") or {}).get("full_name") == repo)


def find_voucher(key: str, patterns: list[Pattern], repo: str, api, read_record,
                 tested_tree, entries_of, now: datetime, gate: Gate = MACOS,
                 accepts=None) -> Voucher | None:
    """The newest run that passed the gate's job on a tree with this input
    key in the last MAX_AGE, or None. The age is the job's, from the time it
    ended, not the record's. `accepts(run, jobs, record)` is the gate's own
    rule, on top of these: it gives the end of the oldest job the pass
    rests on, or None to refuse. Raises on any lookup error."""
    name = gate.prefix + key
    listing = api(f"actions/artifacts?name={name}&per_page=100")
    artifacts = sorted((a for a in listing["artifacts"]
                        if a["name"] == name and not a["expired"]),
                       key=lambda a: a["created_at"], reverse=True)
    for artifact in artifacts[:CANDIDATES]:
        made = parse_time(artifact["created_at"])
        run = api(f"actions/runs/{int(artifact['workflow_run']['id'])}")
        if not trusted_run(run, repo, gate):
            continue
        jobs = api(f"actions/runs/{int(run['id'])}/jobs?filter=latest&per_page=100")["jobs"]
        passed = [j for j in jobs if j["name"] == gate.job]
        if len(passed) != 1 or passed[0]["conclusion"] != "success":
            continue
        ended = parse_time(passed[0]["completed_at"])
        if ended > made or now - ended > MAX_AGE:
            continue
        record = read_record(artifact)
        if record.get("head") != run["head_sha"] or record.get("event") != run["event"]:
            continue
        tree = tested_tree(record)
        if tree is None or tree != record.get("tree"):
            continue
        if input_key(entries_of(tree), patterns, gate) != key:
            continue
        oldest = accepts(run, jobs, record) if accepts else passed[0]["completed_at"]
        if oldest is None:
            continue
        return Voucher(run["html_url"], oldest, run["id"], run["head_sha"],
                       record.get("pull_request"))
    return None


def gh_api(path: str) -> dict:
    out = subprocess.run(["gh", "api", f"repos/{os.environ['GITHUB_REPOSITORY']}/{path}"],
                         check=True, capture_output=True, timeout=60).stdout
    return json.loads(out)


def read_record(artifact: dict) -> dict:
    if artifact["size_in_bytes"] > 10_000:
        raise ValueError(f"record {artifact['id']} is too large")
    data = subprocess.run(
        ["gh", "api", f"repos/{os.environ['GITHUB_REPOSITORY']}/actions/artifacts/"
                      f"{int(artifact['id'])}/zip"],
        check=True, capture_output=True, timeout=60).stdout
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        return json.loads(archive.read(RECORD_FILE))


def tested_tree(record: dict) -> str | None:
    """The tree the record's run tested, rebuilt from its commits: GitHub's
    merge of head into base for a pull request, else head's tree. None if
    the merge has conflicts (GitHub would not have run it), or if the base
    is not in this change's own history: the run's head SHA comes from the
    API, but the record names the base, and the run that wrote the record
    could pick any commit."""
    head = record.get("head") or ""
    need_commit(head)
    if record.get("event") != "pull_request":
        return git("rev-parse", f"{head}^{{tree}}").strip()
    base = record.get("base") or ""
    need_commit(base)
    if git_check("merge-base", "--is-ancestor", base, judge()) is None:
        return None
    merged = git_check("merge-tree", "--write-tree", base, head)
    return None if merged is None else merged.split("\n", 1)[0].strip()


# --- Deciding ---------------------------------------------------------------

class GitHubIO:
    """What decide() reads. Tests pass a fake."""

    def live(self) -> tuple[str, str]:
        """(draft, head SHA) of the pull request now, not when the event fired."""
        # Anything but two words raises, and the full path runs.
        draft, sha = subprocess.run(
            ["gh", "api", f"repos/{os.environ['GITHUB_REPOSITORY']}/pulls/{os.environ['PR_NUMBER']}",
             "--jq", ".draft,.head.sha"],
            check=True, capture_output=True, text=True, timeout=60).stdout.split()
        return draft, sha

    def changed(self) -> list[str]:
        return changed_files()

    def engine_list(self) -> str:
        return git("show", f"HEAD^1:{LIST_FILE}")

    def tracked(self) -> list[str]:
        return tracked_files()

    def gate_list(self) -> str:
        return git("show", f"{judge()}:{NOT_INPUT_FILE}")

    def entries(self) -> list[tuple[str, str, str]]:
        return tree_entries("HEAD")

    def voucher(self, key: str, patterns: list[Pattern]) -> Voucher | None:
        return find_voucher(key, patterns, os.environ["GITHUB_REPOSITORY"], gh_api,
                            read_record, tested_tree, tree_entries,
                            datetime.now(timezone.utc))


def draft_fast_path(head_sha: str, io) -> tuple[bool, str]:
    """(skip, note) for a draft pull request."""
    live_draft, live_sha = io.live()
    if live_draft != "true":
        return False, "The pull request is no longer a draft."
    if not head_sha or live_sha != head_sha:
        return False, ("The pull request's head is not the commit this run was "
                       "started for (a re-run, or a later push).")
    patterns = parse_list(io.engine_list())
    files = io.changed()
    if not files:
        return False, "The diff lists no changed file."
    own = [f for f in files if f.startswith(ALWAYS_FULL)]
    if own:
        return False, ("A change to the CI files that decide this run never takes "
                       "the fast path.\n\n" + bullet_list(own))
    odd = [f for f in files if odd_path(f)]
    if odd:
        return False, ("A changed path is a git file, or holds a control or non-ASCII "
                       "character.\n\n" + bullet_list(odd))
    outside = [f for f in files if not on_list(f, patterns)]
    if outside:
        return False, (f"{len(outside)} of {len(files)} changed files "
                       f"{'is' if len(outside) == 1 else 'are'} not on `{LIST_FILE}`.\n\n"
                       + bullet_list(outside))
    clashes = case_clashes(files, io.tracked())
    if clashes:
        return False, ("A changed path differs only by case from another tracked "
                       "path, and the macOS checkout folds case.\n\n" + bullet_list(clashes))
    return True, (f"**{SKIPPED}**\n\nEvery changed file matches `{LIST_FILE}`. The other "
                  "jobs ran as usual. GitHub counts a job skipped by its `if` as passed."
                  "\n\n" + bullet_list(files))


def same_inputs(io) -> tuple[bool, str]:
    """(skip, note): did `macos` already pass on these Apple build inputs?"""
    patterns = parse_list(io.gate_list())
    key = input_key(io.entries(), patterns)
    voucher = io.voucher(key, patterns)
    if voucher is None:
        return False, (f"Full run: no run in the last {MAX_AGE.days} days passed `macos` "
                       f"on these Apple build inputs (key `{key[:12]}`).")
    return True, (f"**macOS skipped: {voucher.url} passed `macos` on the same Apple "
                  f"build inputs.**\n\nThat job ended {voucher.ended}. Every "
                  f"file that differs from the tree it tested is on `{NOT_INPUT_FILE}` "
                  f"(input key `{key[:12]}`). GitHub counts a job skipped by its `if` "
                  "as passed.\n")


def decide(event: str, draft: str, head_sha: str, io) -> tuple[bool, str]:
    """(skip_macos, Markdown note). Never raises."""
    why_not_fast = ""
    try:
        if event not in ("pull_request", "push"):
            return False, f"Full run: `{event or 'this event'}` always runs everything."
        if event == "pull_request" and draft == "true":
            fast, why = draft_fast_path(head_sha, io)
            if fast:
                return True, why
            why_not_fast = f"\n\nNot the draft fast path: {why}"
        skip, note = same_inputs(io)
        return skip, note + why_not_fast
    except Exception as error:  # noqa: BLE001 — any doubt means the full path
        return False, f"Full run: could not decide ({type(error).__name__}: {error}).{why_not_fast}"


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
    skip, note = decide(os.environ.get("GITHUB_EVENT_NAME", ""), os.environ.get("PR_DRAFT", ""),
                        os.environ.get("PR_HEAD_SHA", ""), GitHubIO())
    write("GITHUB_OUTPUT", f"skip_macos={'true' if skip else 'false'}\n")
    write("GITHUB_STEP_SUMMARY", "## macOS job\n\n" + note + "\n")
    first_line = note.split("\n", 1)[0]  # no file names: they could hold `::` commands
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        print(first_line)
    if skip:
        print(f"::notice title=macos skipped::{first_line.strip('*')}")
    return 0


def run_vouch(gate: Gate = MACOS, **more) -> int:
    """Write the record for this run's tree, with the gate's own fields;
    `vouch` uploads it."""
    event = os.environ["GITHUB_EVENT_NAME"]
    rev = lambda ref: git("rev-parse", "--verify", ref).strip()  # noqa: E731
    record = {"event": event, "tree": rev("HEAD^{tree}"), **more}
    if event == "pull_request":
        record.update(base=rev("HEAD^1"), head=rev("HEAD^2"))
    else:
        record.update(base=None, head=rev("HEAD"))
    patterns = parse_list((REPO / NOT_INPUT_FILE).read_text(encoding="utf-8"))
    record["key"] = input_key(tree_entries("HEAD"), patterns, gate)
    out = Path(os.environ["RUNNER_TEMP"]) / gate.prefix.rstrip("-")
    out.mkdir(parents=True, exist_ok=True)
    (out / RECORD_FILE).write_text(json.dumps(record, indent=2) + "\n", encoding="utf-8")
    write("GITHUB_OUTPUT", f"name={gate.prefix}{record['key']}\npath={out / RECORD_FILE}\n")
    print(f"Recorded {gate.prefix}{record['key']} for tree {record['tree']}.")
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


def missing_folders(patterns: list[Pattern], list_file: str, folder_exists) -> list[str]:
    return [f"{list_file}: {p.text} names {prefix}, which does not exist"
            for p in patterns
            if (prefix := literal_prefix(p)) is not None and not folder_exists(prefix)]


def check_list(patterns: list[Pattern], targets: list[Target], folder_exists) -> list[str]:
    """Faults in the engine list, given Package.swift's targets."""
    faults = []
    excluded = {literal_prefix(p) for p in patterns if p.negated}
    for t in targets:
        folder = f"{PACKAGE_DIR}/{t.folder}"
        listed = on_list(f"{folder}/Probe.swift", patterns)
        if not t.conditional and not listed and folder not in excluded:
            faults.append(f"target {t.name} is declared outside every #if in Package.swift: "
                          f"add {folder}/** to {LIST_FILE}, or !{folder}/** with the "
                          "reason if something built on macOS uses it")
        if t.conditional and listed:
            faults.append(f"{LIST_FILE} lets {folder} skip the macos job, "
                          f"but target {t.name} is declared inside an #if")
    faults += missing_folders(patterns, LIST_FILE, folder_exists)
    for p in patterns:
        prefix = literal_prefix(p)
        if prefix is None or p.negated:
            continue
        for t in targets:
            folder = f"{PACKAGE_DIR}/{t.folder}"
            if t.conditional and (inside(prefix, folder) or inside(folder, prefix)):
                faults.append(f"{LIST_FILE}: {p.text} reaches into {folder}, "
                              f"which belongs to target {t.name} (declared inside an #if)")
    return faults


# --- The not-an-input list ---------------------------------------------------

# The targets DishArtTests and BannedTextCallTests read the source of.
GUARDED_SOURCES = [f"{PACKAGE_DIR}/Sources/{target}/Probe.swift" for target in (
    "StrictJSON", "DishCatalogue", "DishEngine", "WSIESim", "wsie-safety", "wsie-sim", "catalogue-lint")]
# Swift files that read the source tree at test time (through #filePath, or
# through a path another file of the same target makes from it), and what
# each reads. Owner: whoever adds such a test; gate_faults() fails until it is
# entered here, and fails if a path it reads is on the list. A folder read
# whole is entered as a file named Probe in it. docs/app-spec.md says what the
# finder and the test of these entries do not see.
SOURCE_TREE_READERS = {
    f"{PACKAGE_DIR}/Tests/WSIEServicesTests/ContractTests.swift":
        ["supabase/contract.json", f"{PACKAGE_DIR}/Sources/WSIEServices/Probe.swift"],
    f"{PACKAGE_DIR}/Tests/TourAuditTests/AuditLedgerTests.swift":
        ["UITests/AuditWaivers.json", "UITests/AuditBaseline.json", "UITests/AuditComponents.json"],
    f"{PACKAGE_DIR}/Tests/TourAuditTests/StoreShotsTests.swift":
        ["UITests/StoreShots.json"],
    f"{PACKAGE_DIR}/Tests/WSIEFeaturesTests/Shell/StoreShotTests.swift":
        ["UITests/StoreShots.json"],
    f"{PACKAGE_DIR}/Tests/TourAuditTests/TourShardTests.swift":
        ["UITests/TourWeights.json", f"{PACKAGE_DIR}/Tests/TourAuditTests/tour-shard-cases.json"],
    f"{PACKAGE_DIR}/Tests/DishCatalogueTests/LintTests.swift":
        [f"{PACKAGE_DIR}/Catalogue/Probe.json", f"{PACKAGE_DIR}/Catalogue/dishes/Probe.json",
         f"{PACKAGE_DIR}/Tests/Fixtures/lint-cases.json", f"{PACKAGE_DIR}/Tests/Fixtures/dishes/Probe.json"],
    f"{PACKAGE_DIR}/Tests/DishCatalogueTests/RepoJSONReadTests.swift":
        [f"{PACKAGE_DIR}/Sources/Probe.swift", f"{PACKAGE_DIR}/Tests/Probe.swift", "App/Probe.swift",
         "AppTests/Probe.swift", "UITests/Probe.swift"],
    f"{PACKAGE_DIR}/Tests/DishEngineTests/Support.swift":
        [f"{PACKAGE_DIR}/Catalogue/Probe.json", f"{PACKAGE_DIR}/Tests/Fixtures/dishes/Probe.json"],
    f"{PACKAGE_DIR}/Tests/WSIEDesignTests/DesignLogicTests.swift":
        [f"{PACKAGE_DIR}/Sources/DishCatalogue/Resources/catalogue.json"],
    f"{PACKAGE_DIR}/Tests/WSIEDataTests/MigrationTests.swift":
        [f"{PACKAGE_DIR}/Tests/WSIEDataTests/shipped-migrations"],
    f"{PACKAGE_DIR}/Tests/WSIEFeaturesTests/ModuleDependencyTests.swift":
        [f"{PACKAGE_DIR}/Package.swift", f"{PACKAGE_DIR}/Sources/StrictJSON/Probe.swift",
         f"{PACKAGE_DIR}/Sources/DishCatalogue/Probe.swift", f"{PACKAGE_DIR}/Sources/DishEngine/Probe.swift",
         f"{PACKAGE_DIR}/Sources/TourAudit/Probe.swift", f"{PACKAGE_DIR}/Sources/WSIESim/Probe.swift"],
    f"{PACKAGE_DIR}/Tests/WSIESimTests/SafetyTests.swift":
        [f"{PACKAGE_DIR}/safety-gates.json", f"{PACKAGE_DIR}/quality-gates.json",
         f"{PACKAGE_DIR}/Catalogue/Probe.json", f"{PACKAGE_DIR}/Tests/Fixtures/dishes/Probe.json"],
    f"{PACKAGE_DIR}/Tests/DishCatalogueTests/DietTruthTableLintTests.swift":
        [f"{PACKAGE_DIR}/Tests/Fixtures/diet-truth-table.json"],
    f"{PACKAGE_DIR}/Tests/DishCatalogueTests/DishArtTests.swift":
        [f"{PACKAGE_DIR}/Catalogue/Probe.json", f"{PACKAGE_DIR}/Catalogue/dishes/Probe.json", *GUARDED_SOURCES],
    f"{PACKAGE_DIR}/Tests/DishCatalogueTests/JSONTextTests.swift":
        [f"{PACKAGE_DIR}/Catalogue/Probe.json", f"{PACKAGE_DIR}/Catalogue/dishes/Probe.json"],
    f"{PACKAGE_DIR}/Tests/DishCatalogueTests/RecordShapeTests.swift":
        [f"{PACKAGE_DIR}/Catalogue/Probe.json", f"{PACKAGE_DIR}/Catalogue/README.md",
         f"{PACKAGE_DIR}/Catalogue/dishes/Probe.json"],
    f"{PACKAGE_DIR}/Tests/DishCatalogueTests/RepeatedKeyTests.swift":
        [f"{PACKAGE_DIR}/Catalogue/Probe.json", f"{PACKAGE_DIR}/Tests/Fixtures/dishes/Probe.json"],
    f"{PACKAGE_DIR}/Tests/DishCatalogueTests/ShippingTests.swift":
        [f"{PACKAGE_DIR}/Package.swift", f"{PACKAGE_DIR}/Sources/Probe.swift", ".gitignore",
         "project.yml", ".github/workflows/ci.yml"],
    f"{PACKAGE_DIR}/Tests/DishCatalogueTests/TermSpellingTests.swift":
        [f"{PACKAGE_DIR}/Catalogue/Probe.json"],
    f"{PACKAGE_DIR}/Tests/DishCatalogueTests/UnicodeTextTests.swift":
        [f"{PACKAGE_DIR}/Tests/Fixtures/diet-truth-table.json", f"{PACKAGE_DIR}/Catalogue/synonyms.json"],
    f"{PACKAGE_DIR}/Tests/DishCatalogueTests/VocabularyReferenceTests.swift":
        [f"{PACKAGE_DIR}/Catalogue/Probe.json"],
    f"{PACKAGE_DIR}/Tests/DishEngineTests/BannedTextCallTests.swift":
        GUARDED_SOURCES,
    f"{PACKAGE_DIR}/Tests/DishEngineTests/DietTruthTableTests.swift":
        [f"{PACKAGE_DIR}/Tests/Fixtures/diet-truth-table.json"],
    f"{PACKAGE_DIR}/Tests/DishEngineTests/EntryFoldTests.swift":
        [f"{PACKAGE_DIR}/Tests/Fixtures/entry-fold-cases.json"],
    f"{PACKAGE_DIR}/Tests/DishEngineTests/ReasonNameTests.swift":
        [f"{PACKAGE_DIR}/Sources/DishEngine/Probe.swift"],
    f"{PACKAGE_DIR}/Tests/DishEngineTests/ShownPickTests.swift":
        [f"{PACKAGE_DIR}/Sources/DishEngine/Probe.swift"],
    f"{PACKAGE_DIR}/Tests/WSIESimTests/InvariantTests.swift":
        [f"{PACKAGE_DIR}/Catalogue/Probe.json", f"{PACKAGE_DIR}/Catalogue/dishes/Probe.json",
         f"{PACKAGE_DIR}/Tests/Fixtures/dishes/Probe.json"],
}
SWIFT_ROOTS = ("App/", "AppTests/", "UITests/", f"{PACKAGE_DIR}/")
# Names tried inside every source folder (a project.yml `- path:` source or
# a Package.swift target): the build takes in every file there, so none may
# be listed. Other folders the build names are tried with the first only.
PROBE_NAMES = ("Probe.swift", "README.md", "probe.py", "probe.json", "probe.png")
ALWAYS_FULL_PROBES = ("Probe.txt", "Probe.env", "Probe.sh", "Probe.py", "Probe.md",
                      "workflows/Probe.yml")
FILE_PATH = re.compile(r"#file(Path|ID)?\b")
SWIFT_WORDS = r"(?:[\w@]+(?:\(.*?\))? )*"
SWIFT_TYPE = re.compile(rf"^{SWIFT_WORDS}(?:enum|struct|class|actor|extension) (\w+)", re.M)
# A constant or function other files can use, with its first line and the
# lines under it that are further in or that close its parameters. Blank
# lines between them do not end it.
SHARED_DECLARATION = re.compile(
    rf"^(?P<indent> *)(?P<words>{SWIFT_WORDS})(?P<kind>let|var|func) (?P<name>\w+)"
    r"(?P<rest>.*(?:\n(?: *\n)*(?P=indent)(?: +\S|\) ).*)*)", re.M)
SWIFT_EXTENSION = re.compile(rf"^{SWIFT_WORDS}extension (\w+)(.*?)^}}", re.M | re.S)
PATH_TOKEN = re.compile(r"[A-Za-z0-9_.\-/]+")


def strip_hash_comments(text: str) -> str:
    """Drop YAML, shell and Ruby `#` comments (a `#` at a line start or
    after a space)."""
    return "\n".join(re.sub(r"(^|\s)#.*", "", line) for line in text.splitlines())


def macos_job(workflow: str) -> str:
    """The text of the `macos` job in ci.yml."""
    m = re.search(r"^  macos:\n(.*?)(?=^  \S|\Z)", workflow, re.M | re.S)
    if not m:
        raise ValueError(f"{WORKFLOW} has no macos job")
    return m.group(1)


def referenced_paths(text: str, bases: tuple[str, ...]) -> set[str]:
    """Every word of text that could be a path, resolved against each base."""
    found = set()
    for token in PATH_TOKEN.findall(text):
        for base in bases:
            path = posixpath.normpath(posixpath.join(base, token))
            if not path.startswith(".."):
                found.add(path)
    return found


def swift_target(path: str) -> str:
    """The folder whose Swift files share their names: a package target or a root folder."""
    return "/".join(path.split("/")[:4 if path.startswith(f"{PACKAGE_DIR}/") else 1])


def makes_a_path(kind: str, rest: str) -> bool:
    """Whether a Swift declaration that uses a path gives a path or text, or
    is a function that gives bytes: its caller picks the file."""
    stated = re.search(r"->\s*([^{\n]+)" if kind == "func" else r"^:\s*([^={\n]+)", rest)
    if stated:
        return re.search(r"\b(URL|String|Data)\b" if kind == "func" else r"\b(URL|String)\b", stated[1]) is not None
    return kind == "let" and not re.match(r"\s*=\s*try\b", rest)


def shared_paths(text: str, known: set[str]) -> set[str]:
    """The names, as Type.name in a type, that text gives to paths made from
    #filePath or from a known name, for the other files of its target. A
    helper that returns a file's text or Data is one too. docs/app-spec.md
    has the limits and their owner."""
    found = set()
    types = [(m.start(), m.group(1)) for m in SWIFT_TYPE.finditer(text)]
    for m in SHARED_DECLARATION.finditer(text):
        words = set(m["words"].split())
        inside = bool(m["indent"])
        if words & {"private", "fileprivate"} or inside and not words & {"static", "class"}:
            continue
        owner = next((name for at, name in reversed(types) if at < m.start()), "") if inside else ""
        if makes_a_path(m["kind"], m["rest"]) and (
                FILE_PATH.search(m["rest"]) or uses(m["rest"], known | names_inside(owner, known))):
            found.add(f"{owner}.{m['name']}" if owner else m["name"])
    return found


def names_inside(owner: str, known: set[str]) -> set[str]:
    """What code inside the type calls its own known names: `root` and `Self.root` for Paths.root."""
    own = {name.removeprefix(f"{owner}.") for name in known if owner and name.startswith(f"{owner}.")}
    return own | {f"Self.{name}" for name in own}


def uses(text: str, names: set[str]) -> bool:
    return bool(names) and re.search(rf"(?<![\w.])(?:{'|'.join(map(re.escape, sorted(names)))})\b", text) is not None


def source_tree_readers(files: dict[str, str]) -> set[str]:
    """The Swift files that read the source tree: each that names #filePath,
    or a path that a file of its target makes from it."""
    swift = {path: text for path, text in files.items()
             if path.endswith(".swift") and path.startswith(SWIFT_ROOTS)}
    readers = {path for path, text in swift.items() if FILE_PATH.search(text)}
    for target in {swift_target(path) for path in readers}:
        members = {path: text for path, text in swift.items() if swift_target(path) == target}
        known: set[str] = set()
        while new := set().union(*(shared_paths(text, known) for text in members.values())) - known:
            known |= new
        readers |= {path for path, text in members.items() if uses(text, known) or any(
            uses(body, names_inside(owner, known)) for owner, body in SWIFT_EXTENSION.findall(text))}
    return readers


def gate_faults(patterns: list[Pattern], files: dict[str, str], targets: list[Target],
                is_dir, is_file) -> list[str]:
    """Faults in the not-an-input list. files maps the repo paths of
    project.yml, Package.swift, ci.yml, fastlane/*, every tracked .xcconfig
    and every tracked Swift file to their text. A fastlane file the list
    names is data, not a reader."""
    faults = []
    for prefix in ALWAYS_FULL:
        if any(on_list(prefix + name, patterns) for name in ALWAYS_FULL_PROBES):
            faults.append(f"{NOT_INPUT_FILE} names {prefix}, which is always an input")
    readers = {path: (("", PACKAGE_DIR), strip_hash_comments(text))
               for path, text in files.items()
               if path == "project.yml"
               or (path.startswith("fastlane/") and not on_list(path, patterns))}
    readers[WORKFLOW] = (("", PACKAGE_DIR), strip_hash_comments(macos_job(files[WORKFLOW])))
    for path, text in files.items():
        if path.endswith(".xcconfig"):
            readers[path] = ((posixpath.dirname(path),), " ".join(
                re.findall(r'^\s*#include\??\s*"([^"]*)"', text, re.M)))
    package_swift = f"{PACKAGE_DIR}/Package.swift"
    readers[package_swift] = ((PACKAGE_DIR,), " ".join(
        re.findall(r'"([^"]*)"', strip_comments(files[package_swift]))))
    sources = {f"{PACKAGE_DIR}/{t.folder}" for t in targets}
    # A single file under `- path:` holds no others; the readers' loop checks it.
    sources |= {path for path in re.findall(r"^\s*-\s*path:\s*(\S+)", files["project.yml"], re.M)
                if not is_file(path)}
    folders = set(sources)
    for reader, (bases, text) in sorted(readers.items()):
        for path in sorted(referenced_paths(text, bases)):
            if is_dir(path):
                folders.add(path)
            elif (is_file(path) or "/" in path) and on_list(path, patterns):
                faults.append(f"{reader} reads {path}, which {NOT_INPUT_FILE} lists")
    for folder in sorted(folders):
        for name in PROBE_NAMES if folder in sources else PROBE_NAMES[:1]:
            if on_list(f"{folder}/{name}", patterns):
                faults.append(f"the Apple build reads {folder}/, but {NOT_INPUT_FILE} "
                              f"lists {folder}/{name}")
    for path in sorted(source_tree_readers(files) - set(SOURCE_TREE_READERS)):
        faults.append(f"{path} reads the source tree (#filePath, or a path made from it): enter "
                      "it and what it reads in SOURCE_TREE_READERS")
    for reader, reads in SOURCE_TREE_READERS.items():
        for path in reads:
            if on_list(path, patterns):
                faults.append(f"{reader} reads {path}, which {NOT_INPUT_FILE} lists")
    faults += missing_folders(patterns, NOT_INPUT_FILE, is_dir)
    return faults


def main() -> int:
    if sys.argv[1:] == ["decide"]:
        return run_decide()
    if sys.argv[1:] == ["vouch"]:
        return run_vouch()
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main())
