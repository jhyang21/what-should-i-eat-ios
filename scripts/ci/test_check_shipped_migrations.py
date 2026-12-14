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

SCHEMA = """enum Schema {
    // Migration(id: "v0", statements: old),
    static let migrations: [Migration] = [
        Migration(id: "v1", statements: v1),
        Migration(
            id: "v2", statements: v2),
    ]
}
"""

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
        found = self.problems(dep("WSIEData"), LISTING + "v1 0xabc\n")
        self.assertEqual(len(found), 1)
        self.assertIn("migration v2 ", found[0])

    def test_full_list_passes(self):
        self.assertEqual(self.problems(dep("WSIEData"), LISTING + "v1 0xabc\n  v2 0x12\n\n"), [])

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
            csm.schema_ids("/* old */\n" + SCHEMA)

    def test_parsers(self):
        self.assertEqual(csm.schema_ids(SCHEMA), ["v1", "v2"])
        self.assertEqual(csm.listed_ids(LISTING + "v1 0x1\n"), ["v1"])
        declared, reaching = csm.reaching_products(PACKAGE)
        self.assertEqual(declared, {"DishEngine", "WSIEData", "WSIEServices", "WSIEFeatures"})
        self.assertEqual(reaching, {"WSIEData", "WSIEFeatures"})


class RealFilesTest(unittest.TestCase):
    def test_real_files_read(self):
        """The real files parse, and every product the app links is one
        Package.swift declares. Any problem left is a migration not listed
        yet, which the TestFlight step, not CI, enforces."""
        read = lambda path: (csm.REPO / path).read_text(encoding="utf-8")  # noqa: E731
        found = csm.check(read(csm.PROJECT), read(csm.PACKAGE), read(csm.SCHEMA), read(csm.LISTING))
        self.assertTrue(all(p.startswith("migration ") for p in found), found)
        self.assertIn("WSIEData", csm.reaching_products(read(csm.PACKAGE))[1])
        self.assertTrue(csm.app_products(read(csm.PROJECT)))


if __name__ == "__main__":
    unittest.main()
