import Foundation
import StrictJSON

/// One part of the tour when a configuration runs as several jobs
/// (`shard: k-of-n` in the screenshots.yml matrix, which the tour gets as
/// `WSIE_TOUR_SHARD`). States are split by their measured seconds
/// (`TourWeights`), so one slow state does not drag a fixed set of others
/// past the 30-minute rule with it. Every state lands in exactly one shard,
/// so a state's screens, logs and baseline entries stay in one job. The
/// files a shard writes for its whole configuration carry `tag`
/// ("baseline.1-of-2.json"), and the contact sheet fails when a
/// configuration lacks one of its n (DesignDoc.md, section 10, Workflow).
public struct TourShard: Sendable, Equatable {
    /// 1 to `count`.
    public let index: Int
    public let count: Int

    public struct Malformed: Error, CustomStringConvertible {
        public let description: String
    }

    /// nil for an empty value: the whole tour in one job. Throws unless the
    /// value is "k-of-n" written as its tag, with 1 <= k <= n.
    public static func parse(_ raw: String) throws -> TourShard? {
        if raw.isEmpty { return nil }
        let parts = raw.components(separatedBy: "-of-")
        guard parts.count == 2, let index = Int(parts[0]), let count = Int(parts[1]), 1 <= index, index <= count,
              "\(index)-of-\(count)" == raw else {
            throw Malformed(description: "WSIE_TOUR_SHARD '\(raw)' is not k-of-n with 1 <= k <= n")
        }
        return TourShard(index: index, count: count)
    }

    /// The items this shard gets under `split`, in their order.
    public func pick<Item>(_ items: [Item], weight: (Item) throws -> Int) rethrows -> [Item] {
        try Self.split(items.map(weight), count: count)[index - 1].map { items[$0] }
    }

    /// For each of `count` shards, the positions in `weights` it gets, in
    /// ascending order. Heaviest first, ties in position order, each goes to
    /// the shard with the least weight so far, ties to the lower shard.
    /// scripts/screenshots/tour_plan.py predicts the same split (`split_tour`);
    /// both test against Tests/TourAuditTests/tour-shard-cases.json.
    static func split(_ weights: [Int], count: Int) -> [[Int]] {
        let order = weights.indices.sorted { weights[$0] != weights[$1] ? weights[$0] > weights[$1] : $0 < $1 }
        var loads = Array(repeating: 0, count: count)
        var shards = Array(repeating: [Int](), count: count)
        for position in order {
            let lightest = loads.indices.dropFirst().reduce(0) { loads[$1] < loads[$0] ? $1 : $0 }
            shards[lightest].append(position)
            loads[lightest] += weights[position]
        }
        return shards.map { $0.sorted() }
    }

    public var tag: String { "\(index)-of-\(count)" }
}

/// Seconds per tour state in each configuration (`UITests/TourWeights.json`),
/// which `TourShard` splits that configuration by: a state's time differs
/// by configuration, so one configuration's numbers would split another
/// wrong. The contact sheet writes a refreshed copy from each run, and the
/// design lint checks every configuration weighs every state and its
/// heaviest shard is within `TOUR_SHARD_LIMIT`, the 30-minute rule less the
/// overhead allowance and a margin (DesignDoc.md, section 10).
public struct TourWeights: Decodable, Sendable {
    /// One configuration. Its `runs` stamps (the run that measured each
    /// state, or "estimate") are for the lint and the contact sheet only.
    public struct Config: Decodable, Sendable {
        public let seconds: [String: Int]
    }

    public let configs: [String: Config]

    public struct Missing: Error, CustomStringConvertible {
        public let description: String
    }

    public static func decode(_ data: Data) throws -> TourWeights {
        try JSONValue.decode(TourWeights.self, from: data)
    }

    /// Throws for a configuration or state with no weight: a guess would put
    /// the state in a shard the design lint never checked.
    public func weight(of state: String, in config: String) throws -> Int {
        guard let seconds = configs[config]?.seconds else {
            throw Missing(description: "TourWeights.json has no configuration '\(config)'")
        }
        guard let value = seconds[state] else {
            throw Missing(description: "TourWeights.json has no weight for '\(state)' in \(config)")
        }
        return value
    }
}
