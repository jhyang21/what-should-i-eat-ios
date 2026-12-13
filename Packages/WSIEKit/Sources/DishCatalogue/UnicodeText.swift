/// Text operations at the level of Unicode scalars, driven by the pinned
/// tables in `UnicodeTables.swift` (spec section 1, "Custom free-text
/// entries"). The engine, the catalogue lint and the sweep use these and
/// never the runtime's own Unicode data (`String.lowercased`,
/// `decomposedStringWithCompatibilityMapping`, `Unicode.Scalar.Properties`,
/// `hasPrefix` and the like): those follow the Unicode version and the
/// rules of each platform, so the same entry could fold to different text
/// on iOS and Linux. `BannedTextCallTests` fails if a DishEngine,
/// DishCatalogue or WSIESim source calls one of them again.
package enum UnicodeText {
    package typealias Scalars = [Unicode.Scalar]

    struct Tables: Sendable {
        var caseFolding: [UInt32: Scalars] = [:]
        var lowercase: [UInt32: Scalars] = [:]
        var decomposition: [UInt32: Scalars] = [:]
        var combiningClass: [UInt32: UInt8] = [:]
        var nonspacingMark: Set<UInt32> = []
        var format: Set<UInt32> = []
        var punctuation: Set<UInt32> = []
        var whiteSpace: Set<UInt32> = []
        var alphanumeric: Set<UInt32> = []

        /// Every scalar a table maps or lists, for tests that walk them all.
        var listed: Set<UInt32> {
            Set(caseFolding.keys).union(lowercase.keys).union(decomposition.keys).union(combiningClass.keys)
                .union(nonspacingMark).union(format).union(punctuation).union(whiteSpace).union(alphanumeric)
        }
    }

    /// Parsed once, on first use. The data is generated, so a parse
    /// failure is a generator bug: it stops the program.
    static let tables: Tables = {
        var t = Tables()
        t.caseFolding = mappings(caseFoldingData)
        t.lowercase = mappings(lowercaseData)
        t.decomposition = mappings(decompositionData)
        for item in items(combiningClassData) {
            let parts = item.split(separator: ":")
            let k = UInt8(parts[1], radix: 16)!
            for c in run(parts[0]) { t.combiningClass[c] = k }
        }
        t.nonspacingMark = runs(nonspacingMarkData)
        t.format = runs(formatData)
        t.punctuation = runs(punctuationData)
        t.whiteSpace = runs(whiteSpaceData)
        t.alphanumeric = runs(alphanumericData)
        return t
    }()

    static func items(_ data: String) -> [Substring] {
        data.split(whereSeparator: { $0 == " " || $0 == "\n" })
    }

    static func scalar(_ hex: Substring) -> Unicode.Scalar { Unicode.Scalar(UInt32(hex, radix: 16)!)! }

    static func mappings(_ data: String) -> [UInt32: Scalars] {
        var out: [UInt32: Scalars] = [:]
        for item in items(data) {
            let parts = item.split(separator: ">")
            out[UInt32(parts[0], radix: 16)!] = parts[1].split(separator: ",").map(scalar)
        }
        return out
    }

    static func run(_ text: Substring) -> ClosedRange<UInt32> {
        let ends = text.split(separator: "-").map { UInt32($0, radix: 16)! }
        return ends[0]...ends[ends.count - 1]
    }

    static func runs(_ data: String) -> Set<UInt32> {
        Set(items(data).flatMap { run($0) })
    }

    // MARK: Properties

    package static func isWhiteSpace(_ u: Unicode.Scalar) -> Bool { tables.whiteSpace.contains(u.value) }

    /// General category P: Pc, Pd, Ps, Pe, Pi, Pf or Po.
    package static func isPunctuation(_ u: Unicode.Scalar) -> Bool { tables.punctuation.contains(u.value) }

    /// General category Cf.
    package static func isFormat(_ u: Unicode.Scalar) -> Bool { tables.format.contains(u.value) }

    /// General category Mn.
    package static func isNonspacingMark(_ u: Unicode.Scalar) -> Bool { tables.nonspacingMark.contains(u.value) }

    /// Python's `str.isalnum`: a letter (L*) or a scalar with a numeric type.
    package static func isAlphanumeric(_ u: Unicode.Scalar) -> Bool { tables.alphanumeric.contains(u.value) }

    // MARK: Mappings

    /// Full case folding (CaseFolding.txt statuses C and F) of each scalar.
    package static func caseFold<S: Sequence>(_ s: S) -> Scalars where S.Element == Unicode.Scalar {
        mapped(s, tables.caseFolding)
    }

    /// The case fold of a string, as a string: for comparing two texts
    /// without regard to case.
    package static func caseFold(_ s: String) -> String { text(caseFold(s.unicodeScalars)) }

    /// The full lower-case mapping of each scalar alone (Python's
    /// `str.lower`, without its final-sigma rule).
    package static func lowercase<S: Sequence>(_ s: S) -> Scalars where S.Element == Unicode.Scalar {
        mapped(s, tables.lowercase)
    }

    /// Each scalar through `table`; a scalar with no entry maps to itself.
    static func mapped<S: Sequence>(_ s: S, _ table: [UInt32: Scalars]) -> Scalars where S.Element == Unicode.Scalar {
        var out: Scalars = []
        for u in s {
            if let f = table[u.value] { out += f } else { out.append(u) }
        }
        return out
    }

    package static func lowercase(_ s: String) -> String { text(lowercase(s.unicodeScalars)) }

    package static func text<S: Sequence>(_ s: S) -> String where S.Element == Unicode.Scalar {
        var v = String.UnicodeScalarView()
        v.append(contentsOf: s)
        return String(v)
    }

    /// NFKD: the full compatibility decomposition of each scalar (Hangul
    /// syllables by the algorithm of Unicode section 3.12), then the
    /// canonical ordering of each run of marks by combining class.
    package static func decompose<S: Sequence>(_ s: S) -> Scalars where S.Element == Unicode.Scalar {
        var out: Scalars = []
        for u in s {
            let v = u.value
            if (0xAC00...0xD7A3).contains(v) {
                let index = v - 0xAC00
                out.append(Unicode.Scalar(0x1100 + index / 588)!)
                out.append(Unicode.Scalar(0x1161 + (index % 588) / 28)!)
                if index % 28 != 0 { out.append(Unicode.Scalar(0x11A7 + index % 28)!) }
            } else if let d = tables.decomposition[v] {
                out += d
            } else {
                out.append(u)
            }
        }
        var i = 0
        while i < out.count {
            guard combiningClass(out[i]) != 0 else { i += 1; continue }
            var end = i
            while end < out.count && combiningClass(out[end]) != 0 { end += 1 }
            if end - i > 1 {
                // A stable sort: marks of equal class keep their order.
                let sorted = out[i..<end].enumerated().sorted {
                    let (a, b) = (combiningClass($0.element), combiningClass($1.element))
                    return a != b ? a < b : $0.offset < $1.offset
                }
                out.replaceSubrange(i..<end, with: sorted.map(\.element))
            }
            i = end
        }
        return out
    }

    static func combiningClass(_ u: Unicode.Scalar) -> UInt8 { tables.combiningClass[u.value] ?? 0 }

    /// The first scalar raised to upper case when it is an ASCII letter
    /// a to z; any other text is returned as it is.
    package static func capitalizedASCII(_ s: String) -> String {
        var v = s.unicodeScalars
        guard let f = v.first, ("a"..."z").contains(f) else { return s }
        v.replaceSubrange(v.startIndex...v.startIndex, with: [Unicode.Scalar(f.value - 32)!])
        return String(v)
    }

    // MARK: Matching

    /// Whether `s` starts with `prefix`, scalar by scalar (String's own
    /// `hasPrefix` compares grapheme clusters, so a mark after the prefix
    /// hides it).
    package static func hasPrefix(_ s: String, _ prefix: String) -> Bool {
        s.unicodeScalars.starts(with: prefix.unicodeScalars)
    }

    package static func hasSuffix(_ s: String, _ suffix: String) -> Bool {
        s.unicodeScalars.reversed().starts(with: suffix.unicodeScalars.reversed())
    }

    /// `template` with each `key` replaced by `value`, scalar by scalar,
    /// left to right; text a replacement inserts is not searched again.
    package static func filling(_ template: String, _ key: String, with value: String) -> String {
        let t = Array(template.unicodeScalars)
        let k = Array(key.unicodeScalars)
        guard !k.isEmpty else { return template }
        var out = String.UnicodeScalarView()
        var i = 0
        while i < t.count {
            if i + k.count <= t.count && t[i..<(i + k.count)].elementsEqual(k) {
                out.append(contentsOf: value.unicodeScalars)
                i += k.count
            } else {
                out.append(t[i])
                i += 1
            }
        }
        return String(out)
    }

    /// `items` without repeats, the first of each kept, compared scalar by
    /// scalar (`ScalarText`).
    package static func distinct(_ items: [String]) -> [String] {
        var seen: Set<ScalarText> = []
        return items.filter { seen.insert(ScalarText($0)).inserted }
    }
}

/// Text that compares and hashes scalar by scalar. `String ==`,
/// `[String].contains` and `String` keys in a `Set` or `Dictionary` treat
/// canonically equivalent texts as equal ("café" with U+00E9 and "cafe"
/// plus U+0301), which reads the runtime's normalization data. Code that
/// compares, dedups or keys entered or catalogue text uses this type (or
/// `[Unicode.Scalar]`). No test can see a `==`, so the type is the guard.
/// Catalogue ids need neither: the catalogue checks hold them to a-z, 0-9,
/// "-" and "_", and no other text is canonically equivalent to such a string.
package struct ScalarText: Hashable, Sendable {
    package let scalars: [Unicode.Scalar]

    package init(_ s: String) { scalars = Array(s.unicodeScalars) }

    package init(_ s: [Unicode.Scalar]) { scalars = s }
}
