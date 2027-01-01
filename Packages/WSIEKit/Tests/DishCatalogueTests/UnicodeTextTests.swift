import StrictJSON
import Testing
import Foundation
@testable import DishCatalogue

/// `UnicodeText` against Python 3.13's `unicodedata.normalize("NFKD",
/// s.casefold())` (Unicode 15.1.0): each expected value below was printed by
/// that call. The tables come from the same Python, so these cases test the
/// code around them: Hangul by algorithm, the canonical ordering of marks,
/// folds to more than one scalar, and compatibility forms.
@Suite struct UnicodeTextTests {
    static func scalars(_ hex: [UInt32]) -> [Unicode.Scalar] { hex.map { Unicode.Scalar($0)! } }

    static let cases: [(input: [UInt32], fold: [UInt32])] = [
        ([0xD55C, 0xAD6D], [0x1112, 0x1161, 0x11AB, 0x1100, 0x116E, 0x11A8]),  // Hangul, with and without a final
        ([0x61, 0x301, 0x327], [0x61, 0x327, 0x301]),  // marks put in class order
        ([0x61, 0x327, 0x301], [0x61, 0x327, 0x301]),
        ([0x71, 0x307, 0x323, 0x31B], [0x71, 0x31B, 0x323, 0x307]),
        ([0x1E0B, 0x323], [0x64, 0x323, 0x307]),  // a decomposed mark reordered with a typed one
        ([0xDF], [0x73, 0x73]),  // full folding, status F
        ([0x1E9E], [0x73, 0x73]),
        ([0x130], [0x69, 0x307]),  // never status T
        ([0x1F0], [0x6A, 0x30C]),
        ([0xFB01], [0x66, 0x69]),  // compatibility forms
        ([0x338F], [0x6B, 0x67]),
        ([0x2460], [0x31]),
        ([0x212B], [0x61, 0x30A]),
    ]

    @Test func foldMatchesPython() {
        for c in Self.cases {
            let got = UnicodeText.decompose(UnicodeText.caseFold(Self.scalars(c.input))).map(\.value)
            #expect(got == c.fold, "\(c.input.map { String($0, radix: 16) })")
        }
    }

    @Test func propertiesComeFromTheTables() {
        #expect(UnicodeText.unicodeVersion == "15.1.0")
        #expect(UnicodeText.isWhiteSpace("\u{3000}") && UnicodeText.isWhiteSpace("\u{85}"))
        #expect(!UnicodeText.isWhiteSpace("\u{1C}") && !UnicodeText.isWhiteSpace("\u{200B}"))
        #expect(UnicodeText.isFormat("\u{FEFF}") && UnicodeText.isFormat("\u{200B}") && !UnicodeText.isFormat("a"))
        #expect(UnicodeText.isNonspacingMark("\u{301}") && !UnicodeText.isNonspacingMark("\u{20DD}"))
        #expect(UnicodeText.isPunctuation("(") && UnicodeText.isPunctuation("\u{2019}") && !UnicodeText.isPunctuation("+"))
    }

    @Test func scalarMatchingIgnoresGraphemes() {
        // String.hasPrefix compares clusters: ":" then U+0301 is one cluster.
        #expect(UnicodeText.hasPrefix("custom:\u{301}x", "custom:"))
        #expect(!UnicodeText.hasPrefix("custo", "custom:"))
        #expect(UnicodeText.filling("No {e} or {e}", "{e}", with: "{e}x") == "No {e}x or {e}x")
        #expect(UnicodeText.filling("a\u{301}{k}", "{k}", with: "\u{301}") == "a\u{301}\u{301}")
        #expect(UnicodeText.capitalizedASCII("warm") == "Warm")
        #expect(UnicodeText.capitalizedASCII("\u{E9}t\u{E9}") == "\u{E9}t\u{E9}")
        #expect(UnicodeText.caseFold("Stra\u{DF}e") == "strasse")
        #expect(UnicodeText.hasSuffix("a.json", ".json") && !UnicodeText.hasSuffix("json", ".json"))
    }

