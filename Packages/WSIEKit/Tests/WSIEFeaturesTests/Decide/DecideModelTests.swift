#if DEBUG
import DishEngine
import Foundation
import Testing
import WSIEData
@testable import WSIEFeatures

/// Decide's live session (docs/app-spec.md, 2.5): a session that read a
/// different history is never stored against the live mark.
@MainActor
struct DecideModelTests {
    /// `show` refuses an older `newSession()`'s session once a later live
    /// start read more history, and keeps the live session; the live
    /// session itself still shows. The fixture clock and seed are fixed,
    /// so the event between the starts is what makes the contexts differ.
    @Test func showRefusesASessionThatIsNotTheLiveOne() throws {
        let deps = try FeatureDependencies.fixture()
        let model = DecideModel(
            deps: deps, router: AppRouter(), events: StoreEvents(),
            readEpoch: { try deps.store.sessionSnapshot.epoch() }, state: DecideModel.homeState(deps))
        let first = try model.newSession()
        try deps.store.events.record(.rejected, dishId: deps.catalogue.dishes[0].id, sessionId: nil, mode: .guided)
        let live = try model.newSession()
        #expect(first.context != live.context, "the test needs the two starts to read different histories")
        let shown = model.stateName
        #expect(!model.show(first, canUndo: false))
        #expect(model.session?.context == live.context)
        #expect(model.stateName == shown, "a refused session showed a step")
        #expect(model.show(live, canUndo: false))
        #expect(model.session?.context == live.context)
    }
}
#endif
