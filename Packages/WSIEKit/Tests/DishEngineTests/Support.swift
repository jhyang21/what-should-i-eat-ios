import Foundation
@testable import DishCatalogue
@testable import DishEngine

enum Fixture {
    static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let catalogueDir = packageRoot.appendingPathComponent("Catalogue")
    static let dishesDir = packageRoot.appendingPathComponent("Tests/Fixtures/dishes")

    /// The 40-dish test catalogue, without lint (LintTests lint it in ship
    /// mode), so a diet-model fault fails a named test instead of the load.
    static let catalogue = try! Catalogue.unlinted(vocabulary: catalogueDir, dishesIn: dishesDir)

    static let index = CatalogueIndex(catalogue, config: .default)

    /// The catalogue the app ships.
    static let shipped = CatalogueIndex(try! Catalogue.bundled(), config: .default)

    static func dish(_ id: String) -> Dish {
        catalogue.dishes.first { $0.id == id }!
    }

    /// A catalogue from edited dishes, built without lint.
    static func catalogue(_ dishes: [Dish]) -> Catalogue {
        Catalogue(vocabulary: catalogue.vocabulary, dishes: dishes)
    }

    static let utc = TimeZone(identifier: "UTC")!
}

extension Dish.Adaptation {
    /// A one-item `leave_off` entry.
    static func hold(_ id: String, _ note: String) -> Self {
        .init(remove: [id], ask: "leave_off", note: note, sources: nil)
    }
}

extension Dish {
    /// A copy with some fields replaced, through JSON so every field stays as authored.
    func with(id: String? = nil, ingredients: [String]? = nil, mayContain: [String]? = nil,
              crossContact: [String]? = nil, sometimes: [String]? = nil, adaptable: [Adaptation]? = nil, status: String? = nil, cuisines: [String]? = nil,
              attr: [String: Int]? = nil, name: String? = nil, course: String? = nil, format: String? = nil) -> Dish {
        var o = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as! [String: Any]
        if let id { o["id"] = id }
        if let ingredients { o["ingredients"] = ingredients }
        if let mayContain { o["mayContain"] = mayContain }
        if let crossContact { o["crossContact"] = crossContact }
        if let sometimes { o["sometimes"] = sometimes }
        if let adaptable { o["adaptable"] = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(adaptable)) }
        if let status {
            var r = o["review"] as! [String: Any]
            r["status"] = status
            o["review"] = r
        }
        if let cuisines { o["cuisines"] = cuisines }
        if let attr { o["attr"] = attr }
        if let name { o["name"] = name }
        if let course { o["course"] = course }
        if let format { o["format"] = format }
        return try! JSONDecoder().decode(Dish.self, from: JSONSerialization.data(withJSONObject: o))
    }
}
