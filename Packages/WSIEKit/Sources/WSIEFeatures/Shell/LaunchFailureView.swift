import SwiftUI
import WSIEDesign

/// The one launch failure screen (D7): the catalogue or the database would
/// not open. "Try again" runs the whole build again; the database file is
/// never deleted, so a fault that passes loses nothing.
public struct LaunchFailureView: View {
    /// `@MainActor`, as `WSIEStateAction` takes it: a plain function type
    /// is not `Sendable`, so it cannot be handed on.
    private let retry: @MainActor () -> Void

    public init(retry: @escaping @MainActor () -> Void) {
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
                TourEndLine()
            }
            .padding(.horizontal, WSIESize.screenMargin)
            .padding(.vertical, WSIESpace.s4)
        }
    }
}
