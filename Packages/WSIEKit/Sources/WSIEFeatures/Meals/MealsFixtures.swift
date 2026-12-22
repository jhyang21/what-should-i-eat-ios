#if DEBUG
import SwiftUI
import WSIEData
import WSIEServices

/// Meals' named states (docs/app-spec.md, 4.2). Each writes its rows to the
/// fixture store, loads the model, looks up its places, checks it, and
/// shows it in the Meals sheet over Decide.
enum MealsFixtures {
    static let all: [FeatureFixture] = [
        meals("meals-saved", wanted: "saved meals, the first ones with places found", segment: .saved,
              write: { try saveMeals($0) }, reached: {
            $0.saved.count == savedRows && $0.places.count == placedRows
        }),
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
        // Both places asked for and neither found: dish-only rows (D9).
        meals("meals-offline", wanted: "saved meals, both places asked for, none found", segment: .saved, parts: {
            $0.placeLookup = FixturePlaceLookup(.failure(.unavailable))
        }, write: { try saveMeals($0) }, reached: {
            $0.saved.count == savedRows && $0.places.isEmpty
                && ($0.deps.placeLookup as? FixturePlaceLookup)?.lookups.count == placedRows
        }),
    ]

    /// Rows in `meals-saved` and `meals-offline` (4.2: three, the first two
    /// with places) and in `meals-history` (four: two pending, one eaten,
    /// one not). Owner: branch C.
    private static let savedRows = 3
    private static let placedRows = 2
    private static let historyEntries = 4

    /// `savedRows` meals, the first `placedRows` at the first fixture Yelp
    /// places.
    private static func saveMeals(_ deps: FeatureDependencies) throws {
        let dishes = try firstDishes(deps, count: savedRows)
        let places = PlaceFixtures.yelp.prefix(placedRows).map(\.ref)
        for (index, dish) in dishes.enumerated() {
            try deps.store.savedMeals.save(
                dishId: dish, place: places.indices.contains(index) ? places[index] : nil,
                sessionId: nil, mode: .guided)
        }
    }

    /// The first `count` dish ids in catalogue order.
    private static func firstDishes(_ deps: FeatureDependencies, count: Int) throws -> [String] {
        let ids = deps.catalogue.dishes.prefix(count).map(\.id)
        guard ids.count == count else {
            throw FixtureMissedState(wanted: "\(count) dishes", got: "\(ids.count)")
        }
        return ids
    }

    /// A Meals fixture: fixture dependencies changed by `parts`. Labels
    /// only, no trailing closures.
    private static func meals(
        _ name: String,
        wanted: String,
        segment: MealsSegment,
        parts change: @escaping (inout FixtureParts) -> Void = { _ in },
        write: @escaping (FeatureDependencies) throws -> Void,
        reached: @escaping (MealsModel) -> Bool
    ) -> FeatureFixture {
        FeatureFixture(name) {
            var parts = FixtureParts()
            change(&parts)
            let deps = try FeatureDependencies.fixture(parts)
            try write(deps)
            let shell = AppShell(fixture: deps)
            let model = MealsModel(deps: deps, router: shell.router, events: shell.events)
            model.segment = segment
            model.load()
            await model.lookUpPlaces()
            guard model.loaded, reached(model) else { throw FixtureMissedState(wanted: wanted, got: model.stateName) }
            shell.present(.meals, fixture: MealsSheet(model: model, loads: false))
            return AnyView(RootScene(shell: shell))
        }
    }
}
#endif
