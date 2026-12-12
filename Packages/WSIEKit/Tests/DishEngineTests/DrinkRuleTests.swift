import Foundation
import Testing
@testable import DishCatalogue
@testable import DishEngine

/// The drinks rule (spec section 3): the primary and the instant pick are
/// food; at most one alternative is a drink, and only after "Just a bite".
@Suite struct DrinkRuleTests {
    /// Fixtures plus drink copies of a few of them.
    static let engine: Engine = {
        let ds = Fixture.catalogue.dishes
        let drinks = ds.prefix(8).map { $0.with(id: $0.id + "-drink", course: DietModel.drinkCourse, format: "drink") }
        return Engine(catalogue: Fixture.catalogue(ds + drinks))
    }()

    @Test func ruleIdsAreInTheVocabulary() {
        #expect(Fixture.index.drinkAnswer != nil)
    }

    @Test func drinksFollowTheRule() {
        let idx = Self.engine.core
        var drinksShown = 0
        for seed in UInt64(0)..<300 {
            var bite = false
            let pickRandom = randomPick(seed)
            // Half the runs say "Just a bite" whenever asked.
            let pick: (AskedQuestion) -> String = { q in
                let id = q.question.id == CatalogueIndex.DrinkRule.question && seed % 2 == 0
                    ? CatalogueIndex.DrinkRule.option : pickRandom(q)
                if q.question.id == CatalogueIndex.DrinkRule.question && id == CatalogueIndex.DrinkRule.option { bite = true }
                return id
            }
            let ctx = context(hour: Int(seed % 24), day: 6 + Int(seed % 7), seed: seed)
            let (s, _) = run(Self.engine, ctx, pick: pick)
            if let r = instantPick(Self.engine, ctx) { #expect(!idx.isDrink[idx.indexById[r.primary.dish.id]!], "instant \(seed)") }
            guard let rec = recommendation(s) else { continue }
            #expect(rec.primary.dish.course != DietModel.drinkCourse, "\(seed)")
            let drinks = rec.alternatives.filter { $0.dish.course == DietModel.drinkCourse }.count
            #expect(drinks <= (bite ? 1 : 0), "\(seed)")
            drinksShown += drinks
        }
        #expect(drinksShown > 0)
    }

    /// With no food allowed, the engine says no dishes at once, rather than
    /// ask questions or lead with a drink.
    @Test func onlyDrinksMeansNoDishes() {
        let drinks = Fixture.catalogue.dishes.prefix(5).map { $0.with(course: DietModel.drinkCourse, format: "drink") }
        let engine = Engine(catalogue: Fixture.catalogue(drinks))
        let (s, asked) = run(engine, context(), pick: randomPick(1))
        #expect(asked.isEmpty)
        guard case .noDishes = s.nextStep else {
            Issue.record("expected no dishes, got \(s.nextStep)")
            return
        }
    }
}
