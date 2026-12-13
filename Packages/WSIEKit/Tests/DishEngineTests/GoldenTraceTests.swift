import Foundation
import Testing
@testable import DishCatalogue
@testable import DishEngine

/// Same seed, same bytes, on every platform. The hash below was taken on
/// Windows and Linux and matched; CI on Linux checks it on every push. If an
/// intended engine change moves it, rerun on both platforms and update it.
@Suite struct GoldenTraceTests {
    static let expected = "b1ddc925e4dce45a"

    /// The same trace in a zone with daylight saving, across both 2026
    /// changes in New York (8 March, 1 November) and an ordinary week.
    static let expectedNewYork = "d6a64fcd16bb1dee"

    @Test func traceMatchesThePinnedHash() {
        let text = trace { seed in context(hour: Int(seed % 24), day: 8 + Int(seed % 7), seed: seed) }
        #expect(Fnv.hex(Fnv.hash(text)) == Self.expected, "\(text)")
    }

    @Test func newYorkTraceMatchesThePinnedHash() throws {
        let ny = try #require(TimeZone(identifier: "America/New_York"))
        // UTC hours 5-8 on each change day straddle the local 01:00-03:00
        // gap or repeat; other seeds spread over the year.
        let days: [(month: Int, day: Int)] = [(3, 8), (11, 1), (3, 7), (11, 2), (6, 20), (12, 24)]
        let text = trace { seed in
            let d = days[Int(seed % 6)]
            return SessionContext(restrictions: .init(), now: instant(day: d.day, month: d.month, hour: 4 + Int(seed / 6)),
                                  timeZone: ny, history: [], seed: seed, previousOpener: nil)
        }
        #expect(Fnv.hex(Fnv.hash(text)) == Self.expectedNewYork, "\(text)")
    }

    private func trace(_ ctx: (UInt64) -> SessionContext) -> String {
        let engine = Engine(catalogue: Fixture.catalogue)
        var lines: [String] = []
        for seed in UInt64(0)..<24 {
            let ctx = ctx(seed)
            let (s, asked) = run(engine, ctx, pick: randomPick(seed))
            lines.append("seed \(seed) asked " + asked.map { "\($0.question.id)[\($0.options.map(\.id).joined(separator: ","))]" }
                .joined(separator: " "))
            guard case let .recommend(r) = s.nextStep else {
                lines.append("no recommendation")
                continue
            }
            lines.append(describe(r))
            if case let .refined(t) = s.refining(.lighter), case let .recommend(r2) = t.nextStep {
                lines.append("lighter " + describe(r2))
            } else {
                lines.append("lighter none")
            }
            if let r3 = instantPick(engine, ctx) { lines.append("instant " + describe(r3)) }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func describe(_ r: Recommendation) -> String {
        ([r.primary] + r.alternatives).map { p in
            "\(p.dish.id)|\(p.reason)|\(p.contrast ?? "-")|\(p.isWildcard)"
        }.joined(separator: " ; ")
    }
}
