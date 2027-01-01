import Foundation
import StrictJSON

/// How the app writes a search term. The catalogue holds terms in lower
/// case, which is what the place search takes; a title that shows one needs
/// "Places for Thai basil chicken". The capitals come from the vocabulary:
/// the words of the cuisine labels, then `termSpellings` in `enums.json`,
/// which holds the other proper nouns and the set phrases that keep a cuisine
/// word in lower case ("pad thai"). The lint holds every dish name to the same
/// spelling (`name-spelling`), so a proper noun inside a name cannot be
/// missed; one that only starts a name, or stands only in a search term, is
/// added by hand.
public struct TermSpelling: Sendable {
    private let spelled: [ScalarText: String]
    private let longest: Int

    public init(_ vocabulary: Vocabulary) {
        let labels = vocabulary.cuisines.flatMap { Self.words($0.label).split(separator: "&").map { $0.joined(separator: " ") } }
        var spelled: [ScalarText: String] = [:]
        var longest = 1
        for text in labels + vocabulary.termSpellings.map(\.text) {
            spelled[Self.key(text)] = text
            longest = max(longest, Self.words(text).count)
        }
        self.spelled = spelled
        self.longest = longest
    }

    /// `term` with every phrase the vocabulary spells in its spelling, the
    /// longest phrase first; all other text is left as it came.
    public func display(_ term: String) -> String {
        let words = Self.words(term)
        var out: [String] = []
        var at = 0
        while at < words.count {
            let hit = (1...min(longest, words.count - at)).reversed().lazy
                .compactMap { n in self.phrase(words[at..<(at + n)]).map { ($0, n) } }.first
            out.append(hit?.0 ?? words[at])
            at += hit?.1 ?? 1
        }
        return out.joined(separator: " ")
    }

    /// The spelling of `words` as one phrase, inside the brackets and commas
    /// round it.
    private func phrase(_ words: ArraySlice<String>) -> String? {
        let text = words.joined(separator: " ")
        let opening = text.prefix { $0 == "(" }
        let body = text.dropFirst(opening.count)
        let closing = body.reversed().prefix { $0 == ")" || $0 == "," }.count
        return spelled[Self.key(String(body.dropLast(closing)))].map { opening + $0 + body.suffix(closing) }
    }

    private static func words(_ text: String) -> [String] {
        text.unicodeScalars.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
    }

    private static func key(_ text: String) -> ScalarText { ScalarText(UnicodeText.lowercase(text)) }
}
