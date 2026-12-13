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
    /// Built from `DishPick.search`.
    let search: DishSearch
    /// The history entry "I'm having this" made; Directions attaches to it.
    let historyEntryId: MealHistoryEntry.ID
    let sessionId: String
    let mode: SessionMode

    var id: MealHistoryEntry.ID { historyEntryId }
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
