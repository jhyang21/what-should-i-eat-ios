"""Tests for scripts/typecheck_features.py: its cuts, the package it writes and its time
budget. They build nothing. Run: python -m unittest discover -s scripts/tests"""

import contextlib
import io
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
import unittest
import warnings
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import typecheck_features as tc  # noqa: E402

VIEW = "Sources/WSIEFeatures/A.swift"
DECLARED = re.compile(r"^(?:(?:public|final|nonisolated|@\w+) )*"
                      r"(?:enum|struct|class|actor|protocol|extension|typealias|func|let|var) (\w+)", re.M)


# The first line of a program that imports the script.
IMPORT = f"import sys; sys.path.insert(0, {str(Path(tc.__file__).parent)!r}); import typecheck_features as tc\n"


def cut(kind, file=VIEW, **keys):
    return {"file": file, "cut": kind, "reason": "a test", **keys}


class Kit(unittest.TestCase):
    """sources() over a small kit."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.kit = Path(folder.name)

    def write(self, name, text):
        path = self.kit / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(text.encode("utf-8"))

    def result(self, *cuts):
        return {name: data.decode("utf-8") for name, data in tc.sources(self.kit, cuts).items()}

    def assert_refused(self, words, *cuts):
        with self.assertRaisesRegex(tc.CutError, re.escape(words)):
            self.result(*cuts)

    def test_a_new_file_is_compiled_without_being_listed(self):
        self.write(VIEW, "struct A {}\n")
        self.write("Tests/WSIEFeaturesTests/B.swift", "struct B {}\n")
        self.assertEqual(self.result(), {VIEW: "struct A {}\n", "Tests/WSIEFeaturesTests/B.swift": "struct B {}\n"})

    def test_a_cut_after_the_file_was_left_out_fails(self):
        self.write(VIEW, "")
        self.assert_refused("which an earlier entry left out", cut("file"), cut("view-bodies"))

    def test_every_cut_that_names_a_missing_file_fails_at_once(self):
        self.assert_refused("cuts.json names Sources/X.swift, which does not exist\n"
                            "cuts.json names Sources/Y.swift, which does not exist",
                            cut("file", "Sources/X.swift"), cut("file", "Sources/Y.swift"))

    def test_a_text_cut_must_match_once(self):
        self.write(VIEW, "one\ntwo\none\n")
        self.assert_refused("2 times, not once", cut("text", **{"from": "one"}))
        self.assert_refused("0 times, not once", cut("text", **{"from": "three"}))
        self.assert_refused("has no 'four' after 'two'", cut("text", **{"from": "two", "upTo": "four"}))

    def test_a_text_cut_keeps_the_line_numbers(self):
        self.write(VIEW, "one\ntwo\nthree\nfour\n")
        self.assertEqual(self.result(cut("text", **{"from": "two", "upTo": "four"})), {VIEW: "one\n\n\nfour\n"})

    def test_a_view_bodies_cut_with_no_body_fails(self):
        self.write(VIEW, "struct A {}\n")
        self.assert_refused("has no view body to blank", cut("view-bodies"))

    def test_view_bodies_go_and_the_rest_and_its_lines_stay(self):
        self.write(VIEW, 'var body: some View {\n    // a } here\n    Text("}\\"{") { x }\n}\nlet a = 1\n'
                         "func f<T>() -> some View where T: View { g() }\nlet b = 2\n")
        self.assertEqual(self.result(cut("view-bodies")), {
            VIEW: "var body: some View { EmptyView() \n\n\n}\nlet a = 1\n"
                  "func f<T>() -> some View where T: View { EmptyView() }\nlet b = 2\n"})

    def test_a_form_the_brace_reader_cannot_read_is_refused(self):
        for form, body in (("a block comment", "/* } */"), ("a multi-line string", '"""\n}\n"""'),
                           ("a raw string or an extended regex", '#"}"#'), ("a raw string or an extended regex", "#/}/#"),
                           ("a slash that may begin a regex", "let r = /}/"),
                           ("a string inside a string's interpolation", '"\\(a ? "}" : "")"'),
                           ("a string that does not end on its line", '"}\n"')):
            with self.subTest(body):
                self.write(VIEW, "var body: some View {\n" + body + "\n}\n")
                self.assert_refused(f"has {form} in a view body, on line 2", cut("view-bodies"))

    def test_an_interpolation_without_a_string_is_read(self):
        self.write(VIEW, 'var body: some View { Text("\\(f(a) { $0 }) }") }\nlet a = 1\n')
        self.assertEqual(self.result(cut("view-bodies")), {VIEW: "var body: some View { EmptyView() }\nlet a = 1\n"})

    def test_a_body_that_never_closes_fails(self):
        self.write(VIEW, "var body: some View { // }")
        self.assert_refused("no closing brace", cut("view-bodies"))

    def test_an_unknown_cut_fails(self):
        self.write(VIEW, "")
        self.assert_refused("unknown cut 'bodies'", cut("bodies"))

    def test_url_loading_gets_its_module_on_line_one(self):
        for name in ("URLRequest", "URLResponse", "HTTPURLResponse", "URLSession", "URLSessionConfiguration", "URLCache",
                     "URLProtocol", "CachedURLResponse", "HTTPCookieStorage", "URLCredential", "URLProtectionSpace",
                     "URLAuthenticationChallenge"):
            with self.subTest(name):
                self.write(VIEW, f"import Foundation\nlet a: {name}\n")
                self.assertEqual(self.result(), {VIEW: f"import FoundationNetworking; import Foundation\nlet a: {name}\n"})
        self.write(VIEW, "let a: URL\n")
        self.assertEqual(self.result(), {VIEW: "let a: URL\n"})

    def test_a_source_is_compiled_under_its_real_path(self):
        files = tc.at_real_paths({VIEW: b"struct A {}\n", "Sources/A.json": b"{}"}, self.kit)
        self.assertEqual(files, {
            VIEW: f'#sourceLocation(file: "{(self.kit / VIEW).as_posix()}", line: 1)\nstruct A {{}}\n'.encode(),
            "Sources/A.json": b"{}"})

    def test_asset_catalogs_stay_out(self):
        self.write("Sources/WSIEDesign/Resources/A.xcassets/Contents.json", "{}")
        self.assertEqual(self.result(), {})


class Files(unittest.TestCase):
    """The tracked cuts and stand-ins, against the tracked sources."""

    def test_every_tracked_cut_matches_the_sources(self):
        tc.sources()

    def test_a_cut_without_a_reason_fails(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "cuts.json"
            path.write_text(json.dumps({"cuts": [{**cut("file"), "reason": " "}]}), encoding="utf-8")
            with self.assertRaisesRegex(tc.CutError, "no reason given"):
                tc.read_cuts(path)

    def test_every_stand_in_says_what_it_is(self):
        files = tc.stand_ins()
        self.assertTrue(files)
        for name, data in files.items():
            with self.subTest(name):
                head = data.decode("utf-8")[:600]
                self.assertTrue(head.startswith("// STAND-IN for "))
                self.assertIn("written from memory", head)
                self.assertIn("proves nothing about", head)

    def test_a_stand_in_never_replaces_a_real_file(self):
        self.assertEqual(set(tc.stand_ins()) & set(tc.sources()), set())

    def test_every_stand_in_added_to_a_target_is_used(self):
        """One for code that is not here yet, or that has gone, is not kept."""
        code = b"\n".join(data for name, data in tc.sources().items() if name.endswith(".swift")).decode("utf-8")
        code = re.sub(r"//.*", "", code)
        for name, data in tc.stand_ins().items():
            if name.split("/")[1] in tc.TARGETS:
                for declared in DECLARED.findall(data.decode("utf-8")):
                    with self.subTest(declared):
                        self.assertRegex(code, rf"\b{declared}\b")

    def test_the_layers_are_package_swifts(self):
        text = (tc.KIT / "Package.swift").read_text(encoding="utf-8")
        targets = set(re.findall(r'\.target\(\s*name: "(\w+)"', text))
        # Outside the layers. WSIESim uses no geometry and no feature uses it.
        self.assertEqual(targets - {tc.AUDIT, "WSIESim"}, set(tc.LAYERS))

    def test_the_audits_geometry_gives_nothing_coregraphics_adds(self):
        """A conformance or a member more would let code pass here that a Mac refuses."""
        made = b"\n".join(data for name, data in tc.stand_ins().items() if name.startswith("Sources/TourAudit/")).decode("utf-8")
        declaration = r"\b(?:struct|enum|class|protocol|extension|typealias|func|init|subscript|let|var|static)\b"
        lines = [line.strip().removeprefix("public ") for line in made.split("\n") if not line.startswith("//")]
        self.assertEqual([line for line in lines if re.search(declaration, line)], [
            "struct CGPoint: Sendable {", "var x: CGFloat", "var y: CGFloat", "init(x: CGFloat, y: CGFloat) {",
            "struct CGSize: Sendable {", "var width: CGFloat", "var height: CGFloat", "init(width: CGFloat, height: CGFloat) {",
            "struct CGRect: Sendable {", "var origin: CGPoint", "var size: CGSize", "init(origin: CGPoint, size: CGSize) {"])
        chosen = tc.stand_ins()["Tests/TourAuditTests/Geometry.swift"].decode("utf-8")
        self.assertNotRegex(chosen, r"(?m)^(?!//|import |typealias ).")

    def test_a_grdb_version_that_is_not_exact_fails(self):
        with self.assertRaisesRegex(tc.CutError, "one exact GRDB version"):
            tc.grdb_version('.package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0")')


class Manifest(unittest.TestCase):
    """The generated Package.swift is the kit's own, so a setting cannot drift from it."""

    TEXT = (tc.KIT / "Package.swift").read_text(encoding="utf-8")

    def test_every_line_of_the_kits_manifest_is_kept_but_the_ones_it_must_change(self):
        kept = tc.manifest(self.TEXT).split("\n")
        self.assertEqual([line.strip() for line in self.TEXT.split("\n") if line not in kept], [
            "#if os(macOS)", f'.package(url: "https://github.com/groue/GRDB.swift.git", exact: "{tc.grdb_version()}")',
            '.product(name: "GRDB", package: "GRDB.swift"),',
            '.process("Resources/Glyphs.xcassets"), .process("Resources/Yelp.xcassets"),',
            '"WSIEData", "DishEngine", "DishCatalogue", .product(name: "GRDB", package: "GRDB.swift"),'])

    def test_a_layers_new_setting_dependency_and_language_mode_reach_the_build(self):
        text = self.TEXT.replace("[.defaultIsolation(MainActor.self)]",
                                 '[.defaultIsolation(MainActor.self), .enableUpcomingFeature("ExistentialAny")]')
        text = text.replace('dependencies: ["DishEngine", "WSIEData"]', 'dependencies: ["WSIEData"]')
        text = text.replace("[.v6]", "[.v5]")
        made = tc.manifest(text)
        for part in ('.enableUpcomingFeature("ExistentialAny")', 'dependencies: ["WSIEData"]', "swiftLanguageModes: [.v5]"):
            self.assertIn(part, made)
        # Nothing added after it sets either again.
        added = made.split("// Added by")[1]
        self.assertNotIn("swiftSettings", added)
        self.assertNotIn("swiftLanguageModes", added)

    def test_only_the_typechecked_targets_stay_and_the_pure_ones_get_no_stand_in(self):
        added = tc.manifest(self.TEXT).split("// Added by")[1]
        self.assertIn("package.products = []\n", added)
        self.assertIn('package.targets.removeAll { !["StrictJSON", "DishCatalogue", "DishEngine", "WSIEData", "WSIEServices", "WSIEDesign", '
                      '"WSIEFeatures", "TourAudit", "WSIEFeaturesTests", "TourAuditTests"].contains($0.name) }\n', added)
        loop = 'for target in package.targets where !["StrictJSON", "DishCatalogue", "DishEngine", "TourAudit", "TourAuditTests"].contains(target.name) {\n'
        modules = json.loads(added.split(loop)[1].split("target.dependencies += ")[1].split("\n")[0])
        self.assertIn("SwiftUI", modules)
        self.assertEqual(modules, re.findall(r'^  \.target\(name: "(\w+)"', added, re.M))

    def test_a_manifest_it_cannot_change_fails(self):
        for text, words in ((self.TEXT.replace("#if os(macOS)", "#if canImport(Darwin)"), "one `#if os(macOS)`"),
                            (self.TEXT + "\n#if os(iOS)\n#endif\n", "one `#if os(macOS)`"),
                            (self.TEXT.replace("exact:", "from:"), "GRDB package 0 times")):
            with self.subTest(words), self.assertRaisesRegex(tc.CutError, re.escape(words)):
                tc.manifest(text)


