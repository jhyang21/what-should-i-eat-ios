#!/usr/bin/env python3
"""Tests for scripts/ci/engine_only.py, and the real list against the real
Package.swift. Run: python3 -I -B scripts/ci/test_engine_only.py"""

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location("engine_only", HERE / "engine_only.py")
eo = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(eo)

LIST = """
# comment
Packages/WSIEKit/Sources/DishEngine/**
Packages/WSIEKit/Tests/DishEngineTests/**
Packages/WSIEKit/Tests/Fixtures/**
docs/**
*.md
!App/**
"""

PACKAGE = """
// swift-tools-version: 6.2
import PackageDescription
// .target(name: "Commented"),
var targets: [Target] = [
    .target(name: "DishEngine", dependencies: ["DishCatalogue"]),
    .testTarget(name: "DishEngineTests", dependencies: ["DishEngine"]),
    .executableTarget(name: "wsie-sim", path: "Sources/Sim/"),
]
#if os(macOS)
targets += [
    .target(
        name: "WSIEData",
        dependencies: [.product(name: "GRDB", package: "GRDB.swift")]
    ),
    /* .target(name: "Hidden"), */
]
#endif
"""


class PatternTests(unittest.TestCase):
    def test_matching(self):
        p = eo.parse_list(LIST)
        yes = ["Packages/WSIEKit/Sources/DishEngine/Engine.swift",
               "Packages/WSIEKit/Sources/DishEngine/Deep/Nested/X.swift",
               "Packages/WSIEKit/Tests/Fixtures/table.json",
               "docs/PLAN.md", "docs/img/a.png", "README.md",
               "Packages/WSIEKit/Catalogue/README.md", "supabase/README.md"]
        no = ["Packages/WSIEKit/Sources/DishEngineX/A.swift",
              "Packages/WSIEKit/Sources/WSIEData/A.swift",
              "Packages/WSIEKit/Package.swift", "project.yml",
              ".github/workflows/ci.yml", ".github/engine-paths.txt",
              "scripts/ci/engine_only.py", "App/README.md", "App/Sub/x.md",
              "docsx/a.md.txt", "README.mdx"]
        for path in yes:
            self.assertTrue(eo.is_engine_path(path, p), path)
        for path in no:
            self.assertFalse(eo.is_engine_path(path, p), path)

    def test_single_star_stays_in_one_folder(self):
        p = eo.parse_list("Packages/*/x.txt")
        self.assertTrue(eo.is_engine_path("Packages/A/x.txt", p))
        self.assertFalse(eo.is_engine_path("Packages/A/B/x.txt", p))

    def test_last_match_wins(self):
        p = eo.parse_list("docs/**\n!docs/secret/**\ndocs/secret/ok.md")
        self.assertTrue(eo.is_engine_path("docs/a.md", p))
        self.assertFalse(eo.is_engine_path("docs/secret/b.md", p))
        self.assertTrue(eo.is_engine_path("docs/secret/ok.md", p))

    def test_bad_lists(self):
        for text in ["", "# only a comment", "!App/**", "/rooted", "dir/"]:
            with self.assertRaises(ValueError, msg=text):
                eo.parse_list(text)


def no_change():
    return []


