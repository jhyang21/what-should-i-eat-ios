#if DEBUG
import DishCatalogue
import DishEngine
import SwiftUI

/// Decide's named states (docs/app-spec.md, 4.2). Each drives the real
/// engine over the bundled catalogue to its state, so catalogue or engine
/// drift fails `FixtureTests` rather than the tour.
enum DecideFixtures {
    static let all: [FeatureFixture] = [
        decide("decide-first-launch", wanted: "home(firstLaunch)", introDone: false, drive: { _ in }, reached: {
            if case .home(firstLaunch: true) = $0.state { true } else { false }
        }),
        decide("decide-home", wanted: "home", drive: { _ in }, reached: {
            if case .home(firstLaunch: false) = $0.state { true } else { false }
        }),
        // One state per question screen, so each is its own screenshot.
        question("decide-questions-1", count: 0),
        question("decide-questions-2", count: 1),
        question("decide-questions-3", count: 2),
        decide("reveal-guided", wanted: "revealed, guided", drive: { model in
            model.show(try guided(model), canUndo: true)
        }, reached: { revealed($0, mode: .guided) }),
        decide("reveal-instant", wanted: "revealed, instant", drive: { model in
            model.show(try model.newSession().recommendNow(), canUndo: true)
        }, reached: { revealed($0, mode: .instant) }),
        decide(
            "reveal-restricted", wanted: "revealed with notices and disclosures",
            restrictions: { _ in RestrictionSettings(presets: ["vegetarian", "gluten_free"], custom: ["durian"]) },
            drive: { model in
                model.show(try model.newSession().recommendNow(), canUndo: true)
            },
            reached: {
                guard case let .revealed(reveal) = $0.state else { return false }
                return !reveal.recommendation.primary.notices.isEmpty && !reveal.recommendation.disclosures.isEmpty
            }
        ),
        decide("reveal-refined", wanted: "revealed after Lighter", drive: { model in
            guard case let .refined(session) = try guided(model).refining(.lighter) else { return }
            model.show(session, canUndo: true)
        }, reached: {
            revealed($0, mode: .guided) && $0.session?.actions.last == .refine(.lighter)
        }),
        decide("reveal-no-improvement", wanted: "revealed with no strict improvement", drive: { model in
            let session = try guided(model)
            model.show(session, canUndo: true)
            for kind in Refinement.Kind.allCases {
                if case let .noStrictImprovement(closest) = session.refining(Refinement(kind)),
                   case var .revealed(reveal) = model.state {
                    reveal.notice = .noStrictImprovement(closest: closest)
                    model.state = .revealed(reveal)
                    return
                }
            }
        }, reached: {
            guard case let .revealed(reveal) = $0.state, case .noStrictImprovement = reveal.notice else { return false }
            return true
        }),
        decide("reveal-long-names", wanted: "revealed over the longest names", longNames: true, drive: { model in
            model.show(try model.newSession().recommendNow(), canUndo: true)
        }, reached: { revealed($0, mode: .instant) }),
        decide("decide-no-dishes", wanted: "noDishes(canUndo)", restrictions: allPresets, drive: { model in
            // Answers never empty the filter (only restrictions take a dish
            // out for good), so "Not this" runs out the dishes the presets
            // leave. Bounded by the catalogue size.
            var session = try model.newSession().recommendNow()
            for _ in model.deps.catalogue.dishes {
                guard case .recommend = session.nextStep, case let .refined(next) = session.refining(.notThis)
                else { break }
                session = next
            }
            model.show(session, canUndo: true)
        }, reached: {
            if case .noDishes(_, canUndo: true) = $0.state { true } else { false }
        }),
        decide("decide-no-dishes-restrictions", wanted: "noDishes", drive: { model in
            // Every preset, then each pick's first ingredient as a custom
            // entry until no dish is left: the list follows the catalogue.
            var settings = allPresets(model.deps.catalogue)
            for _ in model.deps.catalogue.dishes {
                try model.deps.store.restrictions.save(settings)
                guard case let .recommend(pick) = try model.newSession().recommendNow().nextStep,
                      let next = pick.primary.dish.ingredients
                          .map({ $0.replacingOccurrences(of: "_", with: " ") })
                          .first(where: { !settings.custom.contains($0) })
                else { break }
                settings.custom.append(next)
            }
            model.show(try model.newSession(), canUndo: false)
        }, reached: {
            if case .noDishes(_, canUndo: false) = $0.state { true } else { false }
        }),
    ]

