#if DEBUG
import Testing
@testable import WSIEFeatures

/// After a wipe the composition root replaces only the parts that hold
/// the install id (docs/app-spec.md 2.1: step 8's place lookup, steps 9
/// and 10); everything else the features read stays as it was.
@MainActor
struct FeatureDependenciesTests {
    @Test func replacingInstallBoundKeepsEverythingElse() throws {
        let deps = try FeatureDependencies.fixture()
        let rebuilt = try FeatureDependencies.fixture(FixtureParts())
        let replaced = deps.replacingInstallBound(
            places: rebuilt.places, placeLookup: rebuilt.placeLookup, telemetry: rebuilt.telemetry)
        // Reference fakes, so these check identity: the new telemetry and
        // place lookup, and the old location and directions. `places` and
        // the store are structs, which identity cannot check.
        #expect(replaced.telemetry as AnyObject === rebuilt.telemetry as AnyObject)
        #expect(replaced.telemetry as AnyObject !== deps.telemetry as AnyObject)
        #expect(replaced.placeLookup as AnyObject === rebuilt.placeLookup as AnyObject)
        #expect(replaced.placeLookup as AnyObject !== deps.placeLookup as AnyObject)
        #expect(replaced.location as AnyObject === deps.location as AnyObject)
        #expect(replaced.location as AnyObject !== rebuilt.location as AnyObject)
        #expect(replaced.directions as AnyObject === deps.directions as AnyObject)
    }

    /// The copy's Yelp switch is the search's own source list.
    @Test func asksYelpFollowsTheSearchsSources() throws {
        var parts = FixtureParts()
        let on = try FeatureDependencies.fixture(parts)
        parts.asksYelp = false
        let off = try FeatureDependencies.fixture(parts)
        #expect(on.asksYelp)
        #expect(!off.asksYelp)
    }
}
#endif
