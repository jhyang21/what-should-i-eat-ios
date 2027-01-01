"""The Yelp switch (docs/app-spec.md, 2.1): one place sets it, one place reads it, and the
store texts, the privacy manifest and the location prompt say what the shipped value does.

It reads names, not meaning. Known limits:
- A conditional line in the generated Secrets.xcconfig, or a script that builds the setting's
  or key's name from parts, gets past the source check; scripts/ci/check_archive_switch.py
  catches the value that ships.
- A file allowed to name YelpEdgeProvider or AppAttestClient could pass it on under another name.
- With Yelp off, "price" or "rating" in the description fails even in a denial.
- docs/store/review-notes.md, submission-audit.md and screenshot-plan.md cover both values
  and are not checked.

Run: python -m unittest discover -s scripts/tests"""

import plistlib
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(ROOT / "scripts" / "ci"))
import check_archive_switch  # noqa: E402

SETTING = "YELP_PROVIDER_ENABLED"
INFO_KEY = "YelpProviderEnabled"
PURPOSE_KEY = "NSLocationWhenInUseUsageDescription"
CONFIG = "Config/App.xcconfig"
INFO = "App/Info.plist"
COMPOSITION_ROOT = "App/AppEnvironment.swift"
MANIFEST = "App/PrivacyInfo.xcprivacy"
ANSWERS = "docs/store/app-privacy-answers.md"
STORE_PAGE = "fastlane/metadata/en-US/"
DESCRIPTION = STORE_PAGE + "description.txt"
POLICY = "docs/store/privacy-policy.md"
REVIEW_NOTES = "fastlane/metadata/review_information/notes.txt"
# Turns the switch and every text with it, forward to on and in reverse to off.
YELP_ON = "docs/store/yelp-on.patch"
# The tour shows Settings with the value that ships.
SETTINGS_FIXTURE = "Packages/WSIEKit/Sources/WSIEFeatures/Settings/SettingsFixtures.swift"
# Reads the value that ships, so it names both.
ARCHIVE_CHECK = "scripts/ci/check_archive_switch.py"
# Each names Yelp exactly when the app may ask it.
PUBLIC_TEXTS = (POLICY, "docs/store/support.md", REVIEW_NOTES)
# Each names App Attest exactly when it runs: only Yelp's requests carry it.
ATTEST_TEXTS = (POLICY, REVIEW_NOTES)
# The shipped code that may name each class: the root, the class's own file, and for the provider
# the attest client (its function's name) and the fixture (its unapplied rule).
ATTEST_CLIENT = "Packages/WSIEKit/Sources/WSIEServices/Attest/AppAttestClient.swift"
MAY_NAME = {
    "YelpEdgeProvider": {
        COMPOSITION_ROOT,
        ATTEST_CLIENT,
        "Packages/WSIEKit/Sources/WSIEServices/Places/FixtureProvider.swift",
        "Packages/WSIEKit/Sources/WSIEServices/Places/YelpEdgeProvider.swift",
    },
    "AppAttestClient": {COMPOSITION_ROOT, ATTEST_CLIENT},
}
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
    wanted = {MANIFEST, ANSWERS, *PUBLIC_TEXTS}
    this = Path(__file__).resolve()
    return {
        name: (ROOT / name).read_text(encoding="utf-8", errors="replace")
        for name in names
        if name and (name in wanted or name.startswith(STORE_PAGE) or Path(name).suffix in CODE_SUFFIXES)
        and (ROOT / name).is_file() and (ROOT / name).resolve() != this
    }


def code_lines(text, comment="//"):
    """The lines that are not blank or a whole-line comment, which `comment` (a regex) starts."""
    lines = [line.strip() for line in text.splitlines()]
    return [line for line in lines if line and not re.match(comment, line)]


