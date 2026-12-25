#!/usr/bin/env python3
"""Tests for scripts/ci/check_shipped_migrations.py, and a run on the real
files. Run: python3 -I -B scripts/ci/test_check_shipped_migrations.py"""

from __future__ import annotations

import importlib.util
import subprocess
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location("check_shipped_migrations", HERE / "check_shipped_migrations.py")
csm = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(csm)


def project(app_deps: str, test_deps: str = "") -> str:
    return f"""name: App
packages:
  WSIEKit:
    path: Packages/WSIEKit
targets:
  App:
    type: application
    sources:
      - path: App
    dependencies:
      # The composition root.
{app_deps}
    settings:
      base:
        PRODUCT_NAME: App # trailing comment
  AppTests:
    type: bundle.unit-test
    dependencies:
      - target: App
{test_deps}
"""


def dep(product: str | None, package: str = "WSIEKit") -> str:
    lines = f"      - package: {package}\n"
    return lines + (f"        product: {product}\n" if product else "")


PACKAGE = """// swift-tools-version: 6.2
import PackageDescription
// .library(name: "Commented", targets: ["WSIEData"]),
var products: [Product] = [
    .library(name: "DishEngine", targets: ["DishEngine"]),
]
var targets: [Target] = [
    .target(name: "DishEngine", dependencies: []),
]
#if os(macOS)
dependencies.append(.package(url: "https://example.com/GRDB.swift.git", exact: "7.0.0"))
products += [
    .library(name: "WSIEData", targets: ["WSIEData"]),
    .library(name: "WSIEServices", targets: ["WSIEServices"]),
    .library(name: "WSIEFeatures", targets: ["WSIEFeatures"]),
]
targets += [
    .target(name: "WSIEData", dependencies: [
        "DishEngine", .product(name: "GRDB", package: "GRDB.swift", condition: .when(platforms: [.iOS])),
    ]),
    .target(name: "WSIEServices", dependencies: ["DishEngine"]),
    .target(name: "WSIEFeatures", dependencies: ["WSIEServices", .target(name: "WSIEData")]),
    .testTarget(name: "WSIEDataTests", dependencies: ["WSIEData"]),
]
#endif
"""

SCHEMA = '''struct Migration: Sendable {
    let id: String
    let statements: [String]
}

enum Schema {
    // Migration(id: "v0", statements: old),
    static let migrations: [Migration] = [
        Migration(id: "v1", statements: v1),
        Migration(
            id: "v2", statements: v2),
    ]

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        // In order.
        for migration in migrations {
            let statements = migration.statements
            migrator.registerMigration(migration.id) { db in
                for statement in statements {
                    try db.execute(sql: statement)
                }
            }
        }
        return migrator
    }

    private static let v1: [String] = [
        // The "first" table.
        """
        CREATE TABLE t (
          a TEXT DEFAULT ' '
        )
        """,
        "INSERT INTO t (a) VALUES ('x')",
    ]
    private static let v2: [String] = [
        "DROP TABLE t",
    ]
}
'''
V1 = csm.fingerprint(["CREATE TABLE t ( a TEXT DEFAULT ' ' )", "INSERT INTO t (a) VALUES ('x')"])
V2 = csm.fingerprint(["DROP TABLE t"])

LISTING = "# Migrations that have reached a device.\n#   <id> <fingerprint>\n"


