#if DEBUG
import Testing
@testable import WSIEFeatures

extension MainActorTests {
    /// Every fixture builds and reaches the model state its row of
    /// docs/app-spec.md 4.2 names (3.4, item 4). A fixture that misses throws
    /// `FixtureMissedState`, so catalogue or engine drift fails here by the
    /// fixture's name, not as a wrong screenshot in a 30-minute tour. That
    /// covers the two No dish fits recipes (4.2), which lean on the bundled
    /// catalogue: answers alone never empty the filter.
    ///
    /// One test over every fixture, not `@Test(arguments:)`: arguments are
    /// read off the main actor, and `FeatureFixtures.all` is on it. Each miss
    /// is its own issue, under the fixture's name.
    @MainActor
    struct FixtureTests {
        @Test func everyFixtureReachesItsState() async {
            #expect(!FeatureFixtures.all.isEmpty)
            #expect(!FeatureFixtures.store.isEmpty)
            for fixture in FeatureFixtures.all + FeatureFixtures.store {
                do {
                    _ = try await fixture.make()
                } catch {
                    Issue.record("\(fixture.name): \(error)")
                }
            }
        }

        @Test func namesAreUnique() {
            let names = (FeatureFixtures.all + FeatureFixtures.store).map { $0.name }
            #expect(Set(names).count == names.count)
        }
    }
}
#endif
