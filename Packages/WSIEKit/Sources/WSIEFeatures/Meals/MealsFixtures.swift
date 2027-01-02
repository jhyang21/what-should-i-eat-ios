#if DEBUG
import SwiftUI
import WSIEData
import WSIEServices

/// Meals' named states (docs/app-spec.md, 4.2). Each writes its rows to the
/// fixture store, opens the model (`resume()`), looks up its places, acts
/// on a row if it needs to, checks it, and shows it in the Meals sheet
/// over Decide. A failure state comes from the store's own fault hook, so
/// the model's real path runs; none sets the model's state by hand.
enum MealsFixtures {
    static let all: [FeatureFixture] = [
        meals("meals-saved", wanted: "saved meals, the first ones with places found", segment: .saved,
              write: { try saveMeals($0) }, reached: {
            $0.loaded && $0.saved.count == savedRows && $0.places.count == placedRows
        }),
        meals("meals-saved-long", wanted: "more saved meals than one page, one page built", segment: .saved,
              write: { try saveMeals($0, count: longRows, at: []) }, reached: {
            $0.loaded && $0.saved.count == longRows && $0.builtSaved.count == MealsWindow.rowsPerPage
        }),
        // Apple Maps places: the "Apple Maps" tag and the address, no rating.
        meals("meals-apple", wanted: "saved meals, the first ones with Apple places found", segment: .saved,
              write: { try saveMeals($0, at: PlaceFixtures.apple) }, reached: { showsApplePlaces($0) }),
        meals("meals-saved-empty", wanted: "saved, empty", segment: .saved, write: { _ in }, reached: {
            $0.loaded && $0.saved.isEmpty
        }),
        meals("meals-history", wanted: "history, pending, eaten and not eaten", segment: .history, write: { deps in
            var entries = try firstDishes(deps, count: historyEntries).map {
                try deps.store.history.record(dishId: $0, sessionId: nil, mode: .guided)
            }
            // The two oldest answered, one eaten and one not. The list shows
            // the newest first, so the question is on the first screen.
            try deps.store.history.confirm(entries.removeFirst().id, ate: false)
            try deps.store.history.confirm(entries.removeFirst().id, ate: true)
        }, reached: {
            $0.loaded && $0.history.map(\.confirmation) == [.pending, .pending, .eaten, .notEaten]
        }),
        meals("meals-history-empty", wanted: "history, empty", segment: .history, write: { _ in }, reached: {
            $0.loaded && $0.history.isEmpty
        }),
        // Both places asked for and neither found: dish-only rows (D9).
        meals("meals-offline", wanted: "saved meals, both places asked for, none found", segment: .saved, parts: {
            $0.placeLookup = FixturePlaceLookup(.failure(.unavailable))
        }, write: { try saveMeals($0) }, reached: {
            $0.loaded && $0.saved.count == savedRows && $0.places.isEmpty
                && ($0.deps.placeLookup as? FixturePlaceLookup)?.lookups.count == placedRows
        }),
        meals("meals-forget-confirm", wanted: "saved meals, Forget asked for the first", segment: .saved,
              write: { try saveMeals($0) }, act: { _, model in
            guard let first = model.saved.first else { return }
            model.askToForget(first.dishId)
        }, reached: {
            $0.saved.count == savedRows && $0.forgetting?.dishId == $0.saved.first?.dishId
        }),
        // Meals' first read throws: the error and "Try again", no rows. One
        // read only, armed once the shell is built, so Decide behind the
        // sheet reads as usual.
        meals("meals-load-failed", wanted: "the first read failed", segment: .saved,
              write: { try saveMeals($0) }, beforeOpen: { try faults($0).arm(.read) }, reached: {
            !$0.loaded && $0.loadFailed && $0.deps.store.faults?.thrown == 1
        }),
        // A read after a good first one throws: the rows stay under the error
        // line and its "Try again".
        meals("meals-reload-failed", wanted: "saved meals, the reload failed", segment: .saved,
              write: { try saveMeals($0) }, act: { deps, model in
            try faults(deps).arm(.read)
            model.load()
        }, reached: {
            $0.loaded && $0.loadFailed && $0.saved.count == savedRows && $0.places.count == placedRows
                && $0.deps.store.faults?.thrown == 1
        }),
        // The next write throws: Remove fails, the rows stay, one line says so.
        meals("meals-act-failed", wanted: "saved meals, Remove failed", segment: .saved,
              write: { try saveMeals($0) }, act: { deps, model in
            guard let first = model.saved.first else { return }
            try faults(deps).arm(.write)
            model.remove(first)
        }, reached: {
            $0.actFailure == .remove && $0.saved.count == savedRows && $0.places.count == placedRows
                && $0.deps.store.faults?.thrown == 1
        }),
    ]

