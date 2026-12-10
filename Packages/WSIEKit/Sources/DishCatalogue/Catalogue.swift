import Foundation

/// The merged catalogue: the engine vocabulary plus every dish. One JSON
/// resource, `catalogue.json`, written by `catalogue-lint --merge`.
public struct Catalogue: Codable, Sendable {
    public static let currentFormat = 1

    public let formatVersion: Int
    public let vocabulary: Vocabulary
    public let dishes: [Dish]

    public init(vocabulary: Vocabulary, dishes: [Dish]) {
        formatVersion = Self.currentFormat
        self.vocabulary = vocabulary
        self.dishes = dishes
    }

    /// The catalogue shipped in the `DishCatalogue` resources.
    public static func bundled() throws -> Catalogue {
        guard let url = Bundle.module.url(forResource: "catalogue", withExtension: "json") else {
            throw CatalogueError.missingResource
        }
        return try decode(Data(contentsOf: url))
    }

    public static func decode(_ data: Data) throws -> Catalogue {
        do {
            return try JSONDecoder().decode(Catalogue.self, from: data)
        } catch {
            throw CatalogueError.unreadable(path: "catalogue.json", reason: "\(error)")
        }
    }

    /// Lints dish files against a `Catalogue` folder and builds the catalogue.
    /// Any lint error throws, so an unchecked dish can never load.
    public static func load(vocabulary dir: URL, dishes paths: [URL], ship: Bool) throws -> Catalogue {
        let linter = CatalogueLinter(try LintVocabulary.load(directory: dir))
        let report = linter.run(paths: paths, ship: ship)
        guard report.errors.isEmpty else { throw CatalogueError.lintFailed(errors: report.errors.map(\.line)) }
        return Catalogue(vocabulary: linter.lint.vocabulary, dishes: try decodeDishes(report))
    }

    static func decodeDishes(_ report: LintReport) throws -> [Dish] {
        let dec = JSONDecoder()
        var out: [Dish] = []
        for (path, value) in report.dishes {
            do {
                out.append(try dec.decode(Dish.self, from: Data(value.serialized().utf8)))
            } catch {
                throw CatalogueError.unreadable(path: path, reason: "\(error)")
            }
        }
        return out.sorted { $0.id < $1.id }
    }

    /// Stable JSON: sorted keys, dishes sorted by id.
    public func encoded() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return try enc.encode(self)
    }
}
