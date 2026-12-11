import Testing
@testable import WSIEFeatures

@MainActor
@Test func moduleLinksToEveryLayer() {
    #expect(WSIEFeaturesModule.dependsOn.count == 5)
    _ = FeaturesRootView()
}
