import Observation

/// What the root shows over Decide: one sheet, or the Nearby cover
/// (docs/app-spec.md, 1.2). Areas move between screens only through these
/// methods and never set another area's state. `RootScene` alone binds the
/// two properties, so a swipe-down clears them.
@Observable
final class AppRouter {
    var sheet: AppSheet?
    var nearby: NearbyRoute? {
        didSet {
            if nearby != oldValue { nearbyChanged?(nearby) }
        }
    }

    /// The shell's: told each time the cover opens, closes or moves to
    /// another route, by whatever path, so Nearby's slot (2.5) follows the
    /// cover.
    @ObservationIgnored var nearbyChanged: (@MainActor (NearbyRoute?) -> Void)?

    /// Opens Nearby over the reveal. Closes any sheet first: Nearby comes
    /// only from Decide (D12).
    func openNearby(_ route: NearbyRoute) {
        sheet = nil
        nearby = route
    }

    func closeNearby() {
        nearby = nil
    }

    /// Shows `sheet`, in place of any sheet already up (Settings hands over
    /// to Restrictions this way), and closes Nearby. So Settings never
    /// opens over Nearby, and Nearby's search has stopped before "Delete
    /// everything" can start (2.1).
    func present(_ sheet: AppSheet) {
        nearby = nil
        self.sheet = sheet
    }

    func dismissSheet() {
        sheet = nil
    }
}
