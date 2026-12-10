import Foundation
import Testing
@testable import DishCatalogue
@testable import DishEngine

/// Same seed, same bytes, on every platform. The hash below was taken on
/// Windows and Linux and matched; CI on Linux checks it on every push. If an
/// intended engine change moves it, rerun on both platforms and update it.
@Suite struct GoldenTraceTests {
    static let expected = "0e7139ab8322ac98"

    @Test func traceMatchesThePinnedHash() {
        let engine = Engine(catalogue: Fixture.catalogue)
        var lines: [String] = []
        for seed in UInt64(0)..<24 {
            let ctx = context(hour: Int(seed % 24), day: 8 + Int(seed % 7), seed: seed)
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
        let text = lines.joined(separator: "\n") + "\n"
        #expect(Fnv.hex(Fnv.hash(text)) == Self.expected, "\(text)")
    }

    private func describe(_ r: Recommendation) -> String {
        ([r.primary] + r.alternatives).map { p in
            "\(p.dish.id)|\(p.reason)|\(p.contrast ?? "-")|\(p.isWildcard)"
        }.joined(separator: " ; ")
    }
}
