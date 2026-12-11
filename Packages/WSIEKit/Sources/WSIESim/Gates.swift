import DishCatalogue
@_spi(Simulation) import DishEngine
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
/// must never pass.
public enum Gates {
    struct Gate: Decodable {
        let metric: String
        let min: Double?
        let max: Double?
        let provisional: Bool?
        let note: String?
        /// Required on a provisional gate: who resets it, and the condition
        /// that ends it.
        let owner: String?
        let removeWhen: String?
    }

    struct File: Decodable {
        let gates: [Gate]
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