class DecideTests(unittest.TestCase):
    def run_decide(self, files, event="pull_request", text=LIST, diff="", compare=no_change):
        return eo.decide(event, lambda: files, lambda paths: diff, text, compare)

    def test_engine_only(self):
        ok, note = self.run_decide(["Packages/WSIEKit/Sources/DishEngine/A.swift", "docs/PLAN.md"])
        self.assertTrue(ok)
        self.assertIn("Engine-only", note)
        self.assertIn("interface is the same", note)

    def test_one_file_off_the_list(self):
        ok, note = self.run_decide(["docs/PLAN.md", ".github/workflows/ci.yml"])
        self.assertFalse(ok)
        self.assertIn(".github/workflows/ci.yml", note)
        self.assertNotIn("docs/PLAN.md", note)

    def test_other_events_run_everything(self):
        for event in ["push", "workflow_dispatch", ""]:
            ok, _ = self.run_decide(["docs/PLAN.md"], event=event)
            self.assertFalse(ok, event)

    def test_empty_diff_runs_everything(self):
        self.assertFalse(self.run_decide([])[0])

    def test_errors_run_everything(self):
        def broken():
            raise subprocess.CalledProcessError(1, "git")
        ok, note = eo.decide("pull_request", broken, lambda paths: "", LIST, no_change)
        self.assertFalse(ok)
        self.assertIn("could not decide", note)
        self.assertFalse(self.run_decide(["docs/PLAN.md"], text="")[0])
        source = ["Packages/WSIEKit/Sources/DishEngine/A.swift"]
        ok, note = self.run_decide(source, diff="garbage\n")
        self.assertFalse(ok)
        self.assertIn("could not decide", note)

        def timeout():
            raise subprocess.TimeoutExpired("docker", 600)
        ok, note = self.run_decide(source, compare=timeout)
        self.assertFalse(ok)
        self.assertIn("TimeoutExpired", note)

    def test_interface_change_runs_everything(self):
        ok, note = self.run_decide(["Packages/WSIEKit/Sources/DishEngine/A.swift"],
                                   compare=lambda: ["DishEngine: + enum case Spice.hot: case hot"])
        self.assertFalse(ok)
        self.assertIn("Spice.hot", note)

    def test_interface_compared_only_when_an_engine_source_changed(self):
        calls = []

        def compare():
            calls.append(1)
            return ["DishEngine: + something"]
        for files in [["docs/PLAN.md"], ["Packages/WSIEKit/Tests/Fixtures/t.json"],
                      ["Packages/WSIEKit/Tests/DishEngineTests/T.swift", "README.md"]]:
            ok, note = self.run_decide(files, compare=compare)
            self.assertTrue(ok, files)
            self.assertIn("no engine source changed", note)
        self.assertEqual(calls, [])
        self.assertFalse(self.run_decide(["Packages/WSIEKit/Sources/DishEngine/README.md"],
                                         compare=compare)[0])
        self.assertEqual(calls, [1])

    def test_diff_only_read_for_engine_code(self):
        seen = []
        eo.decide("pull_request", lambda: ["docs/PLAN.md", "Packages/WSIEKit/Tests/Fixtures/t.json",
                                           "Packages/WSIEKit/Sources/DishEngine/A.swift"],
                  lambda paths: seen.extend(paths) or "", LIST, no_change)
        self.assertEqual(seen, ["Packages/WSIEKit/Tests/Fixtures/t.json",
                                "Packages/WSIEKit/Sources/DishEngine/A.swift"])
        self.assertTrue(self.run_decide(["docs/PLAN.md"], diff="garbage\n")[0])  # never read

    def test_long_lists_are_cut(self):
        files = [f"x/{i}.swift" for i in range(eo.SHOWN_FILES + 5)]
        _, note = self.run_decide(files)
        self.assertIn("and 5 more", note)


def diff(*hunks, path="Packages/WSIEKit/Sources/DishEngine/A.swift"):
    head = f"diff --git a/{path} b/{path}\nindex 1..2 100644\n--- a/{path}\n+++ b/{path}\n"
    return head + "".join(hunks)


class CoreGraphicsLineTests(unittest.TestCase):
    def test_added_coregraphics_types(self):
        for path in ["Packages/WSIEKit/Sources/DishEngine/A.swift",
                     "Packages/WSIEKit/Tests/DishEngineTests/T.swift"]:
            for line in ["let r = CGRect(x: 0, y: 0, width: 1, height: 1)",
                         "    var w: CGFloat = 0", "func f(_ p: CoreGraphics.CGPoint)",
                         "XCTAssertEqual(size, CGSize.zero)"]:
                found = eo.cg_lines(diff(f"@@ -1,0 +2 @@\n+{line}\n", path=path))
                self.assertEqual(found, [f"{path}: {line.strip()}"])

    def test_removed_comment_and_string_stay_fast(self):
        quiet = diff("@@ -1 +1,2 @@\n-let w: CGFloat = 0\n+// CGRect is not used here\n"
                     "+let s = \"CGRect\"\n", "@@ -9 +10 @@\n-x\n+/* CGSize */ y\n"
                     "\\ No newline at end of file\n")
        self.assertEqual(eo.cg_lines(quiet), [])
        for line in ["let cgCount = 1", "let MyCGRect = 0", "let c = CGX"]:
            self.assertEqual(eo.cg_lines(diff(f"@@ -1,0 +2 @@\n+{line}\n")), [], line)

    def test_hunk_lines_that_look_like_headers(self):
        # An added line "++ CGRect" shows as "+++ CGRect" inside a hunk.
        self.assertEqual(len(eo.cg_lines(diff("@@ -0,0 +1 @@\n+++ CGRect\n"))), 1)
        self.assertEqual(eo.cg_lines(diff("@@ -1 +0,0 @@\n--- a/note\n")), [])

    def test_doubt_raises(self):
        for bad in [diff("@@ -1,2 +1 @@\n-a\n"),                     # ends inside a hunk
                    diff("@@ -1 +1 @@\n-a\n?b\n"),                   # stray line
                    diff("@@ bad @@\n"),
                    diff("Binary files a/x and b/x differ\n"),
                    'diff --git "a/Packages/WSIEKit/Sources/\\303\\251.swift" "b/x"\n',
                    "something else\n"]:
            with self.assertRaises(ValueError, msg=bad):
                eo.cg_lines(bad)
        self.assertEqual(eo.cg_lines(""), [])


