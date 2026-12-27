import Foundation
import StrictJSON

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
        try decode(bundledData())
    }

    /// The exact bytes of the shipped `catalogue.json`.
    public static func bundledData() throws -> Data {
        guard let url = Bundle.module.url(forResource: "catalogue", withExtension: "json") else {
            throw CatalogueError.missingResource
        }
        return try Data(contentsOf: url)
    }

    /// The `DishCatalogue` resource bundle; tests check what it holds.
    static var resourceBundleURL: URL { Bundle.module.bundleURL }

    public static func decode(_ data: Data) throws -> Catalogue {
        let c: Catalogue
        do {
            c = try JSONDecoder().decode(Catalogue.self, from: data)
        } catch {
            throw CatalogueError.unreadable(path: "catalogue.json", reason: "\(error)")
        }
        try c.vocabulary.checkReferences()
        return c
    }

    /// Lints dish files against a `Catalogue` folder and builds the catalogue.
    /// Any lint error throws, so an unchecked dish can never load.
    public static func load(vocabulary dir: URL, dishes paths: [URL], ship: Bool) throws -> Catalogue {
        let linter = CatalogueLinter(try LintVocabulary.load(directory: dir))
        let report = linter.run(paths: paths, ship: ship)
        guard report.errors.isEmpty else { throw CatalogueError.lintFailed(errors: report.errors.map(\.line)) }
        return Catalogue(vocabulary: linter.lint.vocabulary, dishes: try decodeDishes(report))
    }

    /// Builds the shipped catalogue. Every dish must pass the draft lint, and
    /// only approved dishes ship (spec rule 6); `drafts` counts the rest.
    /// Ship mode adds only the approval check, so this equals a ship lint of
    /// the approved dishes.
    public static func merge(vocabulary dir: URL, dishes paths: [URL]) throws -> (catalogue: Catalogue, drafts: Int) {
        let linter = CatalogueLinter(try LintVocabulary.load(directory: dir))
        var report = linter.run(paths: paths, ship: false)
        guard report.errors.isEmpty else { throw CatalogueError.lintFailed(errors: report.errors.map(\.line)) }
        let all = report.dishes.count
        report.dishes = report.dishes.filter { $0.value["review"]?["status"]?.string == "approved" }
        let cat = Catalogue(vocabulary: linter.lint.vocabulary, dishes: try decodeDishes(report))
        return (cat, all - cat.dishes.count)
    }

    /// The vocabulary and the dish files in `dir`, decoded without lint.
    /// Internal: engine and sim tests load their fixtures this way, so a fault
    /// in the diet model fails a named test, not the fixture load. LintTests
    /// lint the same files: `CatalogueLinter.isDishFile` keeps the folder files
    /// the lint lists (`isFolderFile`) less the ones it reads as reports.
    /// A folder that cannot be listed throws.
    static func unlinted(vocabulary: URL, dishesIn dir: URL) throws -> Catalogue {
        struct File: Decodable { let dishes: [Dish] }
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { CatalogueLinter.isDishFile($0.lastPathComponent) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let dishes = try files.flatMap { try JSONDecoder().decode(File.self, from: Data(contentsOf: $0)).dishes }
        return Catalogue(vocabulary: try Vocabulary.load(directory: vocabulary), dishes: dishes.sorted { $0.id < $1.id })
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