    /// The lint's name fold against `dish_check.py`'s `fold` (Python 3.13):
    /// NFKD, combining marks out, then `str.lower`, which keeps ß.
    @Test func lintFoldMatchesPython() {
        let cases: [(String, String)] = [
            ("\u{130}stanbul", "istanbul"), ("Stra\u{DF}e", "stra\u{DF}e"), ("\u{FB01}sh", "fish"),
            ("Caf\u{E9}\u{2019}s", "cafe's"), ("\u{2460} \u{338F}", "1 kg"), ("\u{1E9E}", "\u{DF}"),
            // Python gives a final ς here; the lint reads only ASCII from
            // the fold, and both sigmas are letters, so no result differs.
            ("\u{3A3}\u{39F}\u{3A3}", "\u{3C3}\u{3BF}\u{3C3}"),
        ]
        for (input, want) in cases {
            #expect(TextMatch.fold(input).unicodeScalars.elementsEqual(want.unicodeScalars), "\(input)")
        }
        #expect(TextMatch.normalize("Caf\u{E9}\u{2019}s  Stra\u{DF}e") == "cafe's stra e")
        for (u, alnum) in [(0x5F, false), (0x41, true), (0x2160, true), (0xBD, true), (0x660, true), (0x300, false),
                           (0x2D, false), (0x3007, true), (0x1F100, true)] as [(UInt32, Bool)] {
            #expect(UnicodeText.isAlphanumeric(Unicode.Scalar(u)!) == alnum, "\(String(u, radix: 16))")
        }
    }
}

/// The generated tables hold the shape the parser and the fold assume.
@Suite struct UnicodeTableInvariantTests {
    /// Each item's first code point, then last, in file order.
    static func spans(_ data: String) -> [(UInt32, UInt32)] {
        UnicodeText.items(data).map { item in
            let r = UnicodeText.run(item.split(separator: ":")[0].split(separator: ">")[0])
            return (r.lowerBound, r.upperBound)
        }
    }

    @Test func runsAndKeysAreSortedAndApart() {
        let tables = [
            ("caseFolding", UnicodeText.caseFoldingData), ("lowercase", UnicodeText.lowercaseData),
            ("decomposition", UnicodeText.decompositionData), ("combiningClass", UnicodeText.combiningClassData),
            ("nonspacingMark", UnicodeText.nonspacingMarkData), ("format", UnicodeText.formatData),
            ("punctuation", UnicodeText.punctuationData), ("whiteSpace", UnicodeText.whiteSpaceData),
            ("alphanumeric", UnicodeText.alphanumericData),
        ]
        for (name, data) in tables {
            let s = Self.spans(data)
            #expect(!s.isEmpty, "\(name) is empty")
            for (a, b) in s { #expect(a <= b && b <= 0x10FFFF && !(0xD800...0xDFFF).contains(a), "\(name) \(a)") }
            for k in s.indices.dropFirst() {
                #expect(s[k].0 > s[k - 1].1, "\(name): item \(k) is out of order or overlaps")
            }
        }
    }

    /// Folding, lower-casing and NFKD give text they leave as it is.
    @Test func mappingsAreIdempotent() {
        let t = UnicodeText.tables
        for k in (Array(t.caseFolding.keys) + Array(t.lowercase.keys) + Array(t.decomposition.keys)).sorted() {
            let u = [Unicode.Scalar(k)!]
            let f = UnicodeText.caseFold(u)
            #expect(UnicodeText.caseFold(f) == f, "fold of \(String(k, radix: 16))")
            let l = UnicodeText.lowercase(u)
            #expect(UnicodeText.lowercase(l) == l, "lower of \(String(k, radix: 16))")
            let d = UnicodeText.decompose(u)
            #expect(UnicodeText.decompose(d) == d, "NFKD of \(String(k, radix: 16))")
        }
        for k: UInt32 in [0xAC00, 0xAC01, 0xD7A3] {
            let d = UnicodeText.decompose([Unicode.Scalar(k)!])
            #expect(UnicodeText.decompose(d) == d)
        }
    }
}

/// The pinned tables against this platform's stdlib and Foundation, over
/// the first planes' common scripts and every scalar in the diet truth
/// table and `synonyms.json`. When the platform's Unicode version is the
/// pin, a difference fails; on another version differences are expected
/// (new characters, changed properties) and are printed for information.
@Suite struct UnicodePlatformTests {
    /// The newest `age` of any assigned scalar: the Unicode version of the
    /// stdlib's data.
    static let platformVersion: (Int, Int) = {
        var best = (0, 0)
        for v in UInt32(0)...0x10FFFF {
            guard let u = Unicode.Scalar(v), let a = u.properties.age else { continue }
            if a.major > best.0 || (a.major == best.0 && a.minor > best.1) { best = (a.major, a.minor) }
        }
        return best
    }()