def sym(path, kind="swift.struct", display="Structure", decl=None, **extra):
    precise = "s:" + "".join(path)
    return {"kind": {"identifier": kind, "displayName": display},
            "identifier": {"precise": precise, "interfaceLanguage": "swift"},
            "pathComponents": list(path),
            "declarationFragments": [{"kind": "text", "spelling": decl or path[-1]}],
            "accessLevel": "public", **extra}


def graph(symbols, relationships=(), module="DishEngine"):
    return {"metadata": {"formatVersion": {"major": 0, "minor": 6, "patch": 0},
                         "generator": "Swift version 6.2.4"},
            "module": {"name": module, "platform": {"operatingSystem": {"name": "linux"}}},
            "symbols": list(symbols), "relationships": list(relationships)}


SPICE = sym(["Spice"], "swift.enum", "Enumeration", "enum Spice")
MILD = sym(["Spice", "mild"], "swift.enum.case", "Case", "case mild")
MEMBER = {"kind": "memberOf", "source": "s:Spicemild", "target": "s:Spice"}


def where(symbol, file="/pkg/Sources/DishEngine/Spice.swift", line=3, doc=None):
    out = {**symbol, "location": {"uri": f"file://{file}", "position": {"line": line, "character": 4}}}
    if doc:
        out["docComment"] = {"lines": [{"text": doc}]}
    return out


