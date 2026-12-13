import Foundation
import Testing
@testable import DishCatalogue
@testable import DishEngine

func instantPick(_ engine: Engine, _ ctx: SessionContext) -> Recommendation? {
    recommendation(engine.startSession(context: ctx).recommendNow())
}

@Suite struct InstantTests {
    let engine = Engine(catalogue: Fixture.catalogue)
    var idx: CatalogueIndex { engine.core }

    @Test func twentyPicksKeepTheRepeatRules() {
        for user in UInt64(0)..<5 {
            var now = instant(day: 7, hour: 7)
            var history: [HistoryEvent] = []
            var got: [(id: String, at: Date)] = []
            for k in 0..<20 {
                let ctx = SessionContext(now: now, timeZone: Fixture.utc, history: history,
                                         seed: SplitMix64.seed(day: Int(user) * 100 + k / 3, counter: k))
                guard let r = instantPick(engine, ctx) else {
                    Issue.record("no pick")
                    return
                }
                let d = r.primary.dish
                var recent: [String] = []
                for g in got.reversed() where !recent.contains(g.id) && recent.count < 3 { recent.append(g.id) }
                #expect(!recent.contains(d.id), "\(d.id) repeats within 3 picks")
                let sameFamily = got.contains { now.timeIntervalSince($0.at) < 24 * 3600 && Fixture.dish($0.id).family == d.family }
                #expect(!sameFamily, "\(d.family) repeats within 24 hours")
                // Alternatives keep the rules too.
                for a in r.alternatives { #expect(!recent.contains(a.dish.id)) }
                got.append((d.id, now))
                history.append(HistoryEvent(dishId: d.id, type: .impression, timestamp: now, mode: .instant))
                now = now.addingTimeInterval(Double(3 + k % 4) * 3600)
            }
        }
    }

    @Test func pickComesFromTheTopThirtyOfThePrior() {
        for seed in UInt64(0)..<60 {
            let ctx = context(hour: Int(seed % 24), day: 6 + Int(seed % 7), seed: seed)
            let base = SessionBase(ctx, core: idx)
            let post = Posterior(logw: base.prior.logPrior, candidates: Array(idx.dishes.indices))
            let top = Set(post.ranked().prefix(idx.config.instantTop).map { idx.dishes[post.indices[$0]].id })
            guard let r = instantPick(engine, ctx) else {
                Issue.record("no pick")
                continue
            }
            #expect(top.contains(r.primary.dish.id))
        }
    }

    @Test func samplingIsSeededNotArgmax() {
        let a = instantPick(engine, context(hour: 12, seed: 99))?.primary.dish.id
        let b = instantPick(engine, context(hour: 12, seed: 99))?.primary.dish.id
        #expect(a != nil && a == b)
        var seen: Set<String> = []
        for k in 0..<40 {
            if let r = instantPick(engine, context(hour: 12, seed: SplitMix64.seed(day: 20_000, counter: k))) {
                seen.insert(r.primary.dish.id)
            }
        }
        #expect(seen.count >= 5)
    }

    @Test func tempering() {
        let post = Posterior(indices: [0, 1], p: [0.8, 0.2])
        let t = Instant.tempered(post, idx.config)
        // p^(1/0.7) renormalized: 0.8^1.4286 / (0.8^1.4286 + 0.2^1.4286).
        let x = DMath.pow(0.8, 1 / 0.7), y = DMath.pow(0.2, 1 / 0.7)
        #expect(abs(t.p[0] - x / (x + y)) < 1e-12)
        #expect(t.p[0] > 0.8)
    }

    /// Four dishes in one family: the family rule blocks all of them, so it
    /// goes first; then the recent-dish rule; then nothing is blocked.
    @Test func rulesRelaxInOrder() {
        let src = Fixture.catalogue.dishes[0]
        let ids = ["a-dish", "b-dish", "c-dish", "d-dish"]
        let toy = Engine(catalogue: Fixture.catalogue(ids.map { src.with(id: $0) }))
        let now = instant(day: 8, hour: 12)
        func shown(_ order: [String]) -> [HistoryEvent] {
            order.enumerated().map { k, id in
                HistoryEvent(dishId: id, type: .impression, timestamp: now.addingTimeInterval(-Double(order.count - k) * 3600))
            }
        }
        for seed in UInt64(0)..<10 {
            // a, b, c shown: only d is not recent; its family is blocked, so
            // the family rule is dropped.
            let r1 = instantPick(toy, SessionContext(now: now, timeZone: Fixture.utc, history: shown(["a-dish", "b-dish", "c-dish"]), seed: seed))
            #expect(r1?.primary.dish.id == "d-dish")
            #expect(r1?.alternatives.isEmpty == true)
            // a, b, c, d shown, d newest: the last three are b, c, d.
            let r2 = instantPick(toy, SessionContext(now: now, timeZone: Fixture.utc, history: shown(["a-dish", "b-dish", "c-dish", "d-dish"]), seed: seed))
            #expect(r2?.primary.dish.id == "a-dish")
        }
        // Three dishes, all shown: both rules go and a dish still comes back.
        let three = Engine(catalogue: Fixture.catalogue(ids.prefix(3).map { src.with(id: $0) }))
        let r3 = instantPick(three, SessionContext(now: now, timeZone: Fixture.utc, history: shown(Array(ids.prefix(3))), seed: 1))
        #expect(r3 != nil)
    }

    /// The relaxed rules are the repeat rules only. Diet restrictions act
    /// before the prior (D′ = hardFilter(D)), so no relaxing reaches them:
    /// with the only vegetarian dish just shown, instant shows it again
    /// rather than a dish vegetarian rules out.
    @Test func relaxingNeverReachesDietRestrictions() {
        let veg = Fixture.dish("oatmeal").with(id: "veg-dish")
        let meat = Fixture.dish("pad-thai")
        let toy = Engine(catalogue: Fixture.catalogue([veg] + ["m-a", "m-b", "m-c"].map { meat.with(id: $0) }))
        let r = RestrictionSettings(presets: ["vegetarian"])
        #expect(HardFilter(r, core: toy.core).allows(toy.core.indexById["veg-dish"]!, toy.core))
        #expect(!HardFilter(r, core: toy.core).allows(toy.core.indexById["m-a"]!, toy.core))
        let now = instant(day: 8, hour: 12)
        let history = [HistoryEvent(dishId: "veg-dish", type: .impression, timestamp: now.addingTimeInterval(-3600))]
        for seed in UInt64(0)..<20 {
            let rec = instantPick(toy, SessionContext(restrictions: r, now: now, timeZone: Fixture.utc, history: history, seed: seed))
            #expect(rec?.primary.dish.id == "veg-dish")
            #expect(rec?.alternatives.isEmpty == true)
        }
    }

    @Test func reasonsComeFromContextOnly() {
        for seed in UInt64(0)..<40 {
            guard let r = instantPick(engine, context(hour: Int(seed % 24), seed: seed)) else { continue }
            #expect(r.mode == .instant)
            #expect(!r.primary.reason.isEmpty)
            #expect(r.primary.citations.isEmpty)
        }
    }

    @Test func instantKeepsTheFilterAndRefines() {
        var rng = SplitMix64(seed: 5)
        let presets = idx.vocabulary.restrictions.map(\.id)
        for seed in UInt64(0)..<200 {
            let r = randomRestrictions(&rng, presets: presets)
            let filter = HardFilter(r, core: idx)
            let s = engine.startSession(context: context(hour: Int(seed % 24), seed: seed, restrictions: r)).recommendNow()
            guard let rec = recommendation(s) else {
                #expect(idx.dishes.indices.allSatisfy { !filter.allows($0, idx) })
                continue
            }
            for p in [rec.primary] + rec.alternatives { #expect(filter.allows(idx.indexById[p.dish.id]!, idx)) }
            if filter.isActive { #expect(!rec.disclosures.isEmpty) }
            // Refining an instant pick: "not this" never comes back.
            if let n = refined(s.refining(.notThis)), let nr = recommendation(n) {
                #expect(nr.primary.dish.id != rec.primary.dish.id)
                #expect(!nr.alternatives.contains { $0.dish.id == rec.primary.dish.id })
            }
        }
    }
}
