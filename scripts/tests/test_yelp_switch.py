"""The Yelp switch (docs/app-spec.md, 2.1): one place sets it, one place reads it, and the
store texts and the privacy manifest say what the shipped value does.
Run: python -m unittest discover -s scripts/tests"""

import plistlib
import re
import subprocess
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
SETTING = "YELP_PROVIDER_ENABLED"
INFO_KEY = "YelpProviderEnabled"
CONFIG = "Config/App.xcconfig"
INFO = "App/Info.plist"
COMPOSITION_ROOT = "App/AppEnvironment.swift"
MANIFEST = "App/PrivacyInfo.xcprivacy"
ANSWERS = "docs/store/app-privacy-answers.md"
DESCRIPTION = "fastlane/metadata/en-US/description.txt"
# Each names Yelp exactly when the app may ask it.
PUBLIC_TEXTS = (
    "docs/store/privacy-policy.md",
    "docs/store/support.md",
    "fastlane/metadata/review_information/notes.txt",
)
# Yelp makes the app collect these: (the manifest's type, the answers table's row).
YELP_TYPES = (
    ("NSPrivacyCollectedDataTypePreciseLocation", "Location > Precise Location"),
    ("NSPrivacyCollectedDataTypeSearchHistory", "Search History"),
)
# What can set a build setting or read the key; "" is the Fastfile and its like.
CODE_SUFFIXES = {".swift", ".xcconfig", ".plist", ".yml", ".yaml", ".sh", ".py", ".rb", ".json", ""}


def read_repo():
    """The files the check reads, tracked or new, by path."""
    names = subprocess.run(
        ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
        cwd=ROOT, capture_output=True, check=True).stdout.decode().split("\0")
    wanted = {MANIFEST, ANSWERS, DESCRIPTION, *PUBLIC_TEXTS}
    this = Path(__file__).resolve()
    return {
        name: (ROOT / name).read_text(encoding="utf-8", errors="replace")
        for name in names
        if name and (name in wanted or Path(name).suffix in CODE_SUFFIXES)
        and (ROOT / name).is_file() and (ROOT / name).resolve() != this
    }


def code_lines(text):
    return [line.strip() for line in text.splitlines() if line.strip() and not line.strip().startswith("//")]


def shipped_swift(files):
    return {
        name: "\n".join(code_lines(text)) for name, text in files.items()
        if name.endswith(".swift") and (name.startswith("App/") or re.match(r"Packages/[^/]+/Sources/", name))
    }


def problems(files):
    found = []

    # One place sets it.
    settings = [line for line in code_lines(files[CONFIG]) if SETTING in line]
    match = re.fullmatch(rf"{SETTING} = (YES|NO)", settings[0]) if len(settings) == 1 else None
    if not match:
        return [f"{CONFIG}: wants exactly one line `{SETTING} = YES` or `= NO`"]
    asks_yelp = match[1] == "YES"
    for name, text in files.items():
        if name.endswith(".md") or name.startswith("AppTests/") or name in (CONFIG, INFO):
            continue
        if SETTING in text:
            found.append(f"{name}: names {SETTING}; only {CONFIG} sets it")
        if INFO_KEY in text and name != COMPOSITION_ROOT and not name.endswith(".swift"):
            found.append(f"{name}: names {INFO_KEY}; only {INFO} holds it")
    for name in ("Config/Debug.xcconfig", "Config/Release.xcconfig"):
        if code_lines(files[name])[-1:] != ['#include "App.xcconfig"']:
            found.append(f"{name}: must include App.xcconfig last, so nothing overrides it")
    if plistlib.loads(files[INFO].encode()).get(INFO_KEY) != f"$({SETTING})":
        found.append(f"{INFO}: {INFO_KEY} must be $({SETTING})")

    # One place reads it and builds the provider.
    for needle, pattern in ((INFO_KEY, INFO_KEY), ("YelpEdgeProvider(", r"\bYelpEdgeProvider(\.init)?\(")):
        places = [name for name, text in shipped_swift(files).items() for _ in re.findall(pattern, text)]
        if places != [COMPOSITION_ROOT]:
            found.append(f"{needle} must appear once in shipped code, in {COMPOSITION_ROOT}; found in {places}")

    # The texts say what the value does.
    state = "on" if asks_yelp else "off"
    manifest = plistlib.loads(files[MANIFEST].encode())
    declared = {entry["NSPrivacyCollectedDataType"] for entry in manifest["NSPrivacyCollectedDataTypes"]}
    for data_type, row in YELP_TYPES:
        if (data_type in declared) != asks_yelp:
            found.append(f"{MANIFEST}: {data_type} does not match Yelp {state}")
        if (f"\n| {row} | Yes |" in files[ANSWERS]) != asks_yelp:
            found.append(f"{ANSWERS}: the row for {row} does not match Yelp {state}")
    for name in PUBLIC_TEXTS:
        if ("yelp" in files[name].lower()) != asks_yelp:
            found.append(f"{name}: {'does not name' if asks_yelp else 'names'} Yelp, but Yelp is {state}")
    if not asks_yelp and re.search(r"\b(price|rating|yelp)", files[DESCRIPTION], re.IGNORECASE):
        found.append(f"{DESCRIPTION}: promises a price or rating, which only Yelp gives, but Yelp is off")
    return found