class CheckTests(unittest.TestCase):
    def problems(self, app_deps: str, listing: str = LISTING, test_deps: str = "") -> list[str]:
        return csm.check(project(app_deps, test_deps), PACKAGE, SCHEMA, listing)

    def test_direct_link_needs_every_migration_listed(self):
        found = self.problems(dep("WSIEData"))
        self.assertEqual(len(found), 2)
        self.assertIn("migration v1 ", found[0])
        self.assertIn("migration v2 ", found[1])

    def test_link_through_another_product_counts(self):
        self.assertEqual(len(self.problems(dep("WSIEFeatures"))), 2)

    def test_entry_without_product_counts(self):
        self.assertEqual(len(self.problems(dep(None))), 2)

    def test_partial_list_names_the_rest(self):
        found = self.problems(dep("WSIEData"), LISTING + f"v1 {V1:#x}\n")
        self.assertEqual(len(found), 1)
        self.assertIn("migration v2 ", found[0])

    def test_full_list_passes(self):
        self.assertEqual(self.problems(dep("WSIEData"), LISTING + f"v1 {V1:#x}\n  v2 {V2:#x}\n\n"), [])

    def test_a_changed_or_removed_listed_migration_fails(self):
        listing = LISTING + f"v1 {V1:#x}\nv2 {V2:#x}\n"
        linked = project(dep("WSIEData"))
        changed = csm.check(linked, PACKAGE, SCHEMA.replace("a TEXT", "a INTEGER"), listing)
        self.assertEqual(len(changed), 1)
        self.assertIn("shipped migration v1 changed", changed[0])
        self.assertIn("shipped migration v0 ", self.problems(dep("WSIEData"), listing + "v0 0x1\n")[0])
        # Changed, and listed twice.
        self.assertEqual(len(self.problems(dep("WSIEData"), listing + "v1 0x1\n")), 2)

    def test_a_changed_listed_migration_fails_without_a_link(self):
        self.assertEqual(self.problems(dep("DishEngine")), [])
        found = self.problems(dep("DishEngine"), LISTING + "v1 0x1\n")
        self.assertEqual(len(found), 1)
        self.assertIn("shipped migration v1 changed", found[0])

    def test_the_schema_starts_with_the_listed_migrations_in_order(self):
        listing = LISTING + f"v1 {V1:#x}\nv2 {V2:#x}\n"
        first = '        Migration(id: "v1", statements: v1),\n'
        second = '        Migration(\n            id: "v2", statements: v2),\n'
        swapped = SCHEMA.replace(first + second, second + first)
        self.assertNotEqual(swapped, SCHEMA)
        for deps in (dep("WSIEData"), dep("DishEngine")):
            found = csm.check(project(deps), PACKAGE, swapped, listing)
            self.assertEqual(len(found), 1, found)
            self.assertIn("must start with the listed ones in the list's order (v1, v2); it has v2, v1", found[0])
        # An unlisted one ahead of a listed one.
        found = csm.check(project(dep("DishEngine")), PACKAGE, swapped, LISTING + f"v1 {V1:#x}\n")
        self.assertEqual(len(found), 1, found)

    def test_a_line_listed_twice_fails(self):
        listing = LISTING + f"v1 {V1:#x}\nv1 {V1:#x}\n"
        self.assertEqual(len(csm.check(project(dep("DishEngine")), PACKAGE, SCHEMA, listing)), 1)

    def test_a_release_ships_only_what_main_lists(self):
        listing = LISTING + f"v1 {V1:#x}\nv2 {V2:#x}\n"
        linked, on_main = project(dep("WSIEData")), [("v1", V1)]
        found = csm.check(linked, PACKAGE, SCHEMA, listing, on_main)
        self.assertEqual(len(found), 1, found)
        self.assertIn("migration v2 is listed here but not on main", found[0])
        self.assertEqual(csm.check(linked, PACKAGE, SCHEMA, listing, on_main + [("v2", V2)]), [])
        self.assertEqual(csm.check(linked, PACKAGE, SCHEMA, listing, on_main, frozen_only=True), [])
        self.assertEqual(csm.check(linked, PACKAGE, SCHEMA, LISTING, on_main, frozen_only=True), [])

    def test_sql_the_fingerprint_would_read_wrongly_raises(self):
        """Each pair is two schemas `normalized` makes one."""
        for a, b in (("CREATE TABLE t (a -- note\n, b)", "CREATE TABLE t (a -- note , b)"),
                     ("SELECT 1 /* it's */ + ' x'", "SELECT 1 /* it's */ + '  x'"),
                     ("CREATE TABLE t ([a b])", "CREATE TABLE t ([a  b])"),
                     ("CREATE TABLE t (`a b`)", "CREATE TABLE t (`a  b`)"),
                     ("CREATE TABLE t (a\u00a0b)", "CREATE TABLE t (a\u2003b)")):
            with self.subTest(a=a):
                self.assertEqual(csm.normalized(a), csm.normalized(b))
                for sql in (a, b):
                    with self.assertRaisesRegex(ValueError, "which the fingerprint cannot read"):
                        csm.fingerprint([sql])
        with self.assertRaisesRegex(ValueError, "`--`"):
            csm.schema_fingerprints(SCHEMA.replace("a TEXT DEFAULT", "a TEXT -- the name\n          DEFAULT"))

    def test_an_unreadable_listed_line_raises(self):
        for line in ("v1", "v1 abc", "v1 0x", "v1 0xXYZ", "v1 0x1 0x2"):
            with self.subTest(line=line), self.assertRaises(ValueError):
                self.problems(dep("WSIEData"), LISTING + line + "\n")

    def test_layout_does_not_count_but_quoted_space_does(self):
        self.assertEqual(csm.schema_fingerprints(SCHEMA.replace("a TEXT DEFAULT", "a  TEXT\n            DEFAULT")),
                         {"v1": V1, "v2": V2})
        self.assertNotEqual(csm.schema_fingerprints(SCHEMA.replace("' '", "'  '"))["v1"], V1)

    def test_a_dependency_in_flow_style_raises(self):
        inline = "{package: WSIEKit, product: WSIEData}"
        with self.assertRaises(ValueError):
            self.problems(f"      - {inline}\n")
        block = project(dep("DishEngine"))
        head = "    dependencies:\n      # The composition root.\n"
        self.assertIn(head, block)
        with self.assertRaises(ValueError):
            csm.app_products(block.replace(head + dep("DishEngine"), f"    dependencies: [{inline}]\n"))

    def test_a_migration_it_cannot_read_raises(self):
        """Such a migration would ship unlisted if the check passed it over."""
        first = "Migration(id: \"v1\", statements: v1),"
        for extra in ('.init(id: "v3", statements: v2),', 'Migration.init(id: "v3", statements: v2),',
                      'Migration (id: "v3", statements: v2),', "Migration(id: third, statements: v2),",
                      'Migration(id: #"v3"#, statements: v2),', "v3Migration,"):
            with self.subTest(extra=extra), self.assertRaises(ValueError):
                csm.migrations(SCHEMA.replace(first, first + " " + extra))
        for more in (" + later", "\n        + later"):
            for old in ("statements: v2),\n    ]", '"DROP TABLE t",\n    ]'):
                with self.subTest(more=more, old=old), self.assertRaises(ValueError):
                    self.assertIn(old, SCHEMA)
                    csm.schema_fingerprints(SCHEMA.replace(old, old + more))

    def test_statement_shapes_it_cannot_read_raise(self):
        drop = '"DROP TABLE t",'
        for bad in ('"DROP TABLE \\(name)",', 'drop,', '"DROP " + "TABLE t",', '#"DROP TABLE t"#,', '',
                    '"""\n        DROP TABLE t', '"""\n      DROP TABLE t\n        """,'):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                csm.schema_fingerprints(SCHEMA.replace(drop, bad))
        for old, new in (("statements: v2", "statements: v3"), ("statements: v2", "statements: v1 + v2"),
                         ('id: "v2"', 'id: "v1"')):
            with self.subTest(new=new), self.assertRaises(ValueError):
                csm.schema_fingerprints(SCHEMA.replace(old, new))

    def test_no_data_link_passes_with_an_empty_list(self):
        self.assertEqual(self.problems(dep("DishEngine") + dep("WSIEServices")), [])
        self.assertEqual(self.problems(dep("WSIEData", package="Other")), [])

    def test_only_application_targets_count(self):
        self.assertEqual(self.problems(dep("DishEngine"), test_deps=dep("WSIEData")), [])

    def test_unknown_product_is_a_problem(self):
        found = self.problems(dep("WSIEDataNew"))
        self.assertEqual(len(found), 1)
        self.assertIn("WSIEDataNew", found[0])

    def test_unreadable_files_raise(self):
        with self.assertRaises(ValueError):
            csm.check("name: App\n", PACKAGE, SCHEMA, LISTING)
        with self.assertRaises(ValueError):
            csm.check(project(dep("WSIEData")).replace("application", "framework"), PACKAGE, SCHEMA, LISTING)
        with self.assertRaises(ValueError):
            csm.check(project(dep("WSIEData")), PACKAGE, "enum Schema {}", LISTING)
        with self.assertRaises(ValueError):
            csm.check(project(dep("WSIEData")), PACKAGE.replace('name: "WSIEData"', 'name: "Data"'), SCHEMA,
                      LISTING)

    def test_nested_target_reference_keeps_its_dependencies(self):
        """A `.target(name:)` in a dependency list is a reference: it must
        not wipe the dependencies of the target it names."""
        package = PACKAGE.replace('.target(name: "WSIEServices", dependencies: ["DishEngine"]),',
                                  '.target(name: "WSIEServices", dependencies: ["WSIEData"]),')
        package = package.replace('dependencies: ["WSIEServices", .target(name: "WSIEData")]',
                                  'dependencies: [.target(name: "WSIEServices"), .byName(name: "DishEngine")]')
        self.assertIn("WSIEServices", csm.reaching_products(package)[1])
        self.assertEqual(len(csm.check(project(dep("WSIEServices")), package, SCHEMA, LISTING)), 2)

    def test_double_slash_inside_a_string_is_not_a_comment(self):
        package = PACKAGE.replace('.target(name: "WSIEServices", dependencies: ["DishEngine"]),',
                                  '.target(name: "WSIEServices", path: "Sources//Services", dependencies: ["WSIEData"]),')
        self.assertIn("WSIEServices", csm.reaching_products(package)[1])

    def test_shapes_it_cannot_read_raise(self):
        services = '.target(name: "WSIEServices", dependencies: ["DishEngine"]),'
        for bad in ('.target(name: "WSIEServices", dependencies: servicesDeps),',
                    '.target(name: "WSIEServices", dependencies: ["DishEngine", someDependency]),',
                    '.target(name: "WSIEServices", dependencies: [.foo(name: "WSIEData")]),',
                    '.target(dependencies: ["WSIEData"], name: "WSIEServices"),',
                    services + "\n    " + services,
                    services + '\n    .library(name: "Extra"),'):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                csm.reaching_products(PACKAGE.replace(services, bad))

    def test_block_comment_names_its_file(self):
        with self.assertRaisesRegex(ValueError, "Schema.swift"):
            csm.migrations("/* old */\n" + SCHEMA)

    def test_parsers(self):
        self.assertEqual(csm.migrations(SCHEMA), [("v1", "v1"), ("v2", "v2")])
        self.assertEqual(csm.listed_migrations(LISTING + "v1 0x1\n"), [("v1", 1)])
        declared, reaching = csm.reaching_products(PACKAGE)
        self.assertEqual(declared, {"DishEngine", "WSIEData", "WSIEServices", "WSIEFeatures"})
        self.assertEqual(reaching, {"WSIEData", "WSIEFeatures"})


