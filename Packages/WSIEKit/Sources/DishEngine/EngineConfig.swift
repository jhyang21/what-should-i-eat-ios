import DishCatalogue
import Foundation

/// Every tunable number in one place (spec section 3, "Tunable").
/// Defaults are the spec values; values the spec leaves open are marked.
public struct EngineConfig: Sendable, Hashable, Codable {
    // Answer model (spec section 2).
    /// Overrides each question's `reliability` when set.
    public var epsilon: Double?
    public var nu: Double = 0.15
    public var beta: Double = 0.5
    public var gamma: Double = 0.5
    /// Answer temperature in the update.
    public var tau: Double = 1

    // Prior (spec section 3).
    /// The popularity the prior reads for a dish below it, so a dish
    /// authored at popularity 0 stays rare instead of gone: the hard
    /// filter, not the prior, decides what is never shown.
    public var popularityFloor: Double = 1e-3
    public var alpha: Double = 0.5
    public var wDow: Double = 0.3
    /// dow(d) = share·slot(brunch) + (1 − share)·[price ≥ `dowTreatMinPrice`].
    public var dowBrunchShare: Double = 0.5
    public var dowTreatMinPrice: Int = 3
    public var wWeather: Double = 0.5
    public var lambdaRep: Double = 1.5
    /// Time constant, in days, of the decay in rep(d).
    public var repDecayDays: Double = 10
    /// A family repeat costs this share of a same-dish repeat.
    public var familyRepShare: Double = 0.5
    /// rep(d) × (1 − this) for a favourite.
    public var favouriteRepSoftening: Double = 0.6
    /// Time constant, in hours, of the passed-over penalty.
    public var shownDecayHours: Double = 12
    /// Weight of the penalty for dishes shown and not acted on.
    public var lambdaShown: Double = 0.5
    public var slotFloor: Double = 0.05
    public var slotBlendMinutes: Int = 45
    public var slots: [SlotWindow] = EngineConfig.defaultSlots
    public var seasonMonths: [String: [Int]] = EngineConfig.defaultSeasonMonths

    // Questions.
    public var secondsPair: Double = 2.0
    public var secondsTernary: Double = 2.5
    public var secondsMulti: Double = 4.0
    public var tieBand: Double = 0.05
    public var openerRepeatFactor: Double = 0.7
    public var cuisineGroups: Int = 4
    public var cuisineMinMass: Double = 0.03
    /// A plan whose EIG (bits) is at most this splits nothing and is never
    /// asked; it absorbs rounding of a zero gain.
    public var minQuestionGain: Double = 1e-9

    // Stop rule.
    public var minQuestions: Int = 2
    public var questionCap: Int = 6
    public var stopTopMass: Double = 0.35
    public var stopTopRatio: Double = 1.5
    public var stopDiverseMass: Double = 0.70
    public var stopMinScore: Double = 0.05

    // Alternatives and reasons.
    public var mmrLambda: Double = 0.7
    public var maxAltSimilarity: Double = 0.85
    public var alternatives: Int = 3
    /// At most this many alternatives are held-back dishes (spec section 3,
    /// "Held-back courses"). Owner: the engine spec; it changes only with
    /// that rule, and the sim's `heldBackViolations` gate reads it.
    public var heldBackAlternatives: Int = 1
    public var wildcardDays: Double = 30
    public var wildcardMinMatch: Double = 0.5
    public var citeMinMatch: Double = 0.6
    public var citeMax: Int = 2
    /// The context factor a reason cites is the one with the highest score:
    /// favourite, then the meal slot (fit × `reasonSlotScale`, cited only
    /// at fit ≥ `reasonSlotMinFit`), then "not had in a while".
    public var reasonFavouriteScore: Double = 1.0
    public var reasonSlotScale: Double = 0.9
    public var reasonSlotMinFit: Double = 0.6
    public var reasonWhileScore: Double = 0.7
    /// The smallest attribute gap a contrast line names;
    /// smaller gaps read "Same feel".
    public var contrastMinDelta: Int = 2
    public var similarity: SimilarityWeights = .standard

