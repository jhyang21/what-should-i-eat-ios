import Foundation
import StrictJSON
import Testing
@testable import DishCatalogue
@testable import DishEngine

/// Runs every row of `Tests/Fixtures/diet-truth-table.json` through the
/// engine and fails by row id. The table is written from the spec, not from
/// this code; `recompute_diet_truth_table.py` holds it to a second reading.
///
/// Rows this suite does not judge, each with its reason:
/// - lint rows (`expect.lint`) and the load row (`expect.load`):
///   `DietTruthTableLintTests` runs them through the Swift lint, since an
///   invalid dish never reaches the engine;
/// - `lintInvalid` lists: the same lint suite checks them; the engine still
///   judges the row, as the recompute does.
@Suite struct DietTruthTableTests {
    typealias Object = [String: Any]

    // Read once and never written: safe to share across tests.
    nonisolated(unsafe) static let table: Object = {
        let url = Fixture.packageRoot.appendingPathComponent("Tests/Fixtures/diet-truth-table.json")
        // A missing or broken table cannot be judged row by row; fail loudly.
        // Read through JSONValue, not JSONSerialization: the table holds exact
        // text (CU109's custom entry starts with U+FEFF) that every platform
        // must see unchanged.
        return try! JSONValue.parse(Data(contentsOf: url)).plain as! Object
    }()

    static var rows: [Object] { table["rows"] as! [Object] }
    static var texts: [String: String] { table["texts"] as! [String: String] }

    /// The shipped vocabulary with the table's fixture words: its terms,
    /// wrappers and separators.
    static let fixtureVocabulary: Vocabulary = {
        var v = Fixture.catalogue.vocabulary
        let syn = table["synonymsFixture"] as! [String: Object]
        v.synonyms = syn.keys.sorted().map { term in
            let s = syn[term]!
            return Synonym(term: term, ingredients: s["ingredients"] as? [String] ?? [], classes: s["classes"] as? [String] ?? [],
                           preset: s["preset"] as? String)
        }
        let w = table["wrappersFixture"] as! [String: [String]]
        v.wrappers = EntryWrappers(prefixes: w["prefixes"]!, suffixes: w["suffixes"]!)
        v.separators = table["separatorsFixture"] as! [String]
        return v
    }()

    static let shippedVocabulary = Fixture.catalogue.vocabulary

    /// Fields the engine needs that no row sets, as `dish_check.py`
    /// LINT_TEMPLATE has them (a main course: cuisine defaults apply).
    nonisolated(unsafe) static let filler: Object = [
        "id": "truth-row", "course": "main", "format": "bowl", "slots": ["lunch": 1],
        "attr": ["temp": 3, "spice": 1, "rich": 2, "fresh": 3, "familiar": 3, "speed": 3, "comfort": 2, "price": 2],
        "textures": ["tender"], "proteins": ["legumes"], "popularity": 0.5, "availability": 3, "equipment": [],
        "absentChecked": [], "claims": [], "search": ["term": "truth row", "alt": [], "fallback": "american"],
        "imageKey": "dish/truth-row", "blurb": "Truth row",
    ]

    static func dish(_ row: Object) throws -> Dish {
        var o = filler
        for (k, v) in table["dishDefaults"] as! Object { o[k] = v }
        for (k, v) in row["dish"] as! Object { o[k] = v }
        return try JSONDecoder().decode(Dish.self, from: Data(JSONValue(plain: o).serialized().utf8))
    }

