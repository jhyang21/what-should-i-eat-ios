#if DEBUG
import DishEngine
import Foundation
import Testing
import WSIEData
@testable import WSIEFeatures

extension MainActorTests {
    /// A write or a read the store fails (docs/app-spec.md, 2.4, 2.5), through
    /// the data layer's fault hook on the harness's in-memory store. An act whose
    /// result is the write (a start, "I'm having this", the bookmark, the
    /// intro flag) changes nothing on screen and says so: it returns `.failed`,
    /// and the view plays the error haptic. A write that only logs or saves
    /// beside an act never blocks the act. One case per act; each fault is
    /// armed after the act's earlier writes, so the act's own write is the
    /// one that fails.
    @MainActor
    @Suite(.timeLimit(.minutes(1)))
    struct DecideFailedWriteTests {
        // MARK: The write is the act

        @Test(arguments: [SessionMode.guided, .instant])
        func aFailedStartStaysHomeAndSaysSo(_ mode: SessionMode) throws {
            let harness = try DecideHarness()
            let faults = try #require(harness.deps.store.faults)
            let model = harness.model()
            let start = {
                mode == .guided ? model.helpMeChoose(on: model.revision) : model.justTellMe(on: model.revision)
            }
            faults.arm(.write, code: .diskFull)
            #expect(start() == .failed)
            #expect(faults.thrown == 1)
            #expect(model.stateName == "home")
            #expect(model.session == nil)
            #expect(model.mark == nil)
            #expect(try harness.deps.store.sessionSnapshot.load() == nil)
            #expect(try harness.deps.store.settings.previousOpener() == nil)
            #expect(harness.sent() == [])
            // The next tap starts.
            #expect(start() == .done)
            #expect(model.session != nil)
            #expect(harness.sent() == [.sessionStarted])
        }

        @Test func aFailedHavingThisKeepsTheRevealAndSaysSo() throws {
            let harness = try DecideHarness()
            let faults = try #require(harness.deps.store.faults)
            let model = harness.model()
            model.justTellMe()
            model.settle()
            let shown = model.stateName
            let revision = model.revision
            faults.arm(.write, code: .ioError)
            #expect(model.havingThis(on: revision) == .failed)
            #expect(faults.thrown == 1)
            #expect(model.stateName == shown)
            #expect(model.revision == revision)
            #expect(harness.router.nearby == nil)
            #expect(try harness.deps.store.history.all().isEmpty)
            // A second tap tries again.
            #expect(model.havingThis())
            #expect(harness.router.nearby != nil)
            #expect(harness.sent() == [.sessionStarted, .dishShown, .dishAccepted])
        }

        @Test func aFailedBookmarkKeepsTheToggleAndSaysSo() throws {
            let harness = try DecideHarness()
            let faults = try #require(harness.deps.store.faults)
            let model = harness.model()
            model.justTellMe()
            model.settle()
            faults.arm(.write, code: .diskFull)
            #expect(model.toggleSave(on: model.revision) == .failed)
            #expect(faults.thrown == 1)
            #expect(!model.isPrimarySaved)
            #expect(harness.events.mealsChanged == 0)
            #expect(try harness.deps.store.savedMeals.all().isEmpty)
            #expect(model.toggleSave())
            #expect(model.isPrimarySaved)
            #expect(harness.sent() == [.sessionStarted, .dishShown, .mealSaved])
        }

        @Test func aFailedIntroFlagKeepsTheCardAndSaysSo() throws {
            let harness = try DecideHarness(introDone: false)
            let faults = try #require(harness.deps.store.faults)
            let model = harness.model()
            faults.arm(.write, code: .diskFull)
            #expect(model.dismissIntro(on: model.revision) == .failed)
            #expect(faults.thrown == 1)
            #expect(model.stateName == "home(firstLaunch)")
            #expect(try harness.deps.store.settings.introDone() == false)
            #expect(model.dismissIntro())
            #expect(model.stateName == "home")
        }

        // MARK: Start over

        /// Start over always goes home and plays no error haptic: the act the
        /// person asked for, leaving, is done on screen. A failed clear only
        /// leaves the snapshot of a session they really had; a relaunch inside
        /// D5's window restores it, and the next start clears it (2.5).
        @Test func aFailedClearStillGoesHomeAndTheNextStartClears() throws {
            let harness = try DecideHarness()
            let store = harness.deps.store
            let faults = try #require(store.faults)
            let model = harness.model()
            model.justTellMe()
            model.settle()
            let left = model.sessionId
            faults.arm(.write, code: .diskFull)
            model.startOver()
            #expect(faults.thrown == 1)
            #expect(model.stateName == "home")
            #expect(model.session == nil)
            let kept = try #require(try store.sessionSnapshot.load())
            #expect(try JSONDecoder().decode(DecideSnapshot.self, from: kept.data).sessionId == left)
            // A relaunch now would restore the session left.
            #expect(harness.model().sessionId == left)
            // The next start, from the home the person is on, clears it.
            #expect(model.justTellMe())
            #expect(model.sessionId != left)
            let next = try #require(try store.sessionSnapshot.load())
            #expect(try JSONDecoder().decode(DecideSnapshot.self, from: next.data).sessionId == model.sessionId)
            #expect(harness.model().sessionId == model.sessionId)
        }

        // MARK: The write is beside the act

