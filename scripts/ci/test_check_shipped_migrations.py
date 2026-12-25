#!/usr/bin/env python3
"""Tests for scripts/ci/check_shipped_migrations.py, and a run on the real
files. Run: python3 -I -B scripts/ci/test_check_shipped_migrations.py"""

from __future__ import annotations

import importlib.util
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

SCHEMA = '''enum Schema {
    // Migration(id: "v0", statements: old),
    static let migrations: [Migration] = [
        Migration(id: "v1", statements: v1),
        Migration(
            id: "v2", statements: v2),
    ]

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
        self.assertEqual(len(self.problems(dep("WSIEData"), listing + "v1 0x1\n")), 1)

    def test_a_changed_listed_migration_fails_without_a_link(self):
        self.assertEqual(self.problems(dep("DishEngine")), [])
        found = self.problems(dep("DishEngine"), LISTING + "v1 0x1\n")
        self.assertEqual(len(found), 1)
        self.assertIn("shipped migration v1 changed", found[0])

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

    def test_v1_has_the_fingerprint_swift_computes(self):
        """`MigrationTests.shippedMigrationsAreFrozen` holds Swift's
        `Fingerprint.of` to the listed value, so the two must agree."""
        self.assertEqual(csm.schema_fingerprints(read(csm.SCHEMA))["v1"], 0x50351C1FFF74371D)
        self.assertEqual(dict(csm.listed_migrations(read(csm.LISTING)))["v1"], 0x50351C1FFF74371D)


if __name__ == "__main__":
    unittest.main()
