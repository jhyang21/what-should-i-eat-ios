import Foundation
import StrictJSON
import Testing
@testable import DishCatalogue

/// Paths and shared vocabulary for the catalogue tests.
enum Paths {
    static let packageRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let catalogue = packageRoot.appendingPathComponent("Catalogue")
    static let fixtures = packageRoot.appendingPathComponent("Tests/Fixtures")
    static let dishes = fixtures.appendingPathComponent("dishes")

    static let linter: CatalogueLinter = {
        // Tests cannot recover from a missing vocabulary; fail loudly.
        try! CatalogueLinter(LintVocabulary.load(directory: catalogue))
    }()
}

/// A temporary folder that removes itself.
final class TempDir {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("wsie-lint-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func write(_ name: String, _ value: JSONValue) throws -> URL {
        let u = url.appendingPathComponent(name)
        try Data(value.serialized().utf8).write(to: u)
        return u
    }

    /// Copies the `.json` files directly in `source`.
    func copyJSONFiles(from source: URL) throws {
        for n in try FileManager.default.contentsOfDirectory(atPath: source.path) where n.hasSuffix(".json") {
            try FileManager.default.copyItem(at: source.appendingPathComponent(n), to: url.appendingPathComponent(n))
        }
    }
}

func dishFile(_ cuisine: String, _ dishes: [JSONValue]) -> JSONValue {
    .object([("cuisine", .string(cuisine)), ("dishes", .array(dishes))])
}

/// Error rule ids the linter reports for one dish in one file.
func rules(_ dish: JSONValue, cuisine: String = "american", ship: Bool = false) throws -> [String] {
    let dir = try TempDir()
    let f = try dir.write(cuisine + ".json", dishFile(cuisine, [dish]))
    let report = Paths.linter.run(paths: [f], ship: ship)
    return Array(Set(report.errors.map(\.rule))).sorted()
}

extension JSONValue {
    /// A copy with `key` set (or added at the end).
    func setting(_ key: String, _ v: JSONValue) -> JSONValue {
        guard case var .object(pairs) = self else { return self }
        if let i = pairs.firstIndex(where: { $0.0 == key }) { pairs[i].1 = v } else { pairs.append((key, v)) }
        return .object(pairs)
    }

    static func strings(_ xs: [String]) -> JSONValue { .array(xs.map { .string($0) }) }
}

func fixtureDish(_ cuisine: String, _ id: String) throws -> JSONValue {
    let doc = try JSONValue.parse(Data(contentsOf: Paths.dishes.appendingPathComponent(cuisine + ".json")))
    guard let d = doc["dishes"]?.array?.first(where: { $0["id"]?.string == id }) else {
        throw CatalogueError.missingResource
    }
    return d
}

/// A fixture dish set back to a new draft.
func draftDish(_ cuisine: String, _ id: String) throws -> JSONValue {
    try fixtureDish(cuisine, id)
        .setting("review", .object([("status", .string("draft")), ("commit", .null), ("fingerprint", .null),
                                    ("allergenReview", .null), ("panel", .null)]))
}

@Suite struct LintSpecCases {
    @Test func fixturesLintClean() throws {
        let report = Paths.linter.run(paths: [Paths.dishes], ship: true)
        #expect(report.errors.map(\.line) == [])
        #expect(report.dishes.count == 40)
    }

    @Test func veganWithFishSauceFails() throws {
        let d = try fixtureDish("mexican", "chips-and-guacamole")
        #expect(try rules(d, cuisine: "mexican") == [])
        let claims = d["claims"]?.stringList ?? []
        #expect(claims.contains("vegan"))
        let ings = (d["ingredients"]?.stringList ?? []) + ["fish_sauce"]
        #expect(try rules(d.setting("ingredients", .strings(ings)), cuisine: "mexican").contains("claims"))
    }

