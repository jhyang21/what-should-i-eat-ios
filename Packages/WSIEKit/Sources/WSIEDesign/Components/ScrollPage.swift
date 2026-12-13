import SwiftUI

/// The one vertical scroll container for a full screen: a `ScrollView` on
/// `background` with a `background` backdrop over the status bar, so text
/// that scrolls up goes under a solid edge instead of under the clock.
///
/// Every screen scrolls through this view; `scripts/lint_design.py` fails a
/// vertical `ScrollView`, `List` or `Form` anywhere else unless its line
/// gives a reason (DesignDoc.md, section 2, Scrolling).
public struct WSIEScrollPage<Content: View>: View {
    private let bottomMargin: CGFloat
    private let content: Content

    /// - Parameter bottomMargin: extra room under the content, for a bar
    ///   laid over the page's bottom edge.
    public init(bottomMargin: CGFloat = 0, @ViewBuilder content: () -> Content) {
        self.bottomMargin = bottomMargin
        self.content = content()
    }

    public var body: some View {
        ScrollView {
            content
        }
        .contentMargins(.bottom, bottomMargin)
        .background(WSIEColor.background)
        .overlay(alignment: .top) {
            // A view of no height at the top of the safe area; its fill
            // ignores the top safe area, so it covers the status bar only.
            WSIEColor.background
                .ignoresSafeArea(edges: .top)
                .frame(height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
