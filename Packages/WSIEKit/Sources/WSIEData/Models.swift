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

    public init(source: PlaceSource, id: String) {
        self.source = source
        self.id = id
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

/// How much of the event log to keep. The defaults match what the engine
/// reads (spec section 6: at most 1,000 events or one year).
public struct EventRetention: Sendable, Hashable {
    public var maxEvents: Int
    public var maxAgeDays: Double

    public init(maxEvents: Int, maxAgeDays: Double) {
        self.maxEvents = maxEvents
        self.maxAgeDays = maxAgeDays
    }

    public init(config: EngineConfig = .default) {
        self.init(maxEvents: config.historyMax, maxAgeDays: config.historyDays)
    }

    /// The oldest timestamp kept at `now`, in seconds since 1970.
    func cutoff(_ now: Date) -> Double {
        now.timeIntervalSince1970 - maxAgeDays * 86_400
    }
}
