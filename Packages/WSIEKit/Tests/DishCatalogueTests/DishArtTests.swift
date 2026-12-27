import Foundation
import StrictJSON
import Testing
@testable import DishCatalogue

/// A dish's `art` object says how its picture is drawn. No approval rests on
/// it, so the catalogue, the engine and the offline checks may not read it.
@Suite struct DishArtTests {
    static var word: Regex<Substring> { /\bart\b/.wordBoundaryKind(.simple) }

    /// Code that may name `art`: the two key lists of the lint.
    static let allowedUses = ["DishCatalogue/Lint.swift": 2]

    static let guardedTargets = [
        "StrictJSON", "DishCatalogue", "DishEngine", "WSIESim", "wsie-safety", "wsie-sim", "catalogue-lint",
    ]

    static func uses(_ source: String) -> Int {
        source.split(whereSeparator: \.isNewline)
            .filter { !$0.drop(while: \.isWhitespace).starts(with: "//") }
            .reduce(0) { $0 + $1.matches(of: word).count }
    }

    /// The merged bundle, from the dish files with `key` dropped.
    static func bundle(without key: String) throws -> Data {
        let dishes = Paths.catalogue.appendingPathComponent("dishes")
        let temp = try TempDir()
        var held = false
        for name in try FileManager.default.contentsOfDirectory(atPath: dishes.path) where CatalogueLinter.isDishFile(name) {
            let raw = try Data(contentsOf: dishes.appendingPathComponent(name))
            held = held || raw.range(of: Data("\"\(key)\"".utf8)) != nil
            let plain = RecordShapeTests.strip(try JSONValue.parse(raw).plain, key)
            try JSONSerialization.data(withJSONObject: plain).write(to: temp.url.appendingPathComponent(name))
        }
        #expect(held, "no dish holds \(key), so this proves nothing")
        return try withExtendedLifetime(temp) {
            try Catalogue.merge(vocabulary: Paths.catalogue, dishes: [temp.url]).catalogue.encoded()
        }
    }

    @Test func bundleIsTheSameWithEveryArtStripped() throws {
        let dishes = Paths.catalogue.appendingPathComponent("dishes")
        let whole = try Catalogue.merge(vocabulary: Paths.catalogue, dishes: [dishes]).catalogue.encoded()
        #expect(try Self.bundle(without: "art") == whole)
        #expect(try Self.bundle(without: "seasons") != whole)
    }

    @Test func nothingTheAppDecidesWithNamesArt() throws {
        let sources = Paths.packageRoot.appendingPathComponent("Sources")
        for target in Self.guardedTargets {
            let walk = try #require(FileManager.default.enumerator(at: sources.appendingPathComponent(target), includingPropertiesForKeys: nil))
            var files = 0
            for case let url as URL in walk where url.pathExtension == "swift" {
                files += 1
                let name = target + "/" + url.lastPathComponent
                let found = Self.uses(try String(contentsOf: url, encoding: .utf8))
                #expect(found == Self.allowedUses[name, default: 0], "\(name) names art \(found) times")
            }
            #expect(files > 0, "\(target) has no Swift file")
        }
    }

    @Test(arguments: ["if dish.art != nil { return }", "public let art: DishArt?", "case art", "record[\"art\"]", "// drawn\r\ncase art"])
    func plantedReadIsFound(_ line: String) {
        #expect(Self.uses(line) == 1)
    }
}
