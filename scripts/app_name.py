#!/usr/bin/env python3
"""The app's public name: one source, every surface written from it or checked against it.

    python scripts/app_name.py           write every surface from Config/name.json
    python scripts/app_name.py --check   CI: write nothing; fail on any problem

Config/name.json holds the App Store name and subtitle, the Home Screen label
and the retired names. To rename the app, edit that file (put the old name in
`retired`), then run this script. No other file needs a hand edit.

What fails:
- a field that is empty, too long, or against Apple's naming rules;
- a generated value (Info.plist's display name, the listing's name.txt and
  subtitle.txt) or a line in LINES that differs from the source;
- a retired name used as a name in any tracked file outside INTERNAL;
- the current name written out in the app's Swift sources, which must read it
  from the bundle.

A retired name can also be plain words ("which way home?"), so its
capitals decide (is_plain_copy). Sentence case is copy; Title Case is the name.
If the name is a question, copy must also be a whole question: one that starts
mid-sentence with a capital, or runs on after its question mark, is the name.
Joined forms (FooBar, foo-bar) are identifiers and never match.

Tests: scripts/tests/test_app_name.py.
"""

import argparse
import json
import plistlib
import re
import subprocess
import sys
from pathlib import Path
from xml.sax.saxutils import escape

ROOT = Path(__file__).resolve().parent.parent
SOURCE = "Config/name.json"
PLIST = "App/Info.plist"
LISTING = "fastlane/metadata/en-US/"

# App Store Connect takes 30 characters for each of the first two. iOS sets no
# limit on the label; a longer one is cut off under the icon.
LIMITS = {"storeName": 30, "subtitle": 30, "homeScreenLabel": 12}
STORE_FIELDS = ("storeName", "subtitle")
FILLER = re.compile(r"\bapp\b|(?<!-)\bfree\b|[$€£¥]", re.IGNORECASE)

# Lines that carry the name, each found exactly once in its file.
LINES = {
    "README.md": ("# {name}",),
    "docs/PLAN.md": ("# {name} — native iPhone app: autonomous build plan",),
    "docs/store/privacy-policy.md": (
        "# {name} Privacy Policy",
        'This policy covers the {name} iPhone app ("the app") and the',
    ),
    "docs/store/support.md": ("# {name} Support",),
}

# Tracked paths where a retired name may stay, with the reason. An entry that
# no longer covers one fails, so the list only shrinks.
INTERNAL = {
    "CLAUDE.md": "the owner edits it; remove this entry once it has the current name",
    "design/directions/": "the frozen mockups the owner chose from",
    "scripts/tests/fixtures/": "logs recorded from real runs",
    "supabase/": "comments in server code; no user or reviewer sees them",
}
SWIFT_SOURCES = re.compile(r"(?:App|Packages/[^/]+/Sources)/.*\.swift")

# Spaces, or a line break with the comment or quote marks that start a line.
GAP = r"(?:\s|[#/*>])+"


def load(root=ROOT):
    return json.loads((root / SOURCE).read_text(encoding="utf-8"))


def words(text):
    return set(re.findall(r"\w+", text.lower()))


def field_problems(source):
    """What is wrong with the source itself."""
    expected = {*LIMITS, "retired"}
    if set(source) != expected:
        return [f"{SOURCE}: needs exactly these keys: {', '.join(sorted(expected))}"]
    problems = []
    for key, limit in LIMITS.items():
        value = source[key]
        if not value or value != " ".join(value.split()):
            problems.append(f"{SOURCE}: {key} is empty or has stray spaces")
        if len(value) > limit:
            problems.append(f"{SOURCE}: {key} has {len(value)} characters; the limit is {limit}")
    for key in STORE_FIELDS:
        if FILLER.search(source[key]):
            problems.append(f"{SOURCE}: {key} holds a price or a filler word")
    if shared := words(source["storeName"]) & words(source["subtitle"]):
        problems.append(f"{SOURCE}: the subtitle repeats the name's {', '.join(sorted(shared))}")
    current = {source["storeName"], source["homeScreenLabel"]}
    if reused := current & set(source["retired"]):
        problems.append(f"{SOURCE}: {', '.join(sorted(reused))} is both current and retired")
    return problems


def is_plain_copy(text, start, end, name):
    """Whether text[start:end], which spells `name` in some capitals, is ordinary words."""
    first, *rest = re.findall(r"[^\W_][\w'’]*", text[start:end])
    if any(word != "I" and (word == "i" or word != word.lower()) for word in rest):
        return False
    if first != first.lower():
        if first != first.capitalize() or re.search(r"[\w,][^\S\n]*\n?[^\S\n]*\Z", text[:start]):
            return False
    if name.endswith("?"):
        runs_on = re.match(r"[^\S\n]*\n?[^\S\n]*[a-z]", text[end:])
        return text[end - 1] == "?" and not runs_on
    return True