        /// A failed snapshot save never blocks an answer; the next act's save
        /// holds every act so far.
        @Test func aFailedSaveNeverBlocksAnAnswer() throws {
            let harness = try DecideHarness()
            let store = harness.deps.store
            let faults = try #require(store.faults)
            let model = harness.model()
            model.helpMeChoose()
            guard case let .asking(first) = model.state, let option = first.options.first else {
                Issue.record("wanted a question, got \(model.stateName)")
                return
            }
            let revision = model.revision
            faults.arm(.write, code: .diskFull)
            model.answer(option.id)
            #expect(faults.thrown == 1)
            #expect(model.revision == revision + 1)
            #expect(model.session?.actions.count == 1)
            let stale = try JSONDecoder().decode(DecideSnapshot.self, from: try #require(try store.sessionSnapshot.load()).data)
            #expect(stale.acts.isEmpty)
            model.justTellMe()
            let saved = try JSONDecoder().decode(DecideSnapshot.self, from: try #require(try store.sessionSnapshot.load()).data)
            #expect(saved.acts.count == 2)
        }

        /// A failed rejection never blocks "Not this": the dish changes, and
        /// the refine's own save still runs.
        @Test func aFailedRejectionNeverBlocksNotThis() throws {
            let harness = try DecideHarness()
            let store = harness.deps.store
            let faults = try #require(store.faults)
            let model = harness.model()
            model.justTellMe()
            model.settle()
            let dish = try #require(model.shown).primary.dish.id
            faults.arm(.write, code: .diskFull)
            #expect(model.refine(.notThis))
            #expect(faults.thrown == 1)
            #expect(model.shown?.primary.dish.id != dish)
            #expect(try store.loggedEvents().filter { $0.type == .rejected }.isEmpty)
            let saved = try JSONDecoder().decode(DecideSnapshot.self, from: try #require(try store.sessionSnapshot.load()).data)
            #expect(saved.acts.last == .refine(Refinement(.notThis, dishId: dish)))
        }

        /// A failed impression is not marked logged, so the next report of the
        /// same screen writes it; `dish_shown` still goes once.
        @Test func aFailedImpressionIsWrittenNextTime() throws {
            let harness = try DecideHarness()
            let faults = try #require(harness.deps.store.faults)
            let model = harness.model()
            model.justTellMe()
            let dish = try #require(model.shown).primary.dish.id
            faults.arm(.write, code: .diskFull)
            model.settle()
            #expect(faults.thrown == 1)
            #expect(try harness.impressions().isEmpty)
            model.settle()
            #expect(try harness.impressions() == [dish])
            #expect(harness.sent() == [.sessionStarted, .dishShown])
        }

        // MARK: A read fails

        /// A rebuild that cannot read the store fails closed (2.5, "A rebuild that cannot read"):
        /// no session built under the old restrictions stays on screen or
        /// takes another act. The session ends, home shows, `failedRebuilds`
        /// grows (the root's error haptic), VoiceOver hears so once, and a
        /// relaunch does not bring it back. Fails if the `leave()` call in
        /// `DecideModel.rebuild()`'s failure branch goes.
        @Test func aRebuildThatCannotReadLeavesTheSession() throws {
            let harness = try DecideHarness()
            let store = harness.deps.store
            let faults = try #require(store.faults)
            let model = harness.model()
            model.justTellMe()
            model.settle()
            // A rebuild that reads is no failure.
            #expect(model.rebuild())
            #expect(model.failedRebuilds == 0)
            model.settle()
            let seen = try harness.impressions()
            try store.restrictions.save(RestrictionSettings(presets: ["vegetarian"]))
            faults.arm(.read, code: .ioError)
            #expect(!model.rebuild())
            #expect(faults.thrown == 1)
            // What the root's haptic watches.
            #expect(model.failedRebuilds == 1)
            #expect(harness.announced.filter { $0 == DecideRevealCopy.somethingWentWrong }.count == 1)
            #expect(model.stateName == "home")
            #expect(model.session == nil)
            #expect(model.shown == nil)
            // No act runs on the session left.
            model.settle()
            #expect(!model.havingThis())
            #expect(!model.refine(.notThis))
            #expect(!model.toggleSave())
            #expect(!model.undo())
            #expect(harness.router.nearby == nil)
            #expect(try store.history.all().isEmpty)
            #expect(try store.savedMeals.all().isEmpty)
            #expect(try store.loggedEvents().allSatisfy { $0.type == .impression })
            #expect(try harness.impressions() == seen)
            #expect(try store.sessionSnapshot.load() == nil)
            #expect(harness.model().session == nil)
            #expect(harness.sent() == [.sessionStarted, .dishShown])
        }

        /// An undo that cannot read the store changes nothing and says so; the
        /// acts stay whole, so the next undo takes the refine back.
        @Test func anUndoThatCannotReadKeepsTheScreen() throws {
            let harness = try DecideHarness()
            let faults = try #require(harness.deps.store.faults)
            let model = harness.model()
            model.justTellMe()
            model.settle()
            #expect(model.refine(.notThis))
            model.settle()
            let revision = model.revision
            let actions = model.session?.actions
            let dish = model.shown?.primary.dish.id
            faults.arm(.read, code: .ioError)
            #expect(!model.undo())
            #expect(faults.thrown == 1)
            #expect(model.revision == revision)
            #expect(model.session?.actions == actions)
            #expect(model.shown?.primary.dish.id == dish)
            #expect(model.undo())
            #expect(model.session?.actions == [.recommendNow])
        }

        /// The bookmark a good save set stays on when the reread after
        /// `mealsChanged` (the root's `refreshSaved()`) cannot read.
        @Test func aFailedBookmarkReadKeepsWhatTheSaveSet() throws {
            let harness = try DecideHarness()
            let faults = try #require(harness.deps.store.faults)
            let model = harness.model()
            model.justTellMe()
            model.settle()
            #expect(model.toggleSave())
            #expect(model.isPrimarySaved)
            faults.arm(.read, code: .ioError)
            model.refreshSaved()
            #expect(faults.thrown == 1)
            #expect(model.isPrimarySaved)
        }
    }
}
#endif