    static func json(_ x: Any?) -> String {
        guard let x, !(x is NSNull) else { return "null" }
        let data = try? JSONSerialization.data(withJSONObject: x, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "\(x)"
    }

    /// Keys where `want` and `got` differ, a key missing on one side included.
    static func differences(_ want: Object, _ got: Object) -> [String] {
        Set(want.keys).union(got.keys).sorted().compactMap { k in
            let (a, b) = (json(want[k]), json(got[k]))
            return a == b ? nil : "\(k) table=\(a) engine=\(b)"
        }
    }

    /// The table's expect with notice and disclosure keys read as the texts
    /// the engine shows.
    static func wanted(_ expect: Object, _ v: Vocabulary) -> Object {
        var w = expect
        let classLabel = Dictionary(uniqueKeysWithValues: v.allergenClasses.map { ($0.id, $0.sentenceLabel) })
        if let ns = expect["notices"] as? [Object] {
            w["notices"] = ns.map { n -> String in
                let key = n["key"] as! String
                switch key {
                case "crossContact":
                    let labels = (n["classes"] as! [String]).map { classLabel[$0] ?? "?\($0)" }
                    let list = labels.count == 1 ? labels[0] : labels.dropLast().joined(separator: ", ") + " and " + labels.last!
                    return v.crossContactNotice.replacingOccurrences(of: "{class}", with: list)
                case "customMiss":
                    return n["text"] as! String
                default:
                    return texts[key] ?? "?\(key)"
                }
            }
        }
        if let ds = expect["disclosures"] as? [String] {
            w["disclosures"] = ds.map { $0 == "customDisclosure" ? v.customDisclosure : texts[$0] ?? "?\($0)" }
        }
        return w
    }

    /// What the engine says for one dish row, in the table's shape.
    static func evaluate(_ row: Object, _ v: Vocabulary) throws -> Object {
        let d = try dish(row)
        let idx = CatalogueIndex(Catalogue(vocabulary: v, dishes: [d]), config: .default)
        let s = row["session"] as? Object ?? [:]
        let f = HardFilter(RestrictionSettings(presets: s["presets"] as? [String] ?? [], custom: s["custom"] as? [String] ?? []),
                           core: idx)
        let verdict = f.verdict(0, idx)
        let p = idx.profiles[0]
        var statuses: [String: String] = [:]
        var others: Set<String> = []
        for c in v.allergenClasses {
            let st = p.status(idx.diet.classBit[c.id]!)
            if st == .absent || st == .unknown { others.insert(st.rawValue) } else { statuses[c.id] = st.rawValue }
        }
        var got: Object = [
            "passes": f.allows(0, idx) && verdict.failedBy.isEmpty,
            "failedBy": verdict.failedBy,
            "statuses": statuses,
            "otherClasses": others.count == 1 ? others.first! : Array(others).sorted(),
            "notices": f.allows(0, idx) ? f.notices(0, idx) : NSNull(),
            "disclosures": f.disclosures,
        ]
        if f.allows(0, idx) != (d.isApproved && (verdict.failedBy.isEmpty || verdict.ask != nil)) {
            got["allowsDisagreesWithVerdict"] = true
        }
        if !f.customRejected.isEmpty { got["customRejected"] = f.customRejected }
        if let k = verdict.ask {
            got["status"] = "adaptable"
            got["ask"] = d.adaptable[k].ask
        }
        return got
    }

    /// What `Engine.checkEntry` says for one entry row, in the table's shape.
    static func check(_ entry: String, _ v: Vocabulary) -> Object {
        let parts = Engine(catalogue: Catalogue(vocabulary: v, dishes: [])).checkEntry(entry).map { part -> Object in
            switch part.check {
            case let .recognised(term): ["part": part.text, "entryCheck": "recognised", "term": term]
            case let .notRecognised(notice): ["part": part.text, "entryCheck": "notRecognised", "notice": notice]
            case .rejected: ["part": part.text, "entryCheck": "rejected"]
            }
        }
        return ["parts": parts]
    }

    @Test func everyRowAgreesWithTheEngine() throws {
        let differ = Set(((Self.table["deliberateDifferences"] as! Object)["synonymRows"] as! [Object]).map { $0["row"] as! String })
        var judged = 0
        var shipped = 0
        for row in Self.rows {
            let id = row["id"] as! String
            let expect = row["expect"] as! Object
            if expect["lint"] != nil || expect["load"] != nil { continue }
            judged += 1
            let both: Bool
            let run: (Vocabulary) throws -> Object
            if let entry = row["entry"] as? String {
                both = true
                run = { Self.check(entry, $0) }
            } else {
                both = !((row["session"] as? Object)?["custom"] as? [String] ?? []).isEmpty
                run = { try Self.evaluate(row, $0) }
            }
            for d in Self.differences(Self.wanted(expect, Self.fixtureVocabulary), try run(Self.fixtureVocabulary)) {
                Issue.record("\(id): \(d)")
            }
            guard both else { continue }
            shipped += 1
            let d = Self.differences(Self.wanted(expect, Self.shippedVocabulary), try run(Self.shippedVocabulary))
            if differ.contains(id) {
                if d.isEmpty { Issue.record("\(id): listed in deliberateDifferences.synonymRows but agrees with the shipped synonyms.json") }
            } else {
                for x in d { Issue.record("\(id): with the shipped synonyms.json, \(x)") }
            }
        }
        #expect(judged > 400 && shipped > 200, "judged \(judged), with shipped words \(shipped)")
    }

    /// The harness hands the engine each entry exactly as the table writes
    /// it. CU109 tests a format character at the start of an entry; a JSON
    /// reader that drops a leading U+FEFF would test a different entry.
    @Test func entriesReachTheEngineUnchanged() throws {
        let row = try #require(Self.rows.first { $0["id"] as? String == "CU109" })
        let custom = try #require((row["session"] as? Object)?["custom"] as? [String])
        #expect(custom.map { Array($0.unicodeScalars) } == [["\u{FEFF}", "p", "e", "a", "n", "u", "t", "s"]])
    }

    /// The table's ingredients are the shipped ones, so a row reads the same
    /// facts the engine ships with.
    @Test func ingredientsFixtureIsTheShippedVocabulary() {
        let fixture = Self.table["ingredientsFixture"] as! [String: Object]
        let shipped = Dictionary(uniqueKeysWithValues: Self.shippedVocabulary.ingredients.map { ($0.id, $0) })
        for id in fixture.keys.sorted() {
            guard let i = shipped[id] else {
                Issue.record("ingredientsFixture \(id): not in ingredients.json")
                continue
            }
            let f = fixture[id]!
            #expect(f["name"] as? String == i.name, "\(id)")
            #expect(Set(f["classes"] as? [String] ?? []) == Set(i.classes), "\(id)")
            #expect(Set(f["mayContain"] as? [String] ?? []) == Set(i.mayContain), "\(id)")
        }
    }
}
