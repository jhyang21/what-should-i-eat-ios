import SwiftUI

public extension View {
    /// Sets text in one of the `WSIEType` styles: face, size (scaling with
    /// Dynamic Type), tracking, line spacing, case and color together.
    func wsieText(_ style: WSIETextStyle, color: Color = WSIEColor.textPrimary) -> some View {
        modifier(WSIETextModifier(style: style, color: color))
    }

    /// Caps text at `lines` with a tail ellipsis at default text sizes. At
    /// accessibility sizes the cap lifts and the text wraps to as many lines
    /// as it needs: at the size where someone needs larger text, nothing
    /// truncates (DesignDoc.md, section 6). The only way to limit lines;
    /// the design lint refuses `.lineLimit` elsewhere.
    ///
    /// Sets `id` as the accessibility identifier: the screenshot tour fails
    /// a clipped-text finding on a capped element at default text sizes
    /// unless a waiver names it, and holds one on uncapped text to the
    /// audit baseline (TourAudit/AuditPolicy.swift).
    func wsieLineLimit(_ lines: Int, id: WSIELineLimitID) -> some View {
        modifier(WSIELineLimitModifier(lines: lines))
            .accessibilityIdentifier(id.rawValue)
    }
}

/// Every element whose lines are capped at default text sizes. The tour's
/// `AuditPolicy.lineLimited` copies these values, and the design lint
/// checks the copy and that every waiver names one of them.
public nonisolated enum WSIELineLimitID: String, Sendable {
    case placeName = "place.row.name"
    case placeMeta = "place.row.meta"
}

struct WSIELineLimitModifier: ViewModifier {
    let lines: Int
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content
            .lineLimit(WSIEAdaptive.usesAccessibilityLayout(dynamicTypeSize) ? nil : lines)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct WSIETextModifier: ViewModifier {
    let style: WSIETextStyle
    let color: Color
    @Environment(\.legibilityWeight) private var legibilityWeight

    func body(content: Content) -> some View {
        content
            .font(style.font(boldText: legibilityWeight == .bold))
            .tracking(style.tracking)
            .lineSpacing(style.lineSpacing)
            .textCase(style.isUppercase ? .uppercase : nil)
            .foregroundStyle(color)
    }
}

extension WSIETextStyle {
    /// The font with Bold Text applied. `Font.custom` may not follow the Bold
    /// Text setting on its own (docs/compile-risk.md, "Bold Text"), so
    /// WSIEDesign swaps the face itself.
    fileprivate func font(boldText: Bool) -> Font {
        font(face: WSIEBoldText.face(for: face, boldText: boldText))
    }

    /// This style's size and Dynamic Type anchor in another face.
    fileprivate func font(face: String) -> Font {
        Font.custom(face, size: size, relativeTo: anchor.textStyle)
    }
}

public extension Text {
    /// A stressed run inside a line set with `.wsieText(style)`: the same
    /// size and Dynamic Type anchor in the bold face (the diet note's
    /// subject). The only other way, besides `.wsieText`, to set type.
    func wsieStressed(_ style: WSIETextStyle) -> Text {
        font(style.font(face: WSIEFontFace.bold))
    }
}

/// The Bold Text face map: each face one step heavier (Regular to Medium,
/// Medium to Bold); Bold and Display Bold stay. DesignDoc.md, section 9.
public nonisolated enum WSIEBoldText {
    public static func face(for face: String, boldText: Bool) -> String {
        guard boldText else { return face }
        switch face {
        case WSIEFontFace.regular: return WSIEFontFace.medium
        case WSIEFontFace.medium: return WSIEFontFace.bold
        default: return face
        }
    }
}