class Checkout(unittest.TestCase):
    """The pinned commit, on real clones of a small repo; nothing is fetched."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        self.addCleanup(folder.cleanup)
        root = Path(folder.name)
        self.origin = root / "origin"
        self.origin.mkdir()
        self.git("init", "--quiet")
        for name, data in self.ONE.items():
            (self.origin / name).parent.mkdir(exist_ok=True)
            (self.origin / name).write_bytes(data)
        self.git("add", ".")
        self.git("commit", "--quiet", "-m", "one")
        self.git("tag", f"v{tc.grdb_version()}")
        self.commit = self.git("rev-parse", "HEAD")
        self.addCleanup(mock.patch.stopall)
        mock.patch.object(tc, "WORK", root / "work").start()
        mock.patch.object(tc, "GRDB_URL", self.origin.as_uri()).start()
        self.pin(self.commit)

    def git(self, *args):
        return subprocess.run(["git", "-C", str(self.origin), "-c", "user.name=t", "-c", "user.email=t@example.com",
                               "-c", "commit.gpgsign=false", "-c", "core.autocrlf=false", *args],
                              check=True, capture_output=True, text=True).stdout.strip()

    ONE = {"Package.swift": b"// one\n", "GRDB/A.swift": b"// a\n"}

    def pin(self, commit, files=ONE):
        mock.patch.object(tc, "GRDB_PINS", {tc.grdb_version(): (commit, tc.digest(files))}).start()

    def test_a_clone_at_the_pinned_commit_is_kept(self):
        self.assertEqual(tc.fetch(), 0)
        self.assertEqual(tc.grdb_sources(tc.grdb_checkout()), self.ONE)
        self.assertEqual(tc.fetch(), 0)

    def test_the_clone_has_the_commits_bytes_whatever_git_is_set_to(self):
        settings = {"GIT_CONFIG_COUNT": "2", "GIT_CONFIG_KEY_0": "core.autocrlf", "GIT_CONFIG_VALUE_0": "true",
                    "GIT_CONFIG_KEY_1": "core.eol", "GIT_CONFIG_VALUE_1": "crlf"}
        with mock.patch.dict(os.environ, settings):
            self.assertEqual(tc.fetch(), 0)

    def test_a_tag_that_moved_is_refused_and_never_gets_the_real_name(self):
        self.pin("0" * 40)
        with self.assertRaisesRegex(tc.CutError, f"at commit {self.commit}, not 0{{40}}"):
            tc.fetch()
        self.assertFalse(tc.grdb_checkout().exists())

    def test_a_wrong_hash_is_refused_at_the_fetch_and_the_error_gives_the_right_one(self):
        self.pin(self.commit, {})
        with self.assertRaisesRegex(tc.CutError, f"their hash is {tc.digest(self.ONE)}"):
            tc.fetch()
        self.assertFalse(tc.grdb_checkout().exists())

    def test_a_change_git_does_not_show_is_refused_on_every_use(self):
        def edit():
            (clone / "Package.swift").write_bytes(b"// two\n")

        def add():
            (clone / "GRDB" / "Evil.swift").write_bytes(b"// evil\n")

        def flag(name):
            edit()
            git("update-index", name, "Package.swift")

        def exclude():
            add()
            (clone / ".git" / "info").mkdir(exist_ok=True)
            (clone / ".git" / "info" / "exclude").write_bytes(b"Evil.swift\n")

        def hide_untracked():
            add()
            git("config", "status.showUntrackedFiles", "no")

        def break_index():
            edit()
            (clone / ".git" / "index").write_bytes(b"broken")

        def git(*args):
            subprocess.run(["git", "-C", str(clone), *args], check=True, capture_output=True)

        cases = {"edited": edit, "assume unchanged": lambda: flag("--assume-unchanged"),
                 "skip worktree": lambda: flag("--skip-worktree"), "excluded": exclude,
                 "untracked not shown": hide_untracked, "broken index": break_index,
                 "no manifest": lambda: (clone / "Package.swift").unlink(), "gone": lambda: (clone / "GRDB" / "A.swift").unlink(),
                 "renamed": lambda: (clone / "GRDB" / "A.swift").rename(clone / "GRDB" / "B.swift")}
        clone = tc.grdb_checkout()
        for name, change in cases.items():
            with self.subTest(name), mock.patch.object(tc, "write_tree") as write_tree, \
                    contextlib.redirect_stdout(io.StringIO()) as out:
                tc.remove(clone)
                tc.fetch()
                change()
                self.assertEqual((tc.main([]), tc.main(["--test"]), tc.main(["--fetch"])), (1, 1, 1))
                self.assertEqual(out.getvalue().count("does not hold the files pinned"), 3)
                self.assertEqual(out.getvalue().count(f"Delete the folder {clone} and run --fetch again"), 3)
                write_tree.assert_not_called()

    def test_a_later_use_runs_no_git(self):
        tc.fetch()
        with mock.patch.object(tc.subprocess, "Popen", side_effect=AssertionError("ran a program")):
            self.assertEqual(tc.fetch(), 0)
            self.assertEqual(tc.grdb_sources(tc.grdb_checkout()), self.ONE)

    def test_the_hash_tells_a_path_from_the_bytes_and_ignores_the_order(self):
        self.assertNotEqual(tc.digest({"a": b"b"}), tc.digest({"ab": b""}))
        self.assertNotEqual(tc.digest({"a": b"1", "b": b"2"}), tc.digest({"a": b"2", "b": b"1"}))
        self.assertEqual(tc.digest({"a": b"1", "B": b"2"}), tc.digest({"B": b"2", "a": b"1"}))

    def test_a_version_without_a_pin_fails(self):
        mock.patch.object(tc, "GRDB_PINS", {}).start()
        with self.assertRaisesRegex(tc.CutError, "add them to GRDB_PINS"):
            tc.fetch()

    def test_a_second_run_in_the_worktree_is_refused_until_the_first_ends(self):
        hold = (f"{IMPORT}"
                f"tc.WORK = tc.Path({str(tc.WORK)!r})\nwith tc.only_run(): print('held', flush=True); input()")
        first = subprocess.Popen([sys.executable, "-B", "-c", hold], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        with first, contextlib.redirect_stdout(io.StringIO()) as out:
            self.assertEqual(first.stdout.readline().strip(), b"held")
            self.assertEqual(tc.main(["--fetch"]), 1)
            self.assertIn("another run is using", out.getvalue())
            first.kill()
        self.assertEqual(tc.main(["--fetch"]), 0)


class Run(unittest.TestCase):
    def setUp(self):
        # main() locks this folder; a real run may be holding the worktree's own.
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        work = mock.patch.object(tc, "WORK", Path(folder.name))
        work.start()
        self.addCleanup(work.stop)

    def run_main(self, *argv):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = tc.main(list(argv))
        return code, out.getvalue()

    def test_a_missing_checkout_names_the_command(self):
        with mock.patch.object(tc, "grdb_checkout", return_value=Path("no-such-folder")):
            code, out = self.run_main()
        self.assertEqual(code, 1)
        self.assertIn("--fetch", out)

    SWIFT = [str(tc.ROOT / "scripts" / "swiftw.cmd")] if os.name == "nt" else ["swift"]

    def run_build(self, exit_code, *argv):
        """main() with builds that end with `exit_code`; checks what was built and where."""
        with mock.patch.object(tc, "grdb_checkout", return_value=Path(__file__).parent), \
                mock.patch.object(tc, "grdb_sources"), mock.patch.object(tc, "grdb_files", return_value={}), \
                mock.patch.object(tc, "write_tree") as write_tree, \
                mock.patch.object(tc.subprocess, "run", return_value=mock.Mock(returncode=exit_code)) as run:
            result = self.run_main(*argv)
        self.assertEqual(write_tree.call_args.args[0], tc.PACKAGE)
        # A failed build is the last one, and --test needs the debug build alone.
        debug = mock.call([*self.SWIFT, "build", "--build-tests"], cwd=tc.PACKAGE)
        release = mock.call([*self.SWIFT, "build", "-c", "release", "-Xswiftc", "-Onone", "-Xswiftc",
                             "-suppress-warnings", "--target", "WSIEFeatures"], cwd=tc.PACKAGE)
        self.assertEqual(run.call_args_list, [debug] if exit_code or argv else [debug, release])
        return result

    def test_a_build_that_passes_says_nothing(self):
        self.assertEqual(self.run_build(0), (0, ""))

    def test_a_failed_build_says_stand_in_or_real(self):
        code, out = self.run_build(1)
        self.assertEqual(code, 1)
        self.assertIn("Stand-in or real?", out)

    def test_code_that_does_not_compile_runs_no_test(self):
        with mock.patch.object(tc, "run_tests") as run_tests:
            code, out = self.run_build(1, "--test")
        self.assertEqual(code, 1)
        self.assertIn("the tests did not run, since the build", out)
        # The build may have failed for want of memory, not in the code.
        self.assertIn("the compiler died", out)
        run_tests.assert_not_called()

    def test_the_tests_run_on_the_build_that_passed(self):
        for why, expected in ((None, 0), ("a test failed", 1)):
            with self.subTest(why), mock.patch.object(tc, "run_tests", return_value=why) as run_tests:
                code, out = self.run_build(0, "--test")
                self.assertEqual(code, expected)
                self.assertEqual("a test failed" in out, expected == 1)
                run_tests.assert_called_once_with([*self.SWIFT, "test", "--skip-build", "--filter", "WSIEFeaturesTests"], tc.PACKAGE, tc.TEST_SECONDS)

    @staticmethod
    def known(test, name, kind="function", **keys):
        return json.dumps({"kind": "test", "payload": {"id": test, "kind": kind, "name": name, **keys}})

    @staticmethod
    def event(kind, test):
        return json.dumps({"kind": "event", "payload": {"kind": kind, "testID": test}})

    def run_script(self, script, seconds=60):
        with contextlib.redirect_stdout(io.StringIO()):
            return tc.run_tests([sys.executable, "-I", "-c", script], ".", seconds)

    def test_a_test_run_passes_only_if_a_test_passed(self):
        self.assertIsNone(self.run_script("print('Test run with 39 tests in 7 suites passed after 2 seconds.')"))
        self.assertIn("no test passed", self.run_script("print('Test run with 0 tests in 0 suites passed after 0 s.')"))
        self.assertIn("no test passed", self.run_script(""))
        self.assertIn("exited 3", self.run_script("print('Test run with 2 tests passed after 1 s.'); raise SystemExit(3)"))

    @staticmethod
    def orphan(alive):
        """A run whose grandchild writes `alive` after 6 s, unless it is stopped too. Its parent has
        ended and it has a session of its own, so neither the process tree nor a session holds it."""
        child = f"import time; time.sleep(6); open({str(alive)!r}, 'w').close()"
        parent = f"import subprocess, sys; subprocess.Popen([sys.executable, '-I', '-c', {child!r}], start_new_session=True)"
        return f"import subprocess, sys, time\nsubprocess.run([sys.executable, '-I', '-c', {parent!r}])\n"

    def test_a_run_past_its_budget_is_stopped_with_all_it_started_and_names_the_test(self):
        with tempfile.TemporaryDirectory() as folder:
            alive = Path(folder) / "alive"
            events = "\n".join([self.known("quick", "quick()"), self.known("slow", "slow(_:)"),
                                self.event("testStarted", "quick"), self.event("testStarted", "slow"),
                                self.event("testEnded", "quick")])
            with warnings.catch_warnings(record=True) as warned:
                warnings.simplefilter("always")
                why = self.run_script(self.orphan(alive) + "open(sys.argv[sys.argv.index('--event-stream-output-path') + 1], 'w')"
                                      f".write({events!r})\ntime.sleep(60)", seconds=3)
            self.assertEqual([str(warning.message) for warning in warned if issubclass(warning.category, ResourceWarning)
                              and "still running" in str(warning.message)], [])
            time.sleep(5)
            self.assertFalse(alive.exists())
        self.assertIn("budget of 3 s", why)
        self.assertTrue(why.endswith("Not finished: slow(_:)"), why)

    def test_a_script_that_is_ended_leaves_no_test_running(self):
        # Windows has no SIGTERM to catch: there the job object ends the run with the script.
        signals = ["SIGKILL"] if os.name == "nt" else ["SIGINT", "SIGTERM", "SIGHUP"]
        for name in signals:
            with self.subTest(name), tempfile.TemporaryDirectory() as folder:
                alive, begun = Path(folder) / "alive", Path(folder) / "begun"
                run = self.orphan(alive) + f"open({str(begun)!r}, 'w').close(); time.sleep(60)"
                script = (f"{IMPORT}"
                          f"tc.end_cleanly_on_signals()\ntc.run_tests([sys.executable, '-I', '-c', {run!r}], '.', 60)")
                process = subprocess.Popen([sys.executable, "-B", "-c", script], stdout=subprocess.DEVNULL,
                                           stderr=subprocess.DEVNULL)
                limit = time.monotonic() + 30
                while not begun.exists() and time.monotonic() < limit:
                    time.sleep(0.05)
                self.assertTrue(begun.exists())
                process.kill() if os.name == "nt" else process.send_signal(getattr(signal, name))
                self.assertNotEqual(process.wait(timeout=20), 0)
                time.sleep(7)
                self.assertFalse(alive.exists())

    def test_a_run_that_ends_by_itself_leaves_nothing_running(self):
        with tempfile.TemporaryDirectory() as folder:
            alive = Path(folder) / "alive"
            self.assertIsNone(self.run_script(self.orphan(alive) + "print('Test run with 1 test passed after 1 s.')"))
            time.sleep(7)
            self.assertFalse(alive.exists())

    def test_a_process_that_will_not_die_is_named_and_does_not_hold_the_script(self):
        """Every process still alive is named, the sleeper among them, and all are gone once it wakes.
        One process or more: on Windows a virtual environment's python starts the real one as its child."""
        started = tc.Job if os.name == "nt" else tc.Descendants
        with tempfile.TemporaryDirectory() as folder:
            sleeper = Path(folder) / "sleeper"
            child = f"import os, time; open({str(sleeper)!r}, 'w').write(str(os.getpid())); time.sleep(5)"
            run = (f"import pathlib, subprocess, sys, time; subprocess.Popen([sys.executable, '-c', {child!r}])\n"
                   f"while not (p := pathlib.Path({str(sleeper)!r})).exists() or not p.read_text(): time.sleep(0.05)")
            with mock.patch.object(started, "kill") as kill, mock.patch.object(tc, "STOP_SECONDS", 0.5), \
                    mock.patch.object(started, "close", autospec=True) as close, \
                    contextlib.redirect_stdout(io.StringIO()) as out:
                tc.run_tests([sys.executable, "-I", "-c", run], ".", 60)
            held = close.call_args.args[0]
            self.addCleanup(held.close)
            kill.assert_called()
            named = re.search(r"did not end: (\d+(?:, \d+)*)\n", out.getvalue())
            self.assertIsNotNone(named, out.getvalue())
            named = set(map(int, named[1].split(", ")))
            self.assertIn(int(sleeper.read_text()), named)
            self.assertLessEqual(set(held.alive()), named)
            limit = time.monotonic() + 30
            while held.alive() and time.monotonic() < limit:
                time.sleep(0.05)
            self.assertEqual([], held.alive())

    def test_a_stopped_run_says_what_had_not_finished(self):
        # Two suites with a test of one name, and a display name.
        a, a2, b = self.known("S.a()", "a()"), self.known("T.a()", "a()"), self.known("S.b()", "b()", displayName="b (1)")
        suite = self.known("S", "S", kind="suite")
        for lines, words in (
                ([], "No test had started."),
                ([suite, a, self.event("testStarted", "S")], "No test had started."),
                ([a, b, self.event("testStarted", "S.a()"), self.event("testStarted", "S.b()"),
                  self.event("testEnded", "S.a()"), '{"kind":"ev'], "Not finished: b (1)"),
                ([a, a2, self.event("testStarted", "S.a()"), self.event("testStarted", "T.a()"),
                  self.event("testEnded", "S.a()")], "Not finished: a()"),
                ([suite, a, self.event("testStarted", "S"), self.event("testStarted", "S.a()"),
                  self.event("testEnded", "S.a()")],
                 "Every test that started had finished; the run hung after them or before the next.")):
            with self.subTest(words):
                self.assertEqual(tc.unfinished("\n".join(lines)), words)

    def test_write_tree_removes_a_stale_file_and_keeps_the_build(self):
        with tempfile.TemporaryDirectory() as name:
            folder = Path(name)
            tc.write_tree(folder, {"Sources/A/a.swift": b"a", "Sources/B/b.swift": b"b"})
            (folder / ".build").mkdir()
            (folder / ".build" / "kept").write_bytes(b"")
            before = (folder / "Sources/A/a.swift").stat().st_mtime_ns
            tc.write_tree(folder, {"Sources/A/a.swift": b"a"})
            left = {p.relative_to(folder).as_posix() for p in folder.rglob("*") if p.is_file()}
            self.assertEqual(left, {"Sources/A/a.swift", ".build/kept"})
            self.assertFalse((folder / "Sources/B").exists())
            self.assertEqual((folder / "Sources/A/a.swift").stat().st_mtime_ns, before)


if __name__ == "__main__":
    unittest.main()
