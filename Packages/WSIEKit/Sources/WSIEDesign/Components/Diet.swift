import SwiftUI

/// The fixed framing of every diet line (DesignDoc.md, Diet note; CLAUDE.md,
/// Diet safety), and the two "Ask without" lines (docs/engine-spec.md, "Ask
/// without"). Diet facts and class-specific notices come from catalogue data
/// through the engine as finished strings; this type never states one.
/// Components add the framing, so no diet line can ship without "typical
/// recipe; confirm with the restaurant". The design lint fails on the ask
/// lines' words in any other file's string literals.
public nonisolated enum WSIEDietCopy {
    /// The phrase every diet line carries.
    public static let phrase = "typical recipe; confirm with the restaurant"

    /// What follows the stressed subject in a diet note.
    public static let sentenceTail = "in the \(phrase)."

    /// The phrase as its own sentence, after a finished notice.
    public static let standalone = String(phrase.prefix(1)).uppercased() + String(phrase.dropFirst()) + "."

    /// A diet note's subject and the framing as one sentence.
    public static func sentence(subject: String) -> String {
        "\(subject) \(sentenceTail)"
    }

    /// A finished notice from the catalogue, then the framing.
    public static func framed(notice: String) -> String {
        "\(notice) \(standalone)"
    }

    /// The ask line for a `leave_off` entry: "Usually made with bacon. Ask
    /// for it without." `sometimes` when the item is one of the dish's
    /// `sometimes` ids, so the recipe may not have it at all. Show it
    /// through `WSIEDietNoticeRow`, which adds the framing.
    /// - Parameter item: the ingredient's catalogue name, unchanged
    ///   ("Bacon", "Sichuan peppercorn"); see `midSentence(_:)`.
    public static func askWithout(item: String, sometimes: Bool) -> String {
        "\(sometimes ? "Sometimes" : "Usually") made with \(midSentence(item)). Ask for it without."
    }

    /// The ask line for a `kitchen_version` entry: "Ask for the vegan version."
    /// Show it through `WSIEDietNoticeRow`, which adds the framing.
    /// - Parameter restriction: the restriction's catalogue label, unchanged
    ///   ("Vegan"); see `midSentence(_:)`.
    public static func askVersion(restriction: String) -> String {
        "Ask for the \(midSentence(restriction)) version."
    }

    /// A catalogue name as it reads mid-sentence: its first letter lower
    /// case ("Bacon" → "bacon", "'Nduja" → "'nduja"), unless its first word
    /// is in `properNounFirstWords` ("Thai basil") or has two or more
    /// capitals, an acronym ("MSG", "BBQ sauce"). Nothing after the first
    /// letter changes.
    static func midSentence(_ name: String) -> String {
        let firstWord = name.prefix { !$0.isWhitespace }
        guard !properNounFirstWords.contains(String(firstWord)),
              firstWord.filter(\.isUppercase).count <= 1,
              let letter = name.firstIndex(where: \.isLetter) else { return name }
        return String(name[..<letter]) + name[letter].lowercased() + name[name.index(after: letter)...]
    }

    /// First words of catalogue names that stay capitalized mid-sentence:
    /// places, peoples, people and brands. A test runs every catalogue
    /// ingredient name and restriction label through `midSentence(_:)` and
    /// fails on an entry no catalogue name starts with. Add a word here when
    /// a new catalogue name starts with one; no research beyond the obvious.
    static let properNounFirstWords: Set<String> = [
        "Alfredo", "American", "Angostura", "Asian", "Buffalo", "Caesar", "Cajun", "Chinese", "Cuban",
        "Dijon", "English", "Filipino", "French", "Hawaiian", "Irish", "Italian", "Japanese", "Kewpie",
        "Maggi", "Mandarin", "Mexican", "Monterey", "Oaxaca", "Parmesan", "Scotch", "Shaoxing", "Sichuan",
        "Spam", "Spanish", "Swiss", "Thai", "Thousand", "Vietnamese", "Worcestershire",
    ]
}

/// The diet note on a reveal: a rounded box with an icon and words, never
/// color alone. `pass` when the typical recipe has none of a restriction,
/// `caution` when one could not be ruled out.
public struct WSIEDietNote: View {
    public nonisolated enum Status: Sendable, Hashable { case pass, caution }

    private let status: Status
    private let subject: String

    /// - Parameter subject: the stressed start, a finished string from the
    ///   engine. The component adds the framing.
    public init(_ status: Status, subject: String) {
        self.status = status
        self.subject = subject
    }

    public var body: some View {
        let color = status == .pass ? WSIEColor.positive : WSIEColor.caution
        HStack(alignment: .firstTextBaseline, spacing: WSIESpace.s2) {
            WSIESymbol(status == .pass ? WSIEIcon.pass : WSIEIcon.caution, style: WSIEType.footnote, color: color)
            Text("\(Text(subject).wsieStressed(WSIEType.footnote)) \(WSIEDietCopy.sentenceTail)")
                .wsieText(WSIEType.footnote, color: color)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(WSIESpace.s3)
        .background(
            status == .pass ? WSIEColor.positiveFill : WSIEColor.cautionFill,
            in: RoundedRectangle(cornerRadius: WSIERadius.tile, style: .continuous)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(WSIEDietCopy.sentence(subject: subject))
    }
}

/// A diet notice row (a cross-contact notice, for one): info icon and
/// `footnote` words, ending with the framing.
public struct WSIEDietNoticeRow: View {
    private let notice: String

    /// - Parameter notice: a finished sentence from the engine, built from
    ///   catalogue data (e.g. `crossContactNotice` with its `{class}` slot
    ///   filled). The component adds "Typical recipe; confirm with the
    ///   restaurant."
    public init(notice: String) {
        self.notice = notice
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: WSIESpace.s2) {
            WSIESymbol(WSIEIcon.info, style: WSIEType.footnote, color: WSIEColor.textSecondary)
            Text(WSIEDietCopy.framed(notice: notice))
                .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
