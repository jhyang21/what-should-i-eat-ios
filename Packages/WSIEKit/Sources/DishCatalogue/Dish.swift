import Foundation

/// One dish as authored in `Catalogue/dishes/<cuisine>.json` (spec section 1).
/// Diet facts are not fields: they are derived from `ingredients`.
public struct Dish: Codable, Sendable, Hashable, Identifiable {
    public struct Adaptation: Codable, Sendable, Hashable {
        public let remove: String
        public let note: String
    }

    public struct SearchTerms: Codable, Sendable, Hashable {
        public let term: String
        public let alt: [String]
        public let fallback: String
    }

    /// The engine reads only `status`. The file's other review keys
    /// (commit, fingerprint, allergenReview, panel) are checker-only: the
    /// lint checks them on the raw JSON, and the bundle drops them.
    public struct Review: Codable, Sendable, Hashable {
        public let status: String
    }

    public let id: String
    public let name: String
    public let aliases: [String]
    public let cuisines: [String]
    public let course: String
    public let format: String
    public let slots: [String: Double]
    public let attr: [String: Int]
    public let textures: [String]
    public let proteins: [String]
    public let seasons: [String: Double]?
    public let popularity: Double
    public let availability: Int
    public let ingredients: [String]
    public let mayContain: [String]
    /// Classes reached through shared equipment. The lint requires the key;
    /// decoding treats a missing key as empty. Whether it becomes
    /// non-optional is an open item (engine-spec, "Record-shape port").
    public let crossContact: [String]?
    /// Ingredients some kitchens add. Their classes and their own
    /// `mayContain` count as the dish's `mayContain`. Optional in the files.
    public let sometimes: [String]?
    public let adaptable: [Adaptation]
    public let absentChecked: [String]
    public let claims: [String]
    public let search: SearchTerms
    public let imageKey: String
    public let blurb: String
    public let review: Review

    public var isApproved: Bool { review.status == "approved" }

    /// The family used by repetition rules: first cuisine plus format.
    public var family: String { (cuisines.first ?? "") + "/" + format }
}

/// A match expression from `questions.json` (see `questions.README.md`).
public indirect enum MatchExpr: Codable, Sendable, Hashable {
    case attr(String, [Double])
    case inField(field: String, values: [String], hit: Double, miss: Double)
    case mean([MatchExpr])
    case min([MatchExpr])
    case max([MatchExpr])
    case not(MatchExpr)
    case const(Double)

    private enum Keys: String, CodingKey {
        case attr, table
        case inField = "in"
        case values, hit, miss, mean, min, max, not, const
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        if let a = try c.decodeIfPresent(String.self, forKey: .attr) {
            self = .attr(a, try c.decode([Double].self, forKey: .table))
        } else if let f = try c.decodeIfPresent(String.self, forKey: .inField) {
            self = .inField(field: f, values: try c.decode([String].self, forKey: .values),
                            hit: try c.decode(Double.self, forKey: .hit), miss: try c.decode(Double.self, forKey: .miss))
        } else if let xs = try c.decodeIfPresent([MatchExpr].self, forKey: .mean) {
            self = .mean(xs)
        } else if let xs = try c.decodeIfPresent([MatchExpr].self, forKey: .min) {
            self = .min(xs)
        } else if let xs = try c.decodeIfPresent([MatchExpr].self, forKey: .max) {
            self = .max(xs)
        } else if let x = try c.decodeIfPresent(MatchExpr.self, forKey: .not) {
            self = .not(x)
        } else if let v = try c.decodeIfPresent(Double.self, forKey: .const) {
            self = .const(v)
        } else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown match shape"))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case let .attr(a, t): try c.encode(a, forKey: .attr); try c.encode(t, forKey: .table)
        case let .inField(f, v, h, m):
            try c.encode(f, forKey: .inField); try c.encode(v, forKey: .values)
            try c.encode(h, forKey: .hit); try c.encode(m, forKey: .miss)
        case let .mean(xs): try c.encode(xs, forKey: .mean)
        case let .min(xs): try c.encode(xs, forKey: .min)
        case let .max(xs): try c.encode(xs, forKey: .max)
        case let .not(x): try c.encode(x, forKey: .not)
        case let .const(v): try c.encode(v, forKey: .const)
        }
    }

    /// m(d) in [0, 1]. `families` maps cuisine id to family id.
    public func evaluate(_ d: Dish, families: [String: String]) -> Double {
        switch self {
        case let .attr(a, table):
            let v = d.attr[a] ?? 0
            return table.indices.contains(v) ? table[v] : 0
        case let .inField(field, values, hit, miss):
            let have: [String]
            switch field {
            case "format": have = [d.format]
            case "course": have = [d.course]
            case "proteins": have = d.proteins
            case "textures": have = d.textures
            case "cuisines": have = d.cuisines
            case "cuisineFamily": have = d.cuisines.compactMap { families[$0] }
            case "ingredients": have = d.ingredients
            default: have = []
            }
            return have.contains(where: values.contains) ? hit : miss
        case let .mean(xs):
            guard !xs.isEmpty else { return 0 }
            var s = 0.0
            for x in xs { s += x.evaluate(d, families: families) }
            return s / Double(xs.count)
        case let .min(xs):
            return xs.map { $0.evaluate(d, families: families) }.min() ?? 0
        case let .max(xs):
            return xs.map { $0.evaluate(d, families: families) }.max() ?? 0
        case let .not(x):
            return 1 - x.evaluate(d, families: families)
        case let .const(v):
            return v
        }
    }
}