class MigratorTests(unittest.TestCase):
    """Only `Schema.migrations` is registered, as the check reads it."""

    def problems(self, schema: str = SCHEMA, **others: str) -> list[str]:
        return csm.migrator_problems({csm.SCHEMA: schema, **others})

    def test_the_pinned_migrator_passes(self):
        self.assertEqual(self.problems(**{"App/A.swift": "try Schema.migrator.migrate(writer)"}), [])

    def test_a_changed_migrator_fails(self):
        for old, new in (("= migration.statements\n", "= migration.statements.dropLast()\n"),
                         ("in migrations {", "in migrations.reversed() {"),
                         ("        return migrator\n",
                          '        migrator.registerMigration("v3") { db in }\n        return migrator\n'),
                         ("    let statements: [String]\n",
                          "    let statements: [String]\n    init(id: String, statements: [String]) {\n"
                          "        self.id = id\n        self.statements = []\n    }\n")):
            with self.subTest(new=new):
                self.assertEqual(SCHEMA.count(old), 1)
                found = self.problems(SCHEMA.replace(old, new))
                self.assertEqual(len(found), 1, found)
                self.assertIn("is not as the check pins it", found[0])
        self.assertIn("expected one `static var migrator", self.problems(SCHEMA.replace("static var m", "static let m"))[0])

    def test_a_migration_registered_elsewhere_fails(self):
        more = 'var m = Schema.migrator\nm.registerMigration("v3") { db in }'
        found = self.problems(**{"App/A.swift": more, "App/B.swift": "m.eraseDatabaseOnSchemaChange = true",
                                 "App/C.swift": "extension DatabaseMigrator {}"})
        self.assertEqual([p.split(" is only for")[0] for p in found],
                         ["App/A.swift: registerMigration", "App/B.swift: eraseDatabaseOnSchemaChange",
                          "App/C.swift: DatabaseMigrator"])
        self.assertEqual(len(self.problems(SCHEMA + "\nfunc f(_ m: inout DatabaseMigrator) {}\n")), 1)


