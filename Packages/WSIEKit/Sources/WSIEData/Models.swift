import DishEngine
import Foundation

/// Who a place came from. Open, like the database's enum columns: a source
/// this build does not know (written by a newer build, or a provider added
/// later) is kept and round-trips unchanged. The raw value is stored in
/// `place_provider` and must never change for a shipped source.
public struct PlaceSource: RawRepresentable, Sendable, Hashable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// Encodes as the bare string, so JSON reads `"yelp"`, not an object.
    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { rawValue }

    /// Yelp, through the `wsie_nearby` edge function.
    public static let yelp = PlaceSource("yelp")
    /// Apple Maps, through MapKit.
    public static let apple = PlaceSource("apple")
}

/// The only part of a place the app may keep: who it came from and their id
/// for it (a Yelp business id or an Apple Maps place id). Yelp terms allow
/// storing business ids; everything shown about the place is fetched again.
/// The one definition for every layer; services and features import it.
public struct PlaceRef: Sendable, Hashable, Codable {
    public let source: PlaceSource
    public let id: String

    /// A source or id that is empty or only spaces.
    public struct Invalid: Error, Hashable {
        public let source: String
        public let id: String
    }

    /// Throws `Invalid` when either part is blank, so a half place never
    /// reaches the store or a lookup. JSON decoding runs the same check.
    public init(source: PlaceSource, id: String) throws {
        guard !TextShape.isBlank(source.rawValue), !TextShape.isBlank(id) else {
            throw Invalid(source: source.rawValue, id: id)
        }
        self.source = source
        self.id = id
    }

    private enum CodingKeys: String, CodingKey {
        case source, id
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(source: container.decode(PlaceSource.self, forKey: .source),
                      id: container.decode(String.self, forKey: .id))
    }
}

public struct SavedMeal: Sendable, Hashable, Identifiable {
    /// The row's `uid`: stable for the life of the meal, across launches
    /// and (later) devices.
    public let id: String
    public let dishId: String
    public let place: PlaceRef?
    /// The user's own words, never provider text: a features-layer rule
    /// with no data-layer check (see `Schema`'s Yelp terms note).
    public let note: String?
    public let savedAt: Date
}

/// The answer to "Did you eat it?".
public enum MealConfirmation: String, Sendable, Hashable, Codable, CaseIterable {
    case pending, eaten, notEaten
}

public struct MealHistoryEntry: Sendable, Hashable, Identifiable {
    /// The row's `uid`, as for `SavedMeal.id`.
    public let id: String
    public let dishId: String
    /// When the user tapped "I'm having this".
    public let chosenAt: Date
    public let sessionId: String?
    public let mode: SessionMode
    public let slot: String?
    public let place: PlaceRef?
    public let confirmation: MealConfirmation
    public let confirmedAt: Date?
}

/// A session's engine input and the live start it reads as of, as one
/// value: the only way to get a context from the store
/// (`DataStore.startSession`, `DataStore.sessionInput(asOf:...)`), so no
/// caller holds a session's context without its mark (app-spec 2.5).
/// Keep the whole value for the session's life and drop it whole.
public struct SessionInput: Sendable, Hashable {
    /// What the engine starts from. A `var` so a rebuild can put back the
    /// opener its live start read (app-spec 2.5, step 2).
    public var context: SessionContext
    /// The live start: every rebuild reads through it and every save
    /// names it.
    public let mark: HistoryMark
}

/// Where the event log stood when a session started live
/// (`DataStore.startSession`). Every rebuild of the session reads its
/// history through the mark (`DataStore.sessionInput(asOf:...)`), so it
/// gets exactly the events the live start got (app-spec 2.5).
///
/// The mark also names its session to the snapshot saves: only the newest
/// live start's mark may save (`SessionSnapshotRepository.save`).
///
/// The features layer keeps it in the session snapshot. The snapshot stays
/// on this device (a sync never copies it), so the event id never leaves
/// the device; every field but `startedAt` is internal to WSIEData. Its
/// coding is part of the snapshot format, pinned by
/// `EngineInputTests.historyMarkCoding`.
public struct HistoryMark: Codable, Sendable, Hashable {
    /// The store clock at the live start: the session's `now`.
    public let startedAt: Date
    /// The largest `taste_event.id` at the live start, 0 for an empty log.
    /// Ids are never reused (`AUTOINCREMENT`), so every event written later
    /// has a larger one, whatever its timestamp.
    let lastEventId: Int64
    /// `settings.live_start_seq` after this start: the count of live starts
    /// (and wipes) so far. A save names it, and only the newest is taken.
    let startSeq: Int64
    /// `EventRetention.readRule` of the build that started the session. The
    /// read through the mark is the live read only under the same rule.
    let readRule: String

