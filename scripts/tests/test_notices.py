"""Every Swift package the app links has a notice in Acknowledgements.

Run: python -m unittest discover -s scripts/tests

The packages come from `.package(url:)` in Packages/WSIEKit/Package.swift
and the remote entries under `packages:` in project.yml. The notices are the
`package:` and `version:` fields in the Settings acknowledgements list. The
repo keeps no Package.resolved: Package.swift's exact pin is the lock CI
honors (see the comment there), so each pin must be exact, and a notice
records the version whose licence it copies; moving the pin fails here
until someone re-reads the licence.
"""

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PACKAGE_SWIFT = ROOT / "Packages" / "WSIEKit" / "Package.swift"
PROJECT_YML = ROOT / "project.yml"
NOTICES = ROOT / "Packages" / "WSIEKit" / "Sources" / "WSIEFeatures" / "Settings" / "Acknowledgements.swift"

SWIFT_PACKAGE = re.compile(r'\.package\(\s*url:\s*"([^"]+)"\s*(?:,\s*(\w+):\s*"([^"]*)")?')
NOTICE = re.compile(r'package:\s*(nil|"([^"]+)"),\s*version:\s*(nil|"([^"]+)")')


def package_name(url):
    """The name a package's URL ends with, without `.git`."""
    name = url.rstrip("/").rsplit("/", 1)[-1]
    return name[:-4] if name.endswith(".git") else name


def swift_packages(text):
    """{name: (requirement kind, version)} for each `.package(url:)`."""
    found = {}
    for url, kind, version in SWIFT_PACKAGE.findall(text):
        found[package_name(url)] = (kind or None, version or None)
    return found


# XcodeGen's ProjectSpec.md, "Swift Package": `version:` is the same as `exactVersion:`.
EXACT = ("exactVersion", "version")
REQUIREMENTS = EXACT + ("from", "majorVersion", "minorVersion", "branch", "revision")


def yml_packages(text):
    """{name: (requirement kind, version)} for each remote entry under the
    top-level `packages:` of an XcodeGen spec. Local `path:` entries are
    the app's own code. An entry the parser cannot read raises, so an odd
    shape fails rather than passing unchecked."""
    lines = text.splitlines()
    try:
        start = lines.index("packages:") + 1
    except ValueError:
        return {}
    block = []
    for line in lines[start:]:
        if line.strip() and not line.lstrip().startswith("#") and not line[0].isspace():
            break
        if line.strip() and not line.lstrip().startswith("#"):
            block.append(line)
    if not block:
        return {}
    indent = len(block[0]) - len(block[0].lstrip())
    entries = []
    for line in block:
        if len(line) - len(line.lstrip()) == indent:
            entries.append([line])
        else:
            entries[-1].append(line)
    found = {}
    for header, *body in entries:
        name, _, flow = header.strip().partition(":")
        if flow.strip().startswith("{"):
            pairs = re.findall(r"(\w+):\s*\"?([^,}\"]*?)\"?\s*(?=[,}])", flow)
        else:
            pairs = [re.fullmatch(r"\s+(\w+):[ \t]*\"?([^\"]*?)\"?[ \t]*", line).groups() for line in body]
        fields = dict(pairs)
        source = fields.get("url") or fields.get("github")
        if not source:
            if "path" not in fields:
                raise ValueError(f"project.yml package {name} has no path, url or github")
            continue
        kind = next((k for k in REQUIREMENTS if k in fields), None)
        found[package_name(source)] = ("exact" if kind in EXACT else kind, fields.get(kind))
    return found


def notices(text):
    """{package name: version} for each notice that names a package."""
    return {name: version or None for _, name, _, version in NOTICE.findall(text) if name}


def linked():
    packages = swift_packages(PACKAGE_SWIFT.read_text(encoding="utf-8"))
    packages.update(yml_packages(PROJECT_YML.read_text(encoding="utf-8")))
    return packages


class Parsers(unittest.TestCase):
    def test_every_package_line_in_package_swift_is_read(self):
        text = PACKAGE_SWIFT.read_text(encoding="utf-8")
        self.assertEqual(len(swift_packages(text)), text.count(".package("))

    def test_every_notice_entry_is_read(self):
        text = NOTICES.read_text(encoding="utf-8")
        self.assertEqual(len(NOTICE.findall(text)), text.count("Acknowledgement("))

    def test_a_remote_xcodegen_package_is_read(self):
        spec = ("name: X\npackages:\n  WSIEKit:\n    path: Packages/WSIEKit\n"
                "  Lottie:\n    url: https://github.com/airbnb/lottie-spm.git\n    exactVersion: 4.5.0\n"
                "targets:\n  X:\n    type: application\n")
        self.assertEqual(yml_packages(spec), {"lottie-spm": ("exact", "4.5.0")})

    def test_other_xcodegen_shapes_are_read(self):
        spec = ("packages:\n    WSIEKit:\n        path: Packages/WSIEKit\n"
                "# a comment\n"
                "    Lottie: {url: https://github.com/airbnb/lottie-spm.git, exactVersion: 4.5.0}\n"
                "targets: {}\n")
        self.assertEqual(yml_packages(spec), {"lottie-spm": ("exact", "4.5.0")})

    def test_version_is_an_exact_pin(self):
        spec = "packages:\n  Lottie:\n    github: airbnb/lottie-spm\n    version: 4.5.0\n"
        self.assertEqual(yml_packages(spec), {"lottie-spm": ("exact", "4.5.0")})

    def test_an_unreadable_xcodegen_entry_fails(self):
        with self.assertRaises(ValueError):
            yml_packages("packages:\n  Lottie:\n    source: somewhere\n")

    def test_a_package_url_names_the_package(self):
        self.assertEqual(package_name("https://github.com/groue/GRDB.swift.git"), "GRDB.swift")
        self.assertEqual(package_name("https://github.com/apple/swift-docc-plugin/"), "swift-docc-plugin")


class Notices(unittest.TestCase):
    def test_the_app_links_a_package(self):
        # GRDB at least; finding none means the parsers broke.
        self.assertTrue(linked(), "found no packages in Package.swift or project.yml")

    def test_every_linked_package_has_a_notice(self):
        have = notices(NOTICES.read_text(encoding="utf-8"))
        for name in sorted(linked()):
            self.assertIn(name, have, f"{name} has no notice in {NOTICES.name}")

    def test_every_package_notice_names_a_linked_package(self):
        packages = linked()
        for name in sorted(notices(NOTICES.read_text(encoding="utf-8"))):
            self.assertIn(name, packages, f"{NOTICES.name} has a notice for {name}, which the app no longer links")

    def test_every_pin_is_exact_and_matches_its_notice(self):
        have = notices(NOTICES.read_text(encoding="utf-8"))
        for name, (kind, version) in sorted(linked().items()):
            self.assertEqual(kind, "exact", f"pin {name} to an exact version")
            self.assertEqual(have.get(name), version,
                             f"{name} is pinned at {version}; re-read its licence and update its notice")


if __name__ == "__main__":
    unittest.main()
