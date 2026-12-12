#!/usr/bin/env python3
"""Fail if a tracked file names a sibling product, a person or a local path.

This repo is public. The words it must never carry are stored as SHA-256
hashes of their lowercase form, so this file does not spell them out.

Each file is split into words (camelCase, snake_case and kebab-case are
split too, so "FooKit" yields "foo"). A word matches when its hash, or the
hash of it joined to the next word ("Foo Bar" -> "foobar"), is listed.

  python3 scripts/ci/check-hygiene.py              check every tracked file
  python3 scripts/ci/check-hygiene.py --hash WORD  print the hash to add
  python3 scripts/ci/check-hygiene.py --self-test  check the rules themselves

To guard a new word, add its hash to BLOCKED_WORD_HASHES with a note on the
kind of word it is (never the word itself).
"""

import hashlib
import re
import subprocess
import sys

BLOCKED_WORD_HASHES = {
    # Sibling products.
    "f24cd4eb1e23e04d9edc413c6720678fe2eb2995b33c69f07e9ab552a2570f48",
    "4a32af8684563f6385709790f1877d6cd1f053c18e946dc723a9f7d97131d16e",
    "6fbb6f51310636a4dd3805121d5a983bb920414d37fa1846fffa94cd72877a8b",
    # People.
    "d979885447a413abb6d606a5d0f45c3b7809e6fde2c83f0df3426f1fc9bfed97",
    # Local user names.
    "fc21dc780e2159f189e88072f99270c5e647ed389b2dd751401d6d5825461d1d",
}

# Folders under a user's home that no tracked file should point into. Every
# home-path pattern below uses this one list.
HOME_FOLDERS = r"(?:Documents|Desktop|Downloads|projects|AppData|OneDrive)\b"
# A home variable in sh, PowerShell or cmd spelling: $HOME, ${HOME:-x},
# $env:USERPROFILE, ${env:HOME}, %USERPROFILE%, %HOMEPATH%.
HOME_VAR = (r"(?:\$\{?(?:env:)?(?:HOME|USERPROFILE|HOMEPATH)(?::-[^}]*)?\}?"
            r"|%(?:USERPROFILE|HOMEPATH)%)")

# Local paths. Repo paths are always relative.
BLOCKED_PATTERNS = [
    (re.compile(r"[A-Za-z]:[\\/]+Users[\\/]", re.I), "Windows user path"),
    (re.compile(r"(?<![\w.])/Users/[^/\s]+/"), "macOS user path"),
    (re.compile(r"(?<![\w.])/home/[^/\s]+/"), "Linux home path"),
    (re.compile(r"~[\\/]+" + HOME_FOLDERS, re.I), "home-relative path"),
    # The same folders reached through a home variable; a quote may close
    # the variable or open the folder.
    (re.compile(HOME_VAR + r"""["']?[\\/]+["']?""" + HOME_FOLDERS, re.I),
     "home-variable path"),
    # A real Supabase project ref. Read the URL and ref from an env var or a
    # secret, never a literal.
    (re.compile(r"\b[a-z0-9]{20}\.supabase\.(co|com|in)\b"), "Supabase project URL"),
    (re.compile(r"--project-ref[= ]+[a-z0-9]{20}\b"), "Supabase project ref"),
]

WORD = re.compile(r"[A-Z]+(?![a-z])|[A-Z]?[a-z]+|[0-9]+[a-z]*")


def digest(word: str) -> str:
    return hashlib.sha256(word.lower().encode()).hexdigest()


def tracked_files() -> list[str]:
    out = subprocess.run(
        ["git", "ls-files", "-z"], check=True, capture_output=True
    ).stdout
    return [p for p in out.decode().split("\0") if p]


def check_line(line: str, hashes: set[str] = BLOCKED_WORD_HASHES) -> list[str]:
    found = []
    words = WORD.findall(line)
    for i, w in enumerate(words):
        if digest(w) in hashes:
            found.append(f"blocked word '{w}'")
        if i + 1 < len(words) and digest(w + words[i + 1]) in hashes:
            found.append(f"blocked word '{w}{words[i + 1]}'")
    for pattern, label in BLOCKED_PATTERNS:
        if pattern.search(line):
            found.append(label)
    return found