class InterfaceTests(unittest.TestCase):
    def changes(self, base, head):
        name = "DishEngine.symbols.json"
        return eo.interface_changes({name: eo.normalise(base)}, {name: eo.normalise(head)})

    def test_moves_comments_and_order_are_no_change(self):
        base = graph([where(SPICE, doc="Heat."), where(MILD)], [MEMBER])
        head = graph([where(MILD, line=40), where(SPICE, "/pkg/Sources/DishEngine/Other.swift",
                                                  doc="How hot a dish is.")], [MEMBER])
        head["metadata"]["generator"] = "another compiler"
        self.assertEqual(self.changes(base, head), [])

    def test_new_enum_case(self):
        hot = sym(["Spice", "hot"], "swift.enum.case", "Case", "case hot")
        got = self.changes(graph([SPICE, MILD], [MEMBER]),
                           graph([SPICE, MILD, hot], [MEMBER, {**MEMBER, "source": "s:Spicehot"}]))
        self.assertEqual(got, ["DishEngine: + Case Spice.hot: case hot",
                               "DishEngine: + Spice.hot memberOf Spice"])

    def test_added_conformance(self):
        conforms = {"kind": "conformsTo", "source": "s:Spice", "target": "s:SH",
                    "targetFallback": "Swift.Hashable"}
        self.assertEqual(self.changes(graph([SPICE]), graph([SPICE], [conforms])),
                         ["DishEngine: + Spice conformsTo Swift.Hashable"])

    def test_changed_and_removed_declarations(self):
        pick = sym(["Picker", "pick(from:)"], "swift.method", "Instance Method",
                   "func pick(from list: [String]) -> String?")
        longer = {**pick, "declarationFragments": [
            {"kind": "text", "spelling": "func pick(from list: [String], limit: Int) -> String?"}]}
        got = self.changes(graph([SPICE, pick]), graph([longer]))
        self.assertEqual(len(got), 3)
        self.assertIn("DishEngine: - Enumeration Spice: enum Spice", got)
        self.assertTrue(any(line.startswith("DishEngine: + ") and "limit: Int" in line for line in got))

    def test_access_and_module_records_count(self):
        internal = {**SPICE, "accessLevel": "package"}
        self.assertEqual(len(self.changes(graph([SPICE]), graph([internal]))), 2)
        self.assertEqual(self.changes(graph([SPICE]), graph([SPICE], module="Other")),
                         ["DishEngine: module record changed"])

    def test_graph_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            (folder / "DishEngine.symbols.json").write_text(json.dumps(graph([SPICE])), encoding="utf-8")
            with self.assertRaises(ValueError):
                eo.load_graphs(folder, ["DishCatalogue", "DishEngine"])
            base = eo.load_graphs(folder, ["DishEngine"])
            (folder / "DishEngine@Swift.symbols.json").write_text(
                json.dumps(graph([sym(["Array", "spiced"])])), encoding="utf-8")
            head = eo.load_graphs(folder, ["DishEngine"])
        self.assertEqual(eo.interface_changes(base, head), ["DishEngine@Swift: symbol graph added"])
        self.assertEqual(eo.interface_changes(head, base), ["DishEngine@Swift: symbol graph removed"])

    def test_swift_image(self):
        ci = ("jobs:\n  linux:\n    runs-on: ubuntu-latest\n\n    container: swift:6.2.4\n"
              "    steps:\n      - run: x\n  other:\n    container: swift:9\n")
        self.assertEqual(eo.swift_image(ci), "swift:6.2.4")
        for bad in ["jobs:\n  linux:\n    runs-on: x\n  other:\n    container: swift:9\n",
                    "jobs:\n  linux:\n    container:\n      image: swift:6.2.4\n",
                    "jobs:\n  linux:\n    container: swift\n"]:
            with self.assertRaises(ValueError, msg=bad):
                eo.swift_image(bad)


