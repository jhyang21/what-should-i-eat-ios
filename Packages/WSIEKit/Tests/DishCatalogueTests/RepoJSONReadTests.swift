import Foundation
import StrictJSON
import Testing

/// Swift reads a JSON file of this repo through `JSONValue` (`parse` or
/// `decode`), which refuses a repeated key. `JSONDecoder` and
/// `JSONSerialization` keep one of the two values and say nothing. This scan
/// fails on a plain read that `known` does not list, in any Swift file.
///
/// It counts reads per file, so a change that takes out one listed read and
/// adds another passes: review must catch that.
@Suite struct RepoJSONReadTests {
    /// Each file that may read JSON plainly, how many times, and what it
    /// reads. None may read a file that a person edits in this repo.
    static let known: [(file: String, uses: Int, reads: String)] = [
        ("Sources/DishCatalogue/Catalogue.swift", 3, "the bundle that catalogue-lint wrote; dishes that JSONValue parsed"),
        ("Sources/StrictJSON/JSONValue.swift", 1, "bytes that `parse` accepted"),
        ("Sources/DishEngine/Session.swift", 2, "a saved session"),
        ("Sources/WSIEDesign/DishArtMap.swift", 1, "the art map that gen_dish_art.py wrote"),
        ("Sources/WSIEFeatures/Decide/DecideModel.swift", 1, "saved state"),
        ("Sources/WSIEFeatures/Shell/NearbySlot.swift", 1, "saved state"),
        ("Sources/WSIEServices/Attest/AppAttestClient.swift", 1, "saved state"),
        ("Sources/WSIEServices/Network/EdgeConfig.swift", 2, "a server's answer"),
        ("Sources/WSIEServices/Places/YelpEdgeProvider.swift", 2, "a server's answer"),
        ("Sources/WSIEServices/Telemetry/TelemetryClient.swift", 1, "a server's answer"),
        ("Sources/WSIEServices/Telemetry/TelemetryQueueStore.swift", 1, "saved state"),
        ("Sources/WSIESim/Options.swift", 1, "a config that JSONValue merged"),
        ("Sources/WSIESim/SimUser.swift", 1, "a dish that it encoded"),
        ("Tests/DishCatalogueTests/JSONTextTests.swift", 2, "text that it encoded"),
        ("Tests/DishCatalogueTests/LintTests.swift", 5, "values that JSONValue parsed, an ingredient that it encoded, and text in the test"),
        ("Tests/DishCatalogueTests/RecordShapeTests.swift", 7, "values that JSONValue parsed"),
        ("Tests/DishCatalogueTests/VocabularyReferenceTests.swift", 2, "a vocabulary that it encoded"),
        ("Tests/DishEngineTests/BannedTextCallTests.swift", 6, "nothing: the names are text in its lists"),
        ("Tests/DishEngineTests/ChoosingTests.swift", 1, "text in the test"),
        ("Tests/DishEngineTests/DietTruthTableTests.swift", 1, "a dish that JSONValue wrote"),
        ("Tests/DishEngineTests/EngineTests.swift", 1, "a session that it encoded"),
        ("Tests/DishEngineTests/HeldBackTests.swift", 2, "a vocabulary that it encoded"),
        ("Tests/DishEngineTests/SkeletonTests.swift", 1, "a generator that it encoded"),
        ("Tests/DishEngineTests/Support.swift", 3, "a dish that it encoded"),
        ("Tests/WSIEDataTests/MigrationTests.swift", 2, "a place that it encoded, and text in the test"),
        ("Tests/WSIEDesignTests/DesignLogicTests.swift", 1, "the bundle that catalogue-lint wrote"),
        ("Tests/WSIEFeaturesTests/Decide/DecideCopyTests.swift", 1, "a restriction that it encoded"),
        ("Tests/WSIEFeaturesTests/Decide/DecideFailedWriteTests.swift", 5, "saved state that the app encoded"),
        ("Tests/WSIEFeaturesTests/Decide/DecideModelTests.swift", 1, "saved state that the app encoded"),
        ("Tests/WSIEFeaturesTests/Decide/DecideRebuildTests.swift", 3, "a dish that it encoded, and saved state that the app encoded"),
        ("Tests/WSIEFeaturesTests/Nearby/NearbySavedTests.swift", 3, "saved state that it encoded, and text in the test"),
        ("Tests/WSIEFeaturesTests/Settings/UsageDataCopyTests.swift", 1, "a batch that it encoded"),
        ("Tests/WSIEFeaturesTests/Shell/NearbySlotTests.swift", 2, "saved state that it encoded"),
        ("Tests/WSIEServicesTests/AppAttestClientTests.swift", 1, "text in the test"),
        ("Tests/WSIEServicesTests/TestSupport.swift", 1, "a request that the app encoded"),
        ("Tests/WSIEServicesTests/YelpTermsTests.swift", 1, "a place that it encoded"),
        ("Tests/WSIESimTests/SafetyTests.swift", 6, "dishes that it encoded"),
    ]

    static let thisFile = "Tests/DishCatalogueTests/RepoJSONReadTests.swift"

