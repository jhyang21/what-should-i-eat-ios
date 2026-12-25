import SwiftUI

/// An action on a state view.
public nonisolated struct WSIEStateAction {
    public let title: String
    /// An accessibility identifier for the button, where two buttons on one
    /// screen share a title (DesignDoc.md, section 9).
    public let identifier: String?
    public let action: @MainActor () -> Void

    public init(_ title: String, identifier: String? = nil, action: @escaping @MainActor () -> Void) {
        self.title = title
        self.identifier = identifier
        self.action = action
    }
}

/// The one layout for empty, offline and error states (DesignDoc.md, Empty
/// and error states): the empty plate on a `neutral` placemat, or a symbol
/// in its place, a `title` line, any `tags`, then a way forward. Never a
/// dead end: give it a primary action, chips, or both, except where the doc lists none.
public struct WSIEStateView<Tags: View>: View {
    private let title: String
    private let message: String?
    private let symbol: String?
    private let tags: Tags
    private let chips: [WSIEChipItem]
    private let onChip: (WSIEChipItem) -> Void
    private let primary: WSIEStateAction?
    private let secondary: WSIEStateAction?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// - Parameters:
    ///   - message: a `body` line under the title. The Copy rules allow none
    ///     on a screen state (DesignDoc.md, Copy, rule 1); the launch
    ///     failure screen keeps one until its copy is cut.
    ///   - symbol: an SF Symbol (`WSIEIcon`) drawn in place of the plate,
    ///     hidden from VoiceOver: the title says the same ("Offline").
    ///   - chips: ways back, such as Undo.
    ///   - primary, secondary: at most one of each.
    ///   - tags: what limited the search, under the title.
    public init(
        title: String,
        message: String? = nil,
        symbol: String? = nil,
        chips: [WSIEChipItem] = [],
        onChip: @escaping (WSIEChipItem) -> Void = { _ in },
        primary: WSIEStateAction? = nil,
        secondary: WSIEStateAction? = nil,
        @ViewBuilder tags: () -> Tags
    ) {
        self.title = title
        self.message = message
        self.symbol = symbol
        self.tags = tags()
        self.chips = chips
        self.onChip = onChip
        self.primary = primary
        self.secondary = secondary
    }

