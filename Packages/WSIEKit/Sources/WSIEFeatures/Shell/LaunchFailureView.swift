import SwiftUI
import WSIEDesign

/// The shell's two dead ends, each with "Try again" and its own words.
/// The launch failure screen (D7): the catalogue or the database would not
/// open; "Try again" runs the whole build again, and the database file is
/// never deleted, so a fault that passes loses nothing. The restart screen
/// (docs/app-spec.md, 3.2): "Delete everything" went through but the
/// rebuild threw; "Try again" runs the rebuild again.
public struct LaunchFailureView: View {
    enum Failure {
        case launch
        case restartAfterWipe

        var title: String {
            switch self {
            case .launch: "Something went wrong."
            case .restartAfterWipe: "Everything was deleted."
            }
        }

        var message: String {
            switch self {
            case .launch: "Your saved meals are kept. Try again."
            case .restartAfterWipe: "The app could not restart itself. Try again, or close and reopen it."
            }
        }

        var id: String {
            switch self {
            case .launch: ShellID.launchFailure
            case .restartAfterWipe: ShellID.restartNeeded
            }
        }
    }

    private let failure: Failure
    /// `@MainActor`, as `WSIEStateAction` takes it: a plain function type
    /// is not `Sendable`, so it cannot be handed on.
    private let retry: @MainActor () -> Void

    /// The launch failure screen.
    public init(retry: @escaping @MainActor () -> Void) {
        self.init(.launch, retry: retry)
    }

    init(_ failure: Failure, retry: @escaping @MainActor () -> Void) {
        self.failure = failure
        self.retry = retry
    }

    public var body: some View {
        WSIEScrollPage {
            VStack(spacing: WSIESpace.s6) {
                WSIEStateView(
                    title: failure.title,
                    message: failure.message,
                    primary: WSIEStateAction("Try again", action: retry)
                )
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(failure.id)
                TourEndLine()
            }
            .padding(.horizontal, WSIESize.screenMargin)
            .padding(.vertical, WSIESpace.s4)
        }
    }
}