def retired_uses(text, source):
    """The (start, end) of each place a retired name is used as a name."""
    current = [m.span() for value in (source["storeName"], source["homeScreenLabel"])
               for m in re.finditer(re.escape(value), text)]
    found = []
    for name in source["retired"]:
        spelled = GAP.join(map(re.escape, name.rstrip("?").split()))
        tail = r"\??" if name.endswith("?") else ""
        for m in re.finditer(rf"(?<!\w){spelled}(?!\w){tail}", text, re.IGNORECASE):
            inside = any(a <= m.start() and m.end() <= b for a, b in current)
            if not inside and not is_plain_copy(text, *m.span(), name):
                found.append(m.span())
    return sorted(found)


def rename(text, source):
    """`text` with every retired name replaced by the store name."""
    for start, end in reversed(retired_uses(text, source)):
        text = text[:start] + source["storeName"] + text[end:]
    return text


def tracked(root=ROOT):
    out = subprocess.run(["git", "ls-files", "-z"], cwd=root, capture_output=True, check=True).stdout
    return [path for path in out.decode("utf-8").split("\0") if path]


def texts(root, paths):
    """Each path that holds UTF-8 text, with the text; the source is left out."""
    for path in paths:
        file = root / path
        if path == SOURCE or not file.is_file():
            continue
        try:
            yield path, file.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue


def internal_entry(path):
    return next((e for e in INTERNAL if path == e or e.endswith("/") and path.startswith(e)), None)


def with_label(plist, label):
    """Info.plist's text with its display name set."""
    pattern = r"(<key>CFBundleDisplayName</key>\s*<string>)[^<]*(</string>)"
    text, count = re.subn(pattern, lambda m: m[1] + escape(label) + m[2], plist)
    if count != 1 or plistlib.loads(text.encode("utf-8"))["CFBundleDisplayName"] != label:
        raise SystemExit(f"app_name: {PLIST} needs one CFBundleDisplayName string")
    return text


def generated(root, source):
    """Each generated file's path and right contents."""
    return {
        PLIST: with_label((root / PLIST).read_text(encoding="utf-8"), source["homeScreenLabel"]),
        LISTING + "name.txt": source["storeName"] + "\n",
        LISTING + "subtitle.txt": source["subtitle"] + "\n",
    }


def surface_problems(root, source, paths):
    """What is wrong with the files, given a sound source."""
    problems = []
    for path, right in generated(root, source).items():
        file = root / path
        if not file.is_file() or file.read_text(encoding="utf-8") != right:
            problems.append(f"{path}: differs from {SOURCE}; run python scripts/app_name.py")
    name = source["storeName"]
    for path, templates in LINES.items():
        file = root / path
        lines = file.read_text(encoding="utf-8").splitlines() if file.is_file() else []
        for template in templates:
            if lines.count(template.format(name=name)) != 1:
                problems.append(f"{path}: needs this line once: {template.format(name=name)}")
    stale = set(INTERNAL)
    for path, text in texts(root, paths):
        uses = retired_uses(text, source)
        if entry := internal_entry(path):
            if uses:
                stale.discard(entry)
            continue
        for start, end in uses:
            line = text.count("\n", 0, start) + 1
            problems.append(f"{path}:{line}: retired name {' '.join(text[start:end].split())!r}")
        if SWIFT_SOURCES.fullmatch(path) and name in text:
            problems.append(f"{path}: writes out the app's name; read CFBundleDisplayName from the bundle")
    problems += [f"scripts/app_name.py: INTERNAL lists {entry}, which holds no retired name; remove it"
                 for entry in sorted(stale)]
    return problems


def write(root, source, paths):
    """Write every surface. Returns the paths changed."""
    listed = root / LISTING / "name.txt"
    old = listed.read_text(encoding="utf-8").strip() if listed.is_file() else ""
    if old and old != source["storeName"] and old not in source["retired"]:
        raise SystemExit(f"app_name: the name was {old!r}; add it to `retired` in {SOURCE} first")
    changed = []

    def put(path, text):
        file = root / path
        if not file.is_file() or file.read_text(encoding="utf-8") != text:
            file.write_text(text, encoding="utf-8", newline="\n")
            changed.append(path)

    for path, text in generated(root, source).items():
        put(path, text)
    for path, text in texts(root, paths):
        if not internal_entry(path):
            put(path, rename(text, source))
    return changed


def main(argv=None, root=ROOT, paths=None):
    parser = argparse.ArgumentParser(description="Write or check every place that carries the app's name.")
    parser.add_argument("--check", action="store_true", help="write nothing; exit 1 on any problem")
    args = parser.parse_args(argv)
    source = load(root)
    paths = tracked(root) if paths is None else paths
    problems = field_problems(source)
    if not problems:
        if not args.check:
            for path in write(root, source, paths):
                print(f"wrote {path}")
        problems = surface_problems(root, source, paths)
    for problem in problems:
        print(f"app_name: {problem}", file=sys.stderr)
    if not problems:
        print(f"app_name: every surface says {source['storeName']!r}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
