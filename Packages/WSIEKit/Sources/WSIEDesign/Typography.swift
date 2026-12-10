import SwiftUI

public extension View {
    /// Sets text in one of the `WSIEType` styles: face, size (scaling with
    /// Dynamic Type), tracking, line spacing, case and color together.
    func wsieText(_ style: WSIETextStyle, color: Color = WSIEColor.textPrimary) -> some View {
        modifier(WSIETextModifier(style: style, color: color))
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
    /// Text setting on its own (docs/compile-risk.md, section 2, item 33), so
    /// WSIEDesign swaps the face itself.
    func font(boldText: Bool) -> Font {
        font(face: WSIEBoldText.face(for: face, boldText: boldText))
    }

    /// This style's size and Dynamic Type anchor in another face, for a
    /// stressed run inside a line (the diet note's subject).
    func font(face: String) -> Font {
        Font.custom(face, size: size, relativeTo: anchor.textStyle)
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
