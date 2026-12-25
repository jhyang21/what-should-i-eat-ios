#if DEBUG
import DishEngine
import Foundation
import Testing
// `engineHistory()` is internal: a read with no mark, for checks only.
@testable import WSIEData
@testable import WSIEFeatures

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
    /// Answers a guided session gives before "Just tell me". Owner: branch
    /// A; enough for an answer to drop with a later one kept.
    static let guidedAnswers = 3

    /// A session from home with no restrictions, no taste log and no
    /// opener, so each seed gives the same session wherever the search
    /// starts.
    private func fresh(_ harness: DecideHarness, _ model: DecideModel, seed: UInt64) throws {
        model.startOver()
        try harness.deps.store.resetTaste()
        try harness.deps.store.restrictions.save(RestrictionSettings())
        try harness.deps.store.settings.setPreviousOpener(nil)
        harness.seed.value = seed
    }

    /// The first option for each question, then "Just tell me".
    private func guided(_ model: DecideModel) {
        model.helpMeChoose()
        for _ in 0..<Self.guidedAnswers {
            guard case let .asking(asked) = model.state, let first = asked.options.first else { break }
            model.answer(first.id, to: asked.question.id)
        }
        if case .asking = model.state { model.justTellMe() }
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
        let (made, settings) = try #require(try droppedAnswerKeptLater(harness, model))
        try checkRebuilt(model, made: made, settings, harness)
        #expect(model.stateName.hasSuffix("updated for restrictions"))
    }

    /// The notice stays while a drop does: after an Undo of a later act,
    /// and after a relaunch.
    @Test func theNoticeOutlivesUndoAndRelaunch() throws {
        let harness = try DecideHarness()
        let model = harness.model()
        _ = try #require(try droppedAnswerKeptLater(harness, model))
        model.settle()
        model.refine(.notThis)
        guard case .refine? = model.session?.actions.last else {
            Issue.record("Not this found nothing better: \(model.stateName)")
            return
        }
        #expect(model.notice == nil)
        model.undo()
        #expect(model.stateName.hasSuffix("updated for restrictions"))
        let relaunched = harness.model()
        #expect(relaunched.stateName.hasSuffix("updated for restrictions"))
    }

    /// Searches seeds and presets for a guided session whose rebuild drops
    /// an answer and keeps a later one, and leaves `model` on it. The acts
    /// made and the restrictions, or nil when no case showed.
    private func droppedAnswerKeptLater(
        _ harness: DecideHarness, _ model: DecideModel
    ) throws -> ([SessionAction], RestrictionSettings)? {
        let presets = harness.deps.catalogue.vocabulary.restrictions.map { RestrictionSettings(presets: [$0.id]) }
        for seed in Self.seeds {
            for settings in presets {
                try fresh(harness, model, seed: seed)
                guided(model)
                let made = model.session?.actions ?? []
                try harness.restrict(model, settings)
                let kept = model.session?.actions ?? []
                let answers = made.indices.filter { if case .answer = made[$0] { true } else { false } }
                guard case .revealed = model.state,
                      let dropped = answers.first(where: { !kept.contains(made[$0]) }),
                      answers.contains(where: { $0 > dropped && kept.contains(made[$0]) }) else { continue }
                return (made, settings)
            }
        }
        Issue.record("no seed and preset dropped an answer and kept a later one")
        return nil
    }

    /// "Just tell me" when the fresh session already recommends (one dish
    /// left): the session is instant, and a rebuild or relaunch under the
    /// same restrictions drops nothing.
    @Test func justTellMeThatChangesNothingIsInstantAndNoDrop() throws {
        let harness = try DecideHarness()
        try harness.deps.store.restrictions.save(try restrictionsAFreshSessionRecommendsUnder(harness.deps))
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

    /// Restrictions under which a new session recommends before it asks:
    /// each step leaves out an ingredient of the instant pick, one that
    /// leaves some dish. Built from the catalogue, so it holds as it grows.
    private func restrictionsAFreshSessionRecommendsUnder(_ deps: FeatureDependencies) throws -> RestrictionSettings {
        var settings = RestrictionSettings()
        var context = try freshContext(deps, seed: 1)
        func start(_ settings: RestrictionSettings) -> Session {
            context.restrictions = settings
            return deps.engine.startSession(context: context)
        }
        for _ in deps.catalogue.dishes {
            let session = start(settings)
            if case .recommend = session.nextStep { return settings }
            guard case let .recommend(instant) = session.recommendNow().nextStep else { break }
            let next = instant.primary.dish.ingredients
                .map { $0.replacingOccurrences(of: "_", with: " ") }
                .filter { !settings.custom.contains($0) }
                .map { settings.custom + [$0] }
                .first { custom in
                    if case .noDishes = start(RestrictionSettings(custom: custom)).nextStep { false } else { true }
                }
            guard let next else { break }
            settings.custom = next
        }
        Issue.record("no restrictions made a new session recommend before asking")
        return settings
    }

    /// Every preset with fewer and fewer custom entries, the fewest dishes
    /// first: there a refine finds nothing better soonest.
    private func tighterSets(_ harness: DecideHarness) throws -> [RestrictionSettings] {
        let emptying = try emptyingRestrictions(harness.deps)
        let presets = harness.deps.catalogue.vocabulary.restrictions.map(\.id)
        return stride(from: emptying.custom.count - 1, through: 0, by: -1).map {
            RestrictionSettings(presets: presets, custom: Array(emptying.custom.prefix($0)))
        }
    }

    // 2.
    @Test func aRefineWithNoStrictImprovementIsDropped() throws {
        let harness = try DecideHarness()
        let model = harness.model()
        for settings in try tighterSets(harness) {
            for seed in Self.seeds {
                for kind in Refinement.Kind.allCases where kind != .notThis {
                    try fresh(harness, model, seed: seed)
                    model.justTellMe()
                    model.settle()
                    model.refine(kind)
                    let made = model.session?.actions ?? []
                    guard case .refine? = made.last else { continue }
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

    /// Undo takes back the last act that applied and every dropped act
    /// after it, so the snapshot keeps none of them (2.5). The case: a
    /// "Not this", then a refine that a tighter set drops while the "Not
    /// this" still applies.
    @Test func undoAlsoTakesBackTheDroppedActsAfterIt() throws {
        let harness = try DecideHarness()
        let model = harness.model()
        for settings in try tighterSets(harness) {
            for seed in Self.seeds {
                for kind in Refinement.Kind.allCases {
                    try fresh(harness, model, seed: seed)
                    model.justTellMe()
                    model.settle()
                    guard model.refine(.notThis) else { continue }
                    model.settle()
                    guard model.refine(kind) else { continue }
                    let made = model.session?.actions ?? []
                    try harness.restrict(model, settings)
                    guard case .revealed = model.state, model.session?.actions == Array(made.dropLast()) else { continue }
                    #expect(model.undo())
                    #expect(model.session?.actions == [.recommendNow])
                    let saved = try #require(try harness.deps.store.sessionSnapshot.load())
                    #expect(try JSONDecoder().decode(DecideSnapshot.self, from: saved.data).acts == [.recommendNow])
                    return
                }
            }
        }
        Issue.record("no refine dropped after a \"Not this\" that still applied")
    }

    // 3.
    @Test func justTellMeWithNoDishIsDroppedAndShowsNoDishFits() throws {
        let harness = try DecideHarness()
        let model = harness.model()
        model.justTellMe()
        let before = try #require(model.shown).primary.dish.id
        try harness.restrict(model, try emptyingRestrictions(harness.deps))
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
        let presets = harness.deps.catalogue.vocabulary.restrictions.map { RestrictionSettings(presets: [$0.id]) }
        var removed = false, alreadyPrimary = false, keptOffTheTiles = false
        search: for seed in Self.seeds {
            try fresh(harness, model, seed: seed)
            model.justTellMe()
            let tiles = try #require(model.shown).alternatives.map(\.dish.id)
            for tile in tiles {
                for settings in presets {
                    try fresh(harness, model, seed: seed)
                    model.justTellMe()
                    model.settle()
                    model.choose(tile)
                    let made = model.session?.actions ?? []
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
        guided(model)
        let made = model.session?.actions ?? []
        let before = try #require(model.shown).primary.dish.id
        try harness.restrict(model, try emptyingRestrictions(harness.deps))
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
            // Each session starts after the last one's events.
            harness.clock.advance(1)
            harness.seed.value = seed
            model.startOver()
            if seed.isMultiple(of: 2) {
                model.helpMeChoose()
                if case let .asking(asked) = model.state, let first = asked.options.first {
                    model.answer(first.id, to: asked.question.id)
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
        let logged = try harness.deps.store.events.engineHistory().filter { $0.timestamp > start }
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
        let eaten = try harness.deps.store.events.engineHistory().filter { $0.type == .confirmedEaten }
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
        #expect(try harness.deps.store.events.engineHistory().count == config.historyMax)
    }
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
