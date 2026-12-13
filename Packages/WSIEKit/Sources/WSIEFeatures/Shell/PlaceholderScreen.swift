import SwiftUI
import WSIEDesign

/// Identifiers every feature screen shares with the screenshot tour.
/// `UITests/TourRegistry.swift` spells the same strings in `TourID`, and
/// `scripts/lint_design.py` checks they match.
nonisolated enum FeatureTourID {
    /// The last line of a screen. The tour scrolls to the bottom and checks
    /// this line is on screen and clear of the pinned bar (DesignDoc §10).
    static let end = "tour.end"
}

/// Phase 8's stand-in for an area's screen (docs/app-spec.md, 6.1, item 2):
/// a heading that names the model's state, carrying the screen's ready id
/// as the first element below the status bar, then the actions the shell
/// needs to move between screens. Each area replaces its uses in phase 9
/// and deletes this file's last use; owner: app shell, removed when no
/// area calls it.
struct PlaceholderScreen<Actions: View>: View {
    let heading: String
    let readyID: String
    let actions: Actions

    init(heading: String, readyID: String, @ViewBuilder actions: () -> Actions) {
        self.heading = heading
        self.readyID = readyID
        self.actions = actions()
    }

    var body: some View {
        WSIEScrollPage {
            VStack(alignment: .leading, spacing: WSIESpace.s6) {
                Text(heading)
                    .wsieText(WSIEType.title)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(readyID)
                Text("Placeholder screen")
                    .wsieText(WSIEType.body, color: WSIEColor.textSecondary)
                VStack(alignment: .leading, spacing: WSIESpace.s3) {
                    actions
                }
                Text("End of screen")
                    .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
                    .accessibilityIdentifier(FeatureTourID.end)
            }
            .padding(.horizontal, WSIESize.screenMargin)
            .padding(.vertical, WSIESpace.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
