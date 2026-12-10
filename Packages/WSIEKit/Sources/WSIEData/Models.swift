import DishEngine
import Foundation

/// A place, by reference only. Yelp terms allow keeping the business id;
/// everything shown about the place is fetched again when online.
public struct PlaceRef: Sendable, Hashable, Codable {
    public enum Provider: String, Sendable, Hashable, Codable, CaseIterable {
        case yelp, apple
    }

    public var provider: Provider
    /// The Yelp business id, or the Apple Maps place id.
    public var id: String

    public init(provider: Provider, id: String) {
        self.provider = provider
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
