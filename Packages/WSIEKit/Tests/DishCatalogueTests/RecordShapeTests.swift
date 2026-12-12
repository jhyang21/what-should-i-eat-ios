import Foundation
import Testing
@testable import DishCatalogue

/// The catalogue README's "Record shape" section (between
/// `<!-- record-shape -->` and `<!-- /record-shape -->`) is the record
/// contract. These tests fail when a key it lists is one Swift does not
/// read (outside `notRead`), or when Swift requires a key it lists only as
/// optional.
///
/// Swift's reads are found by probing the real catalogue files: drop one key
/// from every object in a file and decode it again. A decode that throws
/// means Swift requires the key; a different value means Swift reads it; the
/// same value means Swift ignores it. The lint reads some dish keys from the
/// raw JSON, so `LintWords` adds those. A key Swift asks for that no record
/// holds is not found this way; the loads fail on a required one.
@Suite struct RecordShapeTests {
    struct Section {
        var required: Set<String> = []
        var optional: Set<String> = []
        var keys: Set<String> { required.union(optional).subtracting(RecordShapeTests.values) }
    }

    /// Backticked words in the section that are values, not keys.
    static let values: Set<String> = ["drink", "draft", "approved", "A", "B"]

    static let sideSource = "a dish `sources` entry: only dish_check.py reads them (rule side-source)"

    /// Keys the contract lists that Swift does not read, each with its reason.
    static let notRead: [String: [String: String]] = [
        "Dish": [
            "kind": sideSource,
            "for": sideSource,
            "source": sideSource,
            "min": "names the attribute bound in enums.json, not a dish key",
            "max": "names the attribute bound in enums.json, not a dish key",
            "beverageAlcohol": "names the ingredient field, not a dish key",
        ],
        "ingredients.json": ["version": "a file version for editors"],
        "enums.json": [
            "version": "a file version for editors",
            "sourceKinds": "only dish_check.py reads them (rule side-source)",
            "provesSide": "a source kind field: only dish_check.py reads it (rule side-source)",
        ],
        "synonyms.json": [
            "version": "a file version for editors",
            // Owed. Owner: the engine owner. Removed when the spec's
            // custom-entry text covers the peel and the list split, and
            // Restrictions.swift and the oracle read these from the file.
            "wrappers": "owed: custom-entry peel and split (engine-spec section 2)",
            "prefixes": "owed: custom-entry peel and split (engine-spec section 2)",
            "suffixes": "owed: custom-entry peel and split (engine-spec section 2)",
            "separators": "owed: custom-entry peel and split (engine-spec section 2)",
        ],
        "questions.json": ["version": "a file version for editors"],
    ]

    /// Section title (backticks dropped) → its keys, read from the README.
    static let sections: [String: Section] = {
        let text = try! String(contentsOf: Paths.catalogue.appendingPathComponent("README.md"), encoding: .utf8)
        let start = text.range(of: "<!-- record-shape -->")!, end = text.range(of: "<!-- /record-shape -->")!
        var out: [String: Section] = [:]
        var title = ""
        for line in text[start.upperBound..<end.lowerBound].split(whereSeparator: \.isNewline) {
            if line.hasPrefix("#### ") {
                title = line.dropFirst(5).replacingOccurrences(of: "`", with: "")
                out[title] = Section()
                continue
            }
            for m in line.matches(of: /`([A-Za-z]+)`(\?)?/) {
                let k = String(m.output.1)
                if m.output.2 == nil { out[title]!.required.insert(k) } else { out[title]!.optional.insert(k) }
            }
        }
        return out
    }()

    enum Read { case required, read, ignored }

    /// Drops `key` from every object in the tree.
    static func strip(_ v: Any, _ key: String) -> Any {
        if let o = v as? [String: Any] {
            var r: [String: Any] = [:]
            for (k, x) in o where k != key { r[k] = strip(x, key) }
            return r
        }
        if let a = v as? [Any] { return a.map { strip($0, key) } }
        return v
    }

