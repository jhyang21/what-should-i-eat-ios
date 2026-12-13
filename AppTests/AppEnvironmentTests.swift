import Testing
@testable import WhatShouldIEat

@MainActor
struct AppEnvironmentTests {
    /// The live build order (docs/app-spec.md, 2.1) runs to the end in the
    /// simulator: the bundled catalogue loads and the store opens.
    @Test func compositionRootBuilds() throws {
        let environment = try AppEnvironment.live()
        _ = RootView(launch: .constant(.running(environment)))
    }
}
