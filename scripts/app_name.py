#!/usr/bin/env python3
"""The app's public name: one source, every surface written from it or checked against it.

    python scripts/app_name.py           write every surface from Config/name.json
    python scripts/app_name.py --check   CI: write nothing; fail on any problem

Config/name.json holds the App Store name and subtitle, the Home Screen label
and the retired names. To rename the app, edit that file (add the old name to
`retired`), then run this script. It works out every new text first and writes
only if the result has no problem, so a failed run changes nothing.

What fails:
- a field of the source that is malformed, too long, or against Apple's rules;
- a generated value (Info.plist's display name, the listing's name.txt and
  subtitle.txt) or a line in LINES that differs from the source;
- a listing keyword that repeats a word of the name or subtitle;
- a retired name in any tracked file outside INTERNAL;
- the current name or label written out in the app's Swift sources, which must
  read it from the bundle.

A name matches in any capitals, anywhere, through Markdown marks and over a
line break. A retired name that is also an ordinary phrase carries `copy`, the
one exact form that is plain copy; every other form is the name. Parts of an
identifier, address or path (FooBar, foo_bar, foo.app) never match.

Tests: scripts/tests/test_app_name.py.
"""

import argparse
import html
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
LABEL = re.compile(r"(<key>CFBundleDisplayName</key>\s*<string>)([^<]*)(</string>)")

# App Store Connect takes 30 characters for each of the first two. iOS sets no
# limit on the label; a longer one is cut off under the icon.
LIMITS = {"storeName": 30, "subtitle": 30, "homeScreenLabel": 12}
FILLER = re.compile(r"\bapp\b|(?<!-)\bfree\b|[$€£¥]", re.IGNORECASE)
# Characters that would need escaping in Swift, JSON or Markdown.
UNSAFE = re.compile(r'["\\`*_]')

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
MARKUP = {".html", ".plist", ".svg", ".xcprivacy", ".xml"}

# Marks that dress words without being part of them, and the space between two
# words of a name: marks and at most one line break.
MARKS = r"""[*_`~#>/"“”]"""
GAP = rf"(?={MARKS}*\s)(?:{MARKS}|[^\S\n])*\n?(?:{MARKS}|[^\S\n])*"
# A name's edges: no letter or digit, nor one across the joint of an
# identifier, address or path.
BEFORE = r"(?<![^\W_])(?<![^\W_][_./])(?<!@)"
AFTER = r"(?![^\W_])(?![_./@][^\W_])"
SPELLINGS = {"&": "&(?:amp;)?", "<": "(?:<|&lt;)", ">": "(?:>|&gt;)", "'": "(?:['’]|&#39;|&apos;)"}


def plain(text):
    """`text` without marks, entities, curly apostrophes or extra space."""
    return " ".join(re.sub(MARKS, "", html.unescape(text)).replace("’", "'").split())


def words(text):
    return set(re.findall(r"\w+(?:'\w+)*", plain(text).lower()))


def pattern(name):
    """A regex for `name` in any dress; a final question mark is optional."""
    body = GAP.join("".join(SPELLINGS.get(c, re.escape(c)) for c in word)
                    for word in name.replace("’", "'").rstrip("?").split())
    return BEFORE + body + AFTER + (rf"(?:{MARKS}*\?)?" if name.endswith("?") else "")


def retired_problems(retired):
    if not isinstance(retired, list):
        return [f"{SOURCE}: retired must be a list"]
    problems = []
    for entry in retired:
        if not isinstance(entry, dict) or not {"name"} <= set(entry) <= {"name", "copy"} or not all(
                isinstance(value, str) and words(value) for value in entry.values()):
            problems.append(f"{SOURCE}: retired entry {entry!r} needs a name, and may have copy, each with words")
        elif "copy" in entry and (entry["copy"] == entry["name"] or not re.fullmatch(
                pattern(entry["name"]), entry["copy"], re.IGNORECASE)):
            problems.append(f"{SOURCE}: copy {entry['copy']!r} must be {entry['name']!r} in other capitals")
    return problems