def comment_in(name):
    """What starts a comment there; Swift's `#if` and `#Preview`, and `#include`, are code."""
    return "//" if name.endswith((".swift", ".xcconfig")) else "#"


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
        if name.endswith(".md") or name.startswith("AppTests/") or name in (CONFIG, INFO, ARCHIVE_CHECK):
            continue
        text = "\n".join(code_lines(text, comment_in(name)))
        if SETTING in text:
            found.append(f"{name}: names {SETTING}; only {CONFIG} sets it")
        if INFO_KEY in text and name != COMPOSITION_ROOT and not name.endswith(".swift"):
            found.append(f"{name}: names {INFO_KEY}; only {INFO} holds it")
    for name in ("Config/Debug.xcconfig", "Config/Release.xcconfig"):
        if code_lines(files[name])[-1:] != ['#include "App.xcconfig"']:
            found.append(f"{name}: must include App.xcconfig last, so nothing overrides it")
    info = plistlib.loads(files[INFO].encode())
    if info.get(INFO_KEY) != f"$({SETTING})":
        found.append(f"{INFO}: {INFO_KEY} must be $({SETTING})")

    # One place reads it and builds the provider.
    shipped = shipped_swift(files)
    for needle, pattern in ((INFO_KEY, INFO_KEY), ("YelpEdgeProvider(", r"\bYelpEdgeProvider(\.init)?\("),
                            ("AppAttestClient(", r"\bAppAttestClient(\.init)?\(")):
        places = [name for name, text in shipped.items() for _ in re.findall(pattern, text)]
        if places != [COMPOSITION_ROOT]:
            found.append(f"{needle} must appear once in shipped code, in {COMPOSITION_ROOT}; found in {places}")
    for name, text in shipped.items():
        for named, files_that_may in MAY_NAME.items():
            if re.search(rf"\b{named}\b", text) and name not in files_that_may:
                found.append(f"{name}: names {named}; only {sorted(files_that_may)} may")

    # The texts and the tour's Settings say what the value does.
    state = "on" if asks_yelp else "off"
    if re.findall(r"\.asksYelp = (\w+)", files[SETTINGS_FIXTURE]) != [str(asks_yelp).lower()]:
        found.append(f"{SETTINGS_FIXTURE}: must set asksYelp once, and Yelp is {state}")
    manifest = plistlib.loads(files[MANIFEST].encode())
    declared = {entry["NSPrivacyCollectedDataType"] for entry in manifest["NSPrivacyCollectedDataTypes"]}
    for data_type, row in YELP_TYPES:
        if (data_type in declared) != asks_yelp:
            found.append(f"{MANIFEST}: {data_type} does not match Yelp {state}")
        if (f"\n| {row} | Yes |" in files[ANSWERS]) != asks_yelp:
            found.append(f"{ANSWERS}: the row for {row} does not match Yelp {state}")
    purpose = info.get(PURPOSE_KEY, "")
    if "Apple Maps" not in purpose or ("Yelp" in purpose) != asks_yelp:
        found.append(f"{INFO}: {PURPOSE_KEY} must name Apple Maps, and Yelp only when it is on; Yelp is {state}")
    for name in PUBLIC_TEXTS:
        if ("yelp" in files[name].lower()) != asks_yelp:
            found.append(f"{name}: {'does not name' if asks_yelp else 'names'} Yelp, but Yelp is {state}")
    for name in ATTEST_TEXTS:
        if ("app attest" in files[name].lower()) != asks_yelp:
            found.append(f"{name}: {'does not name' if asks_yelp else 'names'} App Attest, but Yelp is {state}")
    for name, text in files.items():
        if name.startswith(STORE_PAGE) and not asks_yelp and "yelp" in text.lower():
            found.append(f"{name}: names Yelp, but Yelp is off")
    if not asks_yelp and re.search(r"\b(price|rating)", files[DESCRIPTION], re.IGNORECASE):
        found.append(f"{DESCRIPTION}: promises a price or rating, which only Yelp gives, but Yelp is off")
    if asks_yelp and "price" not in files[DESCRIPTION].lower():
        found.append(f"{DESCRIPTION}: does not say that places show a price, but Yelp is on")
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
        for name in (INFO, MANIFEST, ANSWERS, DESCRIPTION, SETTINGS_FIXTURE, *PUBLIC_TEXTS):
            self.assert_names(name, found)

    def test_the_patch_turns_the_switch_and_every_text(self):
        with tempfile.TemporaryDirectory() as folder:
            # A repository of its own: inside another one, git apply would skip every file.
            subprocess.run(["git", "init", "-q", folder], check=True)
            names = re.findall(r"^diff --git a/(\S+)", (ROOT / YELP_ON).read_text(encoding="utf-8"), re.MULTILINE)
            for name in names:
                path = Path(folder, name)
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(self.files[name], encoding="utf-8", newline="\n")
            on = f"{SETTING} = YES" in self.files[CONFIG]
            done = subprocess.run(["git", "-c", "core.autocrlf=false", "apply", *(["-R"] if on else []), ROOT / YELP_ON],
                                  cwd=folder, capture_output=True, text=True, encoding="utf-8")
            self.assertEqual(done.returncode, 0, f"{YELP_ON} no longer applies (its top lines say how to refresh it):\n{done.stderr}")
            turned = {**self.files, **{name: Path(folder, name).read_text(encoding="utf-8") for name in names}}
        self.assertIn(f"\n{SETTING} = {'NO' if on else 'YES'}\n", turned[CONFIG])
        self.assertEqual(problems(turned), [])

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

    def test_a_location_prompt_that_does_not_say_who_gets_it(self):
        self.assert_names(PURPOSE_KEY, self.after(INFO, "Apple Maps", "a search service"))

    def test_a_second_decider(self):
        for line in (f'let on = info["{INFO_KEY}"]', "let yelp = YelpEdgeProvider(config: nil)",
                     "let yelp = YelpEdgeProvider.init(config: nil)"):
            for name in ("App/RootView.swift", "Packages/WSIEKit/Sources/WSIEFeatures/New.swift", COMPOSITION_ROOT):
                with self.subTest(line=line, name=name):
                    self.assert_names("must appear once", self.with_line(name, line))

    def test_a_class_under_another_name(self):
        name = "Packages/WSIEKit/Sources/WSIEFeatures/New.swift"
        for line in ("typealias Places = YelpEdgeProvider", "post(YelpEdgeProvider.functionName)",
                     "typealias Attest = AppAttestClient"):
            with self.subTest(line):
                self.assert_names(name, self.with_line(name, line))

    def test_a_second_attest_client(self):
        self.assert_names("AppAttestClient(", self.with_line("App/RootView.swift", "AppAttestClient(config: nil)"))

    def test_a_comment_sets_nothing(self):
        self.assertEqual(self.with_line("project.yml", f"# {SETTING} is set in {CONFIG}"), [])
        self.assert_names("App/RootView.swift", self.with_line("App/RootView.swift", f"#if {SETTING}"))

    def test_a_text_that_names_what_is_off(self):
        off = {name: re.sub("yelp|app attest", "", text, flags=re.IGNORECASE)
               for name, text in self.files.items() if name.startswith(STORE_PAGE) or name in PUBLIC_TEXTS}
        off = {**self.files, **off, CONFIG: f"{SETTING} = NO"}
        for name, word in ((POLICY, "App Attest"), (REVIEW_NOTES, "App Attest"), (STORE_PAGE + "keywords.txt", "Yelp")):
            with self.subTest(name):
                self.assertNotIn(f"{name}: names {word}, but Yelp is off", problems(off))
                self.assertIn(f"{name}: names {word}, but Yelp is off", problems({**off, name: f"{off[name]}\n{word}\n"}))