class GitTests(unittest.TestCase):
    """changed_files() on a real merge commit, as actions/checkout leaves it."""

    def git(self, *args):
        subprocess.run(["git", "-C", self.dir, *args], check=True, capture_output=True,
                       env={**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
                            "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"})

    def write(self, path, text="x\n"):
        full = Path(self.dir, path)
        full.parent.mkdir(parents=True, exist_ok=True)
        full.write_text(text)

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.dir = self.tmp.name
        self.git("init", "-q", "-b", "base")
        self.write("App/main.swift")
        self.write("docs/a.md")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "base")
        self.old_repo = eo.REPO
        eo.REPO = Path(self.dir)

    def tearDown(self):
        eo.REPO = self.old_repo
        self.tmp.cleanup()

    def decide(self, compare=no_change):
        return eo.decide("pull_request", eo.changed_files, eo.code_diff, LIST, compare)

    def test_merge_commit_diff_includes_rename_sources(self):
        self.git("checkout", "-q", "-b", "pr")
        self.git("mv", "App/main.swift", "docs/main.swift")
        self.write("docs/b.md")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "pr")
        self.git("checkout", "-q", "base")
        self.write("other.txt")  # the base moved on
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "base moved")
        self.git("merge", "-q", "--no-ff", "-m", "merge", "pr")
        files = sorted(eo.changed_files())
        self.assertEqual(files, ["App/main.swift", "docs/b.md", "docs/main.swift"])
        self.assertFalse(self.decide()[0])  # the rename leaves App/

    def test_not_a_merge_commit_runs_everything(self):
        with self.assertRaises(subprocess.CalledProcessError):
            eo.changed_files()
        self.assertFalse(self.decide()[0])

    ENGINE = "Packages/WSIEKit/Sources/DishEngine"
    BEFORE = ("import Foundation\n\n/// Picks a dish.\npublic struct Picker {\n"
              "    public var seed: Int\n    let depth = 3\n}\n")

    def merged_pr(self, change):
        """Base has BEFORE in the engine; the pull request applies change()."""
        self.write(f"{self.ENGINE}/Picker.swift", self.BEFORE)
        self.write(f"{eo.PACKAGE_DIR}/Package.swift", PACKAGE)
        self.write(eo.CI_FILE, "jobs:\n  linux:\n    container: swift:6.2.4\n")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "engine")
        self.git("checkout", "-q", "-b", "pr")
        change()
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "pr")
        self.git("checkout", "-q", "base")
        self.git("merge", "-q", "--no-ff", "-m", "merge", "pr")

    def fake_dump(self, image, jobs, modules):
        """Stands in for docker: one symbol per `public` line of Picker.swift."""
        self.dumped = (image, modules)
        for tree, out in jobs:
            text = (tree / "Sources/DishEngine/Picker.swift").read_text()
            symbols = [sym([line.strip()]) for line in text.splitlines() if "public" in line]
            (out / "DishEngine.symbols.json").write_text(json.dumps(graph(symbols)))

    def test_interface_compared_between_base_and_head(self):
        self.merged_pr(lambda: self.write(f"{self.ENGINE}/Picker.swift",
                                          self.BEFORE.replace("let depth", "public let depth")))
        ok, note = self.decide(lambda: eo.compare_interfaces(self.fake_dump))
        self.assertFalse(ok)
        self.assertIn("+ Structure public let depth = 3", note)
        self.assertEqual(self.dumped, ("swift:6.2.4", ["DishEngine"]))

    def test_internal_change_stays_fast(self):
        self.merged_pr(lambda: self.write(f"{self.ENGINE}/Picker.swift",
                                          self.BEFORE.replace("depth = 3", "depth = 4")))
        ok, note = self.decide(lambda: eo.compare_interfaces(self.fake_dump))
        self.assertTrue(ok, note)

    def test_conditional_code_in_a_library_runs_everything(self):
        self.merged_pr(lambda: self.write(f"{self.ENGINE}/Picker.swift", self.BEFORE.replace(
            "    let depth = 3\n", "    let depth = 3\n    #if os(macOS)\n    public var x = 1\n    #endif\n")))
        ok, note = self.decide(lambda: eo.compare_interfaces(self.fake_dump))
        self.assertFalse(ok)
        self.assertIn("uses #if", note)
        self.assertFalse(hasattr(self, "dumped"))

    def test_failed_dump_runs_everything(self):
        def failing(image, jobs, modules):
            raise RuntimeError("the interface dump failed for head-graphs; see the job log")
        self.merged_pr(lambda: self.write(f"{self.ENGINE}/Picker.swift", self.BEFORE + "\n"))
        ok, note = self.decide(lambda: eo.compare_interfaces(failing))
        self.assertFalse(ok)
        self.assertIn("dump failed", note)

    def test_coregraphics_type_in_engine_tests_runs_everything(self):
        self.merged_pr(lambda: self.write("Packages/WSIEKit/Tests/DishEngineTests/T.swift",
                                          "import Foundation\nlet origin = CGPoint.zero\n"))
        ok, note = self.decide()
        self.assertFalse(ok)
        self.assertIn("CGPoint", note)