def source_problems(source):
    """What is wrong with the source itself."""
    if not isinstance(source, dict) or set(source) != {*LIMITS, "retired"}:
        return [f"{SOURCE}: needs exactly these keys: {', '.join([*LIMITS, 'retired'])}"]
    problems = retired_problems(source["retired"])
    for key, limit in LIMITS.items():
        value = source[key]
        if not isinstance(value, str) or not words(value) or value != " ".join(value.split()):
            problems.append(f"{SOURCE}: {key} is no text, has no words or has stray spaces")
        elif len(value) > limit:
            problems.append(f"{SOURCE}: {key} has {len(value)} characters; the limit is {limit}")
        elif UNSAFE.search(value):
            problems.append(f"{SOURCE}: {key} holds one of \" \\ ` * _")
    if problems:
        return problems
    for key in ("storeName", "subtitle"):
        if FILLER.search(source[key]):
            problems.append(f"{SOURCE}: {key} holds a price or a filler word")
    if shared := words(source["storeName"]) & words(source["subtitle"]):
        problems.append(f"{SOURCE}: the subtitle repeats the name's {', '.join(sorted(shared))}")
    current = {source[key].casefold() for key in ("storeName", "homeScreenLabel")}
    problems += [f"{SOURCE}: {entry['name']!r} is both current and retired"
                 for entry in source["retired"] if entry["name"].casefold() in current]
    return problems


class Names:
    """Finds the current and the retired names in a text."""

    def __init__(self, source):
        copy = {source["storeName"]: None, source["homeScreenLabel"]: None}
        copy |= {entry["name"]: entry.get("copy") for entry in source["retired"]}
        self.retired = {entry["name"] for entry in source["retired"]}
        self.copy = copy
        self.names = sorted(copy, key=len, reverse=True)
        self.regex = re.compile("|".join(f"({pattern(name)})" for name in self.names), re.IGNORECASE)

    def uses(self, text):
        """(match, whether the name is retired) for each use; the longest name wins at a place."""
        for match in self.regex.finditer(text):
            name = self.names[match.lastindex - 1]
            if self.copy[name] is None or plain(match[0]) != plain(self.copy[name]):
                yield match, name in self.retired


def spelled(name, path):
    """The name as a file of this type writes it."""
    suffix = Path(path).suffix
    if suffix in MARKUP:
        return escape(name)
    return name.replace("<", "&lt;") if suffix == ".md" else name


def marked_inside(match):
    """Whether marks split the name, so that replacing it could leave half a pair."""
    return re.search(r'[*_`~"“”]', match[0]) is not None


def internal_entry(path):
    return next((e for e in INTERNAL if path == e or e.endswith("/") and path.startswith(e)), None)


def tracked(root):
    out = subprocess.run(["git", "ls-files", "-z"], cwd=root, capture_output=True, check=True).stdout
    return [path for path in out.decode("utf-8").split("\0") if path]


def read_tree(root, paths):
    """The text of each path that holds UTF-8; the source is left out."""
    tree = {}
    for path in paths:
        if path != SOURCE and (root / path).is_file():
            try:
                tree[path] = (root / path).read_text(encoding="utf-8")
            except UnicodeDecodeError:
                continue
    return tree


def label_of(tree):
    """The display name in Info.plist, or None."""
    found = LABEL.findall(tree.get(PLIST, ""))
    return html.unescape(found[0][1]) if len(found) == 1 else None


