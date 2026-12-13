import SwiftUI

extension View {
    /// Takes a screen out of the accessibility tree while a sheet or cover
    /// is over it. VoiceOver cannot reach it then anyway; the tour then
    /// finds one ready id and one end line, the top screen's
    /// (docs/app-spec.md, 4.1). Every view that presents applies it before
    /// its `.sheet` or `.fullScreenCover`; the design lint checks that.
    func behindPresentation(_ presenting: Bool) -> some View {
        accessibilityHidden(presenting)
    }
}