class PackageTests(unittest.TestCase):
    def test_parse(self):
        got = {(t.name, t.kind, t.folder, t.conditional) for t in eo.parse_targets(PACKAGE)}
        self.assertEqual(got, {
            ("DishEngine", "target", "Sources/DishEngine", False),
            ("DishEngineTests", "testTarget", "Tests/DishEngineTests", False),
            ("wsie-sim", "executableTarget", "Sources/Sim", False),
            ("WSIEData", "target", "Sources/WSIEData", True),
        })

    def test_parse_failures(self):
        for src in ['.target(dependencies: ["A"])', '.target(name: "A"',
                    '#if os(macOS)\n.target(name: "A")\n#endif', "/* open"]:
            with self.assertRaises(ValueError, msg=src):
                eo.parse_targets(src)

    def check(self, text, exists=lambda d: True):
        return eo.check_list(eo.parse_list(text), eo.parse_targets(PACKAGE), exists)

    def test_list_covers_every_unconditional_target(self):
        faults = self.check("Packages/WSIEKit/Sources/DishEngine/**\n"
                            "Packages/WSIEKit/Tests/DishEngineTests/**")
        self.assertEqual(len(faults), 1)
        self.assertIn("target wsie-sim", faults[0])
        # Taken out by name: the target is linked by something built on macOS.
        self.assertEqual(self.check("Packages/WSIEKit/Sources/DishEngine/**\n"
                                    "Packages/WSIEKit/Tests/DishEngineTests/**\n"
                                    "!Packages/WSIEKit/Sources/Sim/**"), [])
        # A broad negation is not a decision about this target.
        faults = self.check("!Packages/WSIEKit/Sources/**\n"
                            "Packages/WSIEKit/Sources/DishEngine/**\n"
                            "Packages/WSIEKit/Tests/DishEngineTests/**")
        self.assertEqual(len(faults), 1)
        self.assertIn("target wsie-sim", faults[0])

    def test_list_must_not_reach_into_a_conditional_target(self):
        base = ("Packages/WSIEKit/Sources/DishEngine/**\n"
                "Packages/WSIEKit/Tests/DishEngineTests/**\n"
                "Packages/WSIEKit/Sources/Sim/**\n")
        self.assertEqual(self.check(base), [])
        for extra in ["Packages/WSIEKit/Sources/WSIEData/**",
                      "Packages/WSIEKit/Sources/WSIEData/Sub/**",
                      "Packages/WSIEKit/Sources/**",
                      "Packages/WSIEKit/**/*.json",
                      "**/*.json"]:
            faults = self.check(base + extra)
            self.assertTrue(any("WSIEData" in f for f in faults), extra)

    def test_list_must_name_existing_folders(self):
        faults = self.check("Packages/WSIEKit/Sources/DishEngine/**\n"
                            "Packages/WSIEKit/Tests/DishEngineTests/**\n"
                            "Packages/WSIEKit/Sources/Sim/**\n*.md\n!Gone/**",
                            exists=lambda d: d not in ("Packages/WSIEKit/Sources/Sim", "Gone"))
        self.assertEqual(len(faults), 2)
        self.assertTrue(all("does not exist" in f for f in faults))


class RepoTests(unittest.TestCase):
    """The real list against the real Package.swift: the list cannot rot."""

    def test_real_list_matches_package(self):
        repo = eo.REPO
        p = eo.parse_list((repo / eo.LIST_FILE).read_text(encoding="utf-8"))
        targets = eo.parse_targets((repo / eo.PACKAGE_DIR / "Package.swift").read_text(encoding="utf-8"))
        self.assertTrue(any(t.conditional for t in targets), "no #if targets found")
        self.assertEqual(eo.check_list(p, targets, lambda d: (repo / d).is_dir()), [])

    def test_real_list_sends_ci_files_to_the_full_path(self):
        p = eo.parse_list((eo.REPO / eo.LIST_FILE).read_text(encoding="utf-8"))
        for path in [".github/workflows/ci.yml", ".github/engine-paths.txt",
                     ".github/macos.env", "Packages/WSIEKit/Package.swift",
                     "project.yml", "scripts/ci/engine_only.py", "App/Info.plist",
                     "Config/Debug.xcconfig", "App/README.md",
                     "Packages/WSIEKit/Sources/WSIEFeatures/README.md"]:
            self.assertFalse(eo.is_engine_path(path, p), path)
        for path in ["README.md", "docs/PLAN.md", "Packages/WSIEKit/Catalogue/README.md",
                     "Packages/WSIEKit/Sources/DishEngine/README.md"]:
            self.assertTrue(eo.is_engine_path(path, p), path)

    def test_real_image_and_modules(self):
        image = eo.swift_image((eo.REPO / eo.CI_FILE).read_text(encoding="utf-8"))
        self.assertTrue(image.startswith("swift:"), image)
        self.assertIn("DishEngine", [t.name for t in eo.libraries()])

    def test_job_timeout_covers_the_dump(self):
        ci = (eo.REPO / eo.CI_FILE).read_text(encoding="utf-8")
        job = ci[ci.index("\n  changes:\n"):]
        minutes = int(job.split("timeout-minutes:", 1)[1].split()[0])
        setup = 120  # seconds for checkout, git archive and Python around the dump
        self.assertGreater(minutes * 60, eo.DUMP_TIMEOUT + setup)


if __name__ == "__main__":
    unittest.main(verbosity=2)
