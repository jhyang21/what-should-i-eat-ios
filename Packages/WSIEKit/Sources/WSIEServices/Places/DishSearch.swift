import Foundation

/// What to look for nearby: one dish's search ladder (engine spec,
/// `search {term, alt[], fallback}`) and the diet search words of the active
/// restrictions (`searchQualifier`, e.g. "halal").
///
/// Build it from the dish's raw terms. The engine's `SearchQuery` already
/// has the qualifiers appended to each term ("pho halal"); this type strips
/// a trailing qualifier it finds, so either form gives the same ladder.
public struct DishSearch: Sendable, Hashable {
    /// The ladder, most specific first, cleaned, deduplicated and at most
    /// `maxRungs` long. Never contains a qualifier.
    public let ladder: [String]
    /// Diet search words of every active restriction, lowercased, in the
    /// catalogue's preset order (`enums.json` → `restrictions`). That order
    /// is the rule for which word a provider that takes fewer applies first;
    /// the engine's `HardFilter.qualifiers` already comes out in it, so pass
    /// that list as is. All of them are kept end to end.
    public let qualifiers: [String]

    /// `wsie_nearby` takes at most four terms.
    public static let maxRungs = 4

    public init(term: String, alt: [String] = [], fallback: String, qualifiers: [String] = []) {
        let cleanQualifiers = Self.dedupe(qualifiers.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }.filter { !$0.isEmpty })
        self.qualifiers = cleanQualifiers

        func clean(_ raw: String) -> String? {
            SearchTermRules.sanitize(Self.strippingQualifiers(raw, cleanQualifiers))
        }
        let head = clean(term).map { [$0] } ?? []
        let tail = clean(fallback).map { [$0] } ?? []
        let middle = alt.compactMap(clean)
        // Keep the specific term and the broad fallback; alternates fill the
        // rungs between them.
        var rungs = Self.dedupe(head + middle + tail)
        if rungs.count > Self.maxRungs, let last = tail.first {
            rungs = Array(Self.dedupe(head + middle).filter { $0.lowercased() != last.lowercased() }
                .prefix(Self.maxRungs - 1)) + [last]
        }
        ladder = Array(rungs.prefix(Self.maxRungs))
    }

    /// The words `wsie_nearby` accepts (`SearchTermRules.edgeQualifiers`), in
    /// preset order. How many of them one request carries is
    /// `YelpEdgeProvider.qualifierEncoding`.
    public var edgeQualifiers: [String] {
        qualifiers.filter { SearchTermRules.edgeQualifiers.contains($0) }
    }

    /// The ladder as Apple search strings: every qualifier in front of each
    /// term, the way `wsie_nearby` puts its one qualifier in front.
    public var appleQueries: [String] {
        guard !qualifiers.isEmpty else { return ladder }
        let prefix = qualifiers.joined(separator: " ")
        return ladder.map { "\(prefix) \($0)" }
    }

    private static func strippingQualifiers(_ raw: String, _ qualifiers: [String]) -> String {
        var words = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        // Drop qualifiers from either end, where the engine or a person put
        // them ("pho halal", "halal pho").
        while let last = words.last, qualifiers.contains(last.lowercased()) { words.removeLast() }
        while let first = words.first, qualifiers.contains(first.lowercased()) { words.removeFirst() }
        return words.joined(separator: " ")
    }

    private static func dedupe(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0.lowercased()).inserted }
    }
}

/// The term rules `wsie_nearby` enforces, applied on the phone so a request
/// is never refused for a stray character.
public enum SearchTermRules {
    /// The server's `TERM_PATTERN` allows at most 60 code points.
    public static let maxLength = 60

    /// A rung with at least this many places (or `limit`, when smaller)
    /// ends the ladder walk. Mirrors `MIN_PLACES` in `wsie_nearby/index.ts`; the
    /// Apple provider walks its ladder by the same rule.
    public static let enoughPlacesPerRung = 3

    /// The `qualifier` values `wsie_nearby` accepts (`QUALIFIERS` in its
    /// `index.ts`).
    public static let edgeQualifiers: Set<String> = ["halal", "kosher", "vegan", "vegetarian", "gluten-free"]

    /// Keeps letters, combining marks, digits, spaces and `' & . , -`;
    /// collapses spaces; drops leading characters until a letter or digit;
    /// cuts to 60 code points. Nil when nothing is left.
    public static func sanitize(_ raw: String) -> String? {
        var scalars: [Unicode.Scalar] = []
        var lastWasSpace = true
        for scalar in raw.unicodeScalars {
            if isSpace(scalar) {
                if !lastWasSpace { scalars.append(" ") }
                lastWasSpace = true
                continue
            }
            guard isAllowed(scalar) else { continue }
            if scalars.isEmpty && !isLetterOrNumber(scalar) { continue }
            scalars.append(scalar)
            lastWasSpace = false
        }
        if scalars.count > maxLength { scalars = Array(scalars.prefix(maxLength)) }
        while let last = scalars.last, last == " " { scalars.removeLast() }
        guard !scalars.isEmpty else { return nil }
        var result = ""
        result.unicodeScalars.append(contentsOf: scalars)
        return result
    }

    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace
    }

    private static func isLetterOrNumber(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    private static func isAllowed(_ scalar: Unicode.Scalar) -> Bool {
        if isLetterOrNumber(scalar) { return true }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark:
            return true
        default:
            return "'&.,-".unicodeScalars.contains(scalar)
        }
    }
}
