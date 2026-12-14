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
    /// - Parameter item: the item's name in its mid-sentence form ("bacon",
    ///   "Sichuan pepper"). This type does not change its case.
    public static func askWithout(item: String, sometimes: Bool) -> String {
        "\(sometimes ? "Sometimes" : "Usually") made with \(item). Ask for it without."
    }

    /// The ask line for a `kitchen_version` entry: "Ask for the vegan version."
    /// Show it through `WSIEDietNoticeRow`, which adds the framing.
    /// - Parameter restriction: the restriction's name in its mid-sentence
    ///   form ("vegan"). This type does not change its case.
    public static func askVersion(restriction: String) -> String {
        "Ask for the \(restriction) version."
    }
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