    public var body: some View {
        VStack(spacing: WSIESpace.s4) {
            if let symbol {
                WSIESymbol(symbol, style: WSIEType.display, color: WSIEColor.textSecondary)
            } else {
                WSIEDishGlyph(
                    .emptyPlate,
                    size: WSIEAdaptive.usesAccessibilityLayout(dynamicTypeSize) ? WSIESize.glyphTile : WSIESize.glyphAnswer
                )
            }
            VStack(spacing: WSIESpace.s2) {
                Text(title)
                    .wsieText(WSIEType.title)
                    .accessibilityAddTraits(.isHeader)
                if let message {
                    Text(message)
                        .wsieText(WSIEType.body, color: WSIEColor.textSecondary)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            tags

            if !chips.isEmpty {
                WSIEFlowLayout() {
                    ForEach(chips) { chip in
                        WSIEChip(chip) { onChip(chip) }
                    }
                }
            }
            if let primary {
                WSIEPrimaryButton(primary.title, action: primary.action)
                    .wsieIdentifier(primary.identifier)
            }
            if let secondary {
                WSIESecondaryButton(secondary.title, action: secondary.action)
                    .wsieIdentifier(secondary.identifier)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

public extension WSIEStateView where Tags == EmptyView {
    /// A state with no tags.
    init(
        title: String,
        message: String? = nil,
        symbol: String? = nil,
        chips: [WSIEChipItem] = [],
        onChip: @escaping (WSIEChipItem) -> Void = { _ in },
        primary: WSIEStateAction? = nil,
        secondary: WSIEStateAction? = nil
    ) {
        self.init(
            title: title, message: message, symbol: symbol, chips: chips, onChip: onChip,
            primary: primary, secondary: secondary, tags: { EmptyView() })
    }
}

/// A map filling the screen with a card of content over its bottom edge:
/// the nearby screen's frame. A container only; the feature passes the map
/// (MapKit) and the card's content. The card hugs its content, and its
/// surface runs on under the home indicator. It stops `WSIESize.mapPeek`
/// below the safe area's top and scrolls past that (accessibility sizes),
/// so no card text scrolls under the status bar and the map always shows
/// (blind review of PR 3, M4).
///
/// The map's safe area ends at the card's top, so map content that keeps to
/// its safe area (MapKit's pins and controls, the gallery's stand-in pins)
/// stays in sight above the card. Its background should ignore the safe
/// area and run under the card and the status bar.
///
/// One scroll view, held to the measured height of its content, rather
/// than a ViewThatFits that swaps a plain card for a scrolling copy: the
/// swap built the card twice, and the accessibility audit flagged the map
/// page for Dynamic Type at every size (screenshots run 48685613226).
public struct WSIEMapCardShell<MapContent: View, Card: View>: View {
    private let map: MapContent
    private let card: Card
    @State private var cardHeight: CGFloat = 0
    @State private var safeHeight: CGFloat = 0

    public init(@ViewBuilder map: () -> MapContent, @ViewBuilder card: () -> Card) {
        self.map = map()
        self.card = card()
    }

    public var body: some View {
        map
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                ScrollView { // design-lint: allow scrolls inside the card, which stops below the map's peek and never reaches the status bar
                    cardBody
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: min(cardHeight, max(0, safeHeight - WSIESize.mapPeek))) // design-lint: allow capped at its content's measured height and below the map's peek; past that it scrolls
                .background {
                    UnevenRoundedRectangle(
                        topLeadingRadius: WSIERadius.sheet,
                        topTrailingRadius: WSIERadius.sheet,
                        style: .continuous
                    )
                    .fill(WSIEColor.surface)
                    .ignoresSafeArea(edges: .bottom)
                }
                .wsieShadow(WSIEShadow.float)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { safeHeight = $0 }
            .background(WSIEColor.background)
    }

    private var cardBody: some View {
        card
            .padding(.horizontal, WSIESize.screenMargin)
            .padding(.vertical, WSIESpace.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

public extension View {
    /// Token chrome for a system sheet: `sheet` corner radius and `surface`
    /// fill. Use on the sheet's root view; never build a custom sheet.
    func wsieSheetChrome() -> some View {
        self
            .presentationCornerRadius(WSIERadius.sheet)
            .presentationBackground(WSIEColor.surface)
    }
}

/// A scrolling screen with its one primary action pinned to the bottom safe
/// area on a `background` bar with a hairline above it. At accessibility
/// sizes the action scrolls with the content instead, so it never covers
/// large text.
///
/// The bar is an overlay, and the content gets a bottom margin of the bar's
/// measured height so its end clears the bar. Content that scrolls under
/// the bar is on screen but covered, so the layout tells its content where
/// the bar starts (`wsiePinnedBarTop`); a feature that counts what is seen
/// measures against it with `WSIEPinnedBar.uncovered(_:barTop:)`.
///
/// One scroll view at every size: only the action moves. The audit raises
/// the text size while it checks clipped text; when this layout swapped
/// whole view trees at the accessibility threshold, the content's elements
/// went away mid-audit and its findings named no element (screenshots run
/// 48880883893: the same content in this layout lost its elements, and
/// inline with one scroll view kept them).
public struct WSIEPinnedActionLayout<Content: View, Action: View>: View {
    private let content: Content
    private let action: Action
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var barHeight: CGFloat = 0
    @State private var barTop: CGFloat?

    public init(@ViewBuilder content: () -> Content, @ViewBuilder action: () -> Action) {
        self.content = content()
        self.action = action()
    }

    public var body: some View {
        let actionScrolls = WSIEAdaptive.usesAccessibilityLayout(dynamicTypeSize)
        WSIEScrollPage(bottomMargin: actionScrolls ? 0 : barHeight) {
            VStack(spacing: WSIESpace.s6) {
                content
                if actionScrolls {
                    action
                        .padding(.horizontal, WSIESize.screenMargin)
                        .padding(.bottom, WSIESpace.s4)
                }
            }
            .environment(\.wsiePinnedBarTop, WSIEPinnedBar.top(measured: barTop, actionScrolls: actionScrolls))
        }
        .overlay(alignment: .bottom) {
            if !actionScrolls {
                WSIEPinnedActionBar { action }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        barHeight = frame.height
                        barTop = frame.minY
                    }
            }
        }
    }
}

private nonisolated struct WSIEPinnedBarTopKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

public nonisolated extension EnvironmentValues {
    /// Where the pinned action bar starts, as a y in global coordinates
    /// (`.global`), for the content of a `WSIEPinnedActionLayout`. Nil when
    /// no bar covers the content: outside the layout, or at accessibility
    /// sizes, where the action scrolls with the content. Before the bar's
    /// first layout it is `-infinity`, so nothing counts as seen until
    /// the bar is measured (`WSIEPinnedBar.top`).
    var wsiePinnedBarTop: CGFloat? {
        get { self[WSIEPinnedBarTopKey.self] }
        set { self[WSIEPinnedBarTopKey.self] = newValue }
    }
}

/// What the pinned action bar leaves in view.
public nonisolated enum WSIEPinnedBar {
    /// The `wsiePinnedBarTop` a layout passes down: nil when the action
    /// scrolls (no bar), `-infinity` while a bar is shown but not yet
    /// measured (it may cover anything), else its measured top.
    static func top(measured: CGFloat?, actionScrolls: Bool) -> CGFloat? {
        actionScrolls ? nil : (measured ?? -.infinity)
    }

    /// The part of `frame` (global coordinates) above the bar that starts
    /// at `barTop` (`wsiePinnedBarTop`): the whole frame when there is no
    /// bar, an empty rect when the bar covers all of it. A tile counts as
    /// seen by this rect, never by its full frame.
    public static func uncovered(_ frame: CGRect, barTop: CGFloat?) -> CGRect {
        guard let barTop else { return frame }
        return CGRect(x: frame.minX, y: frame.minY, width: frame.width,
                      height: max(0, min(frame.maxY, barTop) - frame.minY))
    }

    /// The share of a tile that must show above the bar for it to count as
    /// seen: half, the same as `onScrollVisibilityChange`'s default
    /// threshold, so the two checks a feature makes agree.
    static let seenShare: CGFloat = 0.5

    /// Whether at least `seenShare` of `frame` shows above the bar. A frame
    /// of no height is never seen.
    public static func isSeen(_ frame: CGRect, barTop: CGFloat?) -> Bool {
        frame.height > 0 && uncovered(frame, barTop: barTop).height >= frame.height * seenShare
    }
}

/// Accessibility identifiers that production components carry for the
/// screenshot tour. `UITests/TourRegistry.swift` spells the same strings;
/// `scripts/lint_design.py` checks they match.
public nonisolated enum WSIETourID {
    /// The pinned action bar. At the bottom of a page the tour fails if the
    /// page's end line overlaps it (DesignDoc.md, section 10).
    public static let pinnedActionBar = "pinned.action.bar"
}

/// The bar `WSIEPinnedActionLayout` pins: a hairline, then the action on an
/// opaque `background`, so Reduce Transparency needs nothing more. The
/// `.contain` grouping keeps the identifier the tour finds the bar by; in
/// run 48773169558 the bar without it carried no identifier.
struct WSIEPinnedActionBar<Action: View>: View {
    private let action: Action

    init(@ViewBuilder action: () -> Action) {
        self.action = action()
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(WSIEColor.hairline)
                .frame(height: WSIESize.hairlineWidth)
                .accessibilityHidden(true)
            action
                .padding(.horizontal, WSIESize.screenMargin)
                .padding(.vertical, WSIESpace.s3)
        }
        .background(WSIEColor.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(WSIETourID.pinnedActionBar)
    }
}

extension View {
    /// `accessibilityIdentifier` when `id` is set; otherwise the view as is.
    @ViewBuilder func wsieIdentifier(_ id: String?) -> some View {
        if let id {
            accessibilityIdentifier(id)
        } else {
            self
        }
    }
}
