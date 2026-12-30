#if DEBUG
// `StrictBetter`, `Engine.core` and `CatalogueIndex` are internal: the
// dropped refine's case is picked by the refine's own rule.
import DishCatalogue
@testable import DishEngine
import Foundation
import Testing
import WSIEData
@testable import WSIEFeatures

extension MainActorTests {
    /// D4: a rebuild replays the session's acts under the new restrictions and
    /// drops each act that no longer applies (docs/app-spec.md 2.5, 7.2, one
    /// test per case). The cases are searched for over seeds and restriction
    /// sets built from the catalogue, so they hold as the catalogue grows; a
    /// search that finds no case fails, since the case would then go untested.
    @MainActor
    @Suite(.timeLimit(.minutes(1)))
    struct DecideRebuildTests {
        /// Seeds searched. Owner: branch A; more only if a case stops showing.
        static let seeds: [UInt64] = Array(1...8)
        /// A guided session and a preset whose rebuild drops an answer and
        /// keeps a later one, searched for once.
        private static let droppedAnswer = Result { try DecideRebuildTests().findDroppedAnswer() }

        /// A session from home with no restrictions, no taste log and no
        /// opener, so each seed gives the same session wherever the search
        /// starts.
        private func fresh(_ harness: DecideHarness, _ model: DecideModel, seed: UInt64) throws {
            try leave(model)
            try harness.deps.store.resetTaste()
            try harness.deps.store.restrictions.save(RestrictionSettings())
            try harness.deps.store.settings.setPreviousOpener(nil)
            harness.seed.value = seed
        }

        /// The first option for each of `answers` questions, then "Just tell
        /// me". False when the engine stopped asking first.
        private func guided(_ model: DecideModel, answers: Int) -> Bool {
            model.helpMeChoose()
            for _ in 0..<answers {
                guard case let .asking(asked) = model.state, let first = asked.options.first else { return false }
                model.answer(first.id)
            }
            guard case .asking = model.state else { return false }
            return model.justTellMe()
        }

        /// The rebuild's common promises: the acts kept are the acts made, in
        /// order; the notice shows, and the reveal plays, exactly when one
        /// dropped; every dish on screen (the primary, the tiles and a closest
        /// dish) passes the new restrictions by the hard filter itself, not by
        /// the engine's choosing.
        private func checkRebuilt(
            _ model: DecideModel, made: [SessionAction], _ settings: RestrictionSettings, _ harness: DecideHarness
        ) throws {
            let kept = model.session?.actions ?? []
            #expect(isSubsequence(kept, of: made))
            guard case let .revealed(reveal) = model.state else { return }
            #expect((model.notice != nil) == (kept.count < made.count))
            #expect(model.playsReveal == (kept.count < made.count))
            for dish in [reveal.recommendation.primary.dish.id] + DecideModel.tileIds(reveal).sorted() {
                #expect(passes(dish, settings, harness.deps), "\(dish)")
            }
        }

        // 1.
        @Test func anAnswerTheNewSessionDoesNotAskIsDroppedAndLaterOnesKept() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            let (made, settings) = try droppedAnswerKeptLater(harness, model)
            try checkRebuilt(model, made: made, settings, harness)
            #expect(model.stateName.hasSuffix("updated for restrictions"))
        }

