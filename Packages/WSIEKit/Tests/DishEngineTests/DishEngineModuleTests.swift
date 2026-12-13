import Testing
@testable import DishEngine

@Test func moduleLinksToCatalogue() {
    #expect(DishEngineModule.dependsOn == ["DishCatalogue"])
}
// probe: second draft push
