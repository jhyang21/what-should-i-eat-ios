#if DEBUG
import SwiftUI
import Testing
import WSIEServices
@testable import WSIEFeatures

extension MainActorTests {
    /// After a wipe the composition root replaces only the parts that hold
    /// the install id (docs/app-spec.md 2.1: step 8's place lookup, steps 9
    /// and 10); everything else the features read stays as it was.
    @MainActor
    struct FeatureDependenciesTests {
        @Test func replacingInstallBoundKeepsEverythingElse() throws {
            var parts = FixtureParts()
            let drawn = Drawn()
            parts.map = MapSurface { _ in drawn.view() }
            let deps = try FeatureDependencies.fixture(parts)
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
            _ = replaced.map.view(pins: [])
            #expect(drawn.count == 1)
        }

        /// Counts the times its surface was asked for a view.
        private final class Drawn {
            var count = 0

            func view() -> some View {
                count += 1
                return EmptyView()
            }
        }

        /// The copy's Yelp switch is the search's own source list. A fixture
        /// with Yelp off looks up no saved Yelp place either, as the build does.
        @Test func asksYelpFollowsTheSearchsSources() async throws {
            var parts = FixtureParts()
            let on = try FeatureDependencies.fixture(parts)
            parts.asksYelp = false
            let off = try FeatureDependencies.fixture(parts)
            #expect(on.asksYelp)
            #expect(!off.asksYelp)

            let saved = try #require(PlaceFixtures.yelp.first).ref
            #expect(try await on.placeLookup.place(saved) != nil)
            await #expect(throws: ProviderFailure.notConfigured) { try await off.placeLookup.place(saved) }
        }
    }
}
#endif
