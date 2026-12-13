#if DEBUG
import SwiftUI
import WSIEData
import WSIEServices

/// Meals' named states (docs/app-spec.md, 4.2). Each writes its rows to the
/// fixture store, loads the model, checks it, and shows it in the Meals
/// sheet over Decide.
///
/// `meals-offline` waits on G3 (a place lookup that fails) and is listed in
/// `UITests/TourPending.json` until services PR 2a lands.
enum MealsFixtures {
    static let all: [FeatureFixture] = [
        meals("meals-saved", wanted: "saved meals, the first ones with places", segment: .saved, write: { deps in
            let dishes = try firstDishes(deps, count: savedRows)
            let places = try PlaceFixtures.yelp.prefix(2).map {
                try WSIEData.PlaceRef(source: .yelp, id: $0.ref.id)
            }
            for (index, dish) in dishes.enumerated() {
                try deps.store.savedMeals.save(
                    dishId: dish, place: places.indices.contains(index) ? places[index] : nil,
                    sessionId: nil, mode: .guided)
            }
        }, reached: { $0.saved.count == savedRows }),
        meals("meals-saved-empty", wanted: "saved, empty", segment: .saved, write: { _ in }, reached: {
            $0.saved.isEmpty
        }),
        meals("meals-history", wanted: "history, pending, eaten and not eaten", segment: .history, write: { deps in
            var entries = try firstDishes(deps, count: historyEntries).map {
                try deps.store.history.record(dishId: $0, sessionId: nil, mode: .guided)
            }
            // The last two answered, one eaten and one not; the rest pending.
            try deps.store.history.confirm(entries.removeLast().id, ate: false)
            try deps.store.history.confirm(entries.removeLast().id, ate: true)
        }, reached: { $0.history.count == historyEntries }),
        meals("meals-history-empty", wanted: "history, empty", segment: .history, write: { _ in }, reached: {
            $0.history.isEmpty
        }),
    ]

    /// Rows in `meals-saved` (4.2: three, the first two with places) and in
    /// `meals-history` (four: two pending, one eaten, one not). Owner:
    /// branch C.
    private static let savedRows = 3
    private static let historyEntries = 4

    /// The first `count` dish ids in catalogue order.
    private static func firstDishes(_ deps: FeatureDependencies, count: Int) throws -> [String] {
        let ids = deps.catalogue.dishes.prefix(count).map(\.id)
        guard ids.count == count else {
            throw FixtureMissedState(wanted: "\(count) dishes", got: "\(ids.count)")
        }
        return ids
    }

    /// A Meals fixture. Labels only, no trailing closures.
    private static func meals(
        _ name: String,
        wanted: String,
        segment: MealsSegment,
        write: @escaping (FeatureDependencies) throws -> Void,
        reached: @escaping (MealsModel) -> Bool
    ) -> FeatureFixture {
        FeatureFixture(name) {
            let deps = try FeatureDependencies.fixture()
            try write(deps)
            let shell = AppShell(fixture: deps)
            let model = MealsModel(deps: deps, router: shell.router, events: shell.events)
            model.segment = segment
            try model.load()
            guard reached(model) else { throw FixtureMissedState(wanted: wanted, got: model.stateName) }
            shell.present(.meals, fixture: MealsSheet(model: model, loads: false))
            return AnyView(RootScene(shell: shell))
        }
    }
}
#endif
