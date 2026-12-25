import SwiftUI
import WSIEDesign
import WSIEFeatures

/// What the window shows: the live app, the launch failure screen when the
/// composition root throws (D7), or in debug builds the tour's page.
struct RootView: View {
    @Binding var launch: Launch
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        switch launch {
        case let .running(environment):
            RootScene(shell: environment.shell)
                .task { environment.afterFirstFrame() }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .background: environment.didEnterBackground()
                    case .active: environment.didBecomeActive()
                    default: break
                    }
                }
        case .failed:
            LaunchFailureView { launch = .attempt() }
        #if DEBUG
        case let .gallery(route):
            WSIEComponentGallery(route: route)
        case let .fixture(root):
            root
        #endif
        }
    }
}

/// The composition root's outcome, made once per process by the app.
/// "Try again" builds it again; the store's file is never deleted.
enum Launch {
    case running(AppEnvironment)
    case failed
    #if DEBUG
    /// The screenshot tour's pages: `-uitest-fixture gallery` opens the
    /// component gallery and any other name that feature fixture
    /// (docs/app-spec.md, 4.1). Nothing live is built, so a fixture never
    /// touches the store on disk.
    case gallery(WSIEGalleryRoute)
    case fixture(FixtureRoot)
    #endif

    @MainActor
    static func atStart() -> Launch {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let route = WSIEGalleryRoute(arguments: arguments) { return .gallery(route) }
        if let root = FixtureRoot(arguments: arguments) { return .fixture(root) }
        #endif
        return attempt()
    }

    @MainActor
    static func attempt() -> Launch {
        do {
            return .running(try AppEnvironment.live())
        } catch {
            return .failed
        }
    }
}