    public enum RebuildError: Error, Equatable {
        /// This build reads the log by another rule (retention, known kinds
        /// or modes) than the build that started the session: a rebuild
        /// could not read what the start read, so the caller starts fresh.
        case readRuleChanged
    }
}

extension HistoryMark {
    /// A mark that names no live start, for fixtures and tests that need a
    /// route or a session without running one (a live start would clear
    /// any snapshot they seeded). A save under it throws `endedSession` and
    /// a rebuild through it throws `readRuleChanged`, since the start count
    /// is never negative and no build's read rule is empty. Shipped code
    /// never makes one: it takes its mark from the data store's session
    /// start, `DataStore.startSession`, and so does a test that needs a
    /// save or a rebuild to succeed. `package`, so the app target cannot
    /// reach it, and `scripts/lint_design.py` allows it only in
    /// `*Fixtures.swift` and test targets.
    package static func unbound(startedAt: Date) -> HistoryMark {
        HistoryMark(startedAt: startedAt, lastEventId: 0, startSeq: -1, readRule: "")
    }
}

extension HistoryMark {
    enum CodingKeys: String, CodingKey {
        case startedAt, lastEventId, startSeq, readRule
    }

    /// `startedAt` is coded as seconds since 2001 (`Date`'s own value), not
    /// through the coder's date strategy: a lossy strategy (ISO 8601 with
    /// whole seconds) would move the start and change the read.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        startedAt = Date(timeIntervalSinceReferenceDate: try container.decode(Double.self, forKey: .startedAt))
        lastEventId = try container.decode(Int64.self, forKey: .lastEventId)
        startSeq = try container.decode(Int64.self, forKey: .startSeq)
        readRule = try container.decode(String.self, forKey: .readRule)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(startedAt.timeIntervalSinceReferenceDate, forKey: .startedAt)
        try container.encode(lastEventId, forKey: .lastEventId)
        try container.encode(startSeq, forKey: .startSeq)
        try container.encode(readRule, forKey: .readRule)
    }
}

/// How much of the event log to keep, taken from the `EngineConfig` the app
/// gives the engine, so the store keeps exactly what the engine reads
/// (spec section 6).
struct EventRetention: Sendable, Hashable {
    /// `EngineConfig.historyMax`: the most events read, and the most a
    /// live start keeps (`TasteEventRepository.capCount`).
    let maxEvents: Int
    /// `EngineConfig.historyDays`: older events are not read, and
    /// `TasteEventRepository.pruneExpired` deletes them.
    let maxAgeDays: Double
    /// Raw values of the kinds whose `EngineConfig.signals` weight is zero
    /// (today only `impression`). The count cap drops these first. A kind
    /// this build does not know counts as a signal and is kept.
    let zeroSignalKinds: [String]

    /// How many distinct days with recorded events must fall after an
    /// event's expiry before `pruneExpired` may delete it.
    ///
    /// Why: one session under a clock set a year ahead would otherwise make
    /// the whole log look expired and delete it. One wrong session gives one
    /// day of evidence, so nothing goes; a clock that stays wrong for three
    /// separate days is taken as the time. Waiting costs nothing: reads keep
    /// the age window, so expired events never reach the engine, and the
    /// count cap bounds the size at each live start. Owner: data layer.
    /// Removal condition: none; this is the rule, not a stopgap.
    static let pruneEvidenceDays = 3

    init(config: EngineConfig) {
        maxEvents = config.historyMax
        maxAgeDays = config.historyDays
        // Learning reads `signals[kind] ?? 0`, so a missing weight is zero.
        zeroSignalKinds = TasteEventRepository.knownKinds.filter { (config.signals[$0] ?? 0) == 0 }
    }

    /// Everything the read through a mark depends on, as text: two builds
    /// with the same rule read the same events through the same mark.
    var readRule: String {
        "max=\(maxEvents);days=\(maxAgeDays);kinds=\(TasteEventRepository.knownKinds.joined(separator: ","))"
            + ";modes=\(TasteEventRepository.knownModes.joined(separator: ","))"
    }

    /// The oldest timestamp kept at `now`, in seconds since 1970.
    func cutoff(_ now: Date) -> Double {
        now.timeIntervalSince1970 - maxAgeDays * 86_400
    }

    /// The UTC day number of `time`: whole days since 1970. A UTC day, not a
    /// local one: the rule needs distinct days, not the user's calendar, and
    /// a time zone would be one more input that a trip or a setting can
    /// change.
    static func day(_ time: Date) -> Int64 {
        Int64((time.timeIntervalSince1970 / 86_400).rounded(.down))
    }

    /// The first instant of a UTC day number.
    static func start(ofDay day: Int64) -> Date {
        Date(timeIntervalSince1970: Double(day) * 86_400)
    }
}
