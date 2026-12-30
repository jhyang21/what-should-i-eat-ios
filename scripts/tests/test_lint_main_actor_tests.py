"""Tests for scripts/lint_main_actor_tests.py. Run: python -m unittest discover -s scripts/tests"""

import contextlib
import io
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import lint_main_actor_tests as lint  # noqa: E402

PARENT = "import Testing\n@Suite(.serialized)\nstruct MainActorTests {}\n"


class Outside(unittest.TestCase):
    CAUGHT = {
        "no word that the test is off the main actor": [
            ("@MainActor\n@Test func a() {}", [2]),
            ("@Test func a() {}", [1]),
            ("@Test @MainActor func a() {}", [1]),
            ("@MainActor struct A {\n    @Test func a() {}\n    @Test func b() {}\n}", [2, 3]),
            ("struct A {\n    @Test func a() {}\n}", [2]),
        ],
        "an extension takes its type's isolation, which another file may hold": [
            ("extension A {\n    @Test func a() {}\n}", [2]),
            ("extension MainActorTests { struct A {} }\nextension A {\n    @Test func a() {}\n}", [3]),
        ],
        "the test or its nearest type names the main actor": [
            ("nonisolated struct A {\n    @MainActor @Test func a() {}\n}", [2]),
            ('nonisolated struct A {\n    @MainActor\n    @Test(arguments: [f(1)]) func a() {}\n}', [3]),
            ("nonisolated struct A {\n    @Test(.timeLimit(.minutes(1))) @MainActor func a() {}\n}", [2]),
            ("nonisolated enum A {\n    @MainActor struct B {\n        @Test func a() {}\n    }\n}", [3]),
            ("nonisolated struct A {\n    @Swift.MainActor @Test func a() {}\n}", [2]),
            ("@MainActor struct A {\n    @Testing.Test func a() {}\n}", [2]),
        ],
        "near the parent, but not in it": [
            ("struct MainActorTestsToo {\n    @Test func a() {}\n}", [2]),
            ("extension MainActorTests {}\n@Test func a() {}", [2]),
        ],
        "only the nearest type's word counts, so one the lint cannot read is a finding": [
            ("nonisolated enum N {\n    struct B: OnMainActor {\n        @Test func a() {}\n    }\n}", [3]),
            ("nonisolated enum N {\n    @MainActor @Suite(.enabled(if: a(b()))) struct B {\n        @Test func a() {}\n"
             "    }\n}", [3]),
        ],
        "a nonisolated member before the test does not lend its word": [
            ("@MainActor struct A {\n    nonisolated static let k = 1\n    @Test func a() {}\n}", [3]),
        ],
        "the test before does not lend its attribute": [
            ("nonisolated struct A {\n    @Test func a() {}\n    @MainActor @Test func b() {}\n}", [3]),
        ],
    }
    CLEAN = [
        "extension MainActorTests {\n    @MainActor struct A {\n        @Test func a() {}\n    }\n}",
        "extension MainActorTests {\n    @MainActor @Test func a() {}\n}",
        "extension MainActorTests.A {\n    @Test func a() {}\n}",
        "#if DEBUG\nextension MainActorTests {\n    struct A { @Test func a() {} }\n}\n#endif",
        "nonisolated struct A {\n    @Test func a() {}\n}",
        "@Suite(.timeLimit(.minutes(1)))\nnonisolated struct A {\n    @Test func a() {}\n}",
        "@MainActor func helper() {}\nnonisolated struct A {\n    @MainActor func b() {}\n    @Test func a() {}\n}",
        "actor A {\n    @Test func a() {}\n}",
        "nonisolated extension A {\n    @Test func a() {}\n}",
        "import struct Foundation.URL\nextension MainActorTests {\n    @MainActor struct A { @Test func a() {} }\n}",
        "@Test nonisolated func a() {}",
        "// @Test func a() {}\nlet s = \"@Test func a() {}\"",
    ]

    def test_each_is_caught(self):
        for why, cases in self.CAUGHT.items():
            for source, lines in cases:
                with self.subTest(why=why, source=source):
                    self.assertEqual(lint.outside(source), lines)

    def test_none_is_caught(self):
        for source in self.CLEAN:
            with self.subTest(source=source):
                self.assertEqual(lint.outside(source), [])

    def test_each_kind_of_type_is_read(self):
        for kind in ("struct", "class", "enum", "actor", "extension"):
            with self.subTest(kind=kind):
                source = f"nonisolated enum N {{\n    @MainActor {kind} B {{ @MainActor @Test func a() {{}} }}\n}}"
                self.assertEqual([found[3:] for found in lint.types(source)], [("enum", "N"), (kind, "B")])

    def test_each_modifier_is_read(self):
        for word in ("public", "internal", "package", "private", "fileprivate", "final", "static", "indirect"):
            with self.subTest(word=word):
                self.assertIn("@MainActor", lint.types(f"@MainActor {word} class B {{}}")[0][2])


class Main(unittest.TestCase):
    def run_on(self, files):
        with tempfile.TemporaryDirectory() as folder:
            for name, text in files.items():
                path = Path(folder) / lint.TESTS / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text, encoding="utf-8")
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                code = lint.main(Path(folder))
        return code, out.getvalue()

    def test_a_clean_target_passes(self):
        code, _ = self.run_on({"P.swift": PARENT, "Sub/A.swift": "extension MainActorTests { @Test func a() {} }"})
        self.assertEqual(code, 0)

    def test_a_stray_test_is_named(self):
        code, out = self.run_on({"P.swift": PARENT, "Sub/A.swift": "\n@Test func a() {}"})
        self.assertEqual(code, 1)
        self.assertIn(f"{lint.TESTS}/Sub/A.swift:2:", out)

    def test_a_brace_in_a_raw_string_is_refused(self):
        code, out = self.run_on({"P.swift": PARENT, "A.swift":
                                 'extension MainActorTests { @Test func a() { f(#"a "{" b"#) } }\n@Test func b() {}'})
        self.assertEqual(code, 1)
        self.assertIn("A.swift:1: its braces do not balance", out)

    def test_the_parent_is_checked(self):
        for text, said in [
            ("", "declared 0 times"),
            (PARENT * 2, "declared 2 times"),
            ("struct MainActorTests {}", "is not `.serialized`"),
            ("\n@Suite(/* .serialized */)\nstruct MainActorTests {}", "P.swift:3: MainActorTests is not `.serialized`"),
            ("@Suite(serialized)\nstruct MainActorTests {}", "is not `.serialized`"),
            ("@Suite(.serialized, .timeLimit(.minutes(1)))\nstruct MainActorTests {}", "sets a time limit"),
        ]:
            with self.subTest(text=text):
                code, out = self.run_on({"P.swift": text})
                self.assertEqual(code, 1)
                self.assertIn(said, out)


if __name__ == "__main__":
    unittest.main()
