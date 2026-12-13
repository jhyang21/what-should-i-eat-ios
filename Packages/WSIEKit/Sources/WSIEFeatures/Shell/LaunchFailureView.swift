import SwiftUI
import WSIEDesign

/// Identifiers of the shell's own screens, mirrored by `TourID.Shell` in
/// `UITests/Areas/ShellTour.swift`.
nonisolated enum ShellID {
    /// The launch failure screen's heading.
    static let launchFailure = "shell.launchFailure"
    /// The screen for a fixture name no area lists. The tour never waits
    /// for it, so a typo fails on the state's own ready id.
    static let unknownFixture = "shell.unknownFixture"
}

/// The one launch failure screen (D7): the catalogue or the database would
/// not open. "Try again" runs the whole build again; the database file is
/// never deleted, so a fault that passes loses nothing.
public struct LaunchFailureView: View {
    private let retry: () -> Void

    public init(retry: @escaping () -> Void) {
        self.retry = retry
    }

    public var body: some View {
        WSIEScrollPage {
            VStack(spacing: WSIESpace.s6) {
                WSIEStateView(
                    title: "Something went wrong.",
                    message: "Your saved meals are kept. Try again.",
                    primary: WSIEStateAction("Try again", action: retry)
                )
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(ShellID.launchFailure)
                Text("End of screen")
                    .wsieText(WSIEType.footnote, color: WSIEColor.textSecondary)
                    .accessibilityIdentifier(FeatureTourID.end)
            }
            .padding(.horizontal, WSIESize.screenMargin)
            .padding(.vertical, WSIESpace.s4)
        }
    }
}
