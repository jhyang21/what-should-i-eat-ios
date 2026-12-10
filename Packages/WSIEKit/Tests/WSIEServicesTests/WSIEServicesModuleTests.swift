import Testing
@testable import WSIEServices

@Test func moduleLinksToEngineAndData() {
    #expect(WSIEServicesModule.dependsOn == ["DishEngine", "WSIEData"])
}
