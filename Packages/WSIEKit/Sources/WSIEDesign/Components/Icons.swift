import SwiftUI

/// SF Symbols the components use. One place, so a renamed symbol is one edit.
public nonisolated enum WSIEIcon {
    public static let check = "checkmark"
    public static let pass = "checkmark.circle.fill"
    public static let caution = "exclamationmark.triangle.fill"
    public static let info = "info.circle"
    public static let undo = "arrow.uturn.backward"
    public static let directions = "arrow.triangle.turn.up.right.diamond.fill"
    public static let bookmark = "bookmark"
    public static let bookmarkFilled = "bookmark.fill"
    public static let closed = "clock"
    public static let forward = "arrow.right"
    public static let offline = "wifi.slash"
    public static let dismiss = "xmark"
    public static let more = "ellipsis"
}

/// An SF Symbol set in a text style, hidden from VoiceOver: the words beside
/// it carry the meaning.
struct WSIESymbol: View {
    let name: String
    let style: WSIETextStyle
    let color: Color

    init(_ name: String, style: WSIETextStyle, color: Color) {
        self.name = name
        self.style = style
        self.color = color
    }

    var body: some View {
        Image(systemName: name)
            .wsieText(style, color: color)
            .accessibilityHidden(true)
    }
}
