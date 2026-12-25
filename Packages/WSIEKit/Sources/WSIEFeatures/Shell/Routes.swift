import DishCatalogue
import DishEngine
import WSIEData
import WSIEServices

// Routes as values (docs/app-spec.md, 1.2). Shell-owned: an area that needs
// a new route asks the lead (3.2). `nonisolated` so the `Identifiable` and
// `Hashable` conformances hold off the main actor too, as SwiftUI's
// `sheet(item:)` and `fullScreenCover(item:)` expect.

/// What the root shows over Decide. One at a time.
nonisolated enum AppSheet: Hashable, Identifiable, Sendable {
    case meals
    case settings
    case restrictions(RestrictionsEntry)

    var id: Self { self }
}

/// Where the Restrictions sheet was opened from.
nonisolated enum RestrictionsEntry: Hashable, Sendable {
    case settings
    case firstLaunch
    case noDishes
}

/// Nearby, over the reveal. Made only by "I'm having this" (D12).
nonisolated struct NearbyRoute: Hashable, Identifiable, Sendable {
    let dishId: String
    /// For titles ("No Thai basil chicken nearby.").
    let dishName: String
    /// The dish's search terms and the active restrictions' diet words.
    let search: DishSearch
    /// The history entry "I'm having this" made; Directions attaches to it.
    let historyEntryId: MealHistoryEntry.ID
    let sessionId: String
    let mode: SessionMode
    /// The live start the reveal came from; binds the Nearby slot's save
    /// to it.
    let historyMark: HistoryMark

    var id: MealHistoryEntry.ID { historyEntryId }
}

extension NearbyRoute {
    /// The route "I'm having this" opens for `dish` once it has recorded
    /// `entry` (D12). `qualifiers` are the active restrictions' diet search
    /// words (`DishPick.search.qualifiers`); `DishSearch` takes them apart
    /// from the dish's own terms.
    init(dish: Dish, qualifiers: [String], entry: MealHistoryEntry, sessionId: String, mode: SessionMode,
         historyMark: HistoryMark) {
        let terms = dish.search
        self.init(
            dishId: dish.id, dishName: dish.name,
            search: DishSearch(term: terms.term, alt: terms.alt, fallback: terms.fallback, qualifiers: qualifiers),
            historyEntryId: entry.id, sessionId: sessionId, mode: mode, historyMark: historyMark)
    }
}

/// Sheets inside Nearby.
nonisolated enum NearbySheet: Hashable, Identifiable, Sendable {
    case typePlace

    var id: Self { self }
}

/// Sheets inside Settings.
nonisolated enum SettingsSheet: Hashable, Identifiable, Sendable {
    case acknowledgements

    var id: Self { self }
}
