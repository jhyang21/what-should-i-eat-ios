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

It also holds SOURCE_RULES: code patterns that may appear only in named
files, such as reading the system clock outside the one clock type, or
reading user text by the runtime's Unicode rules in WSIEData (the engine's
banned list, read from BannedTextCallTests.swift, plus the store's own
calls and SQL that folds, trims or pattern-matches text). The privacy
manifest declares the UserDefaults reason exactly when that rule allows
UserDefaults in some file (manifest_problems).
"""

import hashlib
import plistlib
import re
import subprocess
import sys
from pathlib import Path
from xml.parsers.expat import ExpatError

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

# The engine's list of calls that read the runtime's Unicode data, compare
# by grapheme cluster or decode bytes in a way that may drop a leading
# U+FEFF. The WSIEData text rule below reads it from there, so the two
# never drift apart.
ENGINE_BANNED_TEXT_CALLS = "Packages/WSIEKit/Tests/DishEngineTests/BannedTextCallTests.swift"


def engine_banned_text_calls() -> list[str]:
    """The `call` strings of `BannedTextCallTests.banned`, unescaped."""
    with open(ENGINE_BANNED_TEXT_CALLS, encoding="utf-8") as f:
        text = f.read()
    # The list ends where the next static list starts.
    start = text.find("static let banned")
    end = text.find("static let ", start + 1)
    if start < 0 or end < 0:
        raise SystemExit(f"{ENGINE_BANNED_TEXT_CALLS}: cannot find `banned` and the list after it")
    calls = re.findall(r'\(\s*"((?:[^"\\]|\\.)*)",\s*"', text[start:end])
    return [re.sub(r"\\(.)", r"\1", c) for c in calls]


TEXT_CALLS = engine_banned_text_calls()
# Swift calls the engine's list does not name that the store must not make
# either: they decode bytes to text by the runtime's rules or compare by
# Character. The store reads text only through GRDB.
STORE_TEXT_CALLS = ["String(decoding:", "String(cString:", "PropertyListDecoder", "starts(with:"]
# SQL, and GRDB's spelling of it, that compares or changes text by rules
# other than scalar for scalar. SQL keywords and function names ignore
# letter case, so these match in any case. Each pattern has the samples it
# must catch. The schema half of the rule is a test on the real database:
# `UserTextTests.schemaIsBinary` fails on any column or index key that is
# not BINARY, however its SQL is spelled.
STORE_TEXT_PATTERNS = {
    # Any collation but BINARY: COLLATE NOCASE or RTRIM, GRDB's
    # `.collate(` and `.collating(`, `DatabaseCollation`, `add(collation:`.
    r"collat(?!e\s+binary\b)": [
        "entry TEXT NOT NULL COLLATE NOCASE UNIQUE", "entry TEXT collate nocase", "ORDER BY entry Collate RTRIM",
        'Column("entry").collating(.nocase)', 'Column("entry").collate(.nocase)', "db.add(collation: c)",
        "let c = DatabaseCollation.unicodeCompare",
    ],
    # Pattern matches: LIKE folds ASCII case; GLOB is its own matcher.
    r"\b(?:like|glob)\b": [
        "WHERE entry LIKE ?", "WHERE entry like ?", "WHERE entry GLOB ?", 'Column("entry").like(text)',
    ],
    # SQLite's case and trim functions.
    r"\b(?:lower|upper|[lr]?trim)\s*\(": [
        "SELECT LOWER(entry)", "SELECT upper (entry)", "WHERE trim(entry) = ?", "LTRIM(entry)",
        "rtrim(entry, ' ')",
    ],
    # The same as Swift properties, the way GRDB writes SQL functions.
    r"\.(?:lowercased|uppercased|trimmed)\b": [
        'Column("entry").lowercased == text', 'Column("entry").uppercased', 'Column("entry").trimmed',
    ],
}

ROOT = Path(__file__).resolve().parents[2]
DATA_SOURCES = "Packages/WSIEKit/Sources/WSIEData/"
# The WSIEData types services may name (WSIEServicesModule.swift): the
# place reference types and the blank rule they hold ids to. Every other
# public WSIEData type (the store, repositories, rows) is the data layer's
# own; services opens no database.
SERVICES_DATA_ALLOWED = ["PlaceRef", "PlaceSource", "TextShape", "WSIEDataModule"]


def data_public_types() -> list[str]:
    """Top-level public type names declared in WSIEData's sources."""
    declaration = re.compile(
        r"(?m)^(?:@\w+(?:\([^)]*\))?\s+)*public\s+(?:final\s+)?(?:struct|enum|class|actor|protocol|typealias)\s+(\w+)")
    names = set()
    for path in sorted((ROOT / DATA_SOURCES).rglob("*.swift")):
        names.update(declaration.findall(path.read_text(encoding="utf-8")))
    return sorted(names)


