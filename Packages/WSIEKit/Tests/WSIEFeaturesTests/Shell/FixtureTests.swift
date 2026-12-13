#if DEBUG
import Testing
@testable import WSIEFeatures

/// Every fixture builds and reaches the model state its row of
/// docs/app-spec.md 4.2 names (3.4, item 4). A fixture that misses throws
/// `FixtureMissedState`, so catalogue or engine drift fails here by the
/// fixture's name, not as a wrong screenshot in a 30-minute tour. That
/// covers the two No dish fits recipes (4.2), which lean on the bundled
/// catalogue: answers alone never empty the filter.
@MainActor
struct FixtureTests {
    @Test(arguments: FeatureFixtures.all.map(\.name))
    func reachesItsState(_ name: String) async throws {
        let fixture = try #require(FeatureFixtures.named(name))
        _ = try await fixture.make()
    }

    @Test func namesAreUnique() {
        let names = FeatureFixtures.all.map(\.name)
        #expect(Set(names).count == names.count)
    }
}
#endif