def renamed(tree, source):
    """The tree with every surface written from the source."""
    names = Names(source)
    new = dict(tree)
    for path, text in tree.items():
        if internal_entry(path):
            continue
        for match, retired in reversed(list(names.uses(text))):
            if retired and not marked_inside(match):
                text = text[:match.start()] + spelled(source["storeName"], path) + text[match.end():]
        new[path] = text
    new[LISTING + "name.txt"] = source["storeName"] + "\n"
    new[LISTING + "subtitle.txt"] = source["subtitle"] + "\n"
    if PLIST in new:
        new[PLIST] = LABEL.sub(lambda m: m[1] + escape(source["homeScreenLabel"]) + m[3], new[PLIST])
    return new


def forgotten(tree, source):
    """The public names a rename would replace that the source does not retire."""
    known = {source["storeName"], source["homeScreenLabel"], *(entry["name"] for entry in source["retired"])}
    old = {tree.get(LISTING + "name.txt", "").strip(), label_of(tree) or ""}
    return [f"{SOURCE}: the name was {name!r}; add it to retired" for name in sorted(old - known - {""})]


def tree_problems(tree, source):
    """What is wrong with the files, given a sound source."""
    problems = []
    for key, name in (("storeName", "name.txt"), ("subtitle", "subtitle.txt")):
        if tree.get(LISTING + name) != source[key] + "\n":
            problems.append(f"{LISTING}{name}: differs from {SOURCE}; run python scripts/app_name.py")
    try:
        shown = plistlib.loads(tree.get(PLIST, "").encode("utf-8")).get("CFBundleDisplayName")
    except Exception as error:
        shown = f"unreadable: {error}"
    if shown != source["homeScreenLabel"]:
        problems.append(f"{PLIST}: display name is {shown!r}, not {SOURCE}'s; run python scripts/app_name.py")
    for path, templates in LINES.items():
        lines = tree.get(path, "").splitlines()
        for template in templates:
            line = template.format(name=spelled(source["storeName"], path))
            if lines.count(line) != 1:
                problems.append(f"{path}: needs this line once: {line}")
    taken = words(source["storeName"]) | words(source["subtitle"])
    if repeated := taken & words(tree.get(LISTING + "keywords.txt", "")):
        problems.append(f"{LISTING}keywords.txt: repeats {', '.join(sorted(repeated))} from the name or subtitle")
    names = Names(source)
    stale = set(INTERNAL)
    for path, text in tree.items():
        entry = internal_entry(path)
        swift = SWIFT_SOURCES.fullmatch(path)
        for match, retired in names.uses(text):
            where = f"{path}:{text.count(chr(10), 0, match.start()) + 1}"
            if retired and entry:
                stale.discard(entry)
            elif retired:
                hint = "; marks split it, so edit it by hand" if marked_inside(match) else ""
                problems.append(f"{where}: retired name {plain(match[0])!r}{hint}")
            elif swift:
                problems.append(f"{where}: writes out the app's name; read CFBundleDisplayName from the bundle")
    problems += [f"scripts/app_name.py: INTERNAL lists {entry}, which holds no retired name; remove it"
                 for entry in sorted(stale)]
    return problems


def main(argv=None, root=ROOT, paths=None):
    parser = argparse.ArgumentParser(description="Write or check every place that carries the app's name.")
    parser.add_argument("--check", action="store_true", help="write nothing; exit 1 on any problem")
    args = parser.parse_args(argv)
    source = json.loads((root / SOURCE).read_text(encoding="utf-8"))
    problems = source_problems(source)
    if not problems:
        tree = read_tree(root, tracked(root) if paths is None else paths)
        new = tree if args.check else renamed(tree, source)
        problems = tree_problems(new, source) + ([] if args.check else forgotten(tree, source))
    if problems:
        for problem in problems:
            print(f"app_name: {problem}", file=sys.stderr)
        if not args.check:
            print("app_name: wrote nothing", file=sys.stderr)
        return 1
    for path, text in new.items():
        if text != tree.get(path):
            (root / path).write_text(text, encoding="utf-8", newline="\n")
            print(f"wrote {path}")
    print(f"app_name: every surface says {source['storeName']!r}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
