import Foundation
import Testing
@testable import DishCatalogue
@testable import DishEngine

/// Each stop rule (spec section 3, "Stop") fires on its own, with the other
/// rules switched off, and the rules rank only dishes that can be shown.
@Suite struct StopRuleTests {
    /// One dish per family, so the diverse top-4 may take any of them.
    static let distinct = ["pad-thai", "oatmeal", "margherita-pizza", "pho-bo-house", "bibimbap", "chana-masala", "banh-mi"]

    /// Whether the stop rules fire on `mass` (dish id → posterior) when the
    /// best question left scores `topScore` bits/s.
    func stops(_ mass: [(String, Double)], topScore: Double = 1, config: EngineConfig = .default,
               dishes: [Dish]? = nil) -> Bool {
        let idx = toyIndex(dishes ?? mass.map { Fixture.dish($0.0) }, config: config)
        let post = Posterior(indices: mass.map { idx.indexById[$0.0]! }, p: mass.map(\.1))
        let n = idx.dishes.count
        let s = SessionState(logw: Array(repeating: 0, count: n), excluded: Array(repeating: false, count: n))
        return s.shouldStop(post, topScore: topScore, core: idx)
    }

    func only(_ rule: String) -> EngineConfig {
        var c = EngineConfig()
        if rule != "top" { c.stopTopMass = 2 }
        if rule != "diverse" { c.stopDiverseMass = 2 }
        if rule != "floor" { c.stopMinScore = 0 }
        return c
    }

    func spread(_ top: [Double]) -> [(String, Double)] {
        let rest = (1 - top.reduce(0, +)) / Double(Self.distinct.count - top.count)
        return Self.distinct.enumerated().map { ($1, $0 < top.count ? top[$0] : rest) }
    }

    @Test func topMassAndRatioFireTogetherOnly() {
        let c = only("top")
        #expect(stops(spread([0.4, 0.2]), config: c))
        // Ratio 1.33 < 1.5.
        #expect(!stops(spread([0.4, 0.3]), config: c))
        // Ratio above 3, but p₁ < 0.35.
        #expect(!stops(spread([0.34, 0.11]), config: c))
    }

    @Test func diverseMassCountsOneDishPerFamily() {
        let c = only("diverse")
        // Four dishes of one family hold 0.8, but the diverse top-4 takes one
        // of them and three from the rest: 0.2 + 0.15 < 0.7.
        let pad = Fixture.dish("pad-thai")
        let cluster = (0..<4).map { pad.with(id: "pad-\($0)") }
        let others = ["oatmeal", "margherita-pizza", "pho-bo-house", "bibimbap"].map { Fixture.dish($0) }
        let mass = cluster.map { ($0.id, 0.2) } + others.map { ($0.id, 0.05) }
        #expect(!stops(mass, config: c, dishes: cluster + others))
        // The same 0.8 over four families fires.
        let fourFamilies = Array(Self.distinct.prefix(4)).map { ($0, 0.2) } + Self.distinct.dropFirst(4).map { ($0, 0.2 / 3) }
        #expect(stops(fourFamilies, config: c))
    }

    @Test func scoreFloorFiresBelowTheBestScoreOnly() {
        let c = only("floor")
        let flat = spread([])
        #expect(stops(flat, topScore: 0.049, config: c))
        #expect(!stops(flat, topScore: 0.05, config: c))
    }

    /// A drink at 0.40 over food at 0.20: the drink is never the primary, so
    /// p₁ is the food's 0.20 and no rule fires. Before, the drink's 0.40 and
    /// ratio 2 stopped the session and showed the 0.20 dish.
    @Test func heldBackDishesNeverRankInTheStopRules() {
        let drink = Fixture.dish("pho-bo-house").with(id: "a-drink", course: "drink")
        let food = Self.distinct.filter { $0 != "pho-bo-house" }.map { Fixture.dish($0) }
        let rest = 0.4 / Double(food.count - 1)
        let mass = [("a-drink", 0.4)] + food.enumerated().map { ($1.id, $0 == 0 ? 0.2 : rest) }
        let dishes = [drink] + food
        let idx = toyIndex(dishes)
        #expect(idx.isHeld[idx.indexById["a-drink"]!])
        #expect(!stops(mass, dishes: dishes))
        // The same numbers with a main course in its place stop.
        let main = Fixture.dish("pho-bo-house").with(id: "a-drink")
        #expect(stops(mass, dishes: [main] + food))
    }

    /// Two dishes no question can tell apart: every plan has EIG 0, so the
    /// engine recommends at once, before `minQuestions`.
    @Test func twinDishesAskNoQuestion() {
        let d = Fixture.dish("pho-bo-house")
        let twins = Engine(catalogue: Fixture.catalogue([d, d.with(id: "pho-twin")]))
        guard case .recommend = twins.startSession(context: context()).nextStep else {
            Issue.record("twins asked a question")
            return
        }
        // Two dishes that differ still ask.
        let pair = Engine(catalogue: Fixture.catalogue([d, Fixture.dish("pad-thai")]))
        guard case .ask = pair.startSession(context: context()).nextStep else {
            Issue.record("a pair that differs asked nothing")
            return
        }
    }
}