        /// The notice stays while a drop does: after an Undo of a later act,
        /// and after a relaunch.
        @Test func theNoticeOutlivesUndoAndRelaunch() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            _ = try droppedAnswerKeptLater(harness, model)
            model.settle()
            model.refine(.notThis)
            guard case .refine? = model.session?.actions.last else {
                Issue.record("Not this found nothing better: \(model.stateName)")
                return
            }
            #expect(model.notice == nil)
            model.settle()
            #expect(model.undo())
            #expect(model.stateName.hasSuffix("updated for restrictions"))
            let relaunched = harness.model()
            #expect(relaunched.stateName.hasSuffix("updated for restrictions"))
        }

        /// Leaves `model` on a guided session rebuilt under a preset that
        /// dropped an answer and kept a later one. The acts made and the
        /// restrictions.
        private func droppedAnswerKeptLater(
            _ harness: DecideHarness, _ model: DecideModel
        ) throws -> ([SessionAction], RestrictionSettings) {
            let found = try Self.droppedAnswer.get()
            try fresh(harness, model, seed: found.seed)
            #expect(guided(model, answers: found.answers))
            let made = model.session?.actions ?? []
            try harness.restrict(model, found.settings)
            #expect(dropsAnAnswerAndKeepsALaterOne(model, made: made))
            return (made, found.settings)
        }

        /// Every length of guided session that ends in "Just tell me": the
        /// notice shows only on a reveal, and the engine's own end of the
        /// questions does not come back once an answer drops. Each session is
        /// made once and rebuilt under preset after preset: a rebuild replays
        /// every act made, whatever the last one dropped.
        private func findDroppedAnswer() throws -> (seed: UInt64, answers: Int, settings: RestrictionSettings) {
            let harness = try DecideHarness()
            let model = harness.model()
            for seed in Self.seeds {
                // Two answers at least, one to drop and one to keep.
                for answers in 2..<harness.deps.engine.config.questionCap {
                    try fresh(harness, model, seed: seed)
                    guard guided(model, answers: answers) else { break }
                    let made = model.session?.actions ?? []
                    for settings in presets(harness) {
                        try harness.restrict(model, settings)
                        if dropsAnAnswerAndKeepsALaterOne(model, made: made) { return (seed, answers, settings) }
                    }
                }
            }
            throw NoCase(wanted: "a preset that drops an answer and keeps a later one")
        }

        private func dropsAnAnswerAndKeepsALaterOne(_ model: DecideModel, made: [SessionAction]) -> Bool {
            guard case .revealed = model.state else { return false }
            let kept = model.session?.actions ?? []
            let answers = made.indices.filter { if case .answer = made[$0] { true } else { false } }
            guard let dropped = answers.first(where: { !kept.contains(made[$0]) }) else { return false }
            return answers.contains { $0 > dropped && kept.contains(made[$0]) }
        }

        /// Each preset on its own.
        private func presets(_ harness: DecideHarness) -> [RestrictionSettings] {
            harness.deps.catalogue.vocabulary.restrictions.map { RestrictionSettings(presets: [$0.id]) }
        }

        /// "Just tell me" when the fresh session already recommends (one dish
        /// left): the session is instant, and a rebuild or relaunch under the
        /// same restrictions drops nothing.
        @Test func justTellMeThatChangesNothingIsInstantAndNoDrop() throws {
            let harness = try DecideHarness()
            try harness.deps.store.restrictions.save(try RestrictionCases.oneDish.get())
            let context = try freshContext(harness.deps, seed: harness.seed.value)
            guard case .recommend = harness.deps.engine.startSession(context: context).nextStep else {
                Issue.record("a new session with one dish left should recommend before asking")
                return
            }
            let model = harness.model()
            model.justTellMe()
            #expect(model.stateName == "revealed, instant")
            model.rebuild()
            #expect(model.stateName == "revealed, instant")
            #expect(harness.model().stateName == "revealed, instant")
            let modes = harness.telemetry.events.compactMap(\.mode)
            #expect(!modes.isEmpty)
            #expect(modes.allSatisfy { $0 == .instant })
        }

        // 2.
        @Test func aRefineWithNoStrictImprovementIsDropped() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            for settings in try RestrictionCases.tighter() {
                for seed in Self.seeds {
                    for kind in Refinement.Kind.allCases where kind != .notThis {
                        try fresh(harness, model, seed: seed)
                        model.justTellMe()
                        model.settle()
                        guard model.refine(kind) else { continue }
                        let made = model.session?.actions ?? []
                        try harness.restrict(model, settings)
                        guard case .revealed = model.state, model.session?.actions.last == .recommendNow else { continue }
                        try checkRebuilt(model, made: made, settings, harness)
                        #expect(model.stateName.hasSuffix("updated for restrictions"))
                        return
                    }
                }
            }
            Issue.record("no refine lost its improvement under a tighter set")
        }

        /// `apply`, which the replay uses, drops a refine that names a dish no
        /// longer approved, and keeps it while the dish is approved.
        @Test func aRefineThatNamesAnUnapprovedDishIsDropped() throws {
            let bundled = try Catalogue.bundled()
            let named = try #require(bundled.dishes.first)
            let others = Array(bundled.dishes.dropFirst().prefix(40))
            var record = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(named)) as? [String: Any])
            for (status, kept) in [("approved", true), ("draft", false)] {
                record["review"] = ["status": status]
                let dish = try JSONDecoder().decode(Dish.self, from: JSONSerialization.data(withJSONObject: record))
                let engine = Engine(catalogue: Catalogue(vocabulary: bundled.vocabulary, dishes: others + [dish]))
                let context = SessionContext(
                    restrictions: .init(), now: Date(timeIntervalSince1970: 0), timeZone: .gmt, history: [], seed: 7)
                let revealed = engine.startSession(context: context).recommendNow()
                let act = SessionAction.refine(Refinement(.moreLike, dishId: dish.id))
                #expect((DecideModel.apply(act, to: revealed) != nil) == kept, "\(status)")
            }
        }

        /// A "More like this" still applies once the restrictions fail the dish
        /// it names, but no text on the reveal names that dish.
        @Test func aRefineOnADishNowRestrictedKeepsTheActAndNotTheName() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            for seed in Self.seeds {
                try fresh(harness, model, seed: seed)
                model.justTellMe()
                model.settle()
                let named = try #require(model.shown).primary.dish
                #expect(model.refine(.moreLike))
                #expect(try #require(model.shown).primary.reason.contains(named.name))
                let made = model.session?.actions
                try harness.restrict(model, try #require(restrictionsHiding(named, harness.deps)))
                let shown = try #require(model.shown)
                #expect(model.session?.actions == made)
                for pick in [shown.primary] + shown.alternatives {
                    #expect(!pick.reason.isEmpty)
                    #expect(!"\(pick.reason) \(pick.contrast ?? "")".contains(named.name))
                }
            }
        }

        /// Undo takes back the last act that applied and every dropped act
        /// after it, so the snapshot keeps none of them (2.5). The case: a
        /// "Not this", then a refine, then restrictions that leave two dishes
        /// neither of which improves on the refined one: the "Not this" still
        /// applies and the refine drops. Two, because with one dish left "Just
        /// tell me" changes nothing and drops as well.
        @Test func undoAlsoTakesBackTheDroppedActsAfterIt() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            for kind in Refinement.Kind.allCases {
                try fresh(harness, model, seed: 1)
                model.justTellMe()
                model.settle()
                #expect(model.refine(.notThis))
                model.settle()
                let refined = try #require(model.shown).primary.dish.id
                guard model.refine(kind) else { continue }
                let made = model.session?.actions ?? []
                let noBetter = dishesNoBetter(kind, than: refined, harness.deps)
                for (first, second) in zip(noBetter, noBetter.dropFirst()) {
                    guard let settings = restrictionsLeaving([first, second], harness.deps) else { continue }
                    try harness.restrict(model, settings)
                    guard case .revealed = model.state, model.session?.actions == Array(made.dropLast()) else { continue }
                    model.settle()
                    #expect(model.undo())
                    #expect(model.session?.actions == [.recommendNow])
                    let saved = try #require(try harness.deps.store.sessionSnapshot.load())
                    #expect(try JSONDecoder().decode(DecideSnapshot.self, from: saved.data).acts == [.recommendNow])
                    return
                }
            }
            Issue.record("no refine dropped after a \"Not this\" that still applied")
        }

        /// The dishes the engine may lead with that are no improvement on
        /// `dishId` for `kind`, by the refine's own rule. Empty for the kinds
        /// that have none ("Not this", "More like this").
        private func dishesNoBetter(_ kind: Refinement.Kind, than dishId: String, _ deps: FeatureDependencies) -> [String] {
            let core = deps.engine.core
            guard let axis = core.config.refineAxes[kind.rawValue], let star = core.indexById[dishId] else { return [] }
            let better = StrictBetter(
                attribute: axis.attribute, reference: core.attr(star, axis.attribute), lower: axis.lower)
            return core.dishes.indices
                .filter { $0 != star && !core.isHeld[$0] && !better.passes(core.attr($0, axis.attribute)) }
                .map { core.dishes[$0].id }
        }

        // 3.
        @Test func justTellMeWithNoDishIsDroppedAndShowsNoDishFits() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            let before = try #require(model.shown).primary.dish.id
            try harness.restrict(model, try RestrictionCases.emptying.get())
            #expect(model.stateName == "noDishes")
            #expect(model.session?.actions.isEmpty == true)
            // The act stays with the model: loosening brings the dish back.
            try harness.restrict(model, RestrictionSettings())
            #expect(model.shown?.primary.dish.id == before)
            #expect(model.notice == nil)
        }

        // 4.
        @Test func aChosenDishIsDroppedOnlyWhenItCannotLead() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            var removed = false, alreadyPrimary = false, keptOffTheTiles = false
            search: for seed in Self.seeds {
                try fresh(harness, model, seed: seed)
                model.justTellMe()
                let tiles = try #require(model.shown).alternatives.map(\.dish.id)
                for tile in tiles {
                    try fresh(harness, model, seed: seed)
                    model.justTellMe()
                    model.settle()
                    model.choose(tile)
                    let made = model.session?.actions ?? []
                    for settings in presets(harness) {
                        try harness.restrict(model, settings)
                        try checkRebuilt(model, made: made, settings, harness)
                        let primary = model.shown?.primary.dish.id
                        if model.session?.actions.last != .choose(dishId: tile) {
                            if primary == tile {
                                alreadyPrimary = true
                            } else {
                                #expect(try !canLead(tile, settings, harness.deps))
                                removed = true
                            }
                        } else {
                            #expect(primary == tile)
                            if try !onFreshReveal(tile, settings, seed: seed, harness) { keptOffTheTiles = true }
                        }
                        if removed, alreadyPrimary, keptOffTheTiles { break search }
                    }
                }
            }
            #expect(removed, "no chosen dish was removed by a preset")
            #expect(alreadyPrimary, "no chosen dish became the primary on its own")
            #expect(keptOffTheTiles, "no chosen dish led from off the new tiles")
        }

        /// Whether `dishId` is the primary or a tile of a fresh instant reveal
        /// under `settings`.
        private func onFreshReveal(
            _ dishId: String, _ settings: RestrictionSettings, seed: UInt64, _ harness: DecideHarness
        ) throws -> Bool {
            var context = try freshContext(harness.deps, seed: seed)
            context.restrictions = settings
            context.previousOpener = nil
            let session = harness.deps.engine.startSession(context: context).recommendNow()
            guard case let .recommend(recommendation) = session.nextStep else { return false }
            return ([recommendation.primary] + recommendation.alternatives).contains { $0.dish.id == dishId }
        }

        // 5.
        @Test func restrictionsThatPassNoDishKeepTheActs() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            #expect(guided(model, answers: 3))
            let made = model.session?.actions ?? []
            let before = try #require(model.shown).primary.dish.id
            try harness.restrict(model, try RestrictionCases.emptying.get())
            #expect(model.stateName == "noDishes")
            try harness.restrict(model, RestrictionSettings())
            #expect(model.session?.actions == made)
            #expect(model.shown?.primary.dish.id == before)
            #expect(model.notice == nil)
        }
    }

    /// 2.5's promise that a rebuild under the same restrictions is the same
    /// session, and case 6's other half (no drop, no notice): 60 seeds over a
    /// full taste log. Its own suite: at the history cap each replay is the
    /// slowest the engine gets (D14), and Debug is many times slower.
    @MainActor
    @Suite(.timeLimit(.minutes(5)))
    struct DecideSameSessionTests {
        static let seeds: [UInt64] = Array(1...60)

        @Test func aRebuildUnderTheSameRestrictionsChangesNothing() throws {
            let harness = try DecideHarness()
            try fillTasteLog(harness)
            let model = harness.model()
            for seed in Self.seeds {
                try leave(model)
                // Each session starts after the last one's events.
                harness.clock.advance(1)
                harness.seed.value = seed
                if seed.isMultiple(of: 2) {
                    model.helpMeChoose()
                    if case let .asking(asked) = model.state, let first = asked.options.first {
                        model.answer(first.id)
                    }
                    if case .asking = model.state { model.justTellMe() }
                } else {
                    model.justTellMe()
                    model.settle()
                    model.refine(.notThis)
                }
                let made = model.session?.actions
                let shown = model.shown
                model.rebuild()
                #expect(made?.isEmpty == false, "seed \(seed)")
                #expect(model.session?.actions == made, "seed \(seed)")
                #expect(model.shown?.primary.dish.id == shown?.primary.dish.id, "seed \(seed)")
                #expect(model.shown?.alternatives.map(\.dish.id) == shown?.alternatives.map(\.dish.id), "seed \(seed)")
                #expect(model.notice == nil, "seed \(seed)")
            }
        }

        /// "Not this" taps in `aRebuildReadsTheHistoryTheSessionStartedWith`.
        /// Owner: branch A; any number shows a read at the clock's time, since
        /// each event after the start pushes an older one out of the newest
        /// `historyMax`.
        static let sessionActs = 20

        /// A session's own events, logged after its start with the log at
        /// `historyMax`, change nothing its rebuild reads: the live start and
        /// the rebuild read the same events, one for one (2.5, step 1).
        @Test func aRebuildReadsTheHistoryTheSessionStartedWith() throws {
            let harness = try DecideHarness()
            try fillTasteLog(harness)
            harness.clock.advance(1)
            let model = harness.model()
            model.justTellMe()
            let live = try #require(model.session).context.history
            #expect(live.count == harness.deps.engine.config.historyMax)
            // A second apart, each logs a rejection and an impression.
            for _ in 0..<Self.sessionActs {
                harness.clock.advance(1)
                model.settle()
                model.refine(.notThis)
            }
            let start = try #require(model.session).context.now
            let logged = try harness.deps.store.loggedEvents().filter { $0.timestamp > start }
            #expect(logged.count == 2 * Self.sessionActs)
            model.rebuild()
            #expect(model.session?.context.history == live)
            #expect(model.notice == nil)
        }

        /// A meal chosen before the session and confirmed during it logs an
        /// event stamped before the start but written after it. The rebuild
        /// reads through the start's mark, so it reads what the live start
        /// read and shows the same picks (2.5, "History as of the start").
        @Test func aMealConfirmedDuringASessionLeavesItsRebuildAlone() throws {
            let harness = try DecideHarness()
            let dish = try #require(harness.deps.catalogue.dishes.first).id
            let meal = try harness.deps.store.history.record(dishId: dish, sessionId: nil, mode: .instant)
            harness.clock.advance(60)
            let model = harness.model()
            model.justTellMe()
            let live = try #require(model.session).context.history
            let shown = try #require(model.shown)
            harness.clock.advance(60)
            #expect(try harness.deps.store.history.confirm(meal.id, ate: true))
            let start = try #require(model.session).context.now
            let eaten = try harness.deps.store.loggedEvents().filter { $0.type == .confirmedEaten }
            #expect(eaten.map(\.dishId) == [dish])
            #expect(eaten.allSatisfy { $0.timestamp < start })
            model.rebuild()
            #expect(model.session?.context.history == live)
            #expect(model.shown?.primary.dish.id == shown.primary.dish.id)
            #expect(model.shown?.alternatives.map(\.dish.id) == shown.alternatives.map(\.dish.id))
            #expect(model.notice == nil)
        }

        /// `historyMax` events across the half year before the fixture's now,
        /// every kind the app logs on its own, over every dish in turn.
        private func fillTasteLog(_ harness: DecideHarness) throws {
            let config = harness.deps.engine.config
            let span = config.historyDays / 2 * 24 * 60 * 60
            let step = span / Double(config.historyMax)
            let kinds = TasteEventRepository.StandaloneKind.allCases
            let dishes = harness.deps.catalogue.dishes
            harness.clock.advance(-span)
            for index in 0..<config.historyMax {
                try harness.deps.store.events.record(
                    kinds[index % kinds.count], dishId: dishes[index % dishes.count].id, sessionId: nil, mode: .guided)
                harness.clock.advance(step)
            }
            #expect(try harness.deps.store.loggedEvents().count == config.historyMax)
        }
    }
}

/// Goes home from any screen, for a search that starts session after
/// session. Start over runs only on a settled reveal (2.4), and a refused
/// one would leave the old session to be tested again.
@MainActor
private func leave(_ model: DecideModel) throws {
    model.settle()
    model.startOver()
    try #require(model.session == nil)
}

/// Whether `part` is `whole` with some elements left out, order kept.
func isSubsequence<T: Equatable>(_ part: [T], of whole: [T]) -> Bool {
    var rest = whole[...]
    for item in part {
        guard let index = rest.firstIndex(of: item) else { return false }
        rest = rest[rest.index(after: index)...]
    }
    return true
}
#endif