    // Refinement (spec section 5).
    public var notThisPenalty: Double = 1.0
    public var refineEpsilon: Double = 0.05
    /// Slope s of the refinement match.
    public var refineSlope: Double = 2.0
    public var refineWorseFactor: Double = 0.1
    /// η for "more like this".
    public var moreLikeEta: Double = 2.0
    public var moreLikeMaxSimilarity: Double = 0.95
    /// The attribute and direction of each directional refinement, keyed by
    /// `Refinement.Kind` raw value.
    public var refineAxes: [String: RefineAxis] = [
        "lighter": RefineAxis("rich", lower: true), "cheaper": RefineAxis("price", lower: true),
        "lessSpicy": RefineAxis("spice", lower: true), "warmer": RefineAxis("temp", lower: false),
    ]

    // Instant mode (spec section 4).
    public var instantTemperature: Double = 0.7
    public var instantTop: Int = 30
    public var instantRecentDishes: Int = 3
    public var instantFamilyHours: Double = 24

    // Learning (spec section 6).
    /// Time constant of e^(−age/90 days).
    public var decayDays: Double = 90
    public var signals: [String: Double] = [
        "confirmedEaten": 1.0, "saved": 0.8, "directions": 0.7, "accepted": 0.5, "rejected": -0.6, "impression": 0,
    ]
    public var n0: Double = 3
    /// An attribute value within this many points of its minimum is the
    /// "low" learning bucket, within it of the maximum "high", else "mid".
    public var attributeBucketWidth: Int = 1
    /// Weight of an impression in the θ̂ denominators; other events count 1.
    public var impressionWeight: Double = 0.1
    /// personal(d) takes the mean θ̂ within each feature group, then the
    /// weighted mean of those group means over the groups the dish has.
    public var personalGroupWeights: [String: Double] = ["cuisine": 0.4, "format": 0.2, "protein": 0.15, "attr": 0.25]
    public var wPersonalFeatures: Double = 1.0
    public var wPersonalDish: Double = 1.2
    public var personalClip: Double = 1.2
    public var rejectFeatureWeight: Double = 0.3
    public var historyMax: Int = 1000
    public var historyDays: Double = 365
    public var favouriteEaten: Int = 2
    /// A dish last eaten longer ago than this counts as
    /// "not had in a while" in reasons.
    public var whileDays: Double = 30

    public var text: ReasonText = .english

    public init() {}

    public static let `default` = EngineConfig()
}

public struct RefineAxis: Sendable, Hashable, Codable {
    public var attribute: String
    /// True when "better" means a lower value.
    public var lower: Bool

    public init(_ attribute: String, lower: Bool) {
        self.attribute = attribute
        self.lower = lower
    }
}

/// Reason and contrast templates. Copy, not rules: the engine fills them in.
public struct ReasonText: Sendable, Hashable, Codable {
    /// Joins two answer phrases: "warm and spicy".
    public var and: String
    /// Joins answers and a context phrase: "Warm and spicy, and {context}."
    public var answersThenContext: String
    public var slot: [String: String]
    /// `{day}` is filled with the weekday name.
    public var slotWithDay: [String: String]
    public var weekdays: [String]
    public var favourite: String
    public var notInAWhile: String
    public var fallback: String
    /// Contrast words per attribute: [lower, higher].
    public var contrast: [String: [String]]
    public var sameFeel: String
    /// `{word}` and `{dish}`: "Lighter than Tonkotsu ramen".
    public var refined: String
    public var moreLike: String

    public static let english = ReasonText(
        and: " and ",
        answersThenContext: ", and ",
        slot: [
            "breakfast": "good for breakfast", "brunch": "made for brunch", "lunch": "right for lunch",
            "afternoon": "good for the afternoon", "dinner": "right for dinner", "late": "good for late night",
        ],
        slotWithDay: [
            "breakfast": "good for a {day} breakfast", "brunch": "made for a {day} brunch",
            "lunch": "right for a {day} lunch", "afternoon": "good for a {day} afternoon",
            "dinner": "right for a {day} dinner", "late": "good for a late {day} night",
        ],
        weekdays: ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"],
        favourite: "one of your favourites",
        notInAWhile: "you haven't had it in a while",
        fallback: "A good match for right now",
        contrast: [
            "temp": ["Cooler", "Warmer"], "spice": ["Milder", "Spicier"], "rich": ["Lighter", "Richer"],
            "fresh": ["More cooked-down", "Fresher"], "familiar": ["More adventurous", "More familiar"],
            "speed": ["Slower, sit-down", "Quicker"], "comfort": ["Less heavy", "More comforting"],
            "price": ["Cheaper", "Pricier"],
        ],
        sameFeel: "Same feel",
        refined: "{word} than {dish}",
        moreLike: "More like {dish}"
    )
}
