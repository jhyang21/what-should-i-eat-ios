import SwiftUI
import WSIEDesign
import WSIEFeatures

/// Placeholder root. Phase 8 replaces it with the real navigation shell.
struct RootView: View {
    let environment: AppEnvironment

    var body: some View {
        #if DEBUG
        // The screenshot tour opens the component gallery with
        // `-uitest-fixture gallery`. Debug builds only.
        if let route = WSIEGalleryRoute(arguments: ProcessInfo.processInfo.arguments) {
            WSIEComponentGallery(route: route)
        } else {
            FeaturesRootView()
        }
        #else
        FeaturesRootView()
        #endif
    }
}