class ArchiveSwitch(unittest.TestCase):
    def check(self, shipped, config=f"{SETTING} = NO\n"):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "App.xcconfig").write_text(config, encoding="utf-8")
            if shipped is not None:
                app = root / "A.xcarchive" / "Products" / "Applications" / "A.app"
                app.mkdir(parents=True)
                (app / "Info.plist").write_bytes(plistlib.dumps(shipped, fmt=plistlib.FMT_BINARY))
            return check_archive_switch.problem(root / "A.xcarchive", root / "App.xcconfig")

    def test_the_files_value_passes(self):
        self.assertIsNone(self.check({INFO_KEY: "NO"}))

    def test_anything_else_fails(self):
        for shipped in ({INFO_KEY: "YES"}, {INFO_KEY: f"$({SETTING})"}, {}, None):
            with self.subTest(shipped):
                self.assertIsNotNone(self.check(shipped))
        self.assertIsNotNone(self.check({INFO_KEY: "NO"}, config=""))

    def test_the_lane_runs_it_before_the_upload(self):
        lane = "\n".join(code_lines((ROOT / "fastlane/Fastfile").read_text(encoding="utf-8"), "#"))
        self.assertRegex(lane, r"(?s)build_app\(.*sh\([^)]*check_archive_switch\.py.*upload_to_testflight\(")


if __name__ == "__main__":
    unittest.main()
