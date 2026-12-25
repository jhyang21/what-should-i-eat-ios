"""Tests for scripts/lint_test_waits.py. Run: python -m unittest discover -s scripts/tests"""

import contextlib
import io
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import lint_test_waits  # noqa: E402


class Spins(unittest.TestCase):
    """Each source is a spin wait the lint must catch, on the line given."""

    CASES = [
        ("while log.steps.isEmpty { await Task.yield() }", [1]),
        ('while !steps.contains("forget") { await Task.yield() }', [1]),
        ("x()\nwhile a, b {\n    n += 1\n    await Task.yield()\n}", [2]),
        ("while x {\n    if y { await Task.yield() }\n}", [1]),
        ('while !steps.contains(where: { $0 == "a" }) { await Task.yield() }', [1]),
        ("repeat {\n    await Task.yield()\n} while flag", [1]),
        ("while a { await Task . yield ( ) }", [1]),
        ("for _ in 0..<10 { await Task.yield() }", [1]),
        ("for try await x in stream {\n    await Task.yield()\n}", [1]),
        # An argument label `for` or a `repeat each` pack is no loop, and the scan goes on.
        ("func a(for b: Int) {}\nwhile x { await Task.yield() }", [2]),
        ("func a<each T>(_ t: repeat each T) {}\nwhile x { await Task.yield() }", [2]),
    ]

    def test_each_spin_is_caught(self):
        for source, lines in self.CASES:
            with self.subTest(source=source):
                self.assertEqual(lint_test_waits.spins(source), lines)


class Clean(unittest.TestCase):
    """Each source waits without a spin, or names the call only in a comment or string."""

    CASES = [
        'try await log.reached("stop")',
        "for _ in 0..<n { await Task.detached {}.value }",
        "while x { n += 1 }\nawait Task.yield()",
        "repeat { n += 1 } while x\nawait Task.yield()",
        "// while a { await Task.yield() }",
        "/* while a {\n await Task.yield() } */",
        'let s = "while a { await Task.yield() }"',
        'let s = """\nwhile a { await Task.yield() }\n"""',
        "while deadline > now { try await Task.sleep(for: .milliseconds(10)) }",
        "let whileYield = Task.yield",
        "try await Task.sleep(for: window)\nawait Task.yield()",
        "items.forEach { _ in }\nawait Task.yield()",
    ]

    def test_none_is_caught(self):
        for source in self.CASES:
            with self.subTest(source=source):
                self.assertEqual(lint_test_waits.spins(source), [])


class Polls(unittest.TestCase):
    """A loop of `Task.sleep` is a poll; one sleep, or a label `for:`, is not."""

    CASES = [
        ("while a { try await Task.sleep(for: .milliseconds(10)) }", [1]),
        ("x()\nfor _ in 0..<3 {\n    try await Task.sleep(nanoseconds: 1)\n}", [2]),
        ("repeat {\n    try await Task.sleep(for: t)\n} while a", [1]),
        ("while a { try await Task<Never, Never>.sleep(for: t) }", [1]),
        ("while a { try await clock.sleep(for: .milliseconds(10)) }", [1]),
        ("func a(for b: Int) {}\nwhile x { try await Task.sleep(for: t) }", [2]),
    ]
    CLEAN = [
        "try await Task.sleep(for: window)",
        "while a { n += 1 }\ntry await Task.sleep(for: window)",
        'try await Wait.until("a") { a }',
    ]

    def test_each_poll_is_caught(self):
        for source, lines in self.CASES:
            with self.subTest(source=source):
                self.assertEqual(lint_test_waits.polls(source), lines)

    def test_none_is_caught(self):
        for source in self.CLEAN:
            with self.subTest(source=source):
                self.assertEqual(lint_test_waits.polls(source), [])


class Main(unittest.TestCase):
    def run_main(self, files):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name, text in files.items():
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text, encoding="utf-8")
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                status = lint_test_waits.main(root, ("Tests",))
            return status, out.getvalue()

    def test_a_spin_fails_with_its_place(self):
        status, out = self.run_main({
            "Tests/A/ATests.swift": "func f() async {\n    while x { await Task.yield() }\n}\n",
            "Tests/B.swift": 'try await log.reached("a")\n',
        })
        self.assertEqual(status, 1)
        self.assertIn("Tests/A/ATests.swift:2:", out)
        self.assertNotIn("B.swift", out)

    POLL = "func f() async throws {\n    while x { try await Task.sleep(for: t) }\n}\n"

    def test_a_poll_fails_outside_the_wait_file(self):
        status, out = self.run_main({"Tests/A/ATests.swift": self.POLL, "Tests/A/Wait.swift": self.POLL})
        self.assertEqual(status, 1)
        self.assertIn("Tests/A/ATests.swift:2:", out)
        self.assertNotIn("Wait.swift", out)

    def test_the_wait_file_may_not_spin(self):
        status, out = self.run_main({"Tests/A/Wait.swift": "while x { await Task.yield() }\n"})
        self.assertEqual(status, 1)
        self.assertIn("Tests/A/Wait.swift:1:", out)

    def test_wait_files_must_match(self):
        status, out = self.run_main({"Tests/A/Wait.swift": "enum Wait {}\n", "Tests/B/Wait.swift": "enum Wait { }\n"})
        self.assertEqual(status, 1)
        self.assertIn("Tests/B/Wait.swift:1: differs from Tests/A/Wait.swift", out)
        status, _ = self.run_main({"Tests/A/Wait.swift": "enum Wait {}\n", "Tests/B/Wait.swift": "enum Wait {}\n"})
        self.assertEqual(status, 0)

    def test_no_hand_made_wait_passes(self):
        status, _ = self.run_main({"Tests/B.swift": 'try await log.reached("a")\n'})
        self.assertEqual(status, 0)

    def test_it_reads_the_test_folders(self):
        for folder in lint_test_waits.ROOTS:
            self.assertTrue((lint_test_waits.ROOT / folder).is_dir(), folder)


if __name__ == "__main__":
    unittest.main()
