import Foundation
import StrictJSON
import Testing
@testable import DishCatalogue

/// The bundle builder refuses a repeated key in a vocabulary file, a dish file
/// or the allocation, and names the file. `JSONDecoder` keeps one of
/// the two values and says nothing.
@Suite struct RepeatedKeyTests {
    /// `Catalogue/*.json` less the coverage quotas, which only the Python
    /// checker reads: a new vocabulary file is tested without an edit here. A
    /// new file that the builder does not read must be excluded here too.
    static let vocabularyFiles: [String] = try! FileManager.default
        .contentsOfDirectory(atPath: Paths.catalogue.path)
        .filter { $0.hasSuffix(".json") && $0 != "coverage.json" }
        .sorted()

    enum Place: CaseIterable { case topLevel, nested }

    /// Why this build failed; a build that works fails the test.
    static func buildFailure(vocabulary: URL, dishes: [URL]) throws -> String {
        let error = try #require(throws: CatalogueError.self) {
            _ = try Catalogue.merge(vocabulary: vocabulary, dishes: dishes)
        }
        return error.description
    }

    /// Repeats a key of the file at `url`, with its own value, so that the
    /// repeat is the only fault.
    static func plant(_ place: Place, in url: URL) throws -> String {
        let doc = try JSONValue.parse(Data(contentsOf: url))
        let (planted, key) = try #require(place == .topLevel ? doc.repeatingFirstKey() : doc.repeatingFirstNestedKey())
        try Data(planted.serialized().utf8).write(to: url)
        return key
    }

    @Test func theVocabularyFilesAreFound() {
        #expect(Set(Self.vocabularyFiles).isSuperset(of: [
            "enums.json", "hidden-ingredients.json", "ingredients.json", "questions.json", "sentinels.json", "synonyms.json",
        ]))
    }

    @Test(arguments: vocabularyFiles, Place.allCases)
    func repeatInAVocabularyFile(_ name: String, _ place: Place) throws {
        let dir = try TempDir()
        try dir.copyJSONFiles(from: Paths.catalogue)
        let key = try Self.plant(place, in: dir.url.appendingPathComponent(name))
        let failure = try Self.buildFailure(vocabulary: dir.url, dishes: [Paths.dishes])
        #expect(failure.contains("/\(name):") && failure.contains("duplicate key \"\(key)\""), "\(failure)")
    }

    @Test(arguments: Place.allCases)
    func repeatInADishFile(_ place: Place) throws {
        let dir = try TempDir()
        try dir.copyJSONFiles(from: Paths.dishes)
        let key = try Self.plant(place, in: dir.url.appendingPathComponent("thai.json"))
        let failure = try Self.buildFailure(vocabulary: Paths.catalogue, dishes: [dir.url])
        #expect(failure.contains("/thai.json:") && failure.contains("duplicate key \"\(key)\""), "\(failure)")
    }

    /// The test catalogue loads without lint, so nothing else would tell.
    @Test(arguments: Place.allCases)
    func repeatInAnUnlintedDishFile(_ place: Place) throws {
        let dir = try TempDir()
        try dir.copyJSONFiles(from: Paths.fixtures.appendingPathComponent("dishes"))
        let key = try Self.plant(place, in: dir.url.appendingPathComponent("thai.json"))
        let error = try #require(throws: CatalogueError.self) {
            _ = try Catalogue.unlinted(vocabulary: Paths.catalogue, dishesIn: dir.url)
        }
        #expect(error.description.contains("/thai.json:") && error.description.contains("duplicate key \"\(key)\""), "\(error)")
    }

    /// Given a folder, or two dish files in it, the build reports it once.
    @Test(arguments: [[], ["american.json", "thai.json"]])
    func repeatInTheAllocation(_ files: [String]) throws {
        let dir = try TempDir()
        try dir.copyJSONFiles(from: Paths.dishes)
        let entries = JSONValue.object([("thai", .array([])), ("thai", .array([]))])
        try dir.write("_allocation.json", .object([("cuisines", entries)]))
        let paths = files.isEmpty ? [dir.url] : files.map { dir.url.appendingPathComponent($0) }
        let failure = try Self.buildFailure(vocabulary: Paths.catalogue, dishes: paths)
        let reports = failure.split(separator: "\n").filter { $0.contains("/_allocation.json: -: allocation: cannot read") }
        #expect(reports.count == 1 && reports[0].contains("duplicate key \"thai\""), "\(failure)")
    }
}

extension JSONValue {
    /// A copy of an object with its first key written twice, and that key.
    func repeatingFirstKey() -> (JSONValue, String)? {
        guard case let .object(pairs) = self, let first = pairs.first else { return nil }
        return (.object(pairs + [first]), first.0)
    }

    /// The same for the first non-empty object below this value.
    func repeatingFirstNestedKey() -> (JSONValue, String)? {
        func inside(_ v: JSONValue) -> (JSONValue, String)? { v.repeatingFirstKey() ?? v.repeatingFirstNestedKey() }
        switch self {
        case var .object(pairs):
            for n in pairs.indices {
                guard let (changed, key) = inside(pairs[n].1) else { continue }
                pairs[n].1 = changed
                return (.object(pairs), key)
            }
        case var .array(items):
            for n in items.indices {
                guard let (changed, key) = inside(items[n]) else { continue }
                items[n] = changed
                return (.array(items), key)
            }
        default: break
        }
        return nil
    }
}
