import Observation
import WSIEData

enum MealsSegment: Hashable {
    case saved
    case history
}

/// The Meals sheet's model (docs/app-spec.md, 2.2). Phase 8 placeholder
/// (owner: branch C, which replaces the bodies): it reads the real store,
/// with no place names yet (G3: `places` fills from `placeLookup` once
/// services PR 2a lands it).
@Observable
final class MealsModel {
    var segment: MealsSegment = .saved
    var saved: [SavedMeal] = []
    var history: [MealHistoryEntry] = []
    let deps: FeatureDependencies
    let router: AppRouter
    let events: StoreEvents

    init(deps: FeatureDependencies, router: AppRouter, events: StoreEvents) {
        self.deps = deps
        self.router = router
        self.events = events
    }

    func load() throws {
        saved = try deps.store.savedMeals.all()
        history = try deps.store.history.all()
    }

    /// The heading the placeholder shows: the segment and its rows.
    var stateName: String {
        switch segment {
        case .saved: saved.isEmpty ? "saved, empty" : "saved, \(saved.count) meals"
        case .history: history.isEmpty ? "history, empty" : "history, \(history.count) entries"
        }
    }
}
