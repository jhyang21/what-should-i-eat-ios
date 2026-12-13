import Foundation

/// One part of the tour when a configuration runs as several jobs
/// (`shard: k-of-n` in the screenshots.yml matrix, which the tour gets as
/// `WSIE_TOUR_SHARD`): the states whose position in the registry, mod n, is
/// k - 1. Every state lands in exactly one shard, so a state's screens, logs
/// and baseline entries stay in one job. The files a shard writes for its
/// whole configuration carry `tag` ("baseline.1-of-2.json"), and the
/// contact sheet fails when a configuration lacks one of its n (DesignDoc.md,
/// section 10, Workflow).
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

    /// The items whose position mod `count` is `index` - 1, in order.
    public func pick<Item>(_ items: [Item]) -> [Item] {
        items.indices.filter { $0 % count == index - 1 }.map { items[$0] }
    }

    public var tag: String { "\(index)-of-\(count)" }
}
