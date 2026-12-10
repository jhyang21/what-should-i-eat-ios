import DishCatalogue
import Foundation

/// One entry of the app's append-only feedback log (spec section 6).
public struct HistoryEvent: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        case confirmedEaten, saved, directions, accepted, rejected, impression
    }

    public var dishId: String
    public var type: Kind
    public var timestamp: Date
    public var slot: String?
    public var mode: SessionMode

    public init(dishId: String, type: Kind, timestamp: Date, slot: String? = nil, mode: SessionMode = .guided) {
        self.dishId = dishId
        self.type = type
        self.timestamp = timestamp
        self.slot = slot
        self.mode = mode
    }

    /// The user went for the dish: it counts as a recent meal.
    var isTaken: Bool { type == .confirmedEaten || type == .accepted || type == .directions }
    /// Any action on the dish after it was shown.
    var isAction: Bool { type != .impression }
}

public enum SessionMode: String, Sendable, Hashable, Codable {
    case guided, instant
}

public enum Hemisphere: String, Sendable, Hashable, Codable {
    case north, south
}

/// Where the user is, as far as the engine cares: the hemisphere sets the
/// season. Unknown means northern.
public struct Region: Sendable, Hashable, Codable {
    public var hemisphere: Hemisphere

    public init(hemisphere: Hemisphere = .north) {
        self.hemisphere = hemisphere
    }

    public init(latitude: Double?) {
        hemisphere = (latitude ?? 0) < 0 ? .south : .north
    }
}

/// Everything a session needs from the app. The engine reads no clock and
/// no system RNG: `now` and `seed` come from here.
public struct SessionContext: Sendable, Hashable, Codable {
    public var restrictions: RestrictionSettings
    public var now: Date
    public var timeZone: TimeZone
    public var region: Region
    public var history: [HistoryEvent]
    public var seed: UInt64
    /// Outside temperature in °C. P0 always passes nil.
    public var temperatureC: Double?
    /// The first question of the previous session, for pacing.
    public var previousOpener: String?

    public init(restrictions: RestrictionSettings = .init(), now: Date, timeZone: TimeZone,
                region: Region = .init(), history: [HistoryEvent] = [], seed: UInt64,
                temperatureC: Double? = nil, previousOpener: String? = nil) {
        self.restrictions = restrictions
        self.now = now
        self.timeZone = timeZone
        self.region = region
        self.history = history
        self.seed = seed
        self.temperatureC = temperatureC
        self.previousOpener = previousOpener
    }
}

/// A meal slot's local window, in minutes after midnight. `end` before
/// `start` wraps past midnight.
public struct SlotWindow: Sendable, Hashable, Codable {
    public var id: String
    public var start: Int
    public var end: Int
    public var weekendOnly: Bool

    public init(_ id: String, _ start: Int, _ end: Int, weekendOnly: Bool = false) {
        self.id = id
        self.start = start
        self.end = end
        self.weekendOnly = weekendOnly
    }
}

extension EngineConfig {
    /// Spec section 3: breakfast 05–10, brunch 10–12 (weekends), lunch
    /// 11–14:30, afternoon 14:30–17, dinner 17–21:30, late 21:30–05.
    public static let defaultSlots: [SlotWindow] = [
        SlotWindow("breakfast", 5 * 60, 10 * 60),
        SlotWindow("brunch", 10 * 60, 12 * 60, weekendOnly: true),
        SlotWindow("lunch", 11 * 60, 14 * 60 + 30),
        SlotWindow("afternoon", 14 * 60 + 30, 17 * 60),
        SlotWindow("dinner", 17 * 60, 21 * 60 + 30),
        SlotWindow("late", 21 * 60 + 30, 5 * 60),
    ]

    /// Northern-hemisphere months per season; the south shifts by six.
    public static let defaultSeasonMonths: [String: [Int]] = [
        "spring": [3, 4, 5], "summer": [6, 7, 8], "autumn": [9, 10, 11], "winter": [12, 1, 2],
    ]
}