    /// Paths from the package root, and Swift files each must hold at least,
    /// so a moved folder fails instead of scanning nothing.
    static let folders: [(path: String, atLeast: Int)] = [
        ("Sources", 60), ("Tests", 40), ("../../App", 1), ("../../AppTests", 1), ("../../UITests", 5),
    ]

    static func ranges(_ pattern: String, in code: String) -> [Range<String.Index>] {
        let regex = try! NSRegularExpression(pattern: pattern)
        return regex.matches(in: code, range: NSRange(code.startIndex..., in: code)).map { Range($0.range, in: code)! }
    }

    /// Whether the call whose arguments start `rest` has a `from:` of its own,
    /// not one in a nested call. A call that never closes counts, so text the
    /// scan cannot read is reported.
    static func hasFromArgument(_ rest: Substring) -> Bool {
        var depth = 1
        var own = ""
        for c in rest {
            if c == ")" { depth -= 1 }
            if depth == 0 { return !ranges(#"\bfrom\s*:"#, in: own).isEmpty }
            if depth == 1 { own.append(c) }
            if c == "(" { depth += 1 }
        }
        return true
    }

    /// The plain reads in `text`: each `decode(_:from:)` call not made on
    /// `JSONValue`, each decoder that is held to be called later, and each
    /// `jsonObject` call.
    static func plainReads(_ text: String) -> Int {
        let code = text.split(whereSeparator: \.isNewline)
            .filter { !$0.drop(while: \.isWhitespace).starts(with: "//") }
            .joined(separator: "\n")
        return ranges(#"(?<!\bJSONValue)\.decode\("#, in: code).count { hasFromArgument(code[$0.upperBound...]) }
            + ranges(#"\bJSONDecoder\b(?!\(\)\s*\.decode\()"#, in: code).count
            + ranges(#"\bJSONSerialization\s*\.\s*jsonObject\b"#, in: code).count
    }

    @Test func everyPlainReadIsKnown() throws {
        var left = Dictionary(uniqueKeysWithValues: Self.known.map { ($0.file, $0.uses) })
        for folder in Self.folders {
            let root = Paths.packageRoot.appendingPathComponent(folder.path).standardizedFileURL
            let all = FileManager.default.enumerator(atPath: root.path)?.compactMap { $0 as? String } ?? []
            let files = all.filter { $0.hasSuffix(".swift") }.map { $0.replacingOccurrences(of: "\\", with: "/") }.sorted()
            #expect(files.count >= folder.atLeast, "\(folder.path): found \(files.count) Swift files")
            for name in files {
                let file = folder.path + "/" + name
                if file == Self.thisFile { continue }
                let text = try String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)
                let found = Self.plainReads(text)
                let known = left.removeValue(forKey: file) ?? 0
                #expect(found == known, """
                    \(file): \(found) plain JSON reads, \(known) known. Read a file of this repo with \
                    JSONValue.decode or JSONValue.parse (the app and the UI tests: through a reader in \
                    the package, as AuditFiles); list any other read in `known` with what it reads.
                    """)
            }
        }
        #expect(left.isEmpty, "listed, but not found: \(left.keys.sorted())")
    }

    @Test(arguments: [
        ("try JSONDecoder().decode(T.self, from: data)", 1),
        ("try JSONDecoder()\n    .decode(\n        T.self,\n        from: data)", 1),
        ("let d = JSONDecoder()\nlet o = try JSONSerialization.jsonObject(with: data)", 2),
        ("let d = JSONDecoder()\ntry d.decode(T.self, from: a)\ntry d.decode([T].self, from: Data(contentsOf: b))", 3),
        ("try JSONDecoder().decode(T.self, from: Fixture.data(name))", 1),
        ("try JSONDecoder().decode(Dictionary<String, Int>.self, from: d)", 1),
        ("try JSONDecoder().decode(type(of: x), from: d)", 1),
        ("try JSONDecoder().decode(Pair<A, B>.self, from: Data(contentsOf: u))", 1),
        ("try JSONDecoder().decode((A, B).self, from: d", 1),
        ("  /// JSONDecoder keeps one\n// JSONDecoder()", 0),
        ("try JSONValue.decode(T.self, from: Data(contentsOf: url))", 0),
        ("try JSONValue.decode(Pair<A, B>.self, from: Data(contentsOf: url))", 0),
        ("try container.decode(T.self, forKey: .a)", 0),
        ("try container.decode(T.self, forKey: key(from: name))\ntry f(from: d)", 0),
    ])
    func theScanFindsAPlainRead(text: String, count: Int) {
        #expect(Self.plainReads(text) == count)
    }

    @Test(arguments: [
        #"{"a": 1, "a": 1}"#,
        #"{"a": 1, "b": {"c": 1, "c": 2}}"#,
        #"{"a": 1, "b": [{"c": 1, "\u0063": 2}]}"#,
        #"{"a": 1, "caf\u00e9": 1, "cafe\u0301": 2}"#,
    ])
    func decodeRefusesARepeatedKey(_ json: String) throws {
        struct Holder: Decodable { let a: Int }
        #expect(throws: Never.self) { try JSONDecoder().decode(Holder.self, from: Data(json.utf8)) }
        #expect(throws: JSONValue.ParseError.self) { try JSONValue.decode(Holder.self, from: Data(json.utf8)) }
    }
}
