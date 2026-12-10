import Foundation
@testable import DishCatalogue
@testable import DishEngine

enum Fixture {
    static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let catalogueDir = packageRoot.appendingPathComponent("Catalogue")
    static let dishesDir = packageRoot.appendingPathComponent("Tests/Fixtures/dishes")

    /// The 40-dish test catalogue, linted in ship mode.
    static let catalogue: Catalogue = {
        let files = try! FileManager.default.contentsOfDirectory(at: dishesDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix("_") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return try! Catalogue.load(vocabulary: catalogueDir, dishes: files, ship: true)
    }()

    static let index = CatalogueIndex(catalogue, config: .default)

    static func dish(_ id: String) -> Dish {
        catalogue.dishes.first { $0.id == id }!
    }

    /// A catalogue from edited dishes, built without lint.
    static func catalogue(_ dishes: [Dish]) -> Catalogue {
        Catalogue(vocabulary: catalogue.vocabulary, dishes: dishes)
    }

    static let utc = TimeZone(identifier: "UTC")!

    /// The fixture vocabulary plus the spec f4938ef data that `Catalogue/`
    /// does not hold yet: a cross-contact notice, kosher poultry+fish, the
    /// halal and kosher rennet notices, the kosher alcohol notice, and one
    /// ingredient (`pancake_batter`) that may carry tree nuts.
    static let specVocabulary: Vocabulary = {
        var o = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(catalogue.vocabulary)) as! [String: Any]
        o["crossContactNotice"] = "Shares equipment with {class}."
        let rennet: [String: Any] = ["class": "animal_rennet", "text": "Often made with animal rennet."]
        var rs = o["restrictions"] as! [[String: Any]]
        for i in rs.indices {
            switch rs[i]["id"] as! String {
            case "halal":
                rs[i]["notices"] = [rennet]
            case "kosher":
                rs[i]["excludesTogether"] = (rs[i]["excludesTogether"] as! [[String]]) + [["poultry", "fish"]]
                rs[i]["notices"] = [rennet, ["class": "alcohol", "text": "May be cooked with wine or spirits."]]
            default:
                break
            }
        }
        o["restrictions"] = rs
        var ings = o["ingredients"] as! [[String: Any]]
        for i in ings.indices where ings[i]["id"] as! String == "pancake_batter" { ings[i]["mayContain"] = ["tree_nut"] }
        o["ingredients"] = ings
        return try! JSONDecoder().decode(Vocabulary.self, from: JSONSerialization.data(withJSONObject: o))
    }()

    /// The fixture dishes under `specVocabulary`.
    static let specIndex = CatalogueIndex(Catalogue(vocabulary: specVocabulary, dishes: catalogue.dishes), config: .default)
}

extension Dish {
    /// A copy with some fields replaced, through JSON so every field stays as authored.
    func with(id: String? = nil, ingredients: [String]? = nil, mayContain: [String]? = nil,
              crossContact: [String]? = nil, adaptable: [Adaptation]? = nil, status: String? = nil, cuisines: [String]? = nil,
              attr: [String: Int]? = nil, name: String? = nil) -> Dish {
        var o = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as! [String: Any]
        if let id { o["id"] = id }
        if let ingredients { o["ingredients"] = ingredients }
        if let mayContain { o["mayContain"] = mayContain }
        if let crossContact { o["crossContact"] = crossContact }
        if let adaptable { o["adaptable"] = adaptable.map { ["remove": $0.remove, "note": $0.note] } }
        if let status {
            var r = o["review"] as! [String: Any]
            r["status"] = status
            o["review"] = r
        }
        if let cuisines { o["cuisines"] = cuisines }
        if let attr { o["attr"] = attr }
        if let name { o["name"] = name }
        return try! JSONDecoder().decode(Dish.self, from: JSONSerialization.data(withJSONObject: o))
    }
}