    /// `FeatureFixtures.store`'s part: `meals-apple` at invented places, with
    /// Yelp off as in the first release, and dishes a noodle shop serves.
    static let store: [FeatureFixture] = [
        meals("store-meals-apple", wanted: "saved meals, Apple places found, one of them on the top row",
              segment: .saved, parts: { $0.asksYelp = false },
              write: { try saveMeals($0, dishes: storeDishes, at: storePlaces) },
              reached: { showsApplePlaces($0) && $0.saved.first?.place != nil }),
    ]

    /// Oldest first, as they are saved. The list shows the newest first, so
    /// the meal with no place comes last on the screen.
    private static let storeDishes = ["pad-thai", "pho-ga", "tonkotsu-ramen"]
    private static let storePlaces: [PlaceRef?] = [nil] + PlaceFixtures.storeApple.prefix(placedRows).map { $0.ref }

    private static func showsApplePlaces(_ model: MealsModel) -> Bool {
        model.loaded && model.saved.count == savedRows && model.places.count == placedRows
            && model.places.values.allSatisfy { model.placeLine($0) == .apple }
    }

    /// Rows in the saved-meal states (4.2: three, the first two with
    /// places) and in `meals-history` (four: two pending, one eaten, one
    /// not). Owner: branch C.
    private static let savedRows = 3
    private static let placedRows = 2
    private static let historyEntries = 4
    /// One more than a page, the fewest rows that make the list grow.
    private static let longRows = MealsWindow.rowsPerPage + 1

    /// `count` meals, the first `placedRows` at the first of `fixtures`.
    private static func saveMeals(
        _ deps: FeatureDependencies, count: Int = savedRows, at fixtures: [Place] = PlaceFixtures.yelp
    ) throws {
        try saveMeals(deps, dishes: try firstDishes(deps, count: count), at: fixtures.prefix(placedRows).map { $0.ref })
    }

    /// A meal for each of `dishes`, in turn, at the place of the same index;
    /// a dish past the last place has none.
    private static func saveMeals(_ deps: FeatureDependencies, dishes: [String], at places: [PlaceRef?]) throws {
        for (index, dish) in dishes.enumerated() {
            try deps.store.savedMeals.save(
                dishId: dish, place: places.indices.contains(index) ? places[index] : nil,
                sessionId: nil, mode: .guided)
        }
    }

    /// The fixture store's fault hook; fixture stores are in memory, so a
    /// missing hook fails the fixture rather than showing a working store.
    private static func faults(_ deps: FeatureDependencies) throws -> StoreFaults {
        guard let faults = deps.store.faults else {
            throw FixtureMissedState(wanted: "a store with a fault hook", got: "no fault hook")
        }
        return faults
    }

    /// The first `count` dish ids in catalogue order.
    private static func firstDishes(_ deps: FeatureDependencies, count: Int) throws -> [String] {
        let ids = deps.catalogue.dishes.prefix(count).map(\.id)
        guard ids.count == count else {
            throw FixtureMissedState(wanted: "\(count) dishes", got: "\(ids.count)")
        }
        return ids
    }

    /// A Meals fixture: fixture dependencies changed by `parts`; `write`
    /// fills the store before the shell is built, `beforeOpen` runs just
    /// before the model opens, and `act` once its places were looked up.
    /// Labels only, no trailing closures.
    private static func meals(
        _ name: String,
        wanted: String,
        segment: MealsSegment,
        parts change: @escaping (inout FixtureParts) -> Void = { _ in },
        write: @escaping (FeatureDependencies) throws -> Void,
        beforeOpen: @escaping (FeatureDependencies) throws -> Void = { _ in },
        act: @escaping (FeatureDependencies, MealsModel) throws -> Void = { _, _ in },
        reached: @escaping (MealsModel) -> Bool
    ) -> FeatureFixture {
        FeatureFixture(name, shell: {
            var parts = FixtureParts()
            change(&parts)
            let deps = try FeatureDependencies.fixture(parts)
            try write(deps)
            let shell = AppShell(fixture: deps)
            let model = MealsModel(deps: deps, router: shell.router, events: shell.events)
            model.segment = segment
            try beforeOpen(deps)
            await model.resume()
            await model.lookUpPlaces()
            try act(deps, model)
            guard reached(model) else { throw FixtureMissedState(wanted: wanted, got: model.stateName) }
            shell.present(.meals, fixture: MealsSheet(model: model, loads: false))
            return shell
        })
    }
}
#endif