    static func strings(_ v: JSONValue, into out: inout Set<UInt32>) {
        switch v {
        case let .string(s): out.formUnion(s.unicodeScalars.map(\.value))
        case let .array(a): for x in a { strings(x, into: &out) }
        case let .object(ps): for (k, x) in ps { out.formUnion(k.unicodeScalars.map(\.value)); strings(x, into: &out) }
        default: break
        }
    }

    static func sample() throws -> [Unicode.Scalar] {
        var codes = Set<UInt32>(0...0x2FFF)
        for url in [Paths.fixtures.appendingPathComponent("diet-truth-table.json"),
                    Paths.catalogue.appendingPathComponent("synonyms.json")] {
            strings(try JSONValue.parse(Data(contentsOf: url)), into: &codes)
        }
        return codes.sorted().compactMap(Unicode.Scalar.init)
    }

    static func differences() throws -> [String] {
        var out: [String] = []
        for u in try sample() {
            let p = u.properties
            let hex = String(u.value, radix: 16)
            func check(_ what: String, _ same: Bool) { if !same { out.append("\(hex) \(what)") } }
            check("White_Space", UnicodeText.isWhiteSpace(u) == p.isWhitespace)
            check("Cf", UnicodeText.isFormat(u) == (p.generalCategory == .format))
            check("Mn", UnicodeText.isNonspacingMark(u) == (p.generalCategory == .nonspacingMark))
            let punct: Set<Unicode.GeneralCategory> = [.connectorPunctuation, .dashPunctuation, .openPunctuation,
                                                       .closePunctuation, .initialPunctuation, .finalPunctuation,
                                                       .otherPunctuation]
            check("P", UnicodeText.isPunctuation(u) == punct.contains(p.generalCategory))
            check("ccc", Int(UnicodeText.combiningClass(u)) == Int(p.canonicalCombiningClass.rawValue))
            check("lower", UnicodeText.text(UnicodeText.lowercase([u])) == p.lowercaseMapping)
            guard p.generalCategory != .surrogate else { continue }
            let nfkd = String(Character(u)).decomposedStringWithCompatibilityMapping
            check("NFKD", UnicodeText.decompose([u]).elementsEqual(nfkd.unicodeScalars))
        }
        return out
    }

    @Test func tablesMatchThisPlatform() throws {
        let diffs = try Self.differences()
        let v = Self.platformVersion
        let pinned = UnicodeText.unicodeVersion.split(separator: ".").prefix(2).map { Int($0)! }
        if [v.0, v.1] == pinned {
            for d in diffs.prefix(20) { Issue.record(Comment(rawValue: "differs from the platform: \(d)")) }
        } else if !diffs.isEmpty {
            print("UnicodePlatformTests: platform Unicode \(v.0).\(v.1), pin \(UnicodeText.unicodeVersion); "
                  + "\(diffs.count) differences (information only): \(diffs.prefix(20).joined(separator: ", "))")
        }
    }
}

/// JSONValue keeps each string's scalars as written. Foundation's
/// `String(bytes:encoding:)` drops a leading U+FEFF, which once made the
/// truth table's CU109 test a different entry than the one it states.
@Suite struct JSONValueTextTests {
    @Test func aLeadingByteOrderMarkIsKept() throws {
        let raw: [UInt8] = Array(#"{"custom": [""#.utf8) + [0xEF, 0xBB, 0xBF] + Array(#"peanuts", "\ufeffnuts"]}"#.utf8)
        let v = try JSONValue.parse(Data(raw))
        #expect(v["custom"]?.stringList == ["\u{FEFF}peanuts", "\u{FEFF}nuts"])
        let plain = try #require(v.plain as? [String: Any])
        #expect(plain["custom"] as? [String] == ["\u{FEFF}peanuts", "\u{FEFF}nuts"])
        #expect(try JSONValue(plain: plain) == v)
    }

    @Test func invalidUTF8IsStillAnError() {
        #expect(throws: JSONValue.ParseError.self) { try JSONValue.parse(Data([0x22, 0xC3, 0x28, 0x22])) }
    }
}
