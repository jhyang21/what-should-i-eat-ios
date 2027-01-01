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
        decide("reveal-guided", wanted: "revealed, guided", drive: { guided($0) }, reached: {
            revealed($0, mode: .guided) && showsEveryTile($0)
        }),
        decide("reveal-instant", wanted: "revealed, instant", drive: { $0.justTellMe(on: $0.revision) }, reached: {
            revealed($0, mode: .instant)
        }),
        decide(
            "reveal-restricted", wanted: "revealed with notices and disclosures",
            restrictions: { _ in RestrictionSettings(presets: ["vegetarian", "gluten_free"], custom: ["durian"]) },
            drive: { $0.justTellMe(on: $0.revision) },
            reached: {
                guard case let .revealed(reveal) = $0.state else { return false }
                return !reveal.recommendation.primary.notices.isEmpty && !reveal.recommendation.disclosures.isEmpty
            }
        ),
        decide("reveal-refined", wanted: "revealed after Lighter", drive: { model in
            guided(model)
            seen(model)
            model.refine(.lighter, on: model.revision)
        }, reached: {
            guard revealed($0, mode: .guided), case let .refine(refinement)? = $0.session?.actions.last else { return false }
            return refinement.kind == .lighter
        }),
        decide("reveal-no-improvement", wanted: "revealed with a closest match", drive: { model in
            guided(model)
            // "Lighter" until no lighter dish is left. Each one that takes
            // leads with a strictly lighter dish, so it ends.
            repeat { seen(model) } while model.refine(.lighter, on: model.revision) == .done
        }, reached: {
            guard case let .revealed(reveal) = $0.state else { return false }
            return reveal.closest != nil
        }),
        decide("reveal-updated", wanted: "revealed, updated for restrictions", drive: { model in
            // A swap, then a restriction the swapped dish breaks: the
            // rebuild drops the swap (D4). The first ingredient that takes
            // the dish out does it.
            model.justTellMe(on: model.revision)
            seen(model)
            guard case let .revealed(before) = model.state, let tile = before.alternatives.first?.dish else { return }
            model.choose(tile.id, on: model.revision)
            for ingredient in tile.ingredients {
                let entry = ingredient.replacingOccurrences(of: "_", with: " ")
                try model.deps.store.restrictions.save(RestrictionSettings(custom: [entry]))
                model.rebuild()
                if isUpdated(model) { break }
            }
        }, reached: { isUpdated($0) }),
        decide(
            "reveal-ask-without", wanted: "revealed with an \"Ask without\" line",
            restrictions: { _ in RestrictionSettings(presets: ["vegan"]) },
            catalogue: withLeaveOffs,
            drive: { $0.justTellMe(on: $0.revision) },
            reached: {
                guard case let .revealed(reveal) = $0.state else { return false }
                return reveal.recommendation.primary.ask?.ask == leaveOff
            }
        ),
        decide("reveal-long-names", wanted: "revealed over the longest names", catalogue: longestNames, drive: {
            $0.justTellMe(on: $0.revision)
        }, reached: { revealed($0, mode: .instant) && showsEveryTile($0) }),
        decide("decide-no-dishes", wanted: "noDishes(canUndo)", restrictions: allPresets, drive: { model in
            // Answers never empty the filter (only restrictions take a dish
            // out for good), so "Not this" runs out the dishes the presets
            // leave. Bounded by the catalogue size.
            model.justTellMe(on: model.revision)
            for _ in model.deps.catalogue.dishes {
                guard case .revealed = model.state else { break }
                seen(model)
                model.refine(.notThis, on: model.revision)
            }
        }, reached: {
            if case .noDishes(_, canUndo: true) = $0.state { true } else { false }
        }),
        decide("decide-no-dishes-restrictions", wanted: "noDishes", drive: { try restrictingAll($0) }, reached: {
            if case .noDishes(_, canUndo: false) = $0.state { true } else { false }
        }),
    ]

    /// Every preset the catalogue offers. `nonisolated`: it is passed as
    /// the nonisolated `restrictions` function, which a main-actor
    /// function cannot convert to.
    nonisolated private static func allPresets(_ catalogue: Catalogue) -> RestrictionSettings {
        RestrictionSettings(presets: catalogue.vocabulary.restrictions.map(\.id))
    }

    /// Every preset, then from each pick the ingredient most dishes list and
    /// no entry names yet, as a custom entry, until no dish is left. The
    /// entries follow the catalogue. Each can draw a notice line, so taking
    /// the commonest ingredient keeps the page short: with the 14
    /// lines of commit f092f39, the tour's last screen in small-default
    /// rested one wholly under the status bar, where the audit's contrast
    /// call can run out of time (DesignDoc.md, section 9).
    private static func restrictingAll(_ model: DecideModel) throws {
        let dishes = model.deps.catalogue.dishes
        let words = { (id: String) in id.replacingOccurrences(of: "_", with: " ") }
        let uses = Dictionary(dishes.flatMap(\.ingredients).map { (words($0), 1) }, uniquingKeysWith: +)
        var settings = allPresets(model.deps.catalogue)
        for _ in dishes {
            try model.deps.store.restrictions.save(settings)
            model.justTellMe(on: model.revision)
            guard case let .revealed(reveal) = model.state,
                  let next = reveal.recommendation.primary.dish.ingredients.map(words)
                      .filter({ !settings.custom.contains($0) })
                      .max(by: { (uses[$0, default: 0], $0) < (uses[$1, default: 0], $1) })
            else { break }
            settings.custom.append(next)
            seen(model)
            model.startOver(on: model.revision)
        }
    }

    /// How many questions `guided` answers. Owner: branch A; three cites
    /// enough answers in the reason to show its longest form.
    private static let guidedAnswers = 3

    /// "Help me choose", the first option three times, then "Just tell me"
    /// if the engine still asks: a guided pick whose reason cites the
    /// answers.
    private static func guided(_ model: DecideModel) {
        answeringFirst(model, count: guidedAnswers)
        if case .asking = model.state { model.justTellMe(on: model.revision) }
    }

    /// The reveal has settled on screen, as the view reports it: a reveal
    /// act runs only then (2.4).
    private static func seen(_ model: DecideModel) {
        model.dishDidAppear(revision: model.revision)
    }

    /// "Help me choose", then up to `count` questions answered, each with
    /// its first option; it stops early if the engine stops asking.
    private static func answeringFirst(_ model: DecideModel, count: Int) {
        model.helpMeChoose(on: model.revision)
        for _ in 0..<count {
            guard case let .asking(asked) = model.state, let first = asked.options.first else { break }
            model.answer(first.id, on: model.revision)
        }
    }

    /// A guided session asking its question after `count` answers, each
    /// the first option. The engine promises only two questions
    /// (`minQuestions`); the third holds for the fixture seed, and
    /// `reached` fails the fixture test if it stops holding.
    private static func question(_ name: String, count: Int) -> FeatureFixture {
        decide(name, wanted: "asking after \(count) answers", drive: { answeringFirst($0, count: count) }, reached: {
            guard case .asking = $0.state else { return false }
            return $0.session?.actions.count == count
        })
    }

    /// The bundled vocabulary over the 12 dishes with the longest names,
    /// ties by id. Owner: branch A; 12 is enough for one reveal and every
    /// alternative the engine offers (`showsEveryTile`, which fails the
    /// fixture test if they fall short), all of them long. `nonisolated`, as
    /// `allPresets` is.
    nonisolated private static func longestNames(_ bundled: Catalogue) -> Catalogue {
        let dishes = bundled.dishes
            .sorted { ($0.name.count, $1.id) > ($1.name.count, $0.id) }
            .prefix(12)
        return Catalogue(vocabulary: bundled.vocabulary, dishes: Array(dishes))
    }

    /// `Dish.Adaptation.ask` for an item the kitchen can leave off
    /// (`enums.json`, `asks`).
    nonisolated private static let leaveOff = "leave_off"

    /// The bundled vocabulary over the dishes with an item to leave off:
    /// under a diet that may ask, the ones that pass do so by asking.
    nonisolated private static func withLeaveOffs(_ bundled: Catalogue) -> Catalogue {
        Catalogue(
            vocabulary: bundled.vocabulary,
            dishes: bundled.dishes.filter { $0.adaptable.contains { $0.ask == leaveOff } })
    }

    /// A rebuild dropped an act the new restrictions refuse.
    private static func isUpdated(_ model: DecideModel) -> Bool {
        guard case let .revealed(reveal) = model.state, case .updatedForRestrictions = reveal.notice else { return false }
        return true
    }

    private static func revealed(_ model: DecideModel, mode: SessionMode) -> Bool {
        guard case .revealed = model.state else { return false }
        return model.mode == mode
    }

    /// As many "Or maybe" tiles as the engine offers: the tour counts and
    /// compares the tiles of `reveal-guided` and `reveal-long-names`
    /// (`TourChecks.alternativesLineUp`).
    private static func showsEveryTile(_ model: DecideModel) -> Bool {
        guard case let .revealed(reveal) = model.state else { return false }
        return reveal.alternatives.count == EngineConfig().alternatives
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
        catalogue: ((Catalogue) -> Catalogue)? = nil,
        introDone: Bool = true,
        drive: @escaping (DecideModel) throws -> Void,
        reached: @escaping (DecideModel) -> Bool
    ) -> FeatureFixture {
        FeatureFixture(name) {
            var parts = FixtureParts()
            if let catalogue { parts.catalogue = catalogue(try Catalogue.bundled()) }
            parts.introDone = introDone
            let deps = try FeatureDependencies.fixture(parts)
            try deps.store.restrictions.save(restrictions(deps.catalogue))
            let shell = AppShell(fixture: deps)
            let model = shell.decide
            try drive(model)
            model.showStill()
            guard reached(model) else { throw FixtureMissedState(wanted: wanted, got: model.stateName) }
            return AnyView(RootScene(shell: shell))
        }
    }
}
#endif
