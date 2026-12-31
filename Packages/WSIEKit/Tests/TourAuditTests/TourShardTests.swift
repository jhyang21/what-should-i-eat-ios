import Foundation
import StrictJSON
import Testing
@testable import TourAudit

@Test func shardsCoverEveryStateExactlyOnce() throws {
    for size in 0...13 {
        let states = Array(0..<size)
        for count in 1...5 {
            var seen: [Int] = []
            for index in 1...count {
                let shard = try #require(try TourShard.parse("\(index)-of-\(count)"))
                let picked = shard.pick(states) { ($0 * 7) % 5 + 1 }
                #expect(picked == picked.sorted(), "a shard keeps registry order")
                seen += picked
            }
            #expect(seen.sorted() == states, "\(count) shards of \(size) states")
        }
    }
}

/// The cases `split_tour` in scripts/screenshots/tour_plan.py also runs, so
/// the split the lint predicts is the split the tour takes.
@Test func splitMatchesTheSharedCases() throws {
    struct Case: Decodable {
        let name: String
        let weights: [Int]
        let count: Int
        let shards: [[Int]]
    }
    struct Cases: Decodable { let cases: [Case] }
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("tour-shard-cases.json")
    let cases = try JSONValue.decode(Cases.self, from: Data(contentsOf: url)).cases
    #expect(!cases.isEmpty)
    for item in cases {
        #expect(TourShard.split(item.weights, count: item.count) == item.shards, "\(item.name)")
    }
}

@Test func noShardPassesTheAverageByMoreThanTheHeaviestItem() {
    let weights = [1151, 164, 141, 120, 119, 109, 95, 93, 88, 78, 59, 54, 50, 44, 18]
    for count in 1...5 {
        let loads = TourShard.split(weights, count: count).map { $0.reduce(0) { $0 + weights[$1] } }
        let total = weights.reduce(0, +)
        #expect(loads.allSatisfy { $0 * count <= total + count * (weights.max() ?? 0) }, "\(count) shards: \(loads)")
    }
}

@Test func pickHandsOverItsShardOfTheSplit() throws {
    let shard = try #require(try TourShard.parse("2-of-3"))
    #expect(shard.pick(Array("abcdefg")) { Int($0.asciiValue ?? 0) - 96 } == ["c", "f"])
    #expect(shard.tag == "2-of-3")
}

@Test func aMissingWeightStopsTheSplit() throws {
    let weights = try TourWeights.decode(Data(#"""
        {"configs": {"small-ax3": {"runs": {"a": 1}, "seconds": {"a": 3}}, "large-dark": {"runs": {"a": 2, "b": "estimate"}, "seconds": {"a": 5, "b": 1}}},
         "estimates": {}}
        """#.utf8))
    let shard = try #require(try TourShard.parse("1-of-2"))
    #expect(throws: TourWeights.Missing.self) { try shard.pick(["a", "b"]) { try weights.weight(of: $0, in: "small-ax3") } }
    #expect(throws: TourWeights.Missing.self) { try weights.weight(of: "a", in: "small-default") }
    #expect(try weights.weight(of: "a", in: "small-ax3") == 3)
    #expect(try weights.weight(of: "a", in: "large-dark") == 5, "each configuration splits by its own seconds")
}

@Test func shippedWeightsDecode() throws {
    let url = root.appendingPathComponent("UITests/TourWeights.json")
    let configs = try TourWeights.decode(Data(contentsOf: url)).configs
    #expect(!configs.isEmpty)
    #expect(configs.values.allSatisfy { !$0.seconds.isEmpty })
}

@Test func emptyShardMeansTheWholeTour() throws {
    #expect(try TourShard.parse("") == nil)
}

@Test(arguments: ["1", "1/2", "0-of-2", "3-of-2", "1-of-0", "a-of-2", "1-of-2-of-3", " 1-of-2", "+1-of-2", "01-of-2",
                  "-1-of-2", "1-of-", "-of-2"])
func malformedShardFails(_ raw: String) {
    #expect(throws: TourShard.Malformed.self) { try TourShard.parse(raw) }
}