# One line per pattern label that must be caught, and lines that must pass.
# main() skips this file, so the samples may spell the paths out. A new
# pattern needs a sample here: the self-test fails for a label without one.
MUST_FAIL = [
    ("Windows user path", r"C:\Users\someone\repo"),
    ("Windows user path", "c:/Users/someone/repo"),
    ("macOS user path", "open /Users/someone/repo"),
    ("Linux home path", "cd /home/someone/repo"),
    ("home-relative path", "~/Documents/notes"),
    ("home-relative path", r"~\AppData\Local"),
    ("home-variable path", "$USERPROFILE/Documents/x"),
    ("home-variable path", "${HOME}/projects/x"),
    ("home-variable path", '"$HOME"/Documents/x'),
    ("home-variable path", '$HOME/"Documents"/x'),
    ("home-variable path", "${HOME:-/tmp}/projects"),
    ("home-variable path", "$env:HOME/projects"),
    ("home-variable path", r"${env:USERPROFILE}\Documents"),
    ("home-variable path", r"%USERPROFILE%\AppData\Local"),
    ("home-variable path", r"%USERPROFILE%\OneDrive\Documents"),
    ("home-variable path", r"%HOMEDRIVE%%HOMEPATH%\Desktop"),
    ("home-variable path", r"$env:USERPROFILE\Desktop"),
    ("Supabase project URL", "https://abcdefghij0123456789.supabase.co"),
    ("Supabase project ref", "--project-ref abcdefghij0123456789"),
]
# The word check, tested with a made-up word so no real one is spelled here.
PROBE = "zzqprobe"
PROBE_MUST_FAIL = ["zzqprobe", "ZZQPROBE", "ZzqProbe", "zzq_probe", "zzq-probe kit", "Zzq Probe"]
PROBE_MUST_PASS = ["zzqprobes", "zzq", "probe zzq"]

MUST_PASS = [
    "Packages/WSIEKit/Sources/Users/File.swift",
    "$HOME/.cache/tool",
    "$HOME/Library/Developer/Xcode",
    "$HOMEBREW_PREFIX/projects",
    "$HOME_DIR/projects",
    "https://example.supabase.co",
    "$IOS_SUPABASE_URL/functions/v1/wsie_nearby",
    "--project-ref \"$SUPABASE_PROJECT_REF\"",
]


def self_test() -> int:
    faults = []
    for label, line in MUST_FAIL:
        if label not in check_line(line):
            faults.append(f"not caught as {label}: {line}")
    for line in MUST_PASS:
        found = check_line(line)
        if found:
            faults.append(f"wrongly caught {found}: {line}")
    labels = [label for _, label in BLOCKED_PATTERNS]
    sampled = {label for label, _ in MUST_FAIL}
    for label in labels:
        if labels.count(label) > 1:
            faults.append(f"label '{label}' names more than one pattern")
        if label not in sampled:
            faults.append(f"pattern '{label}' has no MUST_FAIL sample")
    probe = {digest(PROBE)}
    for line in PROBE_MUST_FAIL:
        if not check_line(line, probe):
            faults.append(f"word check missed the probe word in: {line}")
    for line in PROBE_MUST_PASS:
        if check_line(line, probe):
            faults.append(f"word check wrongly caught: {line}")
    for fault in faults:
        print(f"::error::{fault}")
    print("Hygiene self-test " + ("FAILED." if faults else "passed."))
    return 1 if faults else 0


def main() -> int:
    if len(sys.argv) == 3 and sys.argv[1] == "--hash":
        print(digest(sys.argv[2]))
        return 0
    if sys.argv[1:] == ["--self-test"]:
        return self_test()

    problems = 0
    for path in tracked_files():
        if path == "scripts/ci/check-hygiene.py":
            continue
        try:
            data = open(path, "rb").read()
        except (FileNotFoundError, IsADirectoryError):
            continue
        if b"\0" in data:
            continue  # binary
        for what in check_line(path):
            print(f"::error file={path}::{what} in the file path")
            problems += 1
        text = data.decode("utf-8", errors="replace")
        for n, line in enumerate(text.splitlines(), 1):
            for what in check_line(line):
                print(f"::error file={path},line={n}::{what}")
                problems += 1

    if problems:
        print(f"{problems} hygiene problem(s). This repo is public: use roles "
              "('the owner', 'other apps on the team') and relative paths.")
        return 1
    print("Hygiene check passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
