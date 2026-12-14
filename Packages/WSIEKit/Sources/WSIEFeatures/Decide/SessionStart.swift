import DishEngine
import Foundation
import WSIEData

/// What `DecideModel.rebuild()` needs besides the acts to remake a session
/// (docs/app-spec.md, 2.5). Never the context itself: restrictions and
/// custom text are read fresh on every rebuild (D15), and the event log
/// through `historyMark`, as the live start read it.
struct SessionStart: Codable, Hashable {
    /// From `DataStore.startSession`: the store clock at the start
    /// (`startedAt`, the session's `now`) and where the event log stood.
    /// Its keys are part of the snapshot format.
    let historyMark: HistoryMark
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
    /// queue does. Still 1: no build has shipped a snapshot, so the move
    /// from `startedAt` to `historyMark` changed no stored bytes (2.5).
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
}
