import SwiftUI

extension View {
    /// Takes a screen out of the accessibility tree while a sheet, a cover
    /// or a page of its own sheet (`SettingsSheetView`) is over it.
    /// VoiceOver cannot reach it behind a sheet or cover anyway; behind a
    /// page, only this keeps it out. The tour then finds one ready id and
    /// one end line, the top screen's (docs/app-spec.md, 4.1). Every view
    /// that presents applies it before its `.sheet` or `.fullScreenCover`;
    /// the design lint checks that.
    ///
    /// The flag goes on one `.contain` container: a bare
    /// `accessibilityHidden(false)` reaches every element inside and undoes
    /// their own `accessibilityHidden(true)`. The tour's
    /// `sufficientElementDescription` audit fails if that comes back. One
    /// modifier chain either way, so the screen keeps its identity when a
    /// sheet opens.
    func behindPresentation(_ presenting: Bool) -> some View {
        accessibilityElement(children: .contain)
            .accessibilityHidden(presenting)
    }
}