class YelpSwitch(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.files = read_repo()

    def after(self, name, old, new):
        """The problems once `old` in one file is `new`."""
        self.assertIn(old, self.files[name])
        return problems({**self.files, name: self.files[name].replace(old, new, 1)})

    def with_line(self, name, line):
        """The problems once one file, new or not, ends with `line`."""
        return problems({**self.files, name: self.files.get(name, "") + f"\n{line}\n"})

    def assert_names(self, name, found):
        self.assertTrue(any(name in problem for problem in found), found)

    def test_the_repo_has_one_switch_and_true_texts(self):
        self.assertEqual(problems(self.files), [])

    def test_a_flipped_value_wants_every_text_changed(self):
        value = re.search(rf"^{SETTING} = (YES|NO)$", self.files[CONFIG], re.MULTILINE)[1]
        flipped = "NO" if value == "YES" else "YES"
        found = self.after(CONFIG, f"{SETTING} = {value}", f"{SETTING} = {flipped}")
        for name in (MANIFEST, ANSWERS, *PUBLIC_TEXTS):
            self.assert_names(name, found)

    def test_a_second_setter(self):
        for name in ("project.yml", ".github/workflows/testflight.yml", "Config/Secrets.example.xcconfig",
                     "fastlane/Fastfile"):
            with self.subTest(name):
                self.assertIn(name, self.files)
                self.assert_names(name, self.with_line(name, f"{SETTING} = YES"))
                self.assert_names(name, self.with_line(name, f"plutil -replace {INFO_KEY} -string YES"))

    def test_a_second_or_conditional_line_in_the_config(self):
        for line in (f"{SETTING}[config=Release] = YES", f"{SETTING} = YES"):
            with self.subTest(line):
                self.assert_names(CONFIG, self.with_line(CONFIG, line))

    def test_an_include_that_can_be_overridden(self):
        for name in ("Config/Debug.xcconfig", "Config/Release.xcconfig"):
            with self.subTest(name):
                self.assert_names(name, self.with_line(name, '#include? "Secrets.xcconfig"'))

    def test_an_info_plist_with_a_value_of_its_own(self):
        self.assert_names(INFO, self.after(INFO, f"$({SETTING})", "YES"))

    def test_a_second_decider(self):
        for line in (f'let on = info["{INFO_KEY}"]', "let yelp = YelpEdgeProvider(config: nil)",
                     "let yelp = YelpEdgeProvider.init(config: nil)"):
            for name in ("App/RootView.swift", "Packages/WSIEKit/Sources/WSIEFeatures/New.swift", COMPOSITION_ROOT):
                with self.subTest(line=line, name=name):
                    self.assert_names("must appear once", self.with_line(name, line))


if __name__ == "__main__":
    unittest.main()