class FrozenListTests(unittest.TestCase):
    def test_a_line_may_be_added_after_the_last_only(self):
        frozen = [("v1", 1), ("v2", 2)]
        self.assertEqual(csm.list_problems("v1 0x1\nv2 0x2\nv3 0x3\n", frozen), [])
        for listing, lines in (("v1 0x9\nv2 0x2\n", [1]), ("v1 0x1\n", [2]), ("v2 0x2\n", [1, 2]),
                               ("v2 0x2\nv1 0x1\n", [1, 2]), ("v0 0x5\nv1 0x1\nv2 0x2\n", [1, 2])):
            with self.subTest(listing=listing):
                found = csm.list_problems(listing, frozen)
                self.assertEqual([int(p.split(": line ")[1].split()[0]) for p in found], lines)
                self.assertIn("put the line and its SQL back", found[0])

    def test_a_bad_commit_on_main_does_not_count(self):
        """A line main edited stays frozen as it was, and putting it back
        passes."""
        self.assertEqual(csm.frozen_list(["# none\n", "v1 0x1\n", "v1 0x9\n", "", "v1\n"]), [("v1", 1)])
        self.assertEqual(csm.frozen_list(["v1 0x1\n", "v1 0x9\n", "v1 0x1\nv2 0x2\n"]), [("v1", 1), ("v2", 2)])


