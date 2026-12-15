#if DEBUG
import Synchronization
import Testing
import WSIEData
import WSIEServices
@testable import WSIEFeatures

/// The parts of the Meals model this branch writes (docs/app-spec.md 2.1):
/// a cancelled place lookup asks for no further ref.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MealsModelTests {
    @Test func aCancelledLookupAsksForNoFurtherRef() async throws {
        let fixture = try FeatureDependencies.fixture()
        let lookup = CancellingLookup()
        let deps = fixture.replacingInstallBound(
            places: fixture.places, placeLookup: lookup, telemetry: fixture.telemetry)
        let refs = PlaceFixtures.yelp.prefix(2).map(\.ref)
        for (dish, ref) in zip(deps.catalogue.dishes.prefix(2), refs) {
            try deps.store.savedMeals.save(dishId: dish.id, place: ref, sessionId: nil, mode: .guided)
        }
        let shell = AppShell(fixture: deps)
        let model = MealsModel(deps: deps, router: shell.router, events: shell.events)
        try model.load()
        #expect(model.saved.compactMap(\.place).count == 2)
        await Task { await model.lookUpPlaces() }.value
        #expect(lookup.lookups.count == 1)
    }
}

/// A lookup that logs each ref and cancels the task it runs in, as closing
/// the sheet or "Delete everything" would. It answers nil without
/// throwing, so only the model's own check can stop the loop.
final class CancellingLookup: PlaceLookup {
    private let asked = Mutex<[PlaceRef]>([])
    var lookups: [PlaceRef] { asked.withLock { $0 } }

    func place(_ ref: PlaceRef) async throws -> Place? {
        asked.withLock { $0.append(ref) }
        withUnsafeCurrentTask { $0?.cancel() }
        return nil
    }

    /// Nothing to resume: it never pauses.
    func resume() async {}
}
#endif