    @Test func shrimpInNameWithoutShellfishFails() throws {
        let d = try fixtureDish("mexican", "chips-and-guacamole").setting("name", .string("Shrimp and guacamole"))
        #expect(try rules(d, cuisine: "mexican").contains("sentinel:shrimp"))
    }

    @Test func unknownIngredientFails() throws {
        let d = try fixtureDish("mexican", "chips-and-guacamole")
        let ings = (d["ingredients"]?.stringList ?? []) + ["unicorn_meat"]
        #expect(try rules(d.setting("ingredients", .strings(ings)), cuisine: "mexican") == ["ingredient-unknown"])
    }

    @Test func duplicateIdFails() throws {
        let dir = try TempDir()
        let d = try fixtureDish("american", "oatmeal")
        try dir.write("american.json", dishFile("american", [d]))
        try dir.write("southern.json", dishFile("southern", [d.setting("cuisines", .strings(["southern"]))]))
        let report = Paths.linter.run(paths: [dir.url], ship: true)
        #expect(report.errors.map(\.rule) == ["id-unique"])
    }

    @Test func thaiCurryWithoutAbsentCheckedFails() throws {
        let d = try fixtureDish("thai", "thai-green-curry")
        #expect(try rules(d, cuisine: "thai") == [])
        // Drop the fish sauce and leave absentChecked empty: the hidden rule fires.
        let ings = (d["ingredients"]?.stringList ?? []).filter { $0 != "fish_sauce" }
        let bare = d.setting("ingredients", .strings(ings))
        #expect(try rules(bare, cuisine: "thai").contains("hidden:thai_curry"))
        // Marking every id of the group absent satisfies it.
        let checked = bare.setting("absentChecked", .strings(["fish_sauce"]))
        #expect(!(try rules(checked, cuisine: "thai").contains("hidden:thai_curry")))
    }

    @Test func adaptableNamingABaseIngredientFails() throws {
        let d = try fixtureDish("american", "breakfast-burrito")
        #expect(try rules(d) == [])
        let ings = d["ingredients"]?.stringList ?? []
        let base = try #require(ings.first { Paths.linter.diet.baseIngredients.contains($0) })
        func entry(_ ask: String) -> JSONValue {
            d.setting("adaptable", .array([.object([("remove", .strings([base])), ("ask", .string(ask)),
                                                    ("note", .string("Hold it"))])]))
        }
        #expect(try rules(entry("leave_off")).contains("adaptable-base"))
        // An ask that allows a base ingredient does not trip the rule.
        let baseAsks = Paths.linter.lint.asks.filter(\.allowsBase)
        let baseAsk = try #require(baseAsks.first).id
        #expect(!(try rules(entry(baseAsk)).contains("adaptable-base")))
    }

    @Test func crossContactChecks() throws {
        let d = try fixtureDish("middle_eastern", "falafel-wrap")
        #expect(try rules(d, cuisine: "middle_eastern") == [])
        // Claims follow crossContact: fish_free is out while fish shares the fryer.
        let claims = try #require(d["claims"]?.stringList)
        #expect(!claims.contains("fish_free") && claims.contains("halal"))
        func with(_ cross: [String], may: [String] = []) throws -> [String] {
            try rules(d.setting("crossContact", .strings(cross)).setting("mayContain", .strings(may)), cuisine: "middle_eastern")
        }
        #expect(try with(["fish", "shellfish"], may: ["fish"]).contains("cross-contact"))
        #expect(try with(["fish", "shellfish", "unicorn"]).contains("enum"))
        #expect(try with(["fish", "fish", "shellfish"]).contains("cross-contact"))
        // Wheat flour brings gluten: crossContact may not name it.
        #expect(try with(["fish", "shellfish", "gluten"]).contains("cross-contact"))
        // Tree nuts are a middle_eastern default: the engine adds them.
        #expect(try with(["fish", "shellfish", "tree_nut"]).contains("cross-contact"))
        // An ingredient's own mayContain also comes from the recipe.
        var v = try LintVocabulary.load(directory: Paths.catalogue)
        let k = try #require(v.vocabulary.ingredients.firstIndex { $0.id == "pita" })
        var pita = try JSONSerialization.jsonObject(with: JSONEncoder().encode(v.vocabulary.ingredients[k])) as! [String: Any]
        pita["mayContain"] = ["egg"]
        v.vocabulary.ingredients[k] = try JSONDecoder().decode(Ingredient.self, from: JSONSerialization.data(withJSONObject: pita))
        let dir = try TempDir()
        let f = try dir.write("middle_eastern.json", dishFile("middle_eastern", [d.setting("crossContact", .strings(["fish", "shellfish", "egg"]))]))
        #expect(CatalogueLinter(v).run(paths: [f], ship: false).errors.contains { $0.rule == "cross-contact" })
        // Dropping crossContact makes fish_free a missing claim.
        #expect(try rules(d.setting("crossContact", .strings([])), cuisine: "middle_eastern").contains("claims-unclaimed"))
    }

