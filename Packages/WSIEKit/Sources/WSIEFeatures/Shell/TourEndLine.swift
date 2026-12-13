import SwiftUI
import WSIEDesign

/// The last line of a feature screen, carrying `FeatureTourID.end`: the
/// tour scrolls to it and checks it clears the pinned bar (DesignDoc §10).
struct TourEndLine: View {
    var body: some View {
        Text("End of screen")
            .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
            .accessibilityIdentifier(FeatureTourID.end)
    }
}