class RepositoryTests(unittest.TestCase):
    """The whole check in a scratch repository, git included."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.repo = Path(folder.name) / "repo"
        self.repo.mkdir()
        self.git("init", "--quiet", "--initial-branch=main")
        self.write(csm.PROJECT, project(dep("WSIEData")))
        self.write(csm.PACKAGE, PACKAGE)
        self.write(csm.SCHEMA, SCHEMA)
        self.write("App/App.swift", "let a = 1\n")
        self.write(csm.LISTING, LISTING)
        self.commit()
        self.lines = f"v1 {V1:#x}\nv2 {V2:#x}\n"
        self.write(csm.LISTING, LISTING + self.lines)
        self.commit()
        self.main_is_here()

    def git(self, *args: str) -> str:
        return csm.git(self.repo, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c",
                       "core.autocrlf=false", "-c", "commit.gpgsign=false", *args)

    def write(self, path: str, text: str) -> None:
        (self.repo / path).parent.mkdir(parents=True, exist_ok=True)
        (self.repo / path).write_text(text, encoding="utf-8", newline="\n")

    def commit(self) -> None:
        self.git("add", "-A")
        self.git("commit", "--quiet", "--no-verify", "-m", "change")

    def main_is_here(self) -> None:
        self.git("update-ref", "refs/remotes/origin/main", "HEAD")

    def edit_v1(self) -> None:
        """v1's SQL and its fingerprint in the list, edited together."""
        schema = SCHEMA.replace("a TEXT", "a INTEGER")
        self.write(csm.SCHEMA, schema)
        self.write(csm.LISTING, LISTING + self.lines.replace(f"{V1:#x}", f"{csm.schema_fingerprints(schema)['v1']:#x}"))

    def assert_v1_line(self, found: list[str]) -> None:
        self.assertEqual(len(found), 1, found)
        self.assertIn(f"line 1 on main is `v1 {V1:#x}`", found[0])

    def test_main_as_it_is_passes(self):
        self.assertEqual(csm.problems_in(self.repo, frozen_only=False), [])

    def test_sql_and_fingerprint_edited_together_fail_on_a_branch(self):
        self.edit_v1()
        for committed in (False, True):
            if committed:
                self.commit()
            for frozen_only in (True, False):
                self.assert_v1_line(csm.problems_in(self.repo, frozen_only))

    def test_the_same_edit_fails_on_main_until_it_is_undone(self):
        self.edit_v1()
        self.commit()
        self.main_is_here()
        self.assert_v1_line(csm.problems_in(self.repo, True))
        self.write("App/App.swift", "let a = 2\n")
        self.commit()
        self.main_is_here()
        self.assert_v1_line(csm.problems_in(self.repo, True))
        self.write(csm.SCHEMA, SCHEMA)
        self.write(csm.LISTING, LISTING + self.lines)
        self.assertEqual(csm.problems_in(self.repo, False), [])

    def test_a_deleted_line_gives_no_advice_to_list_the_new_text(self):
        self.write(csm.SCHEMA, SCHEMA.replace("a TEXT", "a INTEGER"))
        self.write(csm.LISTING, LISTING + f"v2 {V2:#x}\n")
        found = csm.problems_in(self.repo, False)
        self.assertTrue(any(f"line 1 on main is `v1 {V1:#x}`" in p for p in found), found)
        self.assertFalse(any("add the line" in p for p in found), found)

    def test_a_line_added_on_a_branch_passes_ci_and_ships_from_main_only(self):
        schema = SCHEMA.replace("statements: v2),\n", 'statements: v2),\n        Migration(id: "v3", statements: v3),\n')
        schema = schema.replace("    private static let v2", '    private static let v3: [String] = [\n'
                                '        "SELECT 3",\n    ]\n    private static let v2')
        self.write(csm.SCHEMA, schema)
        self.write(csm.LISTING, LISTING + self.lines + f"v3 {csm.fingerprint(['SELECT 3']):#x}\n")
        self.commit()
        self.assertEqual(csm.problems_in(self.repo, True), [])
        self.assertIn("migration v3 is listed here but not on main", csm.problems_in(self.repo, False)[0])
        self.main_is_here()
        self.assertEqual(csm.problems_in(self.repo, False), [])

    def test_a_merged_branchs_own_drafts_are_not_mains(self):
        """Work goes on at the tip of a merged branch: the merge base is that
        tip, and the draft it corrected was never on main."""
        self.git("checkout", "--quiet", "-b", "topic")
        for v3 in ("0x3", "0x4"):
            self.write(csm.LISTING, LISTING + self.lines + f"v3 {v3}\n")
            self.commit()
        self.git("checkout", "--quiet", "main")
        self.git("merge", "--quiet", "--no-ff", "-m", "merge", "topic")
        self.main_is_here()
        self.git("checkout", "--quiet", "topic")
        frozen = csm.frozen_list(csm.main_versions(self.repo))
        self.assertEqual(csm.list_problems(LISTING + self.lines + "v3 0x4\n", frozen), [])
        self.git("checkout", "--quiet", "main")
        self.assertIn(("v3", 4), csm.frozen_list(csm.main_versions(self.repo)))

    def test_the_migrator_is_checked_too(self):
        self.write("App/App.swift", 'm.registerMigration("v3") { db in }\n')
        self.assertEqual(len(csm.problems_in(self.repo, True)), 1)

    def test_no_trusted_copy_is_an_error(self):
        self.git("update-ref", "-d", "refs/remotes/origin/main")
        with self.assertRaisesRegex(ValueError, "merge-base"):
            csm.problems_in(self.repo, True)
        self.main_is_here()
        self.git("clone", "--quiet", "--depth=1", self.repo.as_uri(), str(self.repo.parent / "shallow"))
        with self.assertRaisesRegex(ValueError, "fetch-depth: 0"):
            csm.problems_in(self.repo.parent / "shallow", True)
        self.git("rm", "--quiet", csm.LISTING)
        self.git("commit", "--quiet", "-m", "moved")
        self.main_is_here()
        self.write(csm.LISTING, LISTING + self.lines)
        with self.assertRaisesRegex(ValueError, "no trusted copy"):
            csm.problems_in(self.repo, True)


