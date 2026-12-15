#if DEBUG
import Foundation
import Testing
import WSIEData
@testable import WSIEFeatures

/// Decide's live session (docs/app-spec.md, 2.5): a session that read a
/// different history is never stored against the live mark.
@MainActor
struct DecideModelTests {
    func makeModel() throws -> DecideModel {
        let deps = try FeatureDependencies.fixture()
        return DecideModel(deps: deps, router: AppRouter(), events: StoreEvents(), state: DecideModel.homeState(deps))
    }

    /// `show` refuses a session whose context is not the live one's, and
    /// keeps the live session; the live session itself still shows.
    @Test func showRefusesASessionThatIsNotTheLiveOne() throws {
        let model = try makeModel()
        let live = try model.newSession()
        var context = live.context
        context.seed &+= 1
        let other = model.deps.engine.startSession(context: context)
        #expect(!model.show(other, canUndo: false))
        #expect(model.session?.context == live.context)
        #expect(model.show(live, canUndo: false))
        #expect(model.session?.context == live.context)
    }
}
#endif
