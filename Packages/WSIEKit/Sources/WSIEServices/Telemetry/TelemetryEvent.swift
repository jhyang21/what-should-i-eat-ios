import Foundation
import WSIEData

/// The event types `wsie_event` accepts (`EVENT_TYPES` in its `index.ts`).
public enum TelemetryEventType: String, Sendable, Hashable, CaseIterable, Encodable {
    case sessionStarted = "session_started"
    case questionAnswered = "question_answered"
    case dishShown = "dish_shown"
    case dishAccepted = "dish_accepted"
    case dishRejected = "dish_rejected"
    case dishRefined = "dish_refined"
    case guidedCompleted = "guided_completed"
    case guidedAbandoned = "guided_abandoned"
    case placesShown = "places_shown"
    case placeOpened = "place_opened"
    case directionsOpened = "directions_opened"
    case mealSaved = "meal_saved"
    case mealConfirmed = "meal_confirmed"

    /// The server's metric views split these by mode (`MODE_REQUIRED`).
    var requiresMode: Bool { self == .dishShown || self == .dishAccepted }
}

/// How the dish was picked.
public enum TelemetryMode: String, Sendable, Hashable, CaseIterable, Encodable {
    case guided
    case instant
}

/// One product metric. The type holds only enums, bounded integers, a
/// timestamp and a `CatalogueDishID`: there is no field for a location, a
/// place, a search term or any text, so none can be sent.
///
/// The init checks every rule `wsie_event` checks and returns nil on a
/// break, because the server refuses a whole batch for one bad event.
public struct TelemetryEvent: Sendable, Hashable, Encodable {
    public let type: TelemetryEventType
    public private(set) var timestamp: Date
    public let dishID: CatalogueDishID?
    public let mode: TelemetryMode?
    /// A duration in milliseconds, 0–86,400,000.
    public let milliseconds: Int?
    /// Questions asked so far, 0–50.
    public let questions: Int?
    /// The ladder rung places came from, 0 to `DishSearch.maxRungs - 1`.
    public let rung: Int?
    public let source: PlaceSource?
    /// First dish of the session; `dish_shown` only.
    public let first: Bool?

    /// `source` values the server stores.
    public static let allowedSources: Set<PlaceSource> = [.yelp, .apple]
    /// The server's bound on `milliseconds`; callers clamp to it.
    public static let maxMilliseconds = 86_400_000
    static let maxQuestions = 50
    /// The server's rung bound; both follow the four-term ladder.
    static let maxRung = DishSearch.maxRungs - 1

    public init?(
        _ type: TelemetryEventType,
        at timestamp: Date,
        dishID: CatalogueDishID? = nil,
        mode: TelemetryMode? = nil,
        milliseconds: Int? = nil,
        questions: Int? = nil,
        rung: Int? = nil,
        source: PlaceSource? = nil,
        first: Bool? = nil
    ) {
        if type.requiresMode && mode == nil { return nil }
        if let milliseconds, !(0...Self.maxMilliseconds).contains(milliseconds) { return nil }
        if let questions, !(0...Self.maxQuestions).contains(questions) { return nil }
        if let rung, !(0...Self.maxRung).contains(rung) { return nil }
        if let source, !Self.allowedSources.contains(source) { return nil }
        if first != nil && type != .dishShown { return nil }
        self.type = type
        self.timestamp = timestamp
        self.dishID = dishID
        self.mode = mode
        self.milliseconds = milliseconds
        self.questions = questions
        self.rung = rung
        self.source = source
        self.first = first
    }

    enum CodingKeys: String, CodingKey {
        case type, ts, dishId, mode, ms, questions, rung, source, first
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encode(Self.timestampString(timestamp), forKey: .ts)
        try container.encodeIfPresent(dishID?.value, forKey: .dishId)
        try container.encodeIfPresent(mode, forKey: .mode)
        try container.encodeIfPresent(milliseconds, forKey: .ms)
        try container.encodeIfPresent(questions, forKey: .questions)
        try container.encodeIfPresent(rung, forKey: .rung)
        try container.encodeIfPresent(source?.rawValue, forKey: .source)
        try container.encodeIfPresent(first, forKey: .first)
    }

    /// The same event, its time moved back to `limit` if it was later.
    func clamped(notAfter limit: Date) -> TelemetryEvent {
        var copy = self
        copy.timestamp = min(timestamp, limit)
        return copy
    }

    /// UTC, millisecond precision, `Z`: "2026-12-10T18:04:05.123Z", the form
    /// the server's `TS_PATTERN` takes. The style writes exactly three
    /// fraction digits, rounded to the millisecond (see docs/compile-risk.md).
    static func timestampString(_ date: Date) -> String {
        date.formatted(
            Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .gmt)
        )
    }
}
