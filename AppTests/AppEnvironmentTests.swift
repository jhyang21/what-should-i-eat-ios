import Testing
@testable import WhatShouldIEat

@MainActor
struct AppEnvironmentTests {
    @Test func compositionRootBuilds() {
        let environment = AppEnvironment()
        _ = RootView(environment: environment)
    }
}
