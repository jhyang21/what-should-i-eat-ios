import Testing
@testable import DishEngine

@Test func moduleLinksToCatalogue() {
    #expect(DishEngineModule.dependsOn == ["DishCatalogue"])
}