    /// Every preset the catalogue offers. `nonisolated`: it is passed as
    /// the nonisolated `restrictions` function, which a main-actor
    /// function cannot convert to.
    nonisolated private static func allPresets(_ catalogue: Catalogue) -> RestrictionSettings {
        RestrictionSettings(presets: catalogue.vocabulary.restrictions.map(\.id))
    }

    /// How many questions `guided` answers. Owner: branch A; three cites
    /// enough answers in the reason to show its longest form.
    private static let guidedAnswers = 3

    /// Questions answered with their first option three times, then
    /// "Just tell me" if the engine still asks: a guided pick whose reason
    /// cites the answers.
    private static func guided(_ model: DecideModel) throws -> Session {
        let session = try answeringFirst(model, count: guidedAnswers)
        if case .ask = session.nextStep { return session.recommendNow() }
        return session
    }

    /// A new session with up to `count` questions answered, each with its
    /// first option; it stops early if the engine stops asking.
    private static func answeringFirst(_ model: DecideModel, count: Int) throws -> Session {
        var session = try model.newSession()
        for _ in 0..<count {
            guard case let .ask(asked) = session.nextStep, let first = asked.options.first else { break }
            session = session.answering(asked.answer(first.id))
        }
        return session
    }

    /// A guided session asking its question after `count` answers, each
    /// the first option. The engine promises only two questions
    /// (`minQuestions`); the third holds for the fixture seed, and
    /// `reached` fails the fixture test if it stops holding.
    private static func question(_ name: String, count: Int) -> FeatureFixture {
        decide(name, wanted: "asking after \(count) answers", drive: { model in
            model.show(try answeringFirst(model, count: count), canUndo: false)
        }, reached: {
            guard case .asking = $0.state else { return false }
            return $0.session?.actions.count == count
        })
    }

    /// The bundled vocabulary over the 12 dishes with the longest names,
    /// ties by id. Owner: branch A; 12 is enough for one reveal and its
    /// two alternatives to all be long.
    private static func longestNames(_ bundled: Catalogue) -> Catalogue {
        let dishes = bundled.dishes
            .sorted { ($0.name.count, $1.id) > ($1.name.count, $0.id) }
            .prefix(12)
        return Catalogue(vocabulary: bundled.vocabulary, dishes: Array(dishes))
    }

    private static func revealed(_ model: DecideModel, mode: SessionMode) -> Bool {
        guard case let .revealed(reveal) = model.state else { return false }
        return reveal.recommendation.mode == mode
    }

    /// A Decide fixture: fixture dependencies (the intro flag as
    /// `introDone` says) with `restrictions` saved, a model `drive` brings
    /// to its state, then the root scene over it.
    /// Called with labels only, no trailing closures, so no argument can
    /// land on the wrong closure parameter.
    private static func decide(
        _ name: String,
        wanted: String,
        restrictions: @escaping (Catalogue) -> RestrictionSettings = { _ in RestrictionSettings() },
        longNames: Bool = false,
        introDone: Bool = true,
        drive: @escaping (DecideModel) throws -> Void,
        reached: @escaping (DecideModel) -> Bool
    ) -> FeatureFixture {
        FeatureFixture(name) {
            var parts = FixtureParts()
            if longNames { parts.catalogue = longestNames(try Catalogue.bundled()) }
            parts.introDone = introDone
            let deps = try FeatureDependencies.fixture(parts)
            try deps.store.restrictions.save(restrictions(deps.catalogue))
            let shell = AppShell(fixture: deps)
            let model = shell.decide
            try drive(model)
            guard reached(model) else { throw FixtureMissedState(wanted: wanted, got: model.stateName) }
            return AnyView(RootScene(shell: shell))
        }
    }
}
#endif
