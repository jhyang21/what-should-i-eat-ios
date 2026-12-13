import SwiftUI
import WSIEDesign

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
                TourEndLine()
            }
            .padding(.horizontal, WSIESize.screenMargin)
            .padding(.vertical, WSIESpace.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
