import DishCatalogue
import DishEngine
import Foundation

/// The 1,000-dish timing run: clones of the catalogue's dishes with
/// shifted attributes, timed one engine step at a time.
public enum Timing {
    public struct Result: Sendable {
        public var mean: Double
        public var max: Double
    }

    public static func run(_ catalogue: Catalogue, seed: UInt64, sessions: Int) -> Result {
        let src = catalogue.dishes
        guard !src.isEmpty else { return Result(mean: 0, max: 0) }
        var rng = SplitMix64(seed: SplitMix64.derive(seed, 9_000_000))
        var dishes: [Dish] = []
        var k = 0
        while dishes.count < 1000 {
            let d = src[k % src.count]
            var attr = d.attr
            for a in catalogue.vocabulary.attributes {
                guard let v = attr[a.id] else { continue }
                attr[a.id] = Swift.min(a.max, Swift.max(a.min, v + rng.nextInt(below: 3) - 1))
            }
            dishes.append(d.copy(id: d.id + "-\(k)", attr: attr))
            k += 1
        }
        dishes.sort { $0.id < $1.id }
        let engine = Engine(catalogue: Catalogue(vocabulary: catalogue.vocabulary, dishes: dishes), config: EngineConfig())
        var times: [Double] = []
        for s in 0..<sessions {
            let ctx = SessionContext(now: Date(timeIntervalSince1970: Double(20_454 * 86_400 + s * 3_517)),
                                     timeZone: TimeZone(secondsFromGMT: 0)!, seed: rng.next())
            var t0 = Date()
            var session = engine.startSession(context: ctx)
            times.append(Date().timeIntervalSince(t0) * 1000)
            while case let .ask(q) = session.nextStep {
                let o = q.options[rng.nextInt(below: q.options.count)].id
                t0 = Date()
                session = session.answering(q.answer(o))
                times.append(Date().timeIntervalSince(t0) * 1000)
            }
            for op in [Refinement.notThis, .lighter] {
                t0 = Date()
                _ = session.refining(op)
                times.append(Date().timeIntervalSince(t0) * 1000)
            }
        }
        return Result(mean: times.reduce(0, +) / Double(Swift.max(times.count, 1)), max: times.max() ?? 0)
    }
}

/// Reads a gate file (`safety-gates.json`, `quality-gates.json`) and lists
/// every gate the run misses. A file with no gates fails: an empty check
/// must never pass. An unknown key fails the read: a misspelt `max` would
/// otherwise drop the bound and pass.
public enum Gates {
    struct Gate: Decodable {
        let metric: String
        let min: Double?
        let max: Double?
        let provisional: Bool?
        /// Required on a provisional gate: who resets it, and the condition
        /// that ends it.
        let owner: String?
        let removeWhen: String?

        enum CodingKeys: String, CodingKey, CaseIterable { case metric, min, max, provisional, owner, removeWhen }
    }

    struct File: Decodable {
        let gates: [Gate]

        enum CodingKeys: String, CodingKey, CaseIterable { case gates }

        init(from decoder: Decoder) throws {
            // `about` is prose for people; nothing reads it.
            try Gates.rejectUnknownKeys(decoder, CodingKeys.self, also: ["about"])
            gates = try decoder.container(keyedBy: CodingKeys.self).decode([Gate].self, forKey: .gates)
        }
    }

    private struct AnyKey: CodingKey {
        let stringValue: String
        init?(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { nil }
    }

    static func rejectUnknownKeys<K: CodingKey & CaseIterable>(_ decoder: Decoder, _: K.Type,
                                                               also: Set<String>) throws {
        let known = Set(K.allCases.map(\.stringValue)).union(also)
        let extra = try decoder.container(keyedBy: AnyKey.self).allKeys.map(\.stringValue)
            .filter { !known.contains($0) }.sorted()
        if !extra.isEmpty {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "unknown key " + extra.joined(separator: ", ")))
        }
    }

    public static func check(_ url: URL, metrics: [String: Double]) -> [String] {
        let file: File
        do {
            file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        } catch {
            return ["cannot read \(url.path): \(error)"]
        }
        return check(file.gates, metrics: metrics)
    }

    static func check(_ gates: [Gate], metrics: [String: Double]) -> [String] {
        if gates.isEmpty { return ["no gates"] }
        var out: [String] = []
        for g in gates {
            if g.min == nil && g.max == nil { out.append("\(g.metric): gate has no min or max") }
            if g.provisional == true && ((g.owner ?? "").isEmpty || (g.removeWhen ?? "").isEmpty) {
                out.append("\(g.metric): a provisional gate needs owner and removeWhen")
            }
            guard let v = metrics[g.metric] else {
                out.append("\(g.metric): not measured")
                continue
            }
            let tag = g.provisional == true ? " (provisional)" : ""
            if let lo = g.min, v < lo { out.append("\(g.metric) = \(FixedFormat.fixed(v, 4)) < \(lo)\(tag)") }
            if let hi = g.max, v > hi { out.append("\(g.metric) = \(FixedFormat.fixed(v, 4)) > \(hi)\(tag)") }
        }
        return out
    }
}

extension Gates.Gate {
    // In an extension, so the memberwise initialiser stays.
    init(from decoder: Decoder) throws {
        // `note` is prose for people; nothing reads it.
        try Gates.rejectUnknownKeys(decoder, CodingKeys.self, also: ["note"])
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(metric: try c.decode(String.self, forKey: .metric),
                  min: try c.decodeIfPresent(Double.self, forKey: .min),
                  max: try c.decodeIfPresent(Double.self, forKey: .max),
                  provisional: try c.decodeIfPresent(Bool.self, forKey: .provisional),
                  owner: try c.decodeIfPresent(String.self, forKey: .owner),
                  removeWhen: try c.decodeIfPresent(String.self, forKey: .removeWhen))
    }
}
