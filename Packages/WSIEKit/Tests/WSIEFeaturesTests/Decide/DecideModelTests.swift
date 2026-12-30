#if DEBUG
import DishEngine
import Foundation
import Testing
// `HistoryMark`'s init and fields are internal: a mark of another read rule.
@testable import WSIEData
import WSIEServices
@testable import WSIEFeatures

extension MainActorTests {
    /// Decide's model (docs/app-spec.md 2.2 to 2.5): learning events only once
    /// the dish is on screen, the revision and epoch fences, the snapshot and
    /// its restore window, and the order of telemetry.
    @MainActor
    @Suite(.timeLimit(.minutes(1)))
    struct DecideModelTests {
        // MARK: Home

        @Test func theFirstLaunchCardShowsUntilAnswered() throws {
            let harness = try DecideHarness(introDone: false)
            let model = harness.model()
            #expect(model.stateName == "home(firstLaunch)")
            model.dismissIntro()
            #expect(model.stateName == "home")
            #expect(harness.model().stateName == "home")
        }

        @Test func helpMeChooseAsksAndRecordsTheOpener() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.helpMeChoose()
            guard case let .asking(asked) = model.state else {
                Issue.record("wanted a question, got \(model.stateName)")
                return
            }
            #expect(asked.number == 1)
            #expect(try harness.deps.store.settings.previousOpener() == asked.question.id)
        }

        // MARK: Learning events (2.4)

