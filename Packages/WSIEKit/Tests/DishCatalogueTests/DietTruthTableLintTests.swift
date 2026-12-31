import Foundation
import StrictJSON
import Testing
@testable import DishCatalogue

/// Runs every dish row of `Tests/Fixtures/diet-truth-table.json` through the
/// Swift one-dish lint, as `lint_diet_truth_table.py` runs them through
/// `dish_check.py --lint-dish`, and fails by row id. A lint row must get its
/// `expect.rules` (none when clean), the load row `ingredient-unknown` (any
/// lint error stops `Catalogue.load`), every other row its `lintInvalid`
/// list or nothing.
///
/// Rules this suite does not judge: `pythonOnly` (only `dish_check.py` runs
/// them; CI runs it on every dish file and on this table).
@Suite struct DietTruthTableLintTests {
    typealias Object = [String: Any]

    static let pythonOnly: Set<String> = ["art", "side-source", "obvious-flesh", "name-term"]

    // Read once and never written: safe to share across tests.
    nonisolated(unsafe) static let table: Object = {
        let url = Paths.fixtures.appendingPathComponent("diet-truth-table.json")
        // Read through JSONValue, not JSONSerialization: the table holds exact
        // text (CU109's custom entry starts with U+FEFF) that every platform
        // must see unchanged.
        return try! JSONValue.parse(Data(contentsOf: url)).plain as! Object
    }()

    /// `dish_check.py` LINT_TEMPLATE: the fields a row does not set.
    nonisolated(unsafe) static let template: Object = [
        "id": "lint-row", "name": "Lint row", "aliases": [], "cuisines": ["american"], "course": "main", "format": "bowl",
        "slots": ["lunch": 1], "attr": ["temp": 3, "spice": 1, "rich": 2, "fresh": 3, "familiar": 3, "speed": 3, "comfort": 2, "price": 2],
        "textures": ["tender"], "proteins": ["legumes"], "popularity": 0.5, "availability": 3,
        "ingredients": [], "mayContain": [], "crossContact": [], "equipment": [], "adaptable": [], "absentChecked": [],
        "search": ["term": "lint row", "alt": [], "fallback": "american"], "blurb": "Lint row", "imageKey": "dish/lint-row",
        "review": ["status": "draft", "commit": NSNull(), "fingerprint": NSNull(), "allergenReview": NSNull(), "panel": NSNull()],
    ]

    /// The diet fields `lint_diet_truth_table.py` sends from a row dish.
    static let dietFields = ["name", "aliases", "cuisines", "course", "format", "alcoholic", "ingredients", "sometimes",
                             "mayContain", "crossContact", "crossContactChecked", "adaptable", "absentChecked", "claims"]

    /// The presets the dish passes read as approved: the claims a row
    /// without its own is held to.
    static func claims(_ o: Object) -> [String] {
        let diet = Paths.linter.diet
        let entries = (o["adaptable"] as? [Object] ?? []).map { Set($0["remove"] as? [String] ?? []) }
        let p = diet.profile(ingredients: o["ingredients"] as? [String] ?? [], mayContain: o["mayContain"] as? [String] ?? [],
                             crossContact: o["crossContact"] as? [String] ?? [], sometimes: o["sometimes"] as? [String] ?? [],
                             cuisines: o["course"] as? String == DietModel.drinkCourse ? [] : o["cuisines"] as? [String] ?? [],
                             entries: entries, approved: true, strict: false)
        return diet.presets.filter { $0.passes(p) }.map(\.id)
    }

    static func lintRules(_ row: Object) throws -> Set<String> {
        var dish = (table["dishDefaults"] as! Object)
        for (k, v) in row["dish"] as! Object { dish[k] = v }
        var o = template
        for k in dietFields { if let v = dish[k] { o[k] = v } }
        if o["claims"] == nil { o["claims"] = claims(o) }
        let value = try JSONValue(plain: o)
        let cuisine = (o["cuisines"] as? [String])?.first ?? ""
        return Set(Paths.linter.checkDish(value, cuisine: cuisine, ship: false).map(\.rule))
    }

    static func wanted(_ row: Object) -> Set<String> {
        let expect = row["expect"] as! Object
        if let lint = expect["lint"] as? String { return lint == "error" ? Set(expect["rules"] as? [String] ?? []) : [] }
        if expect["load"] as? String == "error" { return ["ingredient-unknown"] }
        return Set(row["lintInvalid"] as? [String] ?? [])
    }

    @Test func everyRowDishAgreesWithTheLint() throws {
        let rows = (Self.table["rows"] as! [Object]).filter { $0["dish"] is Object }
        #expect(rows.count > 400)
        for row in rows {
            let id = row["id"] as! String
            let want = Self.wanted(row).subtracting(Self.pythonOnly)
            let got = try Self.lintRules(row)
            #expect(got == want, "\(id): lint rules \(got.sorted()), table expects \(want.sorted())")
        }
    }
}
