import SwiftUI

@main
struct WhatShouldIEatApp: App {
    /// Built once, when the app starts (docs/app-spec.md, 2.1).
    @State private var launch = Launch.atStart()

    var body: some Scene {
        WindowGroup {
            RootView(launch: $launch)
        }
    }
}