        @Test func noImpressionUntilTheDishIsOnScreen() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            let dish = try #require(model.shown).primary.dish.id
            #expect(try harness.impressions().isEmpty)
            #expect(harness.sent() == [.sessionStarted])
            model.settle()
            #expect(try harness.impressions() == [dish])
            #expect(harness.sent() == [.sessionStarted, .dishShown])
            // Once per dish per session.
            model.settle()
            #expect(try harness.impressions() == [dish])
            #expect(harness.sent() == [.sessionStarted, .dishShown])
        }

        /// A played reveal that ends under a sheet logs once the sheet has
        /// gone, not before.
        @Test func aRevealUnderASheetLogsOnceTheSheetHasGone() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            model.settle()
            let before = try harness.impressions()
            model.refine(.notThis)
            harness.router.present(.settings)
            let dish = try #require(model.shown).primary.dish.id
            model.settle()
            model.coverDidClose()
            #expect(try harness.impressions() == before)
            harness.router.dismissSheet()
            model.coverDidClose()
            #expect(try harness.impressions() == before + [dish])
        }

        /// A rebuild under the open Restrictions sheet that drops no act shows
        /// its dish still, and the view reports it at once; it logs once the
        /// sheet has gone.
        @Test func aRebuildUnderTheRestrictionsSheetLogsOnceTheSheetHasGone() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            model.settle()
            let before = try harness.impressions()
            let first = try #require(model.shown).primary.dish
            let hiding = try #require(restrictionsHiding(first, harness.deps))
            harness.router.present(.restrictions(.settings))
            try harness.restrict(model, hiding)
            let dish = try #require(model.shown).primary.dish.id
            #expect(dish != first.id)
            #expect(!model.playsReveal)
            model.settle()
            #expect(try harness.impressions() == before)
            harness.router.dismissSheet()
            model.coverDidClose()
            #expect(try harness.impressions() == before + [dish])
        }

        @Test func aTileLogsOnlyOnceTheRevealHasSettled() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            let shown = try #require(model.shown)
            let tile = try #require(shown.alternatives.first).dish.id
            model.alternative(tile, isVisible: true)
            #expect(try harness.impressions().isEmpty)
            model.settle()
            #expect(try Set(harness.impressions()) == [shown.primary.dish.id, tile])
        }

        /// A tile seen while a sheet covers the settled reveal logs once the
        /// sheet has gone, not before.
        @Test func aTileSeenUnderASheetLogsOnceTheSheetHasGone() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            model.settle()
            let shown = try #require(model.shown)
            let tile = try #require(shown.alternatives.first).dish.id
            harness.router.present(.settings)
            model.alternative(tile, isVisible: true)
            #expect(try harness.impressions() == [shown.primary.dish.id])
            harness.router.dismissSheet()
            model.coverDidClose()
            #expect(try Set(harness.impressions()) == [shown.primary.dish.id, tile])
        }

        /// No act on the reveal runs before it has settled on screen, so none
        /// logs an impression, `dish_shown` or `dish_accepted` for a dish not
        /// yet seen (2.4). The view takes no tap until then either. Once it has
        /// settled, each runs.
        @Test(arguments: LateAct.allCases)
        func noRevealActRunsBeforeTheRevealHasSettled(_ act: LateAct) throws {
            let harness = try DecideHarness(introDone: false)
            let (model, _, tile) = try revealWithAnUndo(harness)
            let before = try Trace(harness, model)
            #expect(!model.takesActs)
            #expect(act.tap(model, tile: tile, on: model.revision) == .refused)
            #expect(try Trace(harness, model) == before)
            model.settle()
            #expect(act.tap(model, tile: tile, on: model.revision) == .done)
        }

        /// No act on the reveal runs under a sheet or the Nearby cover, though
        /// it has settled: a late tap as one opens does nothing. Each works
        /// again once the sheet or cover has gone.
        @Test(arguments: LateAct.allCases, [false, true])
        func noRevealActRunsUnderASheet(_ act: LateAct, underNearby: Bool) throws {
            let harness = try DecideHarness(introDone: false)
            let (model, _, tile) = try revealWithAnUndo(harness)
            model.settle()
            if underNearby {
                #expect(model.havingThis())
            } else {
                harness.router.present(.meals)
            }
            let before = try Trace(harness, model)
            #expect(!model.takesActs)
            #expect(act.tap(model, tile: tile, on: model.revision) == .refused)
            #expect(try Trace(harness, model) == before)
            harness.router.closeNearby()
            harness.router.dismissSheet()
            #expect(act.tap(model, tile: tile, on: model.revision) == .done)
        }

        @Test func aTileOutOfViewLogsNothing() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            let shown = try #require(model.shown)
            let tile = try #require(shown.alternatives.first).dish.id
            model.alternative(tile, isVisible: true)
            model.alternative(tile, isVisible: false)
            model.settle()
            #expect(try harness.impressions() == [shown.primary.dish.id])
        }

        /// The reveal for a screen that a rebuild replaced ends after the
        /// rebuild: the stale act logs nothing (the epoch case owed by 2.5).
        @Test func aRevealThatEndsAfterARebuildLogsNothing() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            let stale = model.revision
            try harness.restrict(model, RestrictionSettings(presets: ["vegetarian"]))
            #expect(model.revision != stale)
            model.dishDidAppear(revision: stale)
            #expect(try harness.impressions().isEmpty)
            let dish = try #require(model.shown).primary.dish.id
            model.settle()
            #expect(try harness.impressions() == [dish])
        }

        @Test func aRevealThatEndsAfterDeleteEverythingLogsNothing() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            try harness.wipe()
            model.settle()
            #expect(try harness.impressions().isEmpty)
            #expect(try harness.deps.store.sessionSnapshot.load() == nil)
        }

        @Test func noWritesAfterDeleteEverything() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            model.settle()
            try harness.wipe()
            model.refine(.notThis)
            // Settled, so the acts below fail for the stale epoch alone.
            model.settle()
            #expect(model.toggleSave(on: model.revision) == .failed)
            #expect(model.havingThis(on: model.revision) == .failed)
            #expect(try harness.deps.store.events.count() == 0)
            #expect(try harness.deps.store.history.all().isEmpty)
            #expect(try harness.deps.store.savedMeals.all().isEmpty)
            #expect(harness.router.nearby == nil)
            model.saveSnapshot()
            #expect(try harness.deps.store.sessionSnapshot.load() == nil)
            model.dismissIntro()
            #expect(try harness.deps.store.settings.introDone() == false)
            // The rebuild that the wiped restrictions set off saves nothing,
            // and neither does an act after it.
            model.rebuild()
            model.settle()
            model.refine(.notThis)
            #expect(try harness.deps.store.sessionSnapshot.load() == nil)
        }

        /// A model from before Delete everything neither clears the new
        /// model's snapshot nor sets the intro flag the wipe cleared.
        @Test func aModelFromBeforeDeleteEverythingClearsNothing() throws {
            let harness = try DecideHarness()
            let stale = harness.model()
            try harness.wipe()
            let fresh = harness.model()
            fresh.justTellMe()
            #expect(try harness.deps.store.sessionSnapshot.load() != nil)
            stale.startOver()
            #expect(try harness.deps.store.sessionSnapshot.load() != nil)
            stale.dismissIntro()
            #expect(try harness.deps.store.settings.introDone() == false)
        }

        /// A live start is a write too, so a failed read costs that start: home
        /// stays, nothing is written, and the next tap starts.
        @Test func oneFailedEpochReadCostsOneStart() throws {
            let harness = try DecideHarness()
            let store = harness.deps.store
            let model = harness.model()
            harness.failingEpochReads = 1
            #expect(model.justTellMe(on: model.revision) == .failed)
            #expect(model.stateName == "home")
            #expect(try store.sessionSnapshot.load() == nil)
            #expect(harness.sent() == [])
            #expect(model.justTellMe())
            #expect(try store.sessionSnapshot.load() != nil)
        }

        /// The model asks the reader before each write and keeps nothing, so
        /// one failed read costs one write: here the opening save, after the
        /// start's own read went through.
        @Test func oneFailedEpochReadCostsOneWrite() throws {
            let harness = try DecideHarness()
            let store = harness.deps.store
            let model = harness.model()
            harness.passingEpochReads = 1
            harness.failingEpochReads = 1
            model.justTellMe()
            #expect(harness.failingEpochReads == 0)
            #expect(try store.sessionSnapshot.load() == nil)
            let dish = try #require(model.shown).primary.dish.id
            model.settle()
            #expect(try harness.impressions() == [dish])
            #expect(try store.sessionSnapshot.load() != nil)
        }

        /// When the shell's rebuild after a wipe fails, it keeps the old model
        /// behind the restart screen. That model's reader is stale, so it
        /// writes nothing, even when its reads had failed before the wipe.
        @Test func aModelKeptAfterAWipeWritesNothingEvenAfterAFailedRead() throws {
            let harness = try DecideHarness()
            let store = harness.deps.store
            let model = harness.model()
            // The start goes through and its opening save fails, so a session
            // is live when the wipe comes.
            harness.passingEpochReads = 1
            harness.failingEpochReads = 1
            model.justTellMe()
            #expect(harness.failingEpochReads == 0)
            #expect(model.shown != nil)
            try harness.wipe()
            model.settle()
            model.refine(.notThis)
            model.settle()
            #expect(!model.toggleSave())
            #expect(!model.havingThis())
            model.saveSnapshot()
            model.dismissIntro()
            // A live start is a write too: none begins.
            model.startOver()
            model.justTellMe()
            #expect(model.session == nil)
            model.helpMeChoose()
            #expect(model.session == nil)
            #expect(try store.events.count() == 0)
            #expect(try store.history.all().isEmpty)
            #expect(try store.savedMeals.all().isEmpty)
            #expect(try store.sessionSnapshot.load() == nil)
            #expect(try store.settings.introDone() == false)
        }

        /// Two models on one store, as two scenes are: a live start ends every
        /// earlier session, so the model still showing one saves nothing over
        /// the newer session's snapshot, whatever it does next (2.5,
        /// "Snapshot"; the store refuses its mark as `endedSession`). The
        /// snapshot that loads is the newer one's, under its id and mark, and
        /// a relaunch shows it.
        @Test func twoModelsOneStoreOnlyTheNewerStartSaves() throws {
            let harness = try DecideHarness()
            let store = harness.deps.store
            let earlier = harness.model()
            earlier.justTellMe()
            earlier.settle()
            harness.clock.advance(1)
            // A launch restores the earlier session, so the new start is made
            // from its settled reveal.
            let later = harness.model()
            later.settle()
            later.justTellMe()
            later.settle()
            let laterMark = try #require(later.mark)
            #expect(earlier.mark != laterMark)
            let saved = try #require(try store.sessionSnapshot.load())
            harness.clock.advance(1)
            earlier.refine(.notThis)
            earlier.settle()
            _ = earlier.toggleSave()
            earlier.saveSnapshot()
            let loaded = try #require(try store.sessionSnapshot.load())
            #expect(loaded == saved)
            #expect(loaded.mark == laterMark)
            #expect(try JSONDecoder().decode(DecideSnapshot.self, from: loaded.data).sessionId == later.sessionId)
            let relaunched = harness.model()
            #expect(relaunched.sessionId == later.sessionId)
            #expect(relaunched.mark == laterMark)
        }

        @Test func notThisLogsARejection() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            let dish = try #require(model.shown).primary.dish.id
            model.settle()
            model.refine(.notThis)
            let rejected = try harness.deps.store.loggedEvents().filter { $0.type == .rejected }.map(\.dishId)
            #expect(rejected == [dish])
        }

        // MARK: Announcements (DesignDoc.md, The reveal)

        /// The dish is read out once, when its reveal has settled, and a still
        /// one after a relaunch or a rebuild that drops nothing is not.
        @Test func aPlayedDishIsReadOnceWhenItSettles() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            #expect(harness.announced.isEmpty)
            guard case let .revealed(reveal) = model.state else {
                Issue.record("wanted a reveal, got \(model.stateName)")
                return
            }
            let pick = reveal.recommendation.primary
            model.settle()
            model.settle()
            #expect(harness.announced == ["\(pick.dish.name). \(pick.reason)"])
            #expect(model.rebuild())
            model.settle()
            harness.model().settle()
            #expect(harness.announced.count == 1)
            // A new dish is read in its turn.
            #expect(model.refine(.notThis))
            model.settle()
            #expect(harness.announced.count == 2)
        }

        /// A reveal that ends under a sheet is read once the sheet has gone.
        @Test func aDishUnderASheetIsReadOnceTheSheetHasGone() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            harness.router.present(.settings)
            model.settle()
            #expect(harness.announced.isEmpty)
            harness.router.dismissSheet()
            model.coverDidClose()
            model.coverDidClose()
            #expect(harness.announced.count == 1)
        }

        /// A rebuild under the sheet that drops nothing shows its dish still.
        /// When it cut short a reveal nobody had heard, the dish is still read.
        @Test func aDishShownStillInPlaceOfAnUnheardRevealIsRead() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            let first = try #require(model.shown).primary.dish
            harness.router.present(.restrictions(.settings))
            try harness.restrict(model, try #require(restrictionsHiding(first, harness.deps)))
            #expect(!model.playsReveal)
            model.settle()
            #expect(harness.announced.isEmpty)
            harness.router.dismissSheet()
            model.coverDidClose()
            let dish = try #require(model.shown).primary.dish
            #expect(dish.id != first.id)
            #expect(harness.announced.count == 1)
            #expect(harness.announced.first?.hasPrefix("\(dish.name). ") == true)
        }

        /// A rebuild that drops an act says so before the dish.
        @Test func aDishReplayedForNewRestrictionsSaysSo() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            let tile = try #require(model.shown?.alternatives.first).dish
            model.settle()
            model.choose(tile.id)
            model.settle()
            try harness.restrict(model, try #require(restrictionsHiding(tile, harness.deps)))
            model.settle()
            let dish = try #require(model.shown).primary.dish
            #expect(harness.announced.last?.hasPrefix("Updated for your restrictions. \(dish.name). ") == true)
        }

        // MARK: Acts

        @Test func havingThisRecordsTheMealAndOpensNearby() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            let dish = try #require(model.shown).primary.dish.id
            model.settle()
            #expect(model.havingThis())
            let entry = try #require(try harness.deps.store.history.all().first)
            #expect(entry.dishId == dish)
            #expect(harness.router.nearby?.dishId == dish)
            #expect(harness.router.nearby?.historyEntryId == entry.id)
        }

        /// One decision per dish and session: "I'm having this" tapped again
        /// after Nearby closed reopens it over the same entry, with no second
        /// row, `accepted` event or telemetry. A tap while Nearby is open is
        /// refused.
        @Test(arguments: [SessionMode.guided, .instant])
        func havingThisAgainReopensNearbyOverTheSameEntry(_ mode: SessionMode) throws {
            let harness = try DecideHarness()
            let store = harness.deps.store
            let model = harness.model()
            if mode == .guided { model.helpMeChoose() }
            model.justTellMe()
            model.settle()
            #expect(model.mode == mode)
            #expect(model.havingThis())
            let entryId = try #require(harness.router.nearby).historyEntryId
            #expect(!model.havingThis())
            harness.router.closeNearby()
            model.coverDidClose()
            #expect(model.havingThis())
            #expect(harness.router.nearby?.historyEntryId == entryId)
            // A relaunch keeps the session's id, so the same row answers.
            harness.router.closeNearby()
            let relaunched = harness.model()
            relaunched.settle()
            #expect(relaunched.havingThis())
            #expect(harness.router.nearby?.historyEntryId == entryId)
            #expect(try store.history.all().map(\.id) == [entryId])
            #expect(try store.loggedEvents().filter { $0.type == .accepted }.count == 1)
            #expect(harness.sentCount(.dishAccepted) == 1)
            #expect(harness.sentCount(.guidedCompleted) == (mode == .guided ? 1 : 0))
        }

        /// A new session is a new decision, even for the same dish.
        @Test func havingThisInANewSessionAddsAnEntry() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            for _ in 0..<2 {
                model.justTellMe()
                model.settle()
                #expect(model.havingThis())
                harness.router.closeNearby()
                model.startOver()
            }
            #expect(try harness.deps.store.history.all().count == 2)
            #expect(harness.sentCount(.dishAccepted) == 2)
        }

        /// The funnel counts a guided session as completed once, however many
        /// dishes it accepts, across a relaunch too.
        @Test func aGuidedSessionCompletesOnce() throws {
            let harness = try DecideHarness()
            var model = harness.model()
            model.helpMeChoose()
            model.justTellMe()
            model.settle()
            var accepted = [try #require(model.shown).primary.dish.id]
            #expect(model.havingThis())
            for relaunches in [false, true] {
                harness.router.closeNearby()
                if relaunches {
                    model = harness.model()
                    model.settle()
                }
                let tile = try #require(model.shown?.alternatives.first { !accepted.contains($0.dish.id) }).dish.id
                model.choose(tile)
                model.settle()
                #expect(model.havingThis())
                accepted.append(tile)
            }
            #expect(model.mode == .guided)
            #expect(harness.sentCount(.dishAccepted) == accepted.count)
            #expect(harness.sentCount(.guidedCompleted) == 1)
        }

        // MARK: Late taps (2.4)

        /// Every act a view can send but an answer
        /// (`aLateSecondTapLeavesTheNextQuestionUnanswered`): each does
        /// something on the settled reveal of `revealWithAnUndo`.
        enum LateAct: CaseIterable, Sendable {
            case helpMeChoose, justTellMe, startOver, dismissIntro, refine, choose, undo, havingThis, toggleSave

            /// The act's result; for one that returns none, or only whether it
            /// ran, `.done` when it ran, else `.refused`.
            @MainActor
            func tap(_ model: DecideModel, tile: String, on shown: Int) -> DecideActResult {
                let revision = model.revision
                switch self {
                case .helpMeChoose: return model.helpMeChoose(on: shown)
                case .justTellMe: return model.justTellMe(on: shown)
                case .startOver: model.startOver(on: shown)
                case .dismissIntro: return model.dismissIntro(on: shown)
                case .refine: return model.refine(.notThis, on: shown)
                case .choose: model.choose(tile, on: shown)
                case .undo: return model.undo(on: shown) ? .done : .refused
                case .havingThis: return model.havingThis(on: shown)
                case .toggleSave: return model.toggleSave(on: shown)
                }
                return model.revision == revision ? .refused : .done
            }
        }

        /// Everything an act could change: a refused one leaves it equal.
        struct Trace: Equatable {
            let revision: Int
            let sessionId: String
            let actions: [SessionAction]?
            let isSaved: Bool
            let isNearbyOpen: Bool
            let sent: [TelemetryEventType]
            let events: Int
            let meals: Int
            let introDone: Bool
            let snapshot: Data?

            @MainActor
            init(_ harness: DecideHarness, _ model: DecideModel) throws {
                let store = harness.deps.store
                revision = model.revision
                sessionId = model.sessionId
                actions = model.session?.actions
                isSaved = model.isPrimarySaved
                isNearbyOpen = harness.router.nearby != nil
                sent = harness.sent()
                events = try store.events.count()
                meals = try store.history.all().count
                introDone = try store.settings.introDone()
                snapshot = try store.sessionSnapshot.load()?.data
            }
        }

        /// An instant session whose tile was swapped in: a reveal, not settled
        /// yet, with an Undo. With it, the revision the swap replaced and a
        /// tile with no impression yet.
        private func revealWithAnUndo(_ harness: DecideHarness) throws -> (DecideModel, replaced: Int, tile: String) {
            let model = harness.model()
            model.justTellMe()
            model.settle()
            let first = try #require(model.shown)
            let replaced = model.revision
            model.choose(try #require(first.alternatives.first).dish.id)
            let tile = try #require(model.shown?.alternatives.first { $0.dish.id != first.primary.dish.id }).dish.id
            return (model, replaced, tile)
        }

        @Test(arguments: LateAct.allCases)
        func anActOnAReplacedScreenDoesNothing(_ act: LateAct) throws {
            let harness = try DecideHarness(introDone: false)
            let (model, replaced, tile) = try revealWithAnUndo(harness)
            model.settle()
            let before = try Trace(harness, model)
            #expect(act.tap(model, tile: tile, on: replaced) == .refused)
            #expect(try Trace(harness, model) == before)
        }

        @Test func aTileSeenOnAReplacedScreenLogsNothing() throws {
            let harness = try DecideHarness()
            let (model, replaced, tile) = try revealWithAnUndo(harness)
            model.settle()
            let before = try harness.impressions()
            model.alternative(tile, isVisible: true, on: replaced)
            #expect(try harness.impressions() == before)
            model.alternative(tile, isVisible: true)
            #expect(try harness.impressions() == before + [tile])
        }

        /// A double tap on a button that starts a session, or that ends the
        /// questions, starts nothing more.
        @Test func aDoubleTapStartsOneSession() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            let home = model.revision
            #expect(model.helpMeChoose(on: home) == .done)
            #expect(model.helpMeChoose(on: home) == .refused)
            let question = model.revision
            #expect(model.justTellMe(on: question) == .done)
            #expect(model.justTellMe(on: question) == .refused)
            #expect(model.mode == .guided)
            #expect(harness.sentCount(.sessionStarted) == 1)
            // Home is a new screen too: a tap left over from the reveal does
            // not start a session there.
            let reveal = model.revision
            model.settle()
            model.startOver(on: reveal)
            #expect(model.justTellMe(on: reveal) == .refused)
            #expect(model.stateName == "home")
        }

        /// Pair questions share their option ids, so a late second tap names
        /// the screen it was made on and never answers the next question.
        @Test func aLateSecondTapLeavesTheNextQuestionUnanswered() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.helpMeChoose()
            guard case let .asking(first) = model.state, let option = first.options.first else {
                Issue.record("wanted a question, got \(model.stateName)")
                return
            }
            let answered = model.revision
            #expect(model.answer(option.id))
            guard case let .asking(second) = model.state, let next = second.options.first else {
                Issue.record("wanted a second question, got \(model.stateName)")
                return
            }
            let revision = model.revision
            // An option the second question has, so only the screen it names
            // can refuse it.
            #expect(!model.answer(next.id, on: answered))
            #expect(model.revision == revision)
            #expect(model.session?.actions.count == 1)
            #expect(harness.sentCount(.questionAnswered) == 1)
            // Nor does a tap as a sheet opens over the question.
            harness.router.present(.meals)
            #expect(!model.answer(next.id))
            #expect(model.revision == revision)
            harness.router.dismissSheet()
            #expect(model.answer(next.id))
        }

        /// Delete everything swaps in a new model. The root is keyed by its
        /// model, so no counter of the old one is compared with the new one's.
        @Test func theRootIsKeyedByItsModel() throws {
            let harness = try DecideHarness()
            let root = DecideArea.root(model: harness.model())
            #expect(String(reflecting: type(of: root)).contains("ObjectIdentifier"))
        }

        @Test func saveTogglesTheBookmark() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            let dish = try #require(model.shown).primary.dish.id
            model.settle()
            #expect(model.toggleSave())
            #expect(model.isPrimarySaved)
            #expect(try harness.deps.store.savedMeals.meal(dishId: dish, place: nil) != nil)
            #expect(harness.events.mealsChanged == 1)
            #expect(model.toggleSave())
            #expect(!model.isPrimarySaved)
            #expect(try harness.deps.store.savedMeals.meal(dishId: dish, place: nil) == nil)
        }

        /// A refine that finds nothing better keeps the dish and its revision,
        /// sets the notice and says so, so the view hides that chip (2.4).
        /// Restrictions that leave the fewest dishes come first: there a refine
        /// finds nothing better soonest.
        @Test func aRefineThatFindsNothingBetterKeepsTheDish() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            for settings in try RestrictionCases.tighter() {
                try harness.deps.store.restrictions.save(settings)
                model.startOver()
                model.justTellMe()
                model.settle()
                guard let session = model.session, let dish = model.shown?.primary.dish.id else { continue }
                let kind = DecideRevealCopy.refineKinds.first { kind in
                    if case .noStrictImprovement = session.refining(Refinement(kind, dishId: dish)) { true } else { false }
                }
                guard let kind else { continue }
                let revision = model.revision
                let announced = harness.announced.count
                #expect(model.refusedRefinements.isEmpty)
                #expect(model.refine(kind, on: revision) == .failed)
                // A second tap before the chip goes says and sends nothing more.
                let sent = harness.sent()
                #expect(model.refine(kind, on: revision) == .refused)
                #expect(harness.sent() == sent)
                #expect(harness.announced.dropFirst(announced) == [DecideRevealCopy.nothingBetter])
                // The view shows every chip but this one, until a new screen.
                #expect(model.refusedRefinements == [kind])
                #expect(model.revision == revision)
                #expect(model.shown?.primary.dish.id == dish)
                guard case let .noStrictImprovement(closest)? = model.notice else {
                    Issue.record("wanted the notice, got \(model.stateName)")
                    return
                }
                // The closest dish shows as a tile, so it too passes the
                // restrictions, by the hard filter itself.
                if let closest {
                    #expect(passes(closest.dish.id, settings, harness.deps), "\(closest.dish.id)")
                }
                model.rebuild()
                #expect(model.refusedRefinements.isEmpty)
                return
            }
            Issue.record("no refine found nothing better under any of the restrictions tried")
        }

        /// A refine that finds nothing better when no other dish could stand
        /// in (one dish passes): the notice comes with no closest dish, so no
        /// tile is added and the dish stays.
        @Test func aRefineWithNoClosestDishAddsNoTile() throws {
            let harness = try DecideHarness()
            let settings = try RestrictionCases.oneDish.get()
            try harness.deps.store.restrictions.save(settings)
            let model = harness.model()
            model.justTellMe()
            model.settle()
            let session = try #require(model.session)
            let dish = try #require(model.shown).primary.dish.id
            let kind = try #require(DecideRevealCopy.refineKinds.first { kind in
                if case .noStrictImprovement(closest: nil) = session.refining(Refinement(kind, dishId: dish)) {
                    true
                } else {
                    false
                }
            }, "no refine found nothing better with no closest dish")
            let revision = model.revision
            #expect(model.refine(kind, on: revision) == .failed)
            #expect(model.revision == revision)
            #expect(model.shown?.primary.dish.id == dish)
            guard case let .revealed(reveal) = model.state, case .noStrictImprovement(closest: nil)? = reveal.notice else {
                Issue.record("wanted the notice with no closest dish, got \(model.stateName)")
                return
            }
            #expect(DecideModel.tileIds(reveal) == Set(reveal.recommendation.alternatives.map(\.dish.id)))
        }

        /// The engine may name an "Or maybe" dish as the closest one. It then
        /// shows once, tagged, and still counts as a tile.
        @Test func aClosestDishAlreadyInTheRowShowsOnce() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            let shown = try #require(model.shown)
            let both = try #require(shown.alternatives.first)
            let reveal = RevealState(recommendation: shown, notice: .noStrictImprovement(closest: both))
            #expect(reveal.closest?.dish.id == both.dish.id)
            #expect(reveal.alternatives.map(\.dish.id) == shown.alternatives.dropFirst().map(\.dish.id))
            #expect(DecideModel.tileIds(reveal) == Set(shown.alternatives.map(\.dish.id)))
        }

        @Test func undoTakesBackARefine() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            #expect(!model.revealCanUndo)
            let first = try #require(model.shown).primary.dish.id
            model.settle()
            #expect(model.refine(.notThis))
            #expect(model.revealCanUndo)
            #expect(model.shown?.primary.dish.id != first)
            model.settle()
            #expect(model.undo())
            #expect(model.shown?.primary.dish.id == first)
            #expect(!model.revealCanUndo)
        }

        @Test func aSwapLeadsWithTheTileAndUndoes() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            let shown = try #require(model.shown)
            let tile = try #require(shown.alternatives.first).dish.id
            model.settle()
            model.choose(tile)
            #expect(model.shown?.primary.dish.id == tile)
            #expect(model.revealCanUndo)
            model.settle()
            #expect(model.undo())
            #expect(model.shown?.primary.dish.id == shown.primary.dish.id)
        }

        @Test func undoOnAQuestionGoesBackOne() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.helpMeChoose()
            #expect(!model.questionCanUndo)
            guard case let .asking(first) = model.state, let option = first.options.first else {
                Issue.record("wanted a question, got \(model.stateName)")
                return
            }
            #expect(model.answer(option.id))
            // The engine asks at least `minQuestions` (two).
            guard case .asking = model.state else {
                Issue.record("wanted a second question, got \(model.stateName)")
                return
            }
            #expect(model.questionCanUndo)
            #expect(model.undo())
            guard case let .asking(again) = model.state else {
                Issue.record("wanted a question, got \(model.stateName)")
                return
            }
            #expect(again.question.id == first.question.id)
        }

        /// A refine keeps the session's restrictions (2.3).
        @Test func aRefineKeepsTheRestrictions() throws {
            let harness = try DecideHarness()
            let settings = RestrictionSettings(presets: ["vegetarian"])
            try harness.deps.store.restrictions.save(settings)
            let model = harness.model()
            model.justTellMe()
            model.settle()
            model.refine(.notThis)
            guard case .refine? = model.session?.actions.last else {
                Issue.record("Not this found nothing better: \(model.stateName)")
                return
            }
            #expect(model.session?.context.restrictions == settings)
            let refined = try #require(model.shown)
            for pick in [refined.primary] + refined.alternatives {
                #expect(passes(pick.dish.id, settings, harness.deps), "\(pick.dish.id)")
            }
        }

        // MARK: Snapshot (2.5)

        /// The shell's background hook saves the session again, whatever
        /// happened to the last save.
        @Test func aBackgroundSaveKeepsTheSnapshot() throws {
            let harness = try DecideHarness()
            let shell = AppShell(fixture: harness.deps)
            shell.decide.justTellMe()
            try harness.deps.store.sessionSnapshot.clear()
            shell.didEnterBackground()
            #expect(try harness.deps.store.sessionSnapshot.load() != nil)
        }

        @Test func aSessionLiveAcrossDeleteEverythingNeverSavesAgain() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            try harness.wipe()
            model.rebuild()
            model.settle()
            model.refine(.lighter)
            model.saveSnapshot()
            #expect(try harness.deps.store.sessionSnapshot.load() == nil)
        }

        @Test func aFailedSaveNeverBlocksTheAct() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.justTellMe()
            let dish = try #require(model.shown).primary.dish.id
            model.settle()
            let acts = model.session?.actions.count ?? 0
            // After Delete everything every save throws `staleEpoch`.
            try harness.wipe()
            model.refine(.notThis)
            #expect(model.session?.actions.count == acts + 1)
            #expect(model.shown?.primary.dish.id != dish)
            #expect(try harness.deps.store.sessionSnapshot.load() == nil)
        }

        @Test func aRelaunchInsideTheWindowRestoresTheSessionStill() throws {
            let harness = try DecideHarness()
            let before = harness.model()
            before.helpMeChoose()
            guard case let .asking(asked) = before.state, let option = asked.options.first else {
                Issue.record("wanted a question, got \(before.stateName)")
                return
            }
            before.answer(option.id)
            harness.clock.advance(DecideModel.restoreWindow / 2)
            let after = harness.model()
            #expect(after.sessionId == before.sessionId)
            #expect(after.stateName == before.stateName)
            #expect(after.session?.actions == before.session?.actions)
            #expect(!after.playsReveal)
        }

        /// A snapshot whose history this build reads by another rule (an
        /// update since its start) is cleared, and the relaunch shows home, as
        /// for a snapshot of another version (2.5, "Snapshot"). The same bytes
        /// saved under the live mark with only its read rule changed stand in
        /// for a start made by another build: the row keeps the mark, the
        /// bytes hold none.
        @Test func aRelaunchUnderAChangedReadRuleStartsAtHome() throws {
            let harness = try DecideHarness()
            let store = harness.deps.store
            let before = harness.model()
            before.justTellMe()
            before.settle()
            let saved = try #require(try store.sessionSnapshot.load())
            let mark = saved.mark
            let otherBuild = HistoryMark(
                startedAt: mark.startedAt, lastEventId: mark.lastEventId, startSeq: mark.startSeq,
                readRule: mark.readRule + ";other build")
            try store.sessionSnapshot.save(saved.data, epoch: saved.epoch, mark: otherBuild)
            #expect(try store.sessionSnapshot.load()?.mark == otherBuild)
            let after = harness.model()
            #expect(after.stateName == "home")
            #expect(after.session == nil)
            #expect(try store.sessionSnapshot.load() == nil)
        }

        /// Every path that remakes the session keeps the live start's id and
        /// mark: a step, a rebuild, an undo and a restore. Each reads the
        /// history through that mark, so a write since the start (the "Not
        /// this" here) never reaches the rebuilt context, and every save names
        /// the same mark.
        @Test func everyRebuildKeepsTheStartsMark() throws {
            let harness = try DecideHarness()
            let store = harness.deps.store
            let model = harness.model()
            model.justTellMe()
            let mark = try #require(model.mark)
            let id = model.sessionId
            let history = try #require(model.session).context.history
            #expect(model.session?.context.now == mark.startedAt)
            #expect(try store.sessionSnapshot.load()?.mark == mark)
            harness.clock.advance(1)
            model.settle()
            #expect(model.refine(.notThis))
            #expect(model.mark == mark)
            harness.clock.advance(1)
            try harness.restrict(model, RestrictionSettings(presets: ["vegetarian"]))
            #expect(model.mark == mark)
            #expect(model.sessionId == id)
            #expect(model.session?.context.history == history)
            let revision = model.revision
            model.settle()
            #expect(model.undo(), "undo had no applied act to take back")
            #expect(model.revision > revision)
            #expect(model.mark == mark)
            #expect(model.sessionId == id)
            #expect(try store.sessionSnapshot.load()?.mark == mark)
            harness.clock.advance(60)
            let relaunched = harness.model()
            #expect(relaunched.mark == mark)
            #expect(relaunched.sessionId == id)
            #expect(relaunched.session?.context.now == mark.startedAt)
            #expect(relaunched.session?.context.history == history)
        }

        @Test func aRelaunchPastTheWindowStartsAtHome() throws {
            let harness = try DecideHarness()
            let before = harness.model()
            before.helpMeChoose()
            harness.clock.advance(DecideModel.restoreWindow)
            let after = harness.model()
            #expect(after.stateName == "home")
            #expect(after.session == nil)
            #expect(try harness.deps.store.sessionSnapshot.load() == nil)
            // A guided session that never showed a dish was abandoned.
            #expect(harness.sent().last == .guidedAbandoned)
        }

        @Test func aRestoredRevealKeepsItsImpressions() throws {
            let harness = try DecideHarness()
            let before = harness.model()
            before.justTellMe()
            before.settle()
            let after = harness.model()
            after.settle()
            #expect(try harness.impressions().count == 1)
            // Nor does it send `dish_shown` again.
            #expect(harness.sentCount(.dishShown) == 1)
        }

        // MARK: Reopening Nearby after a relaunch

        @Test func aRelaunchReopensNearbyForTheMealTheRevealChose() throws {
            let harness = try DecideHarness()
            let before = harness.model()
            before.justTellMe()
            before.settle()
            #expect(before.havingThis())
            let route = try #require(harness.router.nearby)
            let after = harness.model()
            #expect(after.restoredRoute(for: route.historyEntryId) == route)
        }

        @Test func noRouteWhenTheRestoredStateIsNotAReveal() throws {
            let harness = try DecideHarness()
            let before = harness.model()
            before.justTellMe()
            before.settle()
            #expect(before.havingThis())
            let route = try #require(harness.router.nearby)
            try harness.deps.store.restrictions.save(try RestrictionCases.emptying.get())
            let after = harness.model()
            #expect(after.stateName == "noDishes")
            #expect(after.restoredRoute(for: route.historyEntryId) == nil)
        }

        @Test func noRouteForAMealFromAnotherSession() throws {
            let harness = try DecideHarness()
            let before = harness.model()
            before.justTellMe()
            let dish = try #require(before.shown).primary.dish.id
            let other = try harness.deps.store.history.record(dishId: dish, sessionId: "another-session", mode: .instant)
            let after = harness.model()
            #expect(after.shown?.primary.dish.id == dish)
            #expect(after.restoredRoute(for: other.id) == nil)
        }

        @Test func noRouteForAnotherDish() throws {
            let harness = try DecideHarness()
            let before = harness.model()
            before.justTellMe()
            let shown = try #require(before.shown)
            let tile = try #require(shown.alternatives.first).dish.id
            let other = try harness.deps.store.history.record(dishId: tile, sessionId: before.sessionId, mode: .instant)
            let after = harness.model()
            #expect(after.shown?.primary.dish.id == shown.primary.dish.id)
            #expect(after.restoredRoute(for: other.id) == nil)
        }

        @Test func noRouteOnceTheHistoryEntryIsGone() throws {
            let harness = try DecideHarness()
            let before = harness.model()
            before.justTellMe()
            before.settle()
            #expect(before.havingThis())
            let route = try #require(harness.router.nearby)
            #expect(try harness.deps.store.history.remove(route.historyEntryId))
            let after = harness.model()
            #expect(after.stateName == before.stateName)
            #expect(after.restoredRoute(for: route.historyEntryId) == nil)
        }

        // MARK: Telemetry order (2.4)

        @Test func startOverAbandonsAGuidedSessionWithNoDish() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.helpMeChoose()
            model.startOver()
            #expect(harness.sent() == [.sessionStarted, .guidedAbandoned])
            #expect(try harness.deps.store.sessionSnapshot.load() == nil)
        }

        @Test func startOverAfterADishAbandonsNothing() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.helpMeChoose()
            model.justTellMe()
            model.settle()
            model.startOver()
            #expect(model.stateName == "home")
            #expect(harness.sent() == [.sessionStarted, .dishShown])
        }

        @Test func aGuidedSessionSendsItsEventsInOrder() throws {
            let harness = try DecideHarness()
            let model = harness.model()
            model.helpMeChoose()
            guard case let .asking(asked) = model.state, let option = asked.options.first else {
                Issue.record("wanted a question, got \(model.stateName)")
                return
            }
            model.answer(option.id)
            if case .asking = model.state { model.justTellMe() }
            let delay: TimeInterval = 2
            harness.clock.advance(delay)
            model.settle()
            #expect(model.havingThis())
            #expect(harness.sent() == [
                .sessionStarted, .questionAnswered, .dishShown, .dishAccepted, .guidedCompleted,
            ])
            let shown = try #require(harness.telemetry.events.first { $0.type == .dishShown })
            #expect(shown.first == true)
            #expect(shown.milliseconds == Int(delay * 1000))
        }
    }
}
#endif
