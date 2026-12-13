import Foundation
import Testing
@testable import DishCatalogue
@testable import DishEngine

func taste(_ events: [HistoryEvent], now: Date, index: CatalogueIndex = Fixture.index) -> TasteModel {
    TasteModel(HistorySummary(events, now: now, core: index), core: index)
}

@Suite struct LearningTests {
    let idx = Fixture.index
    let now = instant(hour: 12)

    func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }
    func i(_ id: String) -> Int { idx.indexById[id]! }

    @Test func oneMealByHand() {
        // One meal eaten today: θ̂ = 1.0 / (n₀ + 1) for each of its features and for the dish.
        let t = taste([HistoryEvent(dishId: "pad-thai", type: .confirmedEaten, timestamp: now)], now: now)
        let theta = 1.0 / (3 + 1)
        for k in idx.featureKeys[i("pad-thai")] { #expect(abs(t.feature[k]! - theta) < 1e-12) }
        #expect(abs(t.personal(i("pad-thai")) - (1.0 * theta + 1.2 * theta)) < 1e-12)
        // Another dish gets 1.0 · (weighted mean over groups of the share of
        // its keys it has in common with pad thai) · θ̂, and no dish term.
        let other = i("thai-green-curry")
        let mine = Set(idx.featureKeys[i("pad-thai")])
        let weights = EngineConfig.default.personalGroupWeights
        var num = 0.0
        var den = 0.0
        for g in weights.keys.sorted() {
            let keys = idx.featureKeys[other].filter { CatalogueIndex.featureGroup($0) == g }
            guard !keys.isEmpty else { continue }
            num += weights[g]! * theta * Double(keys.filter(mine.contains).count) / Double(keys.count)
            den += weights[g]!
        }
        #expect(num > 0)
        #expect(abs(t.personal(other) - num / den) < 1e-12)
    }

    @Test func resetEqualsColdStart() throws {
        let heavy = idx.dishes.prefix(12).enumerated().flatMap { k, d in
            [HistoryEvent(dishId: d.id, type: .impression, timestamp: ago(Double(k) + 1)),
             HistoryEvent(dishId: d.id, type: k % 3 == 0 ? .rejected : .confirmedEaten, timestamp: ago(Double(k) + 0.9))]
        }
        let r = RestrictionSettings(presets: ["vegetarian"])
        // One engine serves a session with the log, then one after a reset
        // (empty log). Nothing carries over: the reset session equals a cold
        // start on a fresh engine, byte for byte. Restrictions stay.
        let used = Engine(catalogue: Fixture.catalogue)
        _ = run(used, context(seed: 3, restrictions: r, history: heavy), pick: randomPick(3))
        let reset = run(used, context(seed: 3, restrictions: r, history: []), pick: randomPick(3)).0
        let cold = run(Engine(catalogue: Fixture.catalogue), context(seed: 3, restrictions: r), pick: randomPick(3)).0
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        #expect(try enc.encode(reset) == (try enc.encode(cold)))
        #expect(recommendation(reset) != nil)
        #expect(recommendation(reset)?.primary.dish.id == recommendation(cold)?.primary.dish.id)
        #expect(recommendation(reset)?.alternatives.map(\.dish.id) == recommendation(cold)?.alternatives.map(\.dish.id))
        #expect(recommendation(reset)?.disclosures.isEmpty == false)
        #expect(prior(now, history: heavy).logPrior != prior(now).logPrior)
        #expect(taste([], now: now).personalByDish.allSatisfy { $0 == 0 })
    }

    @Test func decayShrinksOldEvidence() {
        let fresh = taste([HistoryEvent(dishId: "pho-bo-house", type: .accepted, timestamp: now)], now: now)
        let old = taste([HistoryEvent(dishId: "pho-bo-house", type: .accepted, timestamp: ago(90))], now: now)
        let k = "cuisine:" + Fixture.dish("pho-bo-house").cuisines[0]
        #expect(abs(fresh.feature[k]! - 0.5 / 4) < 1e-12)
        let e = DMath.exp(-1)
        #expect(abs(old.feature[k]! - 0.5 * e / (3 + e)) < 1e-12)
        #expect(old.personal(i("pho-bo-house")) < fresh.personal(i("pho-bo-house")) / 2)
        // Older than a year: gone.
        let gone = taste([HistoryEvent(dishId: "pho-bo-house", type: .accepted, timestamp: ago(366))], now: now)
        #expect(gone.personal(i("pho-bo-house")) == 0)
    }

    @Test func oneRejectionDoesNotSinkACuisine() {
        let d = Fixture.dish("pad-thai")
        let cuisine = d.cuisines[0]
        let mates = idx.dishes.filter { $0.cuisines.contains(cuisine) && $0.id != d.id }
        #expect(!mates.isEmpty)
        let liked = mates.map { HistoryEvent(dishId: $0.id, type: .confirmedEaten, timestamp: ago(20)) }
        let before = taste(liked, now: now)
        let after = taste(liked + [HistoryEvent(dishId: d.id, type: .rejected, timestamp: ago(1))], now: now)
        let k = "cuisine:" + cuisine
        // The cuisine stays liked; the rejected dish takes most of the hit.
        #expect(after.feature[k]! > 0)
        #expect(after.feature[k]! > 0.5 * before.feature[k]!)
        let dishDrop = before.personal(i(d.id)) - after.personal(i(d.id))
        for m in mates {
            let mateDrop = before.personal(i(m.id)) - after.personal(i(m.id))
            #expect(mateDrop < dishDrop / 3)
            #expect(after.personal(i(m.id)) > 0)
        }
        // From a cold start, one rejection moves the cuisine's other dishes
        // by less than a twentieth of a nat.
        let lone = taste([HistoryEvent(dishId: d.id, type: .rejected, timestamp: now)], now: now)
        for m in mates { #expect(lone.personal(i(m.id)) > -0.05) }
        #expect(lone.personal(i(d.id)) < -0.1)
        // The 0.3 weight scales the rejection's feature term in the numerator
        // and its count in the denominator; the dish term takes it whole.
        let key = "cuisine:" + d.cuisines[0]
        #expect(abs(lone.feature[key]! - 0.3 * -0.6 / (3 + 0.3)) < 1e-12)
        #expect(abs(lone.dish[i(d.id)]! - -0.6 / (3 + 1)) < 1e-12)
    }

    @Test func impressionsAloneTeachNothingPositive() {
        let shown = idx.dishes.map { HistoryEvent(dishId: $0.id, type: .impression, timestamp: ago(2)) }
        #expect(taste(shown, now: now).personalByDish.allSatisfy { $0 == 0 })
    }

    @Test func impressionsWeighATenthInTheDenominator() {
        // One acceptance and five impressions today: θ̂_d = 0.5 / (n₀ + 1 + 5 · 0.1).
        var events = [HistoryEvent(dishId: "pho-bo-house", type: .accepted, timestamp: now)]
        events += (0..<5).map { _ in HistoryEvent(dishId: "pho-bo-house", type: .impression, timestamp: now) }
        #expect(abs(taste(events, now: now).dish[i("pho-bo-house")]! - 0.5 / 4.5) < 1e-12)
    }

    @Test func personalIsClipped() {
        let lots = (0..<200).map { HistoryEvent(dishId: "tonkotsu-ramen", type: .confirmedEaten, timestamp: ago(Double($0) * 0.5)) }
        let t = taste(lots, now: now)
        #expect(t.personal(i("tonkotsu-ramen")) == EngineConfig.default.personalClip)
        let hate = (0..<200).map { HistoryEvent(dishId: "tonkotsu-ramen", type: .rejected, timestamp: ago(Double($0) * 0.5)) }
        #expect(taste(hate, now: now).personal(i("tonkotsu-ramen")) >= -EngineConfig.default.personalClip)
    }

    @Test func forgettingADishRemovesItsTerm() {
        let log = [
            HistoryEvent(dishId: "pho-bo-house", type: .confirmedEaten, timestamp: ago(3)),
            HistoryEvent(dishId: "pad-thai", type: .confirmedEaten, timestamp: ago(2)),
        ]
        let forgot = log.filter { $0.dishId != "pho-bo-house" }
        let t = taste(forgot, now: now)
        #expect(t.dish[i("pho-bo-house")] == nil)
        #expect(t.dish[i("pad-thai")] != nil)
    }

    @Test func learningIsDeterministicAcrossLogOrder() {
        let log = (0..<30).map { k in
            HistoryEvent(dishId: idx.dishes[k % idx.dishes.count].id,
                         type: [.accepted, .rejected, .confirmedEaten, .impression][k % 4], timestamp: ago(Double(k)))
        }
        #expect(taste(log, now: now).personalByDish == taste(log.reversed(), now: now).personalByDish)
    }
}
