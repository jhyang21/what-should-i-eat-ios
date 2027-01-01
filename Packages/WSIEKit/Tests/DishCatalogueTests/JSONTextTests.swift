import Foundation
import StrictJSON
import Testing
@testable import DishCatalogue

/// `JSONDecoder` reads the catalogue, the vocabulary files and saved
/// sessions (spec section 1, "Custom free-text entries"). It may stay only
/// while it gives back every string scalar for scalar on each platform the
/// tests run on: a decoder that dropped a leading U+FEFF or normalized text
/// would make an entry or a catalogue term fold differently there (the
/// CU109 lesson). `JSONValue`, the scalar-preserving reader, is the
/// reference.
@Suite struct JSONTextTests {
    /// Each string and key in `v`, in document order.
    static func strings(_ v: JSONValue) -> [ScalarText] {
        switch v {
        case let .string(s): return [ScalarText(s)]
        case let .array(a): return a.flatMap(strings)
        case let .object(pairs): return pairs.flatMap { [ScalarText($0.0)] + strings($0.1) }
        default: return []
        }
    }

    /// Texts a decoder could change: a leading U+FEFF, decomposed and
    /// composed forms, compatibility and format characters.
    static let texts = ["\u{FEFF}peanuts", "cafe\u{301}", "caf\u{E9}", "\u{212A}", "\u{1D40F}eanuts",
                        "a\u{200B}b", "\u{FB00}", "\u{FEFF}", "e\u{301}\u{323}"]

    @Test func decoderKeepsEveryScalar() throws {
        // Raw UTF-8 and \u escapes (surrogate pairs above U+FFFF). Keys are
        // not tried: a `String`-keyed dictionary merges canonically
        // equivalent keys whatever the decoder does, which is why catalogue
        // text must be NFC (dish_check.py) and keys ids.
        let escaped = Self.texts.map { t in t.utf16.map { String(format: "\\u%04X", $0) }.joined() }
        for (n, body) in [Self.texts, escaped].enumerated() {
            let list = Data(("[" + body.map { "\"" + $0 + "\"" }.joined(separator: ",") + "]").utf8)
            let got = try JSONDecoder().decode([String].self, from: list)
            #expect(got.map(ScalarText.init) == Self.texts.map(ScalarText.init), "list \(n)")
        }
        let saved = try JSONEncoder().encode(Self.texts)
        #expect(try JSONDecoder().decode([String].self, from: saved).map(ScalarText.init) == Self.texts.map(ScalarText.init))
    }

    /// The shipped catalogue decoded and encoded again holds the same
    /// strings and keys, scalar for scalar, as its bytes.
    @Test func bundledCatalogueRoundTrips() throws {
        let data = try Catalogue.bundledData()
        let again = try Catalogue.decode(data).encoded()
        let want = Self.strings(try JSONValue.parse(data))
        let got = Self.strings(try JSONValue.parse(again))
        #expect(want.count > 10_000)
        #expect(got.sorted(by: Self.order) == want.sorted(by: Self.order))
    }

    /// Every string and key the decoded vocabulary and dish files hold is
    /// one the files hold, scalar for scalar.
    @Test func sourceFilesRoundTrip() throws {
        let fm = FileManager.default
        let top = try fm.contentsOfDirectory(at: Paths.catalogue, includingPropertiesForKeys: nil)
        let dishes = try fm.contentsOfDirectory(at: Paths.catalogue.appendingPathComponent("dishes"), includingPropertiesForKeys: nil)
        var source: Set<ScalarText> = []
        for url in (top + dishes) where url.pathExtension == "json" {
            source.formUnion(Self.strings(try JSONValue.parse(Data(contentsOf: url))))
        }
        let decoded = try Catalogue.unlinted(vocabulary: Paths.catalogue, dishesIn: Paths.catalogue.appendingPathComponent("dishes"))
        // The top-level keys (formatVersion, vocabulary, ...) are the bundle's
        // own; everything under them comes from the files.
        guard case let .object(top) = try JSONValue.parse(decoded.encoded()) else { Issue.record("not an object"); return }
        let got = Set(top.flatMap { Self.strings($0.1) })
        #expect(got.count > 1_000)
        let lost = got.subtracting(source).map { UnicodeText.text($0.scalars) }.sorted()
        #expect(lost.isEmpty, "\(lost.prefix(10))")
    }

    static func order(_ a: ScalarText, _ b: ScalarText) -> Bool {
        a.scalars.lexicographicallyPrecedes(b.scalars) { $0.value < $1.value }
    }
}
