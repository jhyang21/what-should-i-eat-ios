import Observation
import WSIEData
import WSIEServices

enum MealsSegment: Hashable {
    case saved
    case history
}

/// The Meals sheet's model (docs/app-spec.md, 2.2). Phase 8 placeholder
/// (owner: branch C, which replaces the bodies): it reads the real store
/// and looks up each saved place with the real `placeLookup`.
@Observable
final class MealsModel {
    var segment: MealsSegment = .saved
    var saved: [SavedMeal] = []
    var history: [MealHistoryEntry] = []
    /// Saved meals' places by ref, from `deps.placeLookup` (D9). A ref with
    /// no entry shows a dish-only row: the lookup answered nil or threw.
    /// The placeholder keeps the lookup's `Place`; branch C's rows take
    /// what they show from it.
    var places: [PlaceRef: Place] = [:]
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

    /// Drops places no saved meal names any more, then asks the lookup
    /// once for each saved place not found yet. Stops once its task is
    /// cancelled (the sheet closed, or "Delete everything" began): no
    /// further ref is asked for.
    func lookUpPlaces() async {
        let refs = saved.compactMap(\.place)
        places = places.filter { refs.contains($0.key) }
        var asked = Set<PlaceRef>()
        for ref in refs {
            guard !Task.isCancelled else { return }
            guard places[ref] == nil, asked.insert(ref).inserted else { continue }
            if let place = try? await deps.placeLookup.place(ref) { places[ref] = place }
        }
    }

    /// The heading the placeholder shows: the segment and its rows.
    var stateName: String {
        switch segment {
        case .saved: saved.isEmpty ? "saved, empty" : "saved, \(saved.count) meals, \(places.count) places found"
        case .history: history.isEmpty ? "history, empty" : "history, \(history.count) entries"
        }
    }
}
