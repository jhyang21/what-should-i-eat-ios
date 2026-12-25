import DishEngine
import Foundation

/// What `DecideModel.rebuild()` needs besides the acts and the live
/// start's mark to remake a session (docs/app-spec.md, 2.5). Never the
/// context itself: restrictions and custom text are read fresh on every
/// rebuild (D15), and the event log through the mark, as the live start
/// read it. The mark is not here: the store keeps its one copy in the
/// snapshot row and hands it back on load.
struct SessionStart: Codable, Hashable {
    /// "Help me choose" is guided, "Just tell me" instant. The engine's own
    /// mode stays guided when "Just tell me" changes nothing, so events
    /// read this one.
    let mode: SessionMode
    let seed: UInt64
    /// Read before this session stored its own opener.
    let previousOpener: String?
    let timeZoneId: String
    let temperatureC: Double?
}

/// The bytes Decide keeps in `sessionSnapshot` (2.5, "Snapshot"). No
/// encoded `Session`, context, history or restriction text.
struct DecideSnapshot: Codable, Equatable {
    /// Bumped on any change to these fields once a build has shipped with
    /// them; a snapshot of another version is dropped, as the telemetry
    /// queue does. Still 1: no build has shipped a snapshot, so a
    /// changed field makes only a developer's own snapshot unreadable, and
    /// that one is dropped too (2.5).
    static let currentVersion = 1

    let version: Int
    let start: SessionStart
    /// Every act in the order made, dropped ones too (2.5, step 4).
    let acts: [SessionAction]
    /// For each act, whether it changed the session when made. A rebuild
    /// shows its notice only when one of these no longer applies.
    let appliedLive: [Bool]
    let sessionId: String
    /// Dish ids already logged as impressions, so a relaunch does not log
    /// them twice.
    let impressions: [String]
    /// Dish ids already sent as `dish_shown`, so a relaunch neither sends
    /// one twice nor marks a later one `first`.
    let primaries: [String]
    /// Whether the session has sent `guided_completed`, so a relaunch does
    /// not send it again.
    let sentGuidedCompleted: Bool
}
