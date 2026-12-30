import SwiftUI

/// One entry with a "More" menu: a saved meal, a history entry. The menu
/// sits at the trailing edge of the heading; at accessibility sizes it comes
/// after everything the entry holds, so it reads as the entry's and not as a
/// part of its heading (DesignDoc.md, section 2, Icon menu).
public struct WSIEMenuEntry<Content: View, Items: View>: View {
    private let title: String
    private let detail: String?
    private let menuLabel: String
    private let content: Content
    private let items: Items
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// - Parameters:
    ///   - detail: a `footnote` line under the title: the day.
    ///   - menuLabel: names the whole target ("More for Beef pho").
    ///   - content: what the entry holds under its heading.
    ///   - items: the menu's plain system `Button`s.
    public init(
        title: String, detail: String? = nil, menuLabel: String,
        @ViewBuilder content: () -> Content, @ViewBuilder items: () -> Items
    ) {
        self.title = title
        self.detail = detail
        self.menuLabel = menuLabel
        self.content = content()
        self.items = items()
    }

    public var body: some View {
        let menuLast = WSIEAdaptive.usesAccessibilityLayout(dynamicTypeSize)
        VStack(alignment: .leading, spacing: WSIESpace.s2) {
            HStack(alignment: .top, spacing: WSIESpace.s3) {
                VStack(alignment: .leading, spacing: WSIESpace.s1) {
                    WSIEWords(title, style: WSIEType.headline, isHeader: true)
                    if let detail {
                        Text(detail)
                            .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !menuLast { menu }
            }
            content
            if menuLast { menu }
        }
        .accessibilityElement(children: .contain)
    }

    private var menu: some View {
        WSIEIconMenu(systemImage: WSIEIcon.more, accessibilityLabel: menuLabel) { items }
    }
}
