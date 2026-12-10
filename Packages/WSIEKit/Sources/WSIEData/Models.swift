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
        guard !Self.isBlank(source.rawValue), !Self.isBlank(id) else {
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

    private static func isBlank(_ text: String) -> Bool {
        text.allSatisfy(\.isWhitespace)
    }
}

public struct SavedMeal: Sendable, Hashable, Identifiable {
    /// The row's `uid`: stable for the life of the meal, across launches
    /// and (later) devices.
    public let id: String
    public let dishId: String
    public let place: PlaceRef?
    /// The user's own words. Never provider text.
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

/// How much of the event log to keep, taken from the `EngineConfig` the app
/// gives the engine, so the store keeps exactly what the engine reads
/// (spec section 6).
struct EventRetention: Sendable, Hashable {
    /// `EngineConfig.historyMax`: the most events stored and read.
    let maxEvents: Int
    /// `EngineConfig.historyDays`: older events are not read, and
    /// `TasteEventRepository.pruneExpired` deletes them.
    let maxAgeDays: Double
    /// Raw values of the kinds whose `EngineConfig.signals` weight is zero
    /// (today only `impression`). The count cap drops these first. A kind
    /// this build does not know counts as a signal and is kept.
    let zeroSignalKinds: [String]

    /// How far the clock may read past the newest stored event before
    /// `pruneExpired` refuses to run. A clock set years ahead would
    /// otherwise delete the whole log by age. Refusing costs nothing: the
    /// read filter already hides old events and the count cap bounds the
    /// size. Seven days covers a weekly user. Owner: data layer; revisit
    /// if a sync brings a trusted server time.
    static let pruneClockToleranceDays: Double = 7

    init(config: EngineConfig) {
        maxEvents = config.historyMax
        maxAgeDays = config.historyDays
        // Learning reads `signals[kind] ?? 0`, so a missing weight is zero.
        zeroSignalKinds = TasteEventRepository.knownKinds.filter { (config.signals[$0] ?? 0) == 0 }
    }

    /// The oldest timestamp kept at `now`, in seconds since 1970.
    func cutoff(_ now: Date) -> Double {
        now.timeIntervalSince1970 - maxAgeDays * 86_400
    }
}
