import DishCatalogue
import DishEngine
import Foundation

/// The 1,000-dish timing run (spec section 7, "Timing"): clones of the
/// catalogue's dishes with shifted attributes, and a history of
/// `historyMax` events, the most the prior keeps. Every public session
/// call is timed on its own; each runs three times on the same value
/// (sessions are values, so the work is the same) and the lowest counts,
/// so a pause on a shared runner does not read as a slow step. Steps are
/// the calls a tap makes: start, an answer, "skip the rest", a choose and
/// a refinement. Replays remake a session from its acts: undo, and a
/// rebuild through the public calls as the app's rebuild does.
public enum Timing {
    public struct Result: Sendable {
        public var stepMean: Double
        public var stepMax: Double
        public var replayMax: Double
    }

    /// Milliseconds for `body`, the lowest of three runs, and its value.
    static func lowest<T>(_ body: () -> T) -> (T, Double) {
        let clock = ContinuousClock()
        var best = Double.infinity
        var out: T?
        for _ in 0..<3 {
            let t0 = clock.now
            out = body()
            let d = (clock.now - t0).components
            best = Swift.min(best, Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15)
        }
        return (out!, best)
    }

    /// The session remade from its context and acts through the public
    /// calls; an act that no longer applies is skipped.
    static func rebuild(_ engine: Engine, _ s: Session) -> Session {
        var x = engine.startSession(context: s.context)
        for a in s.actions {
            switch a {
            case let .answer(v): x = x.answering(v)
            case let .refine(r): if case let .refined(n) = x.refining(r) { x = n }
            case .recommendNow: x = x.recommendNow()
            case let .choose(id): x = x.choosing(id) ?? x
            }
        }
        return x
    }

    public static func run(_ catalogue: Catalogue, seed: UInt64, sessions: Int) -> Result {
        let src = catalogue.dishes
        guard !src.isEmpty else { return Result(stepMean: 0, stepMax: 0, replayMax: 0) }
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
        let engine = Engine(catalogue: Catalogue(vocabulary: catalogue.vocabulary, dishes: dishes))
        let kinds = HistoryEvent.Kind.allCases
        let events = engine.config.historyMax
        let days = Swift.max(1, Int(engine.config.historyDays) - 1)
        var steps: [Double] = []
        var replays: [Double] = []
        func step<T>(_ body: () -> T) -> T {
            let (v, ms) = lowest(body)
            steps.append(ms)
            return v
        }
        for s in 0..<sessions {
            let now = Date(timeIntervalSince1970: Double(20_454 * 86_400 + s * 3_517))
            var ctx = SessionContext(now: now, timeZone: TimeZone(secondsFromGMT: 0)!, seed: rng.next())
            ctx.history = (0..<events).map { _ in
                HistoryEvent(dishId: dishes[rng.nextInt(below: dishes.count)].id, type: kinds[rng.nextInt(below: kinds.count)],
                             timestamp: now.addingTimeInterval(-Double(1 + rng.nextInt(below: days * 86_400))),
                             mode: rng.nextDouble() < 0.5 ? .guided : .instant)
            }
            let start = step { engine.startSession(context: ctx) }
            _ = step { start.recommendNow() }
            var session = start
            while case let .ask(q) = session.nextStep {
                let o = q.options[rng.nextInt(below: q.options.count)].id
                let now = session
                session = step { now.answering(q.answer(o)) }
            }
            guard case let .recommend(rec) = session.nextStep else { continue }
            let done = session
            if let alt = rec.alternatives.first?.dish.id, let c = step({ done.choosing(alt) }) { session = c }
            // A dish off screen leads with alternatives picked around it.
            let other = dishes[rng.nextInt(below: dishes.count)].id
            let swapped = session
            if let c = step({ swapped.choosing(other) }) { session = c }
            for op in [Refinement.notThis, .lighter] {
                let now = session
                if case let .refined(n) = step({ now.refining(op) }) { session = n }
            }
            let last = session
            let (_, undo) = lowest { last.undoing() }
            let (_, remade) = lowest { rebuild(engine, last) }
            replays += [undo, remade]
        }
        return Result(stepMean: steps.reduce(0, +) / Double(Swift.max(steps.count, 1)), stepMax: steps.max() ?? 0,
                      replayMax: replays.max() ?? 0)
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
