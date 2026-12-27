import Foundation
import Testing

/// DishEngine, DishCatalogue, StrictJSON, the sweep (WSIESim, wsie-sim,
/// wsie-safety) and catalogue-lint read Unicode only through `UnicodeText` and its pinned
/// tables (spec section 1, "Custom free-text entries"). The calls below read
/// the runtime's own Unicode data or compare by grapheme cluster, so their
/// result can differ between iOS, macOS and Linux and between OS versions:
/// CU109 once passed on Linux and failed on macOS that way. This test fails
/// when a Swift file anywhere under those targets' folders calls one again.
/// Calls on `UnicodeText` itself are allowed.
///
/// The scan reads a line at a time and errs toward reporting. It leaves out
/// only a line that is a `//` comment and lies outside a multi-line string;
/// a code line is read whole, a trailing comment and every string included,
/// and `/* */` comments are read too. A multi-line string opens on a code
/// line whose last token is its opening delimiter (`"""`, after any `#`s
/// of a raw string), outside a comment and outside a one-line string
/// (`lexLine` reads the line's scalars: strings, escapes, interpolations
/// and comments, with a `/* */` comment's depth carried across lines), and
/// closes on a line that starts with the delimiter and the same `#`s.
/// Swift puts nothing after the opening delimiter and nothing before the
/// closing one; the rest of a closing line is read as code and may open the
/// next string. So a `"""` in a comment, escaped in a string or without the
/// raw string's `#`s moves nothing. Only the `#` count and the comment depth
/// cross lines: a multi-line string inside another's interpolation is not
/// tracked.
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
        ("JSONDecoder", "Foundation decoding; allowed only at a call site in `allowed`"),
        (".compare(", "compares grapheme clusters, or by locale with options"),
        (".replacing(", "compares grapheme clusters"),
        ("firstMatch(of:", "compares grapheme clusters"),
    ]

    /// Code text that may hold a banned call, with the reason. An entry with
    /// a file (target/path) is one call site: its text must occur exactly
    /// once in that file, so a second use fails. An entry without a file
    /// must occur somewhere. `everyAllowedTextStillMatches` fails on an entry
    /// nothing uses. Keep the list short: a new entry needs a reason as plain
    /// as these.
    static let allowed: [(file: String?, text: String, why: String)] = [
        (nil, "unicodeScalars.contains(\"", "compares one scalar"),
        ("DishCatalogue/Catalogue.swift", "c = try JSONDecoder().decode(Catalogue.self",
         "the catalogue; JSONTextTests prove the round trip"),
        ("DishCatalogue/Catalogue.swift", "try JSONDecoder().decode(File.self, from: Data(contentsOf: $0))",
         "the dish files; JSONTextTests prove the round trip"),
        ("DishCatalogue/Catalogue.swift", "let dec = JSONDecoder()", "the dish files; JSONTextTests prove the round trip"),
        ("DishCatalogue/Vocabulary.swift", "try JSONDecoder().decode(T.self",
         "the vocabulary files; JSONTextTests prove the round trip"),
        ("DishEngine/Session.swift", "let decoder = JSONDecoder()",
         "a saved session; EngineTests.savedSessionKeepsEntriesScalarForScalar"),
        ("WSIESim/Gates.swift", "file = try JSONDecoder().decode(File.self", "gate ids and numbers; no text is matched"),
        ("WSIESim/SimUser.swift", "try! JSONDecoder().decode(Dish.self",
         "re-reads a dish it just encoded; JSONTextTests prove the round trip"),
        ("WSIESim/Options.swift", "try JSONDecoder().decode(EngineConfig.self",
         "the --config file after a JSONValue merge with ASCII keys; numbers and ids, never matched"),
        ("catalogue-lint/main.swift", "!args[i + 1].hasPrefix(\"--\")", "an ASCII flag prefix on a command-line argument"),
        ("catalogue-lint/main.swift", "if a.hasPrefix(\"--\")", "an ASCII flag prefix on a command-line argument"),
    ]

    /// The targets the scan reads, a file each must hold, and how many Swift
    /// files at least, so a moved folder fails instead of scanning nothing.
    static let targets: [(name: String, expecting: String, atLeast: Int)] = [
        ("DishEngine", "Restrictions.swift", 6),
        ("StrictJSON", "JSONValue.swift", 2),
        ("DishCatalogue", "UnicodeText.swift", 6),
        ("WSIESim", "Oracle.swift", 6),
        ("wsie-sim", "main.swift", 1),
        ("wsie-safety", "main.swift", 1),
        ("catalogue-lint", "main.swift", 1),
    ]

    static func sources(_ target: String) -> URL { Fixture.packageRoot.appendingPathComponent("Sources/" + target) }

    /// The source as the scan reads it, a line for a line: `//` comment
    /// lines outside multi-line strings emptied, then the `allowed` text for
    /// `file`, `UnicodeText.` calls and the names in `func` declarations
    /// removed (`UnicodeText` defines its own `hasPrefix`). `uses[i]` counts
    /// how often `allowed[i]` was removed.
    static func code(_ text: String, file: String) -> (lines: [String], uses: [Int]) {
        // The `#` count of the open multi-line string, or nil outside one,
        // and the depth of the open `/* */` comment.
        var open: Int?
        var comment = 0
        var uses = Array(repeating: 0, count: allowed.count)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { raw -> String in
            let t = raw.trimmingCharacters(in: .whitespaces)
            if let h = open {
                let close = ("\"\"\"" + String(repeating: "#", count: h)).unicodeScalars
                if t.unicodeScalars.starts(with: close) {
                    (open, comment) = lexLine(Substring(t.unicodeScalars.dropFirst(close.count)), comment: 0)
                }
            } else if comment == 0 && t.hasPrefix("//") {
                return ""
            } else {
                (open, comment) = lexLine(t[...], comment: comment)
            }
            var l = String(raw)
            for (i, a) in allowed.enumerated() where (a.file == nil || a.file == file) && l.contains(a.text) {
                uses[i] += l.components(separatedBy: a.text).count - 1
                l = l.replacingOccurrences(of: a.text, with: "")
            }
            return l.replacingOccurrences(of: #"UnicodeText\.\w+"#, with: "UnicodeText", options: .regularExpression)
                .replacingOccurrences(of: #"func \w+"#, with: "func", options: .regularExpression)
        }
        return (lines, uses)
    }

    /// `line` read as code, starting inside `comment` levels of `/* */`
    /// comment (they nest): the `#` count of the multi-line string it opens
    /// (its last token is `"""` after the `#`s, outside a comment and
    /// outside a one-line string), and the comment depth at its end. Reads
    /// scalars, not Characters, so a quote followed by a combining mark is
    /// still a quote.
    static func lexLine(_ line: Substring, comment start: Int) -> (open: Int?, comment: Int) {
        enum Context { case code(parens: Int), string(hashes: Int) }
        let c = Array(line.unicodeScalars)
        var stack: [Context] = [.code(parens: 0)]
        var comment = start
        var i = 0
        func at(_ k: Int) -> Unicode.Scalar? { k < c.count ? c[k] : nil }
        func hashes(from j: Int) -> Int {
            var k = j
            while at(k) == "#" { k += 1 }
            return k - j
        }
        while i < c.count {
            if comment > 0 {
                if c[i] == "/" && at(i + 1) == "*" {
                    comment += 1
                    i += 2
                } else if c[i] == "*" && at(i + 1) == "/" {
                    comment -= 1
                    i += 2
                } else {
                    i += 1
                }
                continue
            }
            switch stack[stack.count - 1] {
            case let .code(parens):
                if c[i] == "/" && at(i + 1) == "/" { return (nil, 0) }
                if c[i] == "/" && at(i + 1) == "*" {
                    comment = 1
                    i += 2
                } else if c[i] == "#" || c[i] == "\"" {
                    let h = hashes(from: i)
                    let q = i + h
                    if at(q) == "\"" {
                        if at(q + 1) == "\"" && at(q + 2) == "\"" {
                            if c[(q + 3)...].allSatisfy({ $0 == " " || $0 == "\t" }) { return (h, 0) }
                            i = q + 3
                        } else {
                            stack.append(.string(hashes: h))
                            i = q + 1
                        }
                    } else {
                        i = q
                    }
                } else if c[i] == "(" {
                    stack[stack.count - 1] = .code(parens: parens + 1)
                    i += 1
                } else if c[i] == ")" {
                    if parens > 0 {
                        stack[stack.count - 1] = .code(parens: parens - 1)
                    } else if stack.count > 1 {
                        stack.removeLast()  // the end of an interpolation
                    }
                    i += 1
                } else {
                    i += 1
                }
            case let .string(h):
                if c[i] == "\\" && hashes(from: i + 1) >= h {
                    let k = i + 1 + h
                    if at(k) == "(" {
                        stack.append(.code(parens: 0))
                    }
                    i = k + 1
                } else if c[i] == "\"" && hashes(from: i + 1) >= h {
                    stack.removeLast()
                    i += 1 + h
                } else {
                    i += 1
                }
            }
        }
        return (nil, comment)
    }

    static func findings(_ text: String, file: String) -> [String] {
        var out: [String] = []
        for (n, line) in code(text, file: file).lines.enumerated() {
            for b in Self.banned where line.contains(b.call) {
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

    /// Every scanned file's text, keyed by target/path.
    static func scannedFiles() throws -> [(file: String, text: String)] {
        var out: [(file: String, text: String)] = []
        for t in targets {
            let dir = sources(t.name)
            let files = swiftFiles(dir)
            #expect(files.contains(t.expecting) && files.count >= t.atLeast, "\(t.name): found \(files)")
            for f in files {
                out.append((t.name + "/" + f, try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8)))
            }
        }
        return out
    }

    @Test func noScannedTargetCallsRuntimeTextFunctions() throws {
        for (file, text) in try Self.scannedFiles() {
            for x in Self.findings(text, file: file) { Issue.record(Comment(rawValue: x)) }
        }
    }

    /// A call-site entry matches once in its file; an entry without a file
    /// matches somewhere. An entry nothing uses is dead and fails.
    @Test func everyAllowedTextStillMatches() throws {
        var uses = Array(repeating: 0, count: Self.allowed.count)
        for (file, text) in try Self.scannedFiles() {
            for (i, n) in Self.code(text, file: file).uses.enumerated() { uses[i] += n }
        }
        for (a, n) in zip(Self.allowed, uses) {
            #expect(a.file == nil ? n > 0 : n == 1, "\(a.file ?? "any file"): \(a.text) used \(n) times")
        }
    }

    /// The scan itself: a banned call is found, a whole-line comment or a
    /// `UnicodeText` call is not.
    @Test func theScanFindsABannedCall() {
        #expect(Self.findings("let a = b.lowercased()", file: "x").count == 1)
        #expect(Self.findings("let a = s.hasPrefix(\"-\")", file: "x").count == 1)
        #expect(Self.findings("let a = u.properties.isWhitespace", file: "x").count == 2)
        #expect(Self.findings("let s = String(bytes: b, encoding: .utf8)", file: "x").count == 1)
        #expect(Self.findings("let a = s.contains(\"--\")", file: "x").count == 1)
        #expect(Self.findings("let a = s.unicodeScalars.contains(\"'\")", file: "x").isEmpty)
        #expect(Self.findings("// b.lowercased()", file: "x").isEmpty)
        #expect(Self.findings("    /// b.lowercased()", file: "x").isEmpty)
        #expect(Self.findings("let o = a.compare(b, options: .caseInsensitive)", file: "x").count == 1)
        #expect(Self.findings("let r = s.replacing(\"a\", with: \"b\")", file: "x").count == 1)
        #expect(Self.findings("let r = s.replacingOccurrences(of: \"a\", with: \"b\")", file: "x").count == 1)
        #expect(Self.findings("let m = s.firstMatch(of: r)", file: "x").count == 1)
        #expect(Self.findings("UnicodeText.isPunctuation(u) || UnicodeText.hasPrefix(a, b)", file: "x").isEmpty)
        #expect(Self.findings("static func hasPrefix(_ s: String) -> Bool", file: "x").isEmpty)
        #expect(Self.findings("let a = x.hasPrefix(y); func f() {}", file: "x").count == 1)
        // A code line is read whole: `//` in a string, a nested string in an
        // interpolation and a trailing comment cut nothing.
        #expect(Self.findings("let u = [\"http://\"].map { $0.lowercased() }", file: "x").count == 1)
        #expect(Self.findings("let u = \"a\\\"//\" + b.lowercased()", file: "x").count == 1)
        #expect(Self.findings("let u = \"\\(g(\"//\")) \" + b.lowercased()", file: "x").count == 1)
        #expect(Self.findings("let u = \"a\" // b.lowercased()", file: "x").count == 1)
        #expect(Self.findings("let r = #\"a\"// \"# + b.lowercased()", file: "x").count == 1)
        #expect(Self.findings("/* b.lowercased() */", file: "x").count == 1)
        #expect(Self.findings("let a = c.isHexDigit || c.wholeNumberValue != nil", file: "x").count == 2)
        // An allowed call site is that text in that file only; a second use fails.
        #expect(Self.findings("let decoder = JSONDecoder()", file: "DishEngine/Session.swift").isEmpty)
        #expect(Self.findings("let d = JSONDecoder()", file: "DishEngine/Session.swift").count == 1)
        #expect(Self.findings("let decoder = JSONDecoder()", file: "DishEngine/Recommend.swift").count == 1)
        // Inside a multi-line string every line is read, one that looks like a comment too.
        #expect(Self.findings("let s = \"\"\"\n// \\(b.lowercased())\n\"\"\"", file: "x").count == 1)
        #expect(Self.findings("let s = \"\"\"\n\"\"\"\n// b.lowercased()", file: "x").isEmpty)
        // A `\"\"\"` in a comment or escaped in the string moves nothing.
        #expect(Self.findings("// a \"\"\" b\nlet s = \"\"\"\n// \\(b.lowercased())\n\"\"\"", file: "x").count == 1)
        #expect(Self.findings("let s = \"\"\"\na \\\"\"\"\n// \\(b.lowercased())\n\"\"\"", file: "x").count == 1)
        #expect(Self.findings("let s = #\"\"\"\n// \\#(b.lowercased())\n\"\"\"#", file: "x").count == 1)
        // A line that closes one multi-line string and opens the next.
        #expect(Self.findings("let s = \"\"\"\na\n\"\"\" + \"\"\"\n// \\(b.lowercased())\n\"\"\"", file: "x").count == 1)
        // A trailing comment that ends in `"""` opens nothing, so the real
        // string's lone opening delimiter on the next line opens it.
        #expect(Self.findings("f() // see \"\"\"\nlet s =\n\"\"\"\n// \\(b.lowercased())\n\"\"\"", file: "x").count == 1)
        #expect(Self.findings("f() /* \"\"\" */ // \"\"\"\nlet s =\n\"\"\"\n// \\(b.lowercased())\n\"\"\"", file: "x").count == 1)
        // In a raw multi-line string, a line that starts with `"""` but not
        // `"""#` is content; the string runs on.
        #expect(Self.findings("let s = #\"\"\"\n\"\"\" a\n// \\#(b.lowercased())\n\"\"\"#", file: "x").count == 1)
        #expect(Self.lexLine("let s = \"\"\"", comment: 0).open == 0)
        #expect(Self.lexLine("let s = ##\"\"\"", comment: 0).open == 2)
        #expect(Self.lexLine("let s = /* \"\"\" */ \"\"\"", comment: 0).open == 0)
        // After an interpolation, a final `"""` that closes the string and adds an
        // empty one opens nothing.
        #expect(Self.lexLine("let s = \"\\(f(\")\")) \"\"\"", comment: 0).open == nil)
        #expect(Self.lexLine("let s = \"a\" + \"\"\"", comment: 0).open == 0)
        // A quote followed by a combining mark is still a quote.
        #expect(Self.findings("let a = \"\u{301}x\" + \"\"\"\n// \\(b.lowercased())\n\"\"\"", file: "x").count == 1)
        // A `/* */` comment that spans lines hides a `"""` until it closes;
        // comments nest, and inside one a `//` line still ends it at `*/`.
        #expect(Self.findings("/*\nlet s = \"\"\"\n*/\nlet t =\n\"\"\"\n// \\(b.lowercased())\n\"\"\"", file: "x").count == 1)
        #expect(Self.findings("/* /* */ \"\"\"\n*/\nlet t =\n\"\"\"\n// \\(b.lowercased())\n\"\"\"", file: "x").count == 1)
        #expect(Self.findings("/*\n// */ let s = \"\"\"\n// \\(b.lowercased())\n\"\"\"", file: "x").count == 1)
        #expect(Self.lexLine("/* a", comment: 0).comment == 1)
        #expect(Self.lexLine("a */ let s = \"\"\"", comment: 1).open == 0)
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
