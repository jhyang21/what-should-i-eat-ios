#if DEBUG
import Testing
@testable import WSIEFeatures

/// After a wipe the composition root replaces only the parts that hold
/// the install id (docs/app-spec.md 2.1, steps 9 and 10); everything
/// else the features read stays as it was.
@MainActor
struct FeatureDependenciesTests {
    @Test func replacingInstallBoundKeepsEverythingElse() throws {
        let deps = try FeatureDependencies.fixture()
        let fresh = FixtureParts()
        let replaced = deps.replacingInstallBound(places: deps.places, telemetry: fresh.telemetry)
        #expect(replaced.telemetry as AnyObject === fresh.telemetry)
        #expect(replaced.telemetry as AnyObject !== deps.telemetry as AnyObject)
        #expect(replaced.directions as AnyObject === deps.directions as AnyObject)
        #expect(replaced.catalogue.dishes.map(\.id) == deps.catalogue.dishes.map(\.id))
        #expect(replaced.timeZone == deps.timeZone)
        #expect(replaced.clock.now() == deps.clock.now())
        #expect(replaced.seed() == deps.seed())
    }
}
#endif
