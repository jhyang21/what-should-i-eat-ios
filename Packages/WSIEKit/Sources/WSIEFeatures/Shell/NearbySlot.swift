import Foundation
import WSIEData

/// Nearby's slot as the shell stores it (docs/app-spec.md, 2.5, "Nearby's
/// slot"): Nearby's own value, with the route it belongs to, so a relaunch
/// reopens the cover only over the same reveal. The bytes go to
/// `SessionSnapshotRepository.saveNearby` as JSON.
///
/// `version` guards B's value only. A field added here must not be
/// optional, so bytes saved before it fail to decode and are dropped.
nonisolated struct NearbySlot: Codable, Equatable, Sendable {
    /// `NearbySaved.version` when this was saved.
    let version: Int
    let sessionId: String
    let historyEntryId: MealHistoryEntry.ID
    let dishId: String
    let saved: NearbySaved

    init(route: NearbyRoute, saved: NearbySaved) {
        version = NearbySaved.version
        sessionId = route.sessionId
        historyEntryId = route.historyEntryId
        dishId = route.dishId
        self.saved = saved
    }

    func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    /// The slot in `data`, or nil when it does not decode or is from
    /// another version, even one whose fields happen to decode.
    static func decoded(_ data: Data) -> NearbySlot? {
        guard let slot = try? JSONDecoder().decode(NearbySlot.self, from: data),
              slot.version == NearbySaved.version
        else { return nil }
        return slot
    }

    /// True when `route` is the reveal this slot was saved over.
    func belongs(to route: NearbyRoute) -> Bool {
        route.historyEntryId == historyEntryId && route.sessionId == sessionId && route.dishId == dishId
    }
}