SERVICES_DATA_FORBIDDEN = [name for name in data_public_types() if name not in SERVICES_DATA_ALLOWED]

# Source rules: (folder, pattern, allowed, message). `folder` is a path
# prefix or a tuple of them. Each Swift file under the folder fails on a
# code line (comments removed) that matches. Each `allowed` entry is
# (file, text, why): with text None the file is exempt; otherwise that
# text is removed from the file's lines before matching. Every entry
# needs its reason. Only `//` comments are removed: a match inside a
# string literal or a `/* */` comment fails too. Reword the line rather
# than teach this file Swift's grammar.
SOURCE_RULES = [
    (
        # The store stamps every row with an injected WallClock, so tests
        # and fixtures control time.
        "Packages/WSIEKit/Sources/WSIEData/",
        # `.now` alone is the inferred `Date.now` (`let t: Date = .now`);
        # `clock.now()` is the injected clock and does not match.
        re.compile(
            r"\bDate\s*(?:\.init)?\s*\(\s*\)|\bDate\.now\b|timeIntervalSinceNow|CFAbsoluteTimeGetCurrent"
            r"|\b(?:Continuous|Suspending)Clock\b|DispatchTime\.now|\bDispatchWallTime\b|systemUptime"
            r"|(?<![\w.])\.now\b(?!\()|\bclock_gettime\b|\bmach_absolute_time\b|\bgettimeofday\b"
            r"|\btime\(nil\)"
        ),
        [("Packages/WSIEKit/Sources/WSIEData/WallClock.swift", None, "the one clock type")],
        "reads the system clock; take the time from the injected WallClock",
    ),
    (
        # The store keeps text the user typed scalar for scalar and compares
        # it as the engine does (UserText.swift, engine-spec "Custom
        # free-text entries"): the engine's banned calls, the store's own
        # (STORE_TEXT_CALLS), and SQL that folds, trims or pattern-matches
        # text (STORE_TEXT_PATTERNS, in any letter case).
        "Packages/WSIEKit/Sources/WSIEData/",
        re.compile("|".join([re.escape(c) for c in TEXT_CALLS + STORE_TEXT_CALLS]
                            + [f"(?i:{p})" for p in STORE_TEXT_PATTERNS])),
        [
            ("Packages/WSIEKit/Sources/WSIEData/", "unicodeScalars.contains(\"", "compares one scalar"),
            ("Packages/WSIEKit/Sources/WSIEData/AppDatabase.swift", "UUID().uuidString.lowercased()",
             "a new row uid: the ASCII hex of a UUID, never user text"),
        ],
        "compares or decodes text with the runtime's rules; keep user text scalar for scalar (UserText)",
    ),
    (
        # Services names only SERVICES_DATA_ALLOWED from the data layer and
        # never GRDB, which it can reach through WSIEData's dependency.
        "Packages/WSIEKit/Sources/WSIEServices/",
        re.compile(r"\bimport\s+(?:\w+\s+)?GRDB\b"
                   + "".join(f"|\\b{name}\\b" for name in SERVICES_DATA_FORBIDDEN)),
        [],
        "uses the data layer beyond " + ", ".join(SERVICES_DATA_ALLOWED) + " or imports GRDB; services opens no database",
    ),
    (
        # User state and ids live in the data layer, so a wipe clears all
        # of it and the install id has one source (app spec D13). The one
        # exception is the data-sharing marker: an "off" the store could not
        # keep, so it cannot live in the store (app spec 2.1, "The
        # data-sharing switch"). UserDefaults is a required-reason API;
        # App/PrivacyInfo.xcprivacy declares CA92.1 for that marker alone.
        # AppStorage and CFPreferences sit on the same defaults.
        # SceneStorage is per-scene state the system keeps outside the data
        # layer, and the iCloud key-value store is another second store.
        # Files written outside the data layer are not checked here (app
        # spec section 5, owner: app shell).
        ("Packages/WSIEKit/Sources/", "App/"),
        re.compile(r"\b(?:UserDefaults|AppStorage|SceneStorage|NSUbiquitousKeyValueStore|CFPreferences\w*)\b"),
        [("Packages/WSIEKit/Sources/WSIEFeatures/Shell/SharingOffMarker.swift", "UserDefaults",
          "keeps a data-sharing off the store could not keep (app spec 2.1); the manifest's CA92.1 reason")],
        "keeps app state in a second store; use the data layer (D13). The privacy manifest's UserDefaults "
        "reason covers SharingOffMarker.swift alone",
    ),
    (
        # The one store outside the data layer is the App Attest key id in
        # the Keychain (D13). The wipe clears it as best effort, and the
        # Keychain outlives an uninstall, so the state carries its install's
        # tag (app spec 2.1, "Install-bound state").
        ("Packages/WSIEKit/Sources/", "App/"),
        re.compile(r"\bSecItem(?:Add|Update|CopyMatching|Delete)\b"),
        [("Packages/WSIEKit/Sources/WSIEServices/Attest/AppAttestClient.swift", None,
          "keeps the App Attest key id, the one Keychain user (D13)")],
        "uses the Keychain outside AppAttestClient.swift; user state goes in the data layer (D13)",
    ),
    (
        # Services keeps state between launches only through a storage
        # protocol the root fills (the rules above keep it off the data
        # layer, defaults and the Keychain). Each such store keeps state of
        # one install, which must carry that install's tag and be dropped on
        # a mismatch (app spec 2.1, "Install-bound state"): a wipe's clear
        # can fail, and the Keychain outlives an uninstall. A new one fails
        # here until it is listed, with how it meets that rule. The check
        # goes by name, so a store protocol not named "...Store" or
        # "...Storing" slips past it.
        "Packages/WSIEKit/Sources/WSIEServices/",
        re.compile(r"\bprotocol\s+\w*(?:Store|Storing)\b"),
        [
            ("Packages/WSIEKit/Sources/WSIEServices/Attest/AppAttestClient.swift",
             "protocol AttestStateStoring", "AttestState carries its install's tag"),
            ("Packages/WSIEKit/Sources/WSIEServices/Telemetry/TelemetryQueueStore.swift",
             "protocol TelemetryQueueStoring", "TelemetryQueueSnapshot carries its install's tag"),
        ],
        "declares a store kept between launches; tag what it keeps with the install and drop it on a "
        "mismatch (app spec 2.1, Install-bound state), then list it here",
    ),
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


def uncommented(line: str) -> str:
    """`line` up to its first `//` outside a string literal."""
    out, in_string, escaped = [], False, False
    for c in line:
        if in_string:
            if escaped:
                escaped = False
            elif c == "\\":
                escaped = True
            elif c == '"':
                in_string = False
        elif c == '"':
            in_string = True
        elif c == "/" and out and out[-1] == "/":
            out.pop()
            break
        out.append(c)
    return "".join(out)


def check_source(path: str, text: str) -> list[tuple[int, str]]:
    found = []
    for folder, pattern, allowed, message in SOURCE_RULES:
        if not path.startswith(folder) or not path.endswith(".swift"):
            continue
        mine = [text for file, text, _ in allowed if path.startswith(file)]
        if None in mine:
            continue
        for n, line in enumerate(text.splitlines(), 1):
            code = uncommented(line)
            for allowed_text in mine:
                code = code.replace(allowed_text, "")
            if pattern.search(code):
                found.append((n, message))
    return found


PRIVACY_MANIFEST = "App/PrivacyInfo.xcprivacy"
DEFAULTS_CATEGORY = "NSPrivacyAccessedAPICategoryUserDefaults"
# Apple's reason for data only the app itself reads and writes; the
# allowed defaults (SharingOffMarker.swift) never leave the phone.
DEFAULTS_REASON = "CA92.1"


def defaults_allowed() -> bool:
    """True when the second-store rule allows UserDefaults in some file."""
    return any(allowed for _, pattern, allowed, _ in SOURCE_RULES if pattern.search("UserDefaults"))


def manifest_problems(data: bytes, defaults_used: bool) -> list[str]:
    """The manifest declares UserDefaults, with DEFAULTS_REASON alone, if
    and only if a source may use it: an API used but not declared fails App
    Review, and one declared but not used claims more than the app does."""
    try:
        manifest = plistlib.loads(data)
    except (ValueError, ExpatError) as error:
        return [f"{PRIVACY_MANIFEST} does not parse: {error}"]
    declared = {entry.get("NSPrivacyAccessedAPIType"): entry.get("NSPrivacyAccessedAPITypeReasons")
                for entry in manifest.get("NSPrivacyAccessedAPITypes", [])}
    reasons = declared.get(DEFAULTS_CATEGORY)
    if defaults_used and reasons != [DEFAULTS_REASON]:
        return [f"{PRIVACY_MANIFEST} must declare {DEFAULTS_CATEGORY} with the one reason {DEFAULTS_REASON}: "
                "the second-store rule allows UserDefaults"]
    if not defaults_used and DEFAULTS_CATEGORY in declared:
        return [f"{PRIVACY_MANIFEST} declares {DEFAULTS_CATEGORY}, but no source may use UserDefaults"]
    return []


def manifest_sample(reason: str | None = None) -> bytes:
    """A manifest for the self-test: UserDefaults with `reason`, or no API."""
    entry = "" if reason is None else (
        f"<dict><key>NSPrivacyAccessedAPIType</key><string>{DEFAULTS_CATEGORY}</string>"
        f"<key>NSPrivacyAccessedAPITypeReasons</key><array><string>{reason}</string></array></dict>")
    return ('<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>'
            f"<key>NSPrivacyAccessedAPITypes</key><array>{entry}</array></dict></plist>").encode()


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

# Code lines each source rule must catch, keyed by a word of the rule's
# message, and lines no rule may catch. The self-test fails for a rule
# without a sample.
DATA = "Packages/WSIEKit/Sources/WSIEData/X.swift"
SERVICES = "Packages/WSIEKit/Sources/WSIEServices/X.swift"
FEATURES = "Packages/WSIEKit/Sources/WSIEFeatures/X.swift"
SOURCE_MUST_FAIL = [
    ("system clock", DATA, "let t: Date = .now"),
    ("system clock", DATA, "let t = Date()"),
    ("system clock", DATA, "let t = Date() // stamped"),
    ("system clock", DATA, "let t = Date.init()"),
    ("system clock", DATA, "let t = Date ( )"),
    ("system clock", DATA, "let w = DispatchWallTime.now()"),
    ("system clock", DATA, "gettimeofday(&tv, nil)"),
    ("runtime's rules", DATA, "let a = name.lowercased() // \"quoted // text\" first"),
    ("runtime's rules", DATA, "let id = UUID().uuidString.lowercased()"),
    ("beyond", SERVICES, "import GRDB"),
    ("beyond", SERVICES, "@testable import GRDB"),
    ("beyond", SERVICES, "import struct GRDB.Row"),
    ("beyond", SERVICES, "let store = try DataStore.onDisk(config: config)"),
    ("beyond", SERVICES, "let meals: SavedMealRepository"),
    ("second store", SERVICES, "let d = UserDefaults.standard"),
    ("second store", "App/X.swift", "let d = UserDefaults.standard"),
    ("second store", FEATURES, "let d = UserDefaults.standard"),
    ("second store", "Packages/WSIEKit/Sources/WSIEFeatures/Shell/SharingOffMarker.swift",
     "@AppStorage(\"seen\") var seen = false"),
    ("second store", FEATURES, "@AppStorage(\"seen\") var seen = false"),
    ("second store", FEATURES, "@SwiftUI.AppStorage(\"seen\") var seen = false"),
    ("second store", FEATURES, "_seen = AppStorage(wrappedValue: false, \"seen\")"),
    ("second store", FEATURES, "@SceneStorage(\"tab\") var tab = 0"),
    ("second store", "App/X.swift", "let kv = NSUbiquitousKeyValueStore.default"),
    ("second store", SERVICES, "let v = CFPreferencesCopyAppValue(key, app)"),
    ("Keychain", SERVICES, "_ = SecItemAdd(insert as CFDictionary, nil)"),
    ("Keychain", FEATURES, "SecItemUpdate(query as CFDictionary, update as CFDictionary)"),
    ("Keychain", "App/X.swift", "SecItemCopyMatching(query as CFDictionary, &item)"),
    ("Keychain", SERVICES, "SecItemDelete(query as CFDictionary)"),
    ("Install-bound", SERVICES, "protocol FavouritesStore: Sendable {"),
    ("Install-bound", SERVICES, "public protocol SearchHistoryStoring {"),
    ("Install-bound", "Packages/WSIEKit/Sources/WSIEServices/Attest/AppAttestClient.swift",
     "protocol AttestKeyStoring: Sendable {"),
] + [("runtime's rules", DATA, f"let x = y{call}z)") for call in TEXT_CALLS + STORE_TEXT_CALLS] + [
    ("runtime's rules", DATA, sample) for samples in STORE_TEXT_PATTERNS.values() for sample in samples]
SOURCE_MUST_PASS = [
    (DATA, "let t = clock.now()"),
    (DATA, "// Date() in a comment"),
    (DATA, "let n = 1 // trimmingCharacters( in a comment"),
    (DATA, "text.unicodeScalars.allSatisfy(UnicodeText.isWhiteSpace)"),
    (DATA, "if value.unicodeScalars.contains(\"\\u{0}\") { throw E() }"),
    (DATA, "entry TEXT NOT NULL UNIQUE COLLATE BINARY CHECK (entry <> '')"),
    (DATA, "ORDER BY entry collate binary"),
    (DATA, "let likely = unlike + globals"),
    (DATA, "let r = range.lowerBound..<range.upperBound"),
    (DATA, "let n = 1 // WHERE entry LIKE ? in a comment"),
    (DATA, "let t = Date(timeIntervalSince1970: seconds)"),
    (SERVICES, "let ref = try PlaceRef(source: PlaceSource.yelp, id: id)"),
    (SERVICES, "guard !TextShape.isBlank(name) else { return nil }"),
    (SERVICES, "static let dependsOn = [DishEngineModule.name, WSIEDataModule.name]"),
    (SERVICES, "// A DataStore in a comment"),
    (SERVICES, "let dataStoreLike = cache"),
    ("Packages/WSIEKit/Sources/WSIEFeatures/X.swift", "let store = try DataStore.onDisk(config: config)"),
    (SERVICES, "// UserDefaults in a comment"),
    (SERVICES, "let s = settings.userDefaultsLike"),
    (SERVICES, "let n = NotUserDefaults()"),
    (SERVICES, "let k = UserDefaultsLike.key"),
    ("Packages/WSIEKit/Tests/WSIEServicesTests/X.swift", "let d = UserDefaults.standard"),
    ("UITests/X.swift", "let d = UserDefaults.standard"),
    ("AppTests/X.swift", "let d = UserDefaults.standard"),
    ("Packages/WSIEKit/Sources/WSIEFeatures/Shell/SharingOffMarker.swift", "private let defaults: UserDefaults?"),
    ("Packages/WSIEKit/Sources/WSIEServices/Attest/AppAttestClient.swift", "_ = SecItemAdd(insert as CFDictionary, nil)"),
    ("Packages/WSIEKit/Sources/WSIEServices/Attest/AppAttestClient.swift", "protocol AttestStateStoring: Sendable {"),
    ("Packages/WSIEKit/Sources/WSIEServices/Telemetry/TelemetryQueueStore.swift",
     "public protocol TelemetryQueueStoring: Sendable {"),
    (SERVICES, "protocol PlaceLookup: Sendable {"),
    (SERVICES, "let store: any TelemetryQueueStoring"),
    ("Packages/WSIEKit/Sources/WSIEFeatures/X.swift", "protocol FavouritesStore {"),
    ("Packages/WSIEKit/Sources/WSIEData/AppDatabase.swift", "UUID().uuidString.lowercased()"),
    ("Packages/WSIEKit/Sources/WSIEData/WallClock.swift", "let t = Date()"),
    ("Packages/WSIEKit/Sources/DishEngine/X.swift", "let t = Date()"),
]
# Calls the engine's list must keep; the WSIEData rule leans on them.
TEXT_CALLS_KEPT = ["lowercased(", "uppercased(", "hasPrefix(", "hasSuffix(", "range(of:",
                   "applyingTransform(", "localizedCompare", "trimmingCharacters(", "String(data:",
                   "JSONDecoder", ".isWhitespace"]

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
    data_types = data_public_types()
    for name in ["DataStore", "AppDatabase"]:
        if name not in data_types:
            faults.append(f"data_public_types() no longer finds {name}; the services allow-list rule reads it")
    for name in SERVICES_DATA_ALLOWED:
        if name not in data_types:
            faults.append(f"SERVICES_DATA_ALLOWED names {name}, which WSIEData does not declare")
    for call in TEXT_CALLS_KEPT:
        if call not in TEXT_CALLS:
            faults.append(f"{ENGINE_BANNED_TEXT_CALLS} no longer bans {call}")
    for folder, _, allowed, message in SOURCE_RULES:
        for file, _, why in allowed:
            if not file.startswith(folder) or not why.strip():
                faults.append(f"source rule '{message}': allowed entry {file} needs a reason and its folder")
    caught = set()
    for word, path, line in SOURCE_MUST_FAIL:
        found = [m for _, m in check_source(path, line) if word in m]
        if not found:
            faults.append(f"source rule '{word}' missed: {line}")
        caught.update(found)
    for pattern, samples in STORE_TEXT_PATTERNS.items():
        own = re.compile(pattern, re.I)
        if not samples:
            faults.append(f"store pattern {pattern} has no sample")
        for sample in samples:
            if not own.search(sample):
                faults.append(f"store pattern {pattern} misses its own sample: {sample}")
    for _, _, _, message in SOURCE_RULES:
        if message not in caught:
            faults.append(f"source rule '{message}' has no SOURCE_MUST_FAIL sample")
    for path, line in SOURCE_MUST_PASS:
        found = check_source(path, line)
        if found:
            faults.append(f"source rule wrongly caught {found}: {path}: {line}")
    for name, data, used, ok in [
        ("declared and used", manifest_sample(DEFAULTS_REASON), True, True),
        ("neither", manifest_sample(), False, True),
        ("used, not declared", manifest_sample(), True, False),
        ("used, another reason", manifest_sample("C56D.1"), True, False),
        ("declared, not used", manifest_sample(DEFAULTS_REASON), False, False),
        ("not a plist", b"<plist", True, False),
    ]:
        if (manifest_problems(data, used) == []) != ok:
            faults.append(f"manifest check got '{name}' wrong")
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
    source_problems = 0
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
        for n, what in check_source(path, text):
            print(f"::error file={path},line={n}::{what}")
            source_problems += 1

    for what in manifest_problems((ROOT / PRIVACY_MANIFEST).read_bytes(), defaults_allowed()):
        print(f"::error file={PRIVACY_MANIFEST}::{what}")
        source_problems += 1

    if problems:
        print(f"{problems} hygiene problem(s). This repo is public: use roles "
              "('the owner', 'other apps on the team') and relative paths.")
    if source_problems:
        print(f"{source_problems} source rule problem(s); see SOURCE_RULES.")
    if problems or source_problems:
        return 1
    print("Hygiene check passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
