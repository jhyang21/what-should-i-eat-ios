import Testing
@testable import TourAudit

@Test func shardsCoverEveryStateExactlyOnce() throws {
    for size in 0...13 {
        let states = Array(0..<size)
        for count in 1...5 {
            var seen: [Int] = []
            for index in 1...count {
                let shard = try #require(try TourShard.parse("\(index)-of-\(count)"))
                let picked = shard.pick(states)
                #expect(picked == picked.sorted(), "a shard keeps registry order")
                seen += picked
            }
            #expect(seen.sorted() == states, "\(count) shards of \(size) states")
        }
    }
}

@Test func shardsSplitByPositionModCount() throws {
    let shard = try #require(try TourShard.parse("2-of-3"))
    #expect(shard.pick(Array("abcdefg")) == ["b", "e"])
    #expect(shard.tag == "2-of-3")
}

@Test func emptyShardMeansTheWholeTour() throws {
    #expect(try TourShard.parse("") == nil)
}

@Test(arguments: ["1", "1/2", "0-of-2", "3-of-2", "1-of-0", "a-of-2", "1-of-2-of-3", " 1-of-2", "+1-of-2", "01-of-2",
                  "-1-of-2", "1-of-", "-of-2"])
func malformedShardFails(_ raw: String) {
    #expect(throws: TourShard.Malformed.self) { try TourShard.parse(raw) }
}