    /// Rules the dish checks lean on, checked in the vocabulary itself.
    @Test func vocabularyInvariants() throws {
        let v = Paths.linter.lint.vocabulary
        let classes = Set(v.allergenClasses.map(\.id))
        #expect(v.crossContactNotice.contains("{class}"))
        for i in v.ingredients {
            // An ingredient's own mayContain names real classes it does not already hold.
            #expect(Set(i.mayContain).isSubset(of: classes) && Set(i.mayContain).isDisjoint(with: i.classes), "\(i.id)")
            // Every pork is meat, every animal_rennet is dairy, and so on (classImplies).
            let m = Paths.linter.diet.mask(i.classes)
            #expect(Paths.linter.diet.closed(m) == m, "\(i.id): classes not closed over classImplies")
        }
        #expect(!v.classImplies.isEmpty)
        for (c, needs) in v.classImplies { #expect(classes.contains(c) && Set(needs).isSubset(of: classes), "\(c)") }
    }

    /// Every id the lint names in code is a vocabulary id, so renaming one
    /// in the vocabulary fails here instead of switching a rule off.
    @Test func hardCodedIdsAreInTheVocabulary() {
        let v = Paths.linter.lint.vocabulary
        let classes = Set(v.allergenClasses.map(\.id))
        let ingredients = Set(v.ingredients.map(\.id))
        let presets = Set(v.restrictions.map(\.id))
        func check(_ ids: some Sequence<String>, in set: some Collection<String>, _ what: String) {
            for id in ids { #expect(set.contains(id), "\(what) \(id)") }
        }
        check(LintWords.proteinClass.keys, in: v.proteins, "protein")
        check(LintWords.proteinClass.values, in: classes, "class")
        check(LintWords.namedOnly, in: classes, "class")
        check([LintWords.animalProduct], in: classes, "class")
        check([LintWords.noProtein], in: v.proteins, "protein")
        check(LintWords.frozenIngredients, in: ingredients, "ingredient")
        check(LintWords.dietWords.map(\.preset), in: presets, "preset")
        check(LintWords.soupFormats.union([LintWords.drinkFormat]), in: v.formats, "format")
        check(LintWords.frozenCourses, in: v.courses, "course")
    }

    @Test func shipModeNeedsApproval() throws {
        let d = try draftDish("american", "oatmeal")
        #expect(try rules(d) == [])
        #expect(try rules(d, ship: true) == ["review-approved"])
    }
}

/// The oracle's own self-test fixtures, exported with the rule set the oracle
/// reports for each (`Tests/Fixtures/lint-cases.json`). The Swift lint must
/// report the same rule set.
@Suite struct LintOracleParity {
    static let cases: JSONValue = {
        try! JSONValue.parse(Data(contentsOf: Paths.fixtures.appendingPathComponent("lint-cases.json")))
    }()

    @Test func goodCasesPass() throws {
        let goods = Self.cases["good"]?.array ?? []
        #expect(goods.count == 42)
        for d in goods {
            let got = try rules(d)
            #expect(got == [], "\(d["name"]?.string ?? ""): \(got)")
        }
    }

    @Test func badCasesMatchOracle() throws {
        let bads = Self.cases["bad"]?.array ?? []
        #expect(bads.count == 248)
        for c in bads {
            let want = c["want"]?.string ?? ""
            let oracle = c["rules"]?.stringList ?? []
            let got = try rules(c["dish"] ?? .null)
            #expect(got.contains(want), "\(want)")
            #expect(got == oracle, "\(want)")
        }
    }

    @Test func malformedValuesMatchOracle() throws {
        let junk = Self.cases["junk"]?.array ?? []
        #expect(junk.count == 144)
        for c in junk {
            let got = try rules(c["dish"] ?? .null)
            #expect(got == (c["rules"]?.stringList ?? []), "\(got) for \(c["dish"]?.serialized() ?? "")")
        }
    }

    @Test func allocationAndMissingFiles() throws {
        let good = (Self.cases["good"]?.array ?? [])[0]
        let dir = try TempDir()
        try dir.write("american.json", dishFile("american", [good]))
        try dir.write("southern.json", dishFile("southern", [good.setting("cuisines", .strings(["southern"]))]))
        let entry = JSONValue.object([("id", .string("x-1")), ("name", .string("X"))])
        try dir.write("_allocation.json", .object([("cuisines", .object([
            ("american", .array([entry])), ("southern", .array([entry])),
        ]))]))
        var lines = Paths.linter.run(paths: [dir.url], ship: false).issues.map(\.line)
        #expect(lines.contains { $0.contains(": allocation: listed under") })
        #expect(lines.contains { $0.contains(": allocation: 'veggie-test-bowl' is not in") })

        let american = dir.url.appendingPathComponent("american.json")
        lines = Paths.linter.run(paths: [american, dir.url], ship: false).issues.map(\.line)
        #expect(lines.filter { $0.contains(": allocation: listed under") }.count == 1)

        func missing(_ id: String, _ needed: [String]) -> JSONValue {
            .object([("id", .string(id)), ("name", .string("x")), ("classes", .strings(["dairy"])),
                     ("note", .string("x")), ("neededBy", .strings(needed))])
        }
        try dir.write("american.missing.json", .object([
            ("cuisine", .string("american")),
            ("missing", .array([missing("cheddar", ["veggie-test-bowl"]), missing("BadId", [])])),
        ]))
        let report = Paths.linter.run(paths: [dir.url], ship: false)
        lines = report.issues.map(\.line)
        // Exists, not snake_case, neededBy not in the allocation.
        #expect(lines.filter { $0.contains(": missing: ") }.count == 3)

        try Data(#"{"dishes": []}"#.utf8).write(to: american)
        #expect(Paths.linter.run(paths: [american], ship: false).errors.map(\.rule) == ["file"])
    }

    /// A cuisine whose value is not a list leaves no plan to check against, so
    /// it is an error for a folder and for a dish file named on its own.
    @Test func allocationCuisineMustBeAList() throws {
        let dir = try TempDir()
        let file = try dir.write("american.json", dishFile("american", [fixtureDish("american", "oatmeal")]))
        try dir.write("_allocation.json", .object([("cuisines", .object([("american", .string("x"))]))]))
        for path in [dir.url, file] {
            let errors = Paths.linter.run(paths: [path], ship: false).errors
            #expect(errors.count == 1 && errors[0].message == "'american' must be a list of {id, name}", "\(errors.map(\.line))")
        }
    }

    /// The oracle's diet truth table over the good cases: for each dish and
    /// preset, whether it passes as approved, and the entry an ask names.
    @Test func dietTableMatchesOracle() throws {
        let goods = try (Self.cases["good"]?.array ?? []).map {
            try JSONDecoder().decode(Dish.self, from: Data($0.serialized().utf8))
        }
        let rows = Self.cases["diets"]?.array ?? []
        #expect(rows.count == goods.count * Paths.linter.diet.presets.count)
        let diet = Paths.linter.diet
        for row in rows {
            let d = goods[Int(row["good"]?.number ?? -1)]
            let pid = row["preset"]?.string ?? ""
            let rule = try #require(diet.preset(pid))
            let p = diet.profile(of: d, asApproved: true)
            #expect(rule.passes(p) == (row["eligible"] == .bool(true)), "\(d.name) \(pid)")
            let k = rule.asks ? DietModel.ask([rule], profile: p, asks: diet.askProfiles(of: d, asApproved: true)) : nil
            #expect(k.map { d.adaptable[$0].remove } == row["ask"]?.stringList, "\(d.name) \(pid)")
        }
    }

    /// The question match fields the oracle accepts are the MatchField cases.
    @Test func matchFieldsMatchOracle() {
        let want = Self.cases["matchFields"]?.stringList ?? []
        #expect(!want.isEmpty)
        #expect(MatchField.allCases.map(\.rawValue).sorted() == want)
    }
}

@Suite struct NameMatcherTests {
    @Test(arguments: [
        ("Anchovies on toast", "anchovy", [String](), true),
        ("Flambéed bananas", "flambe", [], true),
        ("Chicken-fried steak", "chicken", ["chicken fried steak"], false),
        ("Buttery noodles", "butter", [], false),
        ("Scalloped potatoes", "scallop", ["scalloped"], false),
        ("Fried chicken and chicken-fried steak", "chicken", ["chicken fried steak"], true),
        ("Crème brûlée", "creme brulee", [], true),
        ("Chef\u{2019}s special", "chef's", [], true),
        ("Beef ribs", "rib", [], true),
        ("Bacon-wrapped dates", "bacon", [], true),
        ("Baconator", "bacon", [], false),
    ])
    func matcher(_ text: String, _ word: String, _ exceptions: [String], _ expected: Bool) {
        #expect(TextMatch.hits(text, word, exceptions: exceptions) == expected)
    }

    @Test func forms() {
        #expect(TextMatch.forms("anchovy") == ["anchovied", "anchovies", "anchovyed", "anchovyes", "anchovyd", "anchovys", "anchovy"])
        #expect(TextMatch.forms("egg") == ["egged", "egges", "eggd", "eggs", "egg"])
    }

    @Test func normalize() {
        #expect(TextMatch.normalize("  Jalapeño-Cheddar  Bites! ") == "jalapeno cheddar bites")
        #expect(TextMatch.normalize("ＣＡＦＥ") == "cafe")
    }

    /// The id shapes, scalar by scalar: a mark after a hyphen or underscore
    /// never hides a doubled one.
    @Test func idShapes() {
        for s in ["pad-thai", "a1", "b-2-c"] { #expect(CatalogueLinter.isSlug(s), "\(s)") }
        for s in ["", "-a", "a-", "a--b", "a-\u{301}-b", "A", "é"] { #expect(!CatalogueLinter.isSlug(s), "\(s)") }
        for s in ["tree_nut", "a1", "b_2_c"] { #expect(CatalogueLinter.isSnake(s), "\(s)") }
        for s in ["", "_a", "1a", "a_", "a__b", "a_\u{301}_b", "a-b"] { #expect(!CatalogueLinter.isSnake(s), "\(s)") }
    }
}

@Suite struct CatalogueLoadTests {
    @Test func fixturesLoadAndRoundTrip() throws {
        let cat = try Catalogue.load(vocabulary: Paths.catalogue, dishes: [Paths.dishes], ship: true)
        #expect(cat.dishes.count == 40)
        #expect(cat.dishes.map(\.id) == cat.dishes.map(\.id).sorted())
        let again = try Catalogue.decode(cat.encoded())
        #expect(again.dishes == cat.dishes)
        #expect(again.vocabulary == cat.vocabulary)
        #expect(try again.encoded() == cat.encoded())
    }

    @Test func lintErrorsBlockLoading() throws {
        let dir = try TempDir()
        let d = try fixtureDish("american", "oatmeal").setting("ingredients", .strings(["unicorn_meat"]))
        try dir.write("american.json", dishFile("american", [d]))
        #expect(throws: CatalogueError.self) {
            try Catalogue.load(vocabulary: Paths.catalogue, dishes: [dir.url], ship: true)
        }
    }

    /// The unlinted load the engine and sim tests use reads the same dish
    /// files as the linter: a `.missing.json` report beside them is skipped.
    @Test func unlintedLoadReadsTheLintersDishFiles() throws {
        let dir = try TempDir()
        try dir.write("american.json", dishFile("american", [fixtureDish("american", "oatmeal")]))
        try dir.write("american.missing.json", JSONValue.parse(Data(#"""
            {"cuisine": "american", "missing": [{"id": "unicorn_meat", "name": "unicorn meat",
             "classes": ["meat"], "note": "test", "neededBy": []}]}
            """#.utf8)))
        let linted = try Catalogue.load(vocabulary: Paths.catalogue, dishes: [dir.url], ship: true)
        #expect(linted.dishes.count == 1)
        #expect(try Catalogue.unlinted(vocabulary: Paths.catalogue, dishesIn: dir.url).encoded() == linted.encoded())
    }

    /// The one dish-file rule, edge cases included.
    @Test func dishFileRule() {
        for n in ["american.json", "middle_eastern.json", ".json"] { #expect(CatalogueLinter.isDishFile(n), "\(n)") }
        for n in ["_allocation.json", "american.missing.json", "american.json.bak", "american.JSON",
                  "american"] {
            #expect(!CatalogueLinter.isDishFile(n), "\(n)")
        }
    }

    /// A file named just `.json` is a dish file to both loaders: the lint
    /// reports it (its name is no cuisine id), and the unlinted load reads it.
    @Test func bareDotJsonIsReadNotSkipped() throws {
        let dir = try TempDir()
        try dir.write(".json", dishFile("american", [fixtureDish("american", "oatmeal")]))
        let report = Paths.linter.run(paths: [dir.url], ship: true)
        #expect(report.errors.contains { URL(fileURLWithPath: $0.path).lastPathComponent == ".json" && $0.rule == "file" })
        #expect(try Catalogue.unlinted(vocabulary: Paths.catalogue, dishesIn: dir.url).dishes.map(\.id) == ["oatmeal"])
    }

    /// The unlinted load throws on a folder it cannot list; it never yields
    /// an empty catalogue.
    @Test func unlintedLoadThrowsOnAMissingFolder() throws {
        let dir = try TempDir()
        #expect(throws: (any Error).self) {
            try Catalogue.unlinted(vocabulary: Paths.catalogue, dishesIn: dir.url.appendingPathComponent("none"))
        }
    }

    /// A question match on a field the engine cannot read fails the load,
    /// so no option silently scores every dish as a miss.
    @Test func unknownMatchFieldFailsTheLoad() throws {
        let good = #"{"in": "course", "values": ["main"], "hit": 1, "miss": 0.1}"#
        #expect(try JSONDecoder().decode(MatchExpr.self, from: Data(good.utf8)) == .inField(field: .course, values: ["main"], hit: 1, miss: 0.1))
        let bad = #"{"in": "colour", "values": ["red"], "hit": 1, "miss": 0.1}"#
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(MatchExpr.self, from: Data(bad.utf8)) }
    }

    /// The bundled resource must be the current merge of `Catalogue/`. If this
    /// fails, run `catalogue-lint --merge` and commit the result.
    @Test func bundledResourceIsCurrent() throws {
        let bundled = try Catalogue.bundled()
        let fresh = try Catalogue.merge(vocabulary: Paths.catalogue,
                                        dishes: [Paths.catalogue.appendingPathComponent("dishes")]
                                            .filter { FileManager.default.fileExists(atPath: $0.path) }).catalogue
        #expect(bundled.formatVersion == Catalogue.currentFormat)
        #expect(bundled.vocabulary == fresh.vocabulary)
        #expect(bundled.dishes == fresh.dishes)
    }

    @Test func everyShippedDishIsApproved() throws {
        let shipped = try Catalogue.bundled().dishes
        #expect(!shipped.isEmpty)
        #expect(shipped.filter { !$0.isApproved }.map(\.id) == [])
    }

    @Test func mergeDropsAnUnapprovedDish() throws {
        let approved = try fixtureDish("american", "oatmeal")
        let draft = try draftDish("american", "breakfast-burrito")
        let dir = try TempDir()
        let file = try dir.write("american.json", dishFile("american", [approved, draft]))
        let merged = try Catalogue.merge(vocabulary: Paths.catalogue, dishes: [file])
        #expect(merged.catalogue.dishes.map(\.id) == ["oatmeal"])
        #expect(merged.drafts == 1)
    }
}

@Suite struct DietModelTests {
    static let diet = Paths.linter.diet

    @Test func statusOrder() throws {
        let d = Self.diet
        let dairy = try #require(d.classBit["dairy"])
        let gluten = try #require(d.classBit["gluten"])
        let pork = try #require(d.classBit["pork"])
        let fish = try #require(d.classBit["fish"])
        let animal = try #require(d.classBit["animal_product"])
        let p = d.profile(ingredients: ["cheddar", "bacon"], mayContain: ["gluten"], cuisines: ["american"],
                          entries: [["bacon"]], approved: true)
        #expect(p.status(dairy) == .contains)
        #expect(p.status(gluten) == .mayContain)
        // adaptable ranks first: only the bacon brings pork, though it is listed.
        #expect(p.status(pork) == .adaptable)
        // The cheddar brings animal_product too, outside the entry.
        #expect(p.status(animal) == .contains)
        #expect(p.status(fish) == .absent)
        let draft = d.profile(ingredients: ["cheddar"], mayContain: [], cuisines: ["american"], entries: [], approved: false)
        #expect(draft.status(fish) == .unknown)
        #expect(draft.status(dairy) == .contains)
    }

    @Test func unknownIngredientFailsEveryPreset() {
        let p = Self.diet.profile(ingredients: ["brown_rice", "unicorn_meat"], mayContain: [], cuisines: ["american"],
                                  entries: [], approved: true)
        for r in Self.diet.presets { #expect(!r.passes(p), "\(r.id)") }
    }

    /// adaptable never passes as served; only a rule that asks may show the
    /// dish, through an entry that leaves the item out.
    @Test func adaptableFailsAndOnlyAskingRulesAsk() throws {
        let d = Self.diet
        let p = d.profile(ingredients: ["brown_rice", "bacon"], mayContain: [], cuisines: ["american"],
                          entries: [["bacon"]], approved: true)
        let gone = d.profile(ingredients: ["brown_rice"], mayContain: [], cuisines: ["american"],
                             entries: [], approved: true)
        for r in d.presets where r.excludes & (1 << UInt32(d.classBit["pork"]!)) != 0 {
            let def = try #require(d.presetById[r.id])
            #expect(!r.passes(p), "\(r.id)")
            #expect(r.asks == (def.adaptableAllowed && !def.allergy), "\(r.id)")
            #expect(DietModel.ask([r], profile: p, asks: [gone]) == 0, "\(r.id)")
        }
        #expect(try #require(d.preset("vegetarian")).asks)
    }

    /// The drink course is a vocabulary course.
    @Test func drinkCourseIsInTheVocabulary() {
        #expect(Paths.linter.lint.vocabulary.courses.contains(DietModel.drinkCourse))
    }
}
