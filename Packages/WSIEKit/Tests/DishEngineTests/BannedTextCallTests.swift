import Foundation
import Testing

/// DishEngine, DishCatalogue and the sweep (WSIESim) read Unicode only
/// through `UnicodeText` and its pinned tables (spec section 1, "Custom
/// free-text entries"). The calls below read the runtime's own Unicode data
/// or compare by grapheme cluster, so their result can differ between iOS,
/// macOS and Linux and between OS versions: CU109 once passed on Linux and
/// failed on macOS that way. This test fails when a source in those targets
/// calls one again. Comments are not read, and calls on `UnicodeText`
/// itself are allowed.
@Suite struct BannedTextCallTests {
    /// Each banned call and the reason, for the failure message.
    static let banned: [(call: String, why: String)] = [
        ("lowercased(", "runtime case mapping"),
        ("uppercased(", "runtime case mapping"),
        (".capitalized", "runtime case mapping"),
        ("localizedLowercase", "runtime case mapping and locale"),
        ("localizedUppercase", "runtime case mapping and locale"),
        ("localizedCapitalized", "runtime case mapping and locale"),
        ("decomposedString", "runtime normalization"),
        ("precomposedString", "runtime normalization"),
        ("folding(", "runtime folding and locale"),
        ("applyingTransform(", "runtime transliteration"),
        (".properties", "runtime Unicode properties"),
        ("generalCategory", "runtime Unicode properties"),
        (".isWhitespace", "runtime Unicode properties"),
        (".isNewline", "runtime Unicode properties"),
        (".isLetter", "runtime Unicode properties"),
        (".isNumber", "runtime Unicode properties"),
        (".isPunctuation", "runtime Unicode properties"),
        (".isSymbol", "runtime Unicode properties"),
        (".isUppercase", "runtime Unicode properties"),
        (".isLowercase", "runtime Unicode properties"),
        (".isCased", "runtime Unicode properties"),
        ("CharacterSet", "runtime Unicode properties"),
        ("hasPrefix(", "compares grapheme clusters"),
        ("hasSuffix(", "compares grapheme clusters"),
        (".contains(\"", "compares grapheme clusters"),
        ("replacingOccurrences(", "Foundation string search"),
        ("trimmingCharacters(", "Foundation character sets"),
        ("components(separatedBy", "Foundation string search"),
        ("range(of:", "Foundation string search"),
        ("caseInsensitiveCompare", "runtime case mapping"),
        ("localizedCompare", "runtime collation and locale"),
        ("localizedStandardCompare", "runtime collation and locale"),
        ("NSString", "Foundation string semantics"),
        ("NSRegularExpression", "Foundation string search"),
        ("Locale", "the device's locale"),
        // Bytes to text: may drop a leading U+FEFF
        ("String(bytes:", "Foundation drops a leading U+FEFF"),
        ("String(data:", "Foundation drops a leading U+FEFF"),
        ("String(contentsOf", "Foundation drops a leading U+FEFF"),
        ("JSONSerialization", "may drop a leading U+FEFF"),
    ]

    /// Text that may hold a banned call, with the reason. Keep it short: a
    /// new entry needs a reason as plain as these.
    static let allowed: [(text: String, why: String)] = [
        ("unicodeScalars.contains(\"", "compares one scalar"),
        ("keySet.contains(\"alcoholic\")", "Set<String> lookup of an ASCII key"),
    ]

    static func sources(_ target: String) -> URL { Fixture.packageRoot.appendingPathComponent("Sources/" + target) }

    /// The source with comments, `UnicodeText.` calls, the `allowed` text
    /// and the names in `func` declarations removed (`UnicodeText` defines
    /// its own `hasPrefix`).
    static func code(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var l = String(line)
            if let r = l.range(of: "//") { l = String(l[..<r.lowerBound]) }
            for a in allowed { l = l.replacingOccurrences(of: a.text, with: "") }
            return l.replacingOccurrences(of: #"UnicodeText\.\w+"#, with: "UnicodeText", options: .regularExpression)
                .replacingOccurrences(of: #"func \w+"#, with: "func", options: .regularExpression)
        }.joined(separator: "\n")
    }

    static func findings(_ text: String, file: String) -> [String] {
        let lines = code(text).split(separator: "\n", omittingEmptySubsequences: false)
        var out: [String] = []
        for (n, line) in lines.enumerated() {
            for b in Self.banned where line.contains(b.call) {
                out.append("\(file):\(n + 1): \(b.call) (\(b.why)); use UnicodeText")
            }
        }
        return out
    }

    static func scan(_ target: String, expecting file: String) throws {
        let dir = sources(target)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".swift") }.sorted()
        #expect(files.contains(file) && files.count > 5, "found \(files)")
        for f in files {
            let text = try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8)
            for x in findings(text, file: target + "/" + f) { Issue.record(Comment(rawValue: x)) }
        }
    }

    @Test func dishEngineCallsNoRuntimeTextFunctions() throws {
        try Self.scan("DishEngine", expecting: "Restrictions.swift")
    }

    @Test func dishCatalogueCallsNoRuntimeTextFunctions() throws {
        try Self.scan("DishCatalogue", expecting: "JSONValue.swift")
    }

    @Test func theSweepCallsNoRuntimeTextFunctions() throws {
        try Self.scan("WSIESim", expecting: "Oracle.swift")
    }

    /// The scan itself: a banned call is found, a comment or a `UnicodeText`
    /// call is not.
    @Test func theScanFindsABannedCall() {
        #expect(Self.findings("let a = b.lowercased()", file: "x").count == 1)
        #expect(Self.findings("let a = s.hasPrefix(\"-\")", file: "x").count == 1)
        #expect(Self.findings("let a = u.properties.isWhitespace", file: "x").count == 2)
        #expect(Self.findings("let s = String(bytes: b, encoding: .utf8)", file: "x").count == 1)
        #expect(Self.findings("let a = s.contains(\"--\")", file: "x").count == 1)
        #expect(Self.findings("let a = s.unicodeScalars.contains(\"'\")", file: "x").isEmpty)
        #expect(Self.findings("// b.lowercased()", file: "x").isEmpty)
        #expect(Self.findings("UnicodeText.isPunctuation(u) || UnicodeText.hasPrefix(a, b)", file: "x").isEmpty)
        #expect(Self.findings("static func hasPrefix(_ s: String) -> Bool", file: "x").isEmpty)
        #expect(Self.findings("let a = x.hasPrefix(y); func f() {}", file: "x").count == 1)
    }
}
