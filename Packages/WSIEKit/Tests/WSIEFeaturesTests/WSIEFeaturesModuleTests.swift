import Testing
@testable import WSIEFeatures

extension MainActorTests {
    @MainActor
    @Test func moduleLinksToEveryLayer() {
        #expect(WSIEFeaturesModule.dependsOn.count == 5)
    }
}
