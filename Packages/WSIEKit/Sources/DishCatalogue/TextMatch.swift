import Foundation

/// Text folding and the name matcher (`Catalogue/README.md`, "The name
/// matcher"). Pure string code apart from Foundation's NFKD mapping, which
/// follows the Unicode tables on every platform.
public enum TextMatch {
    /// Lower-case, curly apostrophes made straight, accents removed.
    public static func fold(_ s: String) -> String {
        let straight = s.replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "\u{2018}", with: "'")
        let decomposed = straight.decomposedStringWithCompatibilityMapping
        var out = String.UnicodeScalarView()
        for u in decomposed.unicodeScalars where u.properties.canonicalCombiningClass == .notReordered {
            out.append(u)
        }
        return String(out).lowercased()
    }

    /// `fold`, then every character other than a-z, 0-9 and the apostrophe
    /// becomes a space, and runs of spaces collapse. The result is ASCII.
    public static func normalize(_ s: String) -> String {
        var words: [String] = []
        var cur = ""
        for u in fold(s).unicodeScalars {
            if u.isASCII && isWordByte(UInt8(u.value)) {
                cur.unicodeScalars.append(u)
            } else if !cur.isEmpty {
                words.append(cur)
                cur = ""
            }
        }
        if !cur.isEmpty { words.append(cur) }
        return words.joined(separator: " ")
    }

    /// Lower-case, fold accents, collapse spaces: the custom-entry form.
    public static func normalizeEntry(_ s: String) -> String {
        fold(s).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    @inline(__always)
    static func isWordByte(_ b: UInt8) -> Bool {
        (b >= 0x61 && b <= 0x7A) || (b >= 0x30 && b <= 0x39) || b == 0x27
    }

    /// The forms of a word or phrase, longest first. For a phrase the forms
    /// apply to its last word.
    public static func forms(_ w: String) -> [String] {
        var f: Set<String> = [w, w + "s", w + "es", w + "ed", w + "d"]
        if w.hasSuffix("y") {
            let stem = String(w.dropLast())
            f.insert(stem + "ies")
            f.insert(stem + "ied")
        }
        return f.sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
    }

    /// Normalized text, ready to match many words against.
    public struct Prepared: Sendable, Hashable {
        public let bytes: [UInt8]
        public init(_ text: String) { bytes = Array(TextMatch.normalize(text).utf8) }
    }

    /// The forms of one word or phrase as bytes, longest first.
    public struct Pattern: Sendable, Hashable {
        public let forms: [[UInt8]]
        public init(_ word: String) { forms = TextMatch.forms(word).map { Array($0.utf8) } }
    }

    /// Non-overlapping hits, scanning left to right; at each start the
    /// longest form that fits wins. The same as the oracle's regex
    /// `(?<![a-z0-9'])(?:forms...)(?![a-z0-9'])`.
    static func spans(_ t: [UInt8], _ p: Pattern) -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        let n = t.count
        var i = 0
        while i < n {
            var next = i + 1
            if i == 0 || !isWordByte(t[i - 1]) {
                for f in p.forms where !f.isEmpty && i + f.count <= n {
                    let end = i + f.count
                    if end < n && isWordByte(t[end]) { continue }
                    var same = true
                    for k in 0..<f.count where t[i + k] != f[k] {
                        same = false
                        break
                    }
                    if same {
                        out.append((i, end))
                        next = end
                        break
                    }
                }
            }
            i = next
        }
        return out
    }

    /// True when `word` hits `text` outside every exception hit.
    public static func hits(_ t: Prepared, _ word: Pattern, exceptions: [Pattern] = []) -> Bool {
        let hs = spans(t.bytes, word)
        if hs.isEmpty { return false }
        let ex = exceptions.flatMap { spans(t.bytes, $0) }
        return hs.contains { a, b in !ex.contains { x, y in x <= a && b <= y } }
    }

    public static func hits(_ text: String, _ word: String, exceptions: [String] = []) -> Bool {
        hits(Prepared(text), Pattern(word), exceptions: exceptions.map(Pattern.init))
    }
}