    static func probe(_ json: Any, keys: Set<String>, decode: (Data) throws -> AnyHashable) throws -> [String: Read] {
        let base = try decode(JSONSerialization.data(withJSONObject: json))
        var out: [String: Read] = [:]
        for k in keys.sorted() {
            let data = try JSONSerialization.data(withJSONObject: strip(json, k))
            if let v = try? decode(data) { out[k] = v == base ? .ignored : .read } else { out[k] = .required }
        }
        return out
    }

    static func json(_ name: String) throws -> Any {
        try JSONSerialization.jsonObject(with: Data(contentsOf: Paths.catalogue.appendingPathComponent(name)))
    }

    /// What Swift does with each key of each section.
    static func reads() throws -> [String: [String: Read]] {
        let d = JSONDecoder()
        var out: [String: [String: Read]] = [:]
        let files = try FileManager.default.contentsOfDirectory(atPath: Paths.catalogue.appendingPathComponent("dishes").path)
            .filter { $0.hasSuffix(".json") }.sorted()
        // Files without `dishes` (the allocation) are not dish files.
        let dishes = try files.flatMap { (try json("dishes/" + $0) as? [String: Any])?["dishes"] as? [Any] ?? [] }
        out["Dish"] = try probe(dishes, keys: sections["Dish"]!.keys) { try d.decode([Dish].self, from: $0) }
        out["ingredients.json"] = try probe(json("ingredients.json"), keys: sections["ingredients.json"]!.keys) {
            try d.decode(Vocabulary.IngredientsFile.self, from: $0).ingredients
        }
        out["enums.json"] = try probe(json("enums.json"), keys: sections["enums.json"]!.keys) { data in
            let e = try d.decode(Vocabulary.EnumsFile.self, from: data)
            return [AnyHashable(e.cuisines), e.cuisineFamilies, e.cuisineMayContain, e.courses, e.formats, e.slots,
                    e.textures, e.proteins, e.seasons, e.attributes, e.allergenClasses, e.restrictions,
                    e.crossContactNotice, e.customDisclosure, e.classImplies,
                    try d.decode(Vocabulary.AsksFile.self, from: data).asks]
        }
        out["synonyms.json"] = try probe(json("synonyms.json"), keys: sections["synonyms.json"]!.keys) {
            try d.decode(Vocabulary.SynonymsFile.self, from: $0).synonyms
        }
        out["questions.json"] = try probe(json("questions.json"), keys: sections["questions.json"]!.keys) {
            let q = try d.decode(Vocabulary.QuestionsFile.self, from: $0)
            return [AnyHashable(q.heldBack), q.questions]
        }
        return out
    }

    @Test func sectionsAreTheOnesSwiftReads() {
        #expect(Set(Self.sections.keys) == Set(Self.notRead.keys))
    }

    @Test func everyContractKeyIsReadOrNamed() throws {
        let reads = try Self.reads()
        // The lint reads these dish keys from the raw JSON.
        let lint = LintWords.keys.union(LintWords.optional).union(LintWords.reviewKeys)
        for (title, section) in Self.sections.sorted(by: { $0.key < $1.key }) {
            let r = reads[title] ?? [:]
            let unread = Set(r.filter { $0.value == .ignored }.keys).subtracting(title == "Dish" ? lint : [])
            #expect(unread == Set((Self.notRead[title] ?? [:]).keys), "\(title): Swift ignores \(unread.sorted())")
            // Swift must not reject a record the contract allows.
            let required = Set(r.filter { $0.value == .required }.keys)
            #expect(required.isSubset(of: section.required), "\(title): Swift requires \(required.subtracting(section.required).sorted())")
        }
    }

    /// The lint's own dish key lists match the contract's.
    @Test func lintKeysAreTheContractsKeys() throws {
        let dish = try #require(Self.sections["Dish"])
        let required = LintWords.keys.subtracting(LintWords.optional)
        #expect(required.isSubset(of: dish.required), "\(required.subtracting(dish.required).sorted())")
        #expect(LintWords.optional.isSubset(of: dish.optional), "\(LintWords.optional.subtracting(dish.optional).sorted())")
        #expect(Set(LintWords.reviewKeys).isSubset(of: dish.required))
    }
}
