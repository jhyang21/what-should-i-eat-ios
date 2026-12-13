import Foundation
import Testing
@testable import DishCatalogue

/// An id one vocabulary record names that no record defines is a load
/// error (spec section 1): `DietModel.mask` would read an unknown class as
/// no class, so a typo would make a rule or a typed entry filter nothing.
@Suite struct VocabularyReferenceTests {
    static let shipped = try! Vocabulary.load(directory: Paths.catalogue)

    @Test func everyUnknownReferenceIsNamed() {
        var v = Self.shipped
        v.synonyms += [
            Synonym(term: "peanutz", ingredients: [], classes: ["peanutt"], preset: nil),
            Synonym(term: "durian fruit", ingredients: ["no_such_fruit"], classes: [], preset: nil),
            Synonym(term: "plant based", ingredients: [], classes: [], preset: "vegann"),
            Synonym(term: "nothing at all", ingredients: [], classes: [], preset: nil),
        ]
        v.classImplies["pork"] = ["meet"]
        v.cuisineMayContain["atlantis"] = ["peanut"]
        #expect(v.referenceErrors() == [
            "cuisineMayContain: unknown cuisine \"atlantis\"",
            "classImplies pork: unknown class \"meet\"",
            "synonym \"peanutz\": unknown class \"peanutt\"",
            "synonym \"durian fruit\": unknown ingredient \"no_such_fruit\"",
            "synonym \"plant based\": unknown preset \"vegann\"",
            "synonym \"nothing at all\": names no class, ingredient or preset",
        ])
    }

    @Test func restrictionsAndIngredientsAreChecked() throws {
        let data = try JSONEncoder().encode(Self.shipped)
        var o = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        var rs = o["restrictions"] as! [[String: Any]]
        rs[0]["excludes"] = (rs[0]["excludes"] as! [String]) + ["fishh"]
        rs[0]["notices"] = [["class": "rennett", "text": "Often made with animal rennet."]]
        o["restrictions"] = rs
        var ings = o["ingredients"] as! [[String: Any]]
        ings[0]["mayContain"] = ["glutenn"]
        o["ingredients"] = ings
        let v = try JSONDecoder().decode(Vocabulary.self, from: JSONSerialization.data(withJSONObject: o))
        let id = Self.shipped.restrictions[0].id
        let ing = Self.shipped.ingredients[0].id
        #expect(v.referenceErrors() == [
            "restriction \(id) excludes: unknown class \"fishh\"",
            "restriction \(id) notices: unknown class \"rennett\"",
            "ingredient \(ing) mayContain: unknown class \"glutenn\"",
        ])
    }

    /// Both load paths refuse it: the vocabulary folder and the bundle.
    @Test func loadingFailsOnAnUnknownReference() throws {
        var v = Self.shipped
        v.synonyms.append(Synonym(term: "peanutz", ingredients: [], classes: ["peanutt"], preset: nil))
        let bad = try JSONEncoder().encode(Catalogue(vocabulary: v, dishes: []))
        #expect(throws: CatalogueError.self) { try Catalogue.decode(bad) }
        #expect(throws: Never.self) { try Catalogue.decode(JSONEncoder().encode(Catalogue(vocabulary: Self.shipped, dishes: []))) }

        let dir = try TempDir()
        for name in try FileManager.default.contentsOfDirectory(atPath: Paths.catalogue.path) where name.hasSuffix(".json") {
            try FileManager.default.copyItem(at: Paths.catalogue.appendingPathComponent(name),
                                             to: dir.url.appendingPathComponent(name))
        }
        let syn = dir.url.appendingPathComponent("synonyms.json")
        var o = try JSONSerialization.jsonObject(with: Data(contentsOf: syn)) as! [String: Any]
        o["synonyms"] = (o["synonyms"] as! [Any]) + [["term": "peanutz", "ingredients": [], "classes": ["peanutt"]]]
        try JSONSerialization.data(withJSONObject: o).write(to: syn)
        #expect(throws: CatalogueError.self) { try Vocabulary.load(directory: dir.url) }
    }
}
