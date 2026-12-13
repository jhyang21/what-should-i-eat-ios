import Foundation
import Testing

/// DishEngine, DishCatalogue and the sweep (WSIESim, wsie-sim) read Unicode only
/// through `UnicodeText` and its pinned tables (spec section 1, "Custom
/// free-text entries"). The calls below read the runtime's own Unicode data
/// or compare by grapheme cluster, so their result can differ between iOS,
/// macOS and Linux and between OS versions: CU109 once passed on Linux and
/// failed on macOS that way. This test fails when a Swift file anywhere
/// under those targets' folders calls one again. Calls on `UnicodeText`
/// itself are allowed. The scan reads a line at a time and errs toward
/// reporting: it leaves out a `//` comment outside plain string literals,
/// but reads the whole line, comment included, when the line holds a raw
/// string (`#"`) or a `"""` delimiter or lies inside a multi-line string.
/// It does not leave out `/* */` comments; a call named in one is reported.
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
        (".isTitlecase", "runtime Unicode properties"),
        (".isHexDigit", "runtime Unicode properties"),
        (".hexDigitValue", "runtime Unicode properties"),
        (".isWholeNumber", "runtime Unicode properties"),
        (".wholeNumberValue", "runtime Unicode properties"),
        (".isMathSymbol", "runtime Unicode properties"),
        (".isCurrencySymbol", "runtime Unicode properties"),
        (".changesWhen", "runtime Unicode properties"),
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
        ("JSONDecoder", "Foundation decoding; allowed only in `allowedIn`"),
    ]

    /// Calls allowed in one file only (target/path), with the reason.
    static let allowedIn: [(file: String, call: String, why: String)] = [
        ("DishCatalogue/Catalogue.swift", "JSONDecoder", "the catalogue; JSONTextTests prove the round trip"),
        ("DishCatalogue/Vocabulary.swift", "JSONDecoder", "the vocabulary files; JSONTextTests prove the round trip"),
        ("DishEngine/Session.swift", "JSONDecoder", "a saved session; EngineTests.savedSessionKeepsEntriesScalarForScalar"),
        ("WSIESim/Gates.swift", "JSONDecoder", "gate ids and numbers; no text is matched"),
        ("WSIESim/SimUser.swift", "JSONDecoder", "re-reads a dish it just encoded; JSONTextTests prove the round trip"),
        ("wsie-sim/main.swift", "JSONDecoder", "the --config file after a JSONValue merge; ids and reason wording, never matched"),
    ]

    /// Text that may hold a banned call, with the reason. Keep it short: a
    /// new entry needs a reason as plain as these.
    static let allowed: [(text: String, why: String)] = [
        ("unicodeScalars.contains(\"", "compares one scalar"),
        ("keySet.contains(\"alcoholic\")", "Set<String> lookup of an ASCII key"),
    ]

    static func sources(_ target: String) -> URL { Fixture.packageRoot.appendingPathComponent("Sources/" + target) }

    /// `line` up to its first `//` outside a string literal.
    static func uncommented(_ line: Substring) -> String {
        var out = String.UnicodeScalarView()
        var inString = false, escaped = false
        for u in line.unicodeScalars {
            if inString {
                if escaped { escaped = false } else if u == "\\" { escaped = true } else if u == "\"" { inString = false }
            } else if u == "\"" {
                inString = true
            } else if u == "/" && out.last == "/" {
                out.removeLast()
                break
            }
            out.append(u)
        }
        return String(out)
    }

    /// The source with comments, `UnicodeText.` calls, the `allowed` text
    /// and the names in `func` declarations removed (`UnicodeText` defines
    /// its own `hasPrefix`).
    static func code(_ text: String) -> String {
        var inMultiLine = false
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let delimiters = line.components(separatedBy: "\"\"\"").count - 1
            let whole = inMultiLine || delimiters > 0 || line.contains("#\"")
            if delimiters % 2 == 1 { inMultiLine.toggle() }
            var l = whole ? String(line) : uncommented(line)
            for a in allowed { l = l.replacingOccurrences(of: a.text, with: "") }
            return l.replacingOccurrences(of: #"UnicodeText\.\w+"#, with: "UnicodeText", options: .regularExpression)
                .replacingOccurrences(of: #"func \w+"#, with: "func", options: .regularExpression)
        }.joined(separator: "\n")
    }

    static func findings(_ text: String, file: String) -> [String] {
        let lines = code(text).split(separator: "\n", omittingEmptySubsequences: false)
        var out: [String] = []
        for (n, line) in lines.enumerated() {
            for b in Self.banned where line.contains(b.call)
                && !Self.allowedIn.contains(where: { $0.file == file && $0.call == b.call }) {
                out.append("\(file):\(n + 1): \(b.call) (\(b.why)); use UnicodeText")
            }
        }
        return out
    }

    /// Every Swift file under `dir`, at any depth, as a path relative to it.
    static func swiftFiles(_ dir: URL) -> [String] {
        let all = FileManager.default.enumerator(atPath: dir.path)?.compactMap { $0 as? String } ?? []
        return all.filter { $0.hasSuffix(".swift") }.map { $0.replacingOccurrences(of: "\\", with: "/") }.sorted()
    }

    static func scan(_ target: String, expecting file: String, atLeast count: Int = 6) throws {
        let dir = sources(target)
        let files = swiftFiles(dir)
        #expect(files.contains(file) && files.count >= count, "found \(files)")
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
        try Self.scan("wsie-sim", expecting: "main.swift", atLeast: 1)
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
        // `//` inside a string literal is not a comment; an escaped quote does not end the string
        #expect(Self.findings("let u = [\"http://\"].map { $0.lowercased() }", file: "x").count == 1)
        #expect(Self.findings("let u = \"a\\\"//\" + b.lowercased()", file: "x").count == 1)
        #expect(Self.findings("let u = \"a\" // b.lowercased()", file: "x").isEmpty)
        #expect(Self.findings("let a = c.isHexDigit || c.wholeNumberValue != nil", file: "x").count == 2)
        #expect(Self.findings("let d = JSONDecoder()", file: "DishEngine/Recommend.swift").count == 1)
        #expect(Self.findings("let d = JSONDecoder()", file: "DishEngine/Session.swift").isEmpty)
        // a raw string or a multi-line string: the whole line is read, `//` and all
        #expect(Self.findings("let r = #\"a\"// \"# + b.lowercased()", file: "x").count == 1)
        #expect(Self.findings("let s = \"\"\"\nhttp:// \\(b.lowercased())\n\"\"\"", file: "x").count == 1)
        #expect(Self.findings("let s = \"\"\" // b.lowercased()\n\"\"\"", file: "x").count == 1)
        #expect(Self.findings("let s = \"\"\"\n\"\"\"\n// b.lowercased()", file: "x").isEmpty)
        #expect(Self.findings("/* b.lowercased() */", file: "x").count == 1)
    }

    /// The scan reaches files in nested folders.
    @Test func theScanReadsNestedFolders() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("banned-scan-\(UUID().uuidString)")
        let nested = dir.appendingPathComponent("Inner/Deeper")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("let a = 1\n".utf8).write(to: dir.appendingPathComponent("Top.swift"))
        try Data("let a = 1\n".utf8).write(to: nested.appendingPathComponent("Low.swift"))
        try Data("x\n".utf8).write(to: nested.appendingPathComponent("notes.md"))
        #expect(Self.swiftFiles(dir) == ["Inner/Deeper/Low.swift", "Top.swift"])
    }
}
