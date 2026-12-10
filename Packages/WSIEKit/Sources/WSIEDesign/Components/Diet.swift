import SwiftUI

/// The fixed words of every diet line (DesignDoc.md, Diet note; CLAUDE.md,
/// Diet safety). Components add them; features pass only the subject
/// ("No peanuts", "May contain shellfish"), so no diet line can ship
/// without "typical recipe; confirm with the restaurant".
public nonisolated enum WSIEDietCopy {
    /// The phrase every diet line carries.
    public static let phrase = "typical recipe; confirm with the restaurant"

    /// "No peanuts in the typical recipe; confirm with the restaurant."
    public static func sentence(subject: String) -> String {
        "\(subject) \(sentenceTail)"
    }

    /// What follows the stressed subject in a diet note.
    public static let sentenceTail = "in the \(phrase)."

    /// "Checked for peanuts and shellfish: typical recipe; confirm with the restaurant."
    public static func notice(lead: String) -> String {
        "\(lead): \(phrase)."
    }
}

/// The diet note on a reveal: a rounded box with an icon and words, never
/// color alone. `pass` when the typical recipe has none of a restriction,
/// `caution` when one could not be ruled out.
public struct WSIEDietNote: View {
    public nonisolated enum Status: Sendable, Hashable { case pass, caution }

    private let status: Status
    private let subject: String

    /// - Parameter subject: the stressed start, "No peanuts" or "May contain
    ///   shellfish". The component adds the rest of the sentence.
    public init(_ status: Status, subject: String) {
        self.status = status
        self.subject = subject
    }

    public var body: some View {
        let color = status == .pass ? WSIEColor.positive : WSIEColor.caution
        HStack(alignment: .firstTextBaseline, spacing: WSIESpace.s2) {
            WSIESymbol(status == .pass ? WSIEIcon.pass : WSIEIcon.caution, style: WSIEType.footnote, color: color)
            Text("\(Text(subject).font(WSIEType.footnote.font(face: WSIEFontFace.bold))) \(WSIEDietCopy.sentenceTail)")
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

/// A one-line diet notice under a list or in settings: info icon and
/// `footnote` words that end with the fixed phrase.
public struct WSIEDietNoticeRow: View {
    private let lead: String

    /// - Parameter lead: "Checked for peanuts and shellfish". The component
    ///   adds ": typical recipe; confirm with the restaurant."
    public init(lead: String) {
        self.lead = lead
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: WSIESpace.s2) {
            WSIESymbol(WSIEIcon.info, style: WSIEType.footnote, color: WSIEColor.textSecondary)
            Text(WSIEDietCopy.notice(lead: lead))
                .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