def read(path):
    return (csm.REPO / path).read_text(encoding="utf-8")


class RealFilesTest(unittest.TestCase):
    def test_real_files_read(self):
        """The real files parse, and every product the app links is one
        Package.swift declares. Any problem left is a migration not listed
        yet, which the TestFlight step, not CI, enforces; a listed one
        that changed ("shipped migration ...") fails here too."""
        found = csm.check(read(csm.PROJECT), read(csm.PACKAGE), read(csm.SCHEMA), read(csm.LISTING))
        self.assertTrue(all(p.startswith("migration ") for p in found), found)
        self.assertIn("WSIEData", csm.reaching_products(read(csm.PACKAGE))[1])
        self.assertTrue(csm.app_products(read(csm.PROJECT)))
        self.assertEqual(csm.migrator_problems(csm.shipped_sources(csm.REPO)), [])

    def test_the_workflows_run_the_check_with_mains_history(self):
        """TestFlight runs the full check before it builds; CI the frozen
        part. Each checkout has the history the check reads."""
        command = "run: python3 -I -B scripts/ci/check_shipped_migrations.py"
        for name, job, line in (("testflight.yml", "  beta:\n", command + "\n"),
                                ("ci.yml", "  hygiene:\n", command + " --frozen-only\n")):
            with self.subTest(name=name):
                text = read(f".github/workflows/{name}")
                self.assertEqual(text.count(line), 1)
                before = text[text.index(job):text.index(line)]
                self.assertEqual(before.count("uses: actions/checkout@"), 1)
                self.assertIn("          fetch-depth: 0\n", before)
                self.assertNotIn("xcodebuild", before)
                self.assertNotIn("fastlane beta", before)

    def test_v1_has_the_fingerprint_swift_computes(self):
        """`MigrationTests.shippedMigrationsAreFrozen` holds Swift's
        `Fingerprint.of` to the listed value, so the two must agree."""
        self.assertEqual(csm.schema_fingerprints(read(csm.SCHEMA))["v1"], 0x50351C1FFF74371D)
        self.assertEqual(dict(csm.listed_migrations(read(csm.LISTING)))["v1"], 0x50351C1FFF74371D)


if __name__ == "__main__":
    unittest.main()
