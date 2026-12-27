import DishEngine
import Foundation
import Observation
import os
import WSIEData
import WSIEDesign
import WSIEServices

/// What Decide shows (docs/app-spec.md, 2.2). Engine calls are synchronous
/// on the main actor (2.3), so there is no working or pending state.
enum DecideState {
    case home(firstLaunch: Bool)
    case asking(AskedQuestion)
    case revealed(RevealState)
    case noDishes(NoDishes, canUndo: Bool)
}

struct RevealState {
    let recommendation: Recommendation
    var notice: RevealNotice?

    /// The "Closest match" tile: a refine found nothing better, and this
    /// dish comes nearest.
    var closest: DishPick? {
        if case let .noStrictImprovement(closest?) = notice { closest } else { nil }
    }

    /// The "Or maybe" tiles. The engine may name one of them as the
    /// closest dish; it then shows once, as "Closest match".
    var alternatives: [DishPick] {
        recommendation.alternatives.filter { $0.dish.id != closest?.dish.id }
    }
}

enum RevealNotice {
    /// A refine found no strictly better dish; `closest` shows as a tile.
    case noStrictImprovement(closest: DishPick?)
    /// A rebuild dropped acts the new restrictions no longer allow (D4).
    case updatedForRestrictions
}

/// What became of a tap. The view confirms `done`, plays the error haptic
/// for `failed`, and stays silent for `refused` (2.4).
enum DecideActResult {
    case done
    /// It ran and did not take: a write failed, or nothing fits better.
    case failed
    /// It did not run: the screen it was made on has been replaced or
    /// takes no act now (`takesActs`), or the chip has gone
    /// (`refusedRefinements`).
    case refused
}

/// The Decide flow's model: it steps the engine, logs the learning events
/// of 2.4, and keeps the acts that `rebuild()` replays (2.5).
///
/// Every act a view can send names the screen it was drawn on
/// (`on revision:`) and runs only when `takesAct(on:)` allows it: that
/// screen shows, its reveal has settled and nothing covers it (2.4).
///
/// Every data write first asks the shell's epoch reader (`mayWrite()`):
/// once "Delete everything" has run, the reader of a model made before it
/// throws for ever, so that model writes nothing, the snapshot, its clear
/// and the intro flag included (2.5, "Epoch"). The model keeps no epoch of
/// its own.
@Observable
final class DecideModel {
    private(set) var state: DecideState
    /// The session on screen with its id and live start, nil on home. The
    /// only value `show` takes, so no session from another start can
    /// show, be saved or log under this one's mark.
    private var live: LiveSession?
    /// The live session, nil on the home screen.
    var session: Session? { live?.session }
    /// A lowercase UUID per engine session (2.4), empty on home.
    var sessionId: String { live?.id ?? "" }
    /// The live start every rebuild reads through and every save names
    /// (2.5), nil on home.
    var mark: HistoryMark? { live?.mark }
    /// Counts every screen the model shows, home too. A view passes back
    /// the value it was drawn for (`isShowing(_:)`).
    private(set) var revision = 0
    /// Whether the dish on the reveal is bookmarked (no place).
    private(set) var isPrimarySaved = false
    /// Whether the screen shown plays the reveal. A live act, and a
    /// rebuild that drops an act, play it; a restored session, and a
    /// rebuild that drops none, show the dish still.
    private(set) var playsReveal = true
    /// Refinements that found nothing better for the dish on screen. The
    /// view hides their chips, as an action that cannot run is hidden
    /// (DesignDoc.md, Primary button, Disabled); a new screen clears them.
    private(set) var refusedRefinements: Set<Refinement.Kind> = []

    let deps: FeatureDependencies
    let router: AppRouter
    let events: StoreEvents
    /// The shell's epoch reader for this model: it reads again after a
    /// failed read, and throws `staleEpoch` for ever once Delete
    /// everything has run.
    let readEpoch: SnapshotEpochReader
    /// Speaks to VoiceOver: `WSIEAnnounce.post` in the app, a recorder in
    /// tests.
    private let announce: @MainActor (String) -> Void

    @ObservationIgnored private var start: SessionStart?
    /// Every act in the order made. A live act joins only when it changed
    /// the session, except the opening "Just tell me"; a replay may later
    /// drop one (2.5, step 4).
    @ObservationIgnored private var acts: [SessionAction] = []
    /// For each act, whether it changed the session when made.
    @ObservationIgnored private var appliedLive: [Bool] = []
    /// For each act, whether the last replay applied it.
    @ObservationIgnored private var applied: [Bool] = []
    /// A revision whose reveal ended under a sheet or the Nearby cover,
    /// so not yet seen (2.4).
    @ObservationIgnored private var settledUnderCover: Int?
    /// A played screen VoiceOver has not heard yet. A rebuild that shows
    /// the dish still under a sheet keeps the debt of the reveal it cut
    /// short, so the dish is read once the sheet has gone.
    @ObservationIgnored private var owesAnnouncement = false
    @ObservationIgnored private var impressions: Set<String> = []
    /// Dish ids sent as `dish_shown`, in order.
    @ObservationIgnored private var primaries: [String] = []
    /// Whether this session has sent `guided_completed`: once, however many
    /// dishes it accepts.
    @ObservationIgnored private var sentGuidedCompleted = false
    /// Alternative tiles the view reports at least half visible.
    @ObservationIgnored private var visibleAlternatives: Set<String> = []
    /// The revision whose reveal has finished on screen, if the current
    /// one has. Observed: the reveal's controls take taps only once it has.
    private var settledRevision: Int?
    /// Rebuilds that could not read and ended the session (2.5, "A rebuild
    /// that cannot read"). Each one makes the root play the error haptic,
    /// beside the announcement `rebuild()` posts, so the jump home is
    /// never silent.
    private(set) var failedRebuilds = 0

    private static let logger = Logger(subsystem: "com.immform.whatshouldieat", category: "decide")

    /// D5's restore window. Owner: app shell (D5); it lives here because
    /// only Decide reads the snapshot. Changes only from TestFlight feedback.
    static let restoreWindow: TimeInterval = 3 * 60 * 60

    init(
        deps: FeatureDependencies, router: AppRouter, events: StoreEvents,
        readEpoch: @escaping SnapshotEpochReader, state: DecideState,
        announce: @escaping @MainActor (String) -> Void = WSIEAnnounce.post
    ) {
        self.deps = deps
        self.router = router
        self.events = events
        self.readEpoch = readEpoch
        self.state = state
        self.announce = announce
    }

    /// Home, with the first-launch card while the data layer's intro flag
    /// is unset (D11). A failed read shows the plain home.
    static func homeState(_ deps: FeatureDependencies) -> DecideState {
        .home(firstLaunch: (try? deps.store.settings.introDone()) == false)
    }

    /// `shown` is the screen on show now: the rule for what a view reports
    /// late, such as a reveal that ends after its screen has gone.
    private func isShowing(_ shown: Int) -> Bool {
        shown == revision
    }

    /// The one rule every act passes first (2.4): the screen it was made
    /// on shows, and takes acts.
    private func takesAct(on shown: Int) -> Bool {
        isShowing(shown) && takesActs
    }

    /// Home, as a new screen.
    private func showHome() {
        state = Self.homeState(deps)
        revision += 1
    }

    // MARK: Starting and leaving

    /// "Help me choose": a new session that asks. `failed` when none could
    /// start (the start is a write): home stays.
    @discardableResult
    func helpMeChoose(on shown: Int) -> DecideActResult {
        guard takesAct(on: shown) else { return .refused }
        guard let fresh = beginSession(.guided) else { return .failed }
        if case let .ask(question) = fresh.session.nextStep, mayWrite() {
            // After `SessionStart` has read the old opener (2.5).
            write("previous opener") { try deps.store.settings.setPreviousOpener(question.question.id) }
        }
        send(.sessionStarted, mode: .guided)
        show(fresh)
        saveSnapshot()
        return .done
    }

    /// "Just tell me": from home a new instant session, or from a question
    /// a recommendation from the answers so far. `failed` when no session
    /// could start, as for `helpMeChoose(on:)`.
    @discardableResult
    func justTellMe(on shown: Int) -> DecideActResult {
        guard takesAct(on: shown) else { return .refused }
        if let live, case .ask = live.session.nextStep {
            if let next = live.applying(.recommendNow) { record(.recommendNow, next) }
            return .done
        }
        guard let fresh = beginSession(.instant) else { return .failed }
        // The opening "Just tell me" is kept even when it changes nothing
        // (one dish passes, or none): once the restrictions change, the
        // rebuild gives the dish it asked for. The session is instant
        // either way; the mode is the person's act, not the engine's step.
        let next = fresh.applying(.recommendNow)
        acts = [.recommendNow]
        appliedLive = [next != nil]
        applied = appliedLive
        send(.sessionStarted, mode: .instant)
        show(next ?? fresh)
        saveSnapshot()
        return .done
    }

    func startOver(on shown: Int) {
        guard takesAct(on: shown) else { return }
        leave()
    }

    /// Ends the session and goes home: Start over, and a rebuild that
    /// failed. A guided session that showed no dish was abandoned. A
    /// failed clear leaves the snapshot for the next start to clear (2.5).
    private func leave() {
        if let start, start.mode == .guided, primaries.isEmpty {
            send(.guidedAbandoned, mode: .guided)
        }
        if mayWrite() { write("snapshot clear") { try deps.store.sessionSnapshot.clear() } }
        endSession()
        showHome()
    }

    /// "Nothing to avoid" on the first-launch card: the card goes until
    /// Delete everything (D11). `failed` when the flag was not written: the
    /// card stays.
    @discardableResult
    func dismissIntro(on shown: Int) -> DecideActResult {
        guard takesAct(on: shown) else { return .refused }
        var written = false
        if mayWrite() {
            do {
                try deps.store.settings.setIntroDone()
                written = true
            } catch {
                Self.logger.error("intro flag write failed: \(String(describing: error), privacy: .public)")
            }
        }
        showHome()
        return written ? .done : .failed
    }

    // MARK: Acts

    /// Answers the question on screen `shown`. The question's id would not
    /// be enough: Undo can bring the same one back. False when the answer
    /// changed nothing; the view then plays no haptic, since feedback
    /// follows a result (2.4).
    @discardableResult
    func answer(_ optionId: String, on shown: Int) -> Bool {
        guard takesAct(on: shown), let live, case let .ask(question) = live.session.nextStep else { return false }
        let answer = question.answer(optionId)
        guard let next = live.applying(.answer(answer)) else { return false }
        send(.questionAnswered, mode: mode, questions: next.session.questionsAnswered)
        record(.answer(answer), next)
        return true
    }

    /// A refine chip on the reveal. The refine names the dish on screen,
    /// so a replay refines the same dish whatever came before it. `failed`
    /// when nothing fits better: the dish stays, the refinement joins
    /// `refusedRefinements` and VoiceOver hears why.
    @discardableResult
    func refine(_ kind: Refinement.Kind, on shown: Int) -> DecideActResult {
        guard takesAct(on: shown), !refusedRefinements.contains(kind),
              let live, let mode, case let .revealed(reveal) = state
        else { return .refused }
        let dishId = reveal.recommendation.primary.dish.id
        markPrimaryShown(reveal)
        // "Not this" is a taste signal whether or not the dish leaves, so
        // the rejection is logged before the engine answers (2.4).
        if kind == .notThis {
            if mayWrite() {
                write("rejected") {
                    try deps.store.events.record(.rejected, dishId: dishId, sessionId: sessionId, mode: mode)
                }
            }
            send(.dishRejected, dishId: dishId, mode: mode)
        } else {
            send(.dishRefined, dishId: dishId, mode: mode)
        }
        let refinement = Refinement(kind, dishId: dishId)
        switch live.refining(refinement) {
        case let .refined(next):
            record(.refine(refinement), next)
            return .done
        case let .noStrictImprovement(closest):
            // Same dish, so no new revision: the reveal does not replay.
            state = .revealed(RevealState(recommendation: reveal.recommendation, notice: .noStrictImprovement(closest: closest)))
            refusedRefinements.insert(kind)
            saveSnapshot()
            announce(DecideRevealCopy.nothingBetter)
            return .failed
        }
    }

    /// A tile tap: `dishId` leads (D16).
    func choose(_ dishId: String, on shown: Int) {
        guard takesAct(on: shown), let live, case let .revealed(reveal) = state,
              let next = live.applying(.choose(dishId: dishId))
        else { return }
        markPrimaryShown(reveal)
        record(.choose(dishId: dishId), next)
    }

    /// Undo pops the last act that applied, and any dropped acts after it.
    /// An act dropped before that one still shows the notice. False when
    /// nothing was undone (no act, or the store could not be read); the
    /// screen then stays and the view plays no haptic.
    @discardableResult
    func undo(on shown: Int) -> Bool {
        guard takesAct(on: shown), let live, let last = applied.lastIndex(of: true) else { return false }
        let kept = (acts, appliedLive, applied)
        acts.removeSubrange(last...)
        appliedLive.removeSubrange(last...)
        applied.removeSubrange(last...)
        // Within one run the read rule cannot change, so a throw is a
        // failed read like any other.
        guard let replayed = try? replay(id: live.id, mark: live.mark) else {
            (acts, appliedLive, applied) = kept
            return false
        }
        show(replayed.live, notice: replayed.dropped ? .updatedForRestrictions : nil)
        saveSnapshot()
        return true
    }

    /// Undo on the reveal: only after a refine or a tile swap. Undoing the
    /// answer that ended the questions would reopen them; Start over does
    /// that.
    var revealCanUndo: Bool {
        switch session?.actions.last {
        case .refine, .choose: true
        default: false
        }
    }

    /// Undo on a question: once an answer exists.
    var questionCanUndo: Bool { !(session?.actions.isEmpty ?? true) }

    // MARK: Rebuild (2.5)

    /// The restrictions changed: replay every act against the new ones (D4).
    /// On home it only rereads the intro flag, which the Restrictions sheet
    /// sets when it saves from the first-launch card. A rebuild that drops
    /// an act plays the reveal once the sheet has gone, in place of a
    /// sentence (2.5); one that drops none shows the dish still.
    ///
    /// It fails closed: when the store cannot be read (or reads by another
    /// rule), no session built under the old restrictions may stay on
    /// screen or take another act, so the session ends and home shows.
    /// False then: VoiceOver hears so, and `failedRebuilds` grows, which
    /// the root watches (2.5, "A rebuild that cannot read").
    @discardableResult
    func rebuild() -> Bool {
        guard let live else {
            if case .home = state { showHome() }
            return true
        }
        guard let replayed = try? replay(id: live.id, mark: live.mark) else {
            leave()
            failedRebuilds += 1
            announce(DecideRevealCopy.somethingWentWrong)
            return false
        }
        show(replayed.live, notice: replayed.dropped ? .updatedForRestrictions : nil, plays: replayed.dropped)
        saveSnapshot()
        return true
    }

    /// The session `id` remade from `start` and `acts` with the store's
    /// current restrictions, and its history through `mark`: the same read
    /// the live start made (2.5, steps 1 to 4), so the result keeps `id`
    /// and `mark`. Sets `applied`. `dropped` when an act that changed the
    /// session when made changes nothing now. Nil when the store cannot be
    /// read. Throws
    /// `readRuleChanged` when this build reads history by another rule than
    /// the one the session started under (an update since): no rebuild can
    /// match the start then.
    private func replay(id: String, mark: HistoryMark) throws -> (live: LiveSession, dropped: Bool)? {
        guard let start else { return nil }
        let timeZone = TimeZone(identifier: start.timeZoneId) ?? deps.timeZone
        var input: SessionInput
        do {
            input = try deps.store.sessionInput(
                asOf: mark, timeZone: timeZone, seed: start.seed, temperatureC: start.temperatureC)
        } catch HistoryMark.RebuildError.readRuleChanged {
            throw HistoryMark.RebuildError.readRuleChanged
        } catch {
            Self.logger.error("rebuild could not read the store: \(String(describing: error), privacy: .public)")
            return nil
        }
        // The opener this session stored has replaced the one it read.
        input.context.previousOpener = start.previousOpener
        var replayed = LiveSession(id: id, input: input, engine: deps.engine)
        applied = []
        for act in acts {
            let next = replayed.applying(act)
            applied.append(next != nil)
            if let next { replayed = next }
        }
        let dropped = zip(appliedLive, applied).contains { made, now in made && !now }
        return (replayed, dropped)
    }

    /// `act` on `session`, or nil when it changes nothing (2.5, step 4).
    static func apply(_ act: SessionAction, to session: Session) -> Session? {
        switch act {
        case let .answer(answer):
            let next = session.answering(answer)
            return next.actions.count > session.actions.count ? next : nil
        case let .refine(refinement):
            if case let .refined(next) = session.refining(refinement) { return next }
            return nil
        case .recommendNow:
            let next = session.recommendNow()
            return next.actions.count > session.actions.count ? next : nil
        case let .choose(dishId):
            return session.choosing(dishId)
        }
    }

    // MARK: Reveal events (2.4)

    /// The reveal's timeline has ended for `revision`: the primary is on
    /// screen. Logs its impression and `dish_shown`, then the tiles already
    /// visible, and reads the dish out if that is still owed
    /// (`owesAnnouncement`). Nothing else logs an impression first. A
    /// reveal that ends under a sheet or the Nearby cover waits for
    /// `coverDidClose()`.
    func dishDidAppear(revision shown: Int) {
        guard isShowing(shown), case let .revealed(reveal) = state else { return }
        guard !isCovered else {
            settledUnderCover = shown
            return
        }
        settledUnderCover = nil
        markPrimaryShown(reveal)
        settledRevision = shown
        for id in Self.tileIds(reveal) where visibleAlternatives.contains(id) {
            logImpression(id)
        }
        saveSnapshot()
        guard owesAnnouncement else { return }
        owesAnnouncement = false
        announce(DecideRevealCopy.announcement(reveal))
    }

    /// The sheet or the Nearby cover over Decide has gone, so a reveal that
    /// ended under it is now on screen. The root calls it when `isCovered`
    /// changes; `dishDidAppear` waits again while still covered.
    /// A tile seen while covered logs now.
    func coverDidClose() {
        if let pending = settledUnderCover {
            dishDidAppear(revision: pending)
            return
        }
        guard takesActs, case let .revealed(reveal) = state else { return }
        var wrote = false
        for id in Self.tileIds(reveal) where visibleAlternatives.contains(id) {
            wrote = logImpression(id) || wrote
        }
        if wrote { saveSnapshot() }
    }

    /// The screen is whole: a reveal has finished, uncovered when it did;
    /// every other screen is whole at once.
    var isSettled: Bool {
        if case .revealed = state { settledRevision == revision } else { true }
    }

    /// An act on the screen may run: a reveal has settled, so nothing logs
    /// a dish not yet seen (2.4), and no sheet or Nearby cover is over the
    /// screen, so a second tap while one opens does nothing.
    var takesActs: Bool {
        isSettled && !isCovered
    }

    /// A sheet or the Nearby cover is over Decide.
    var isCovered: Bool {
        router.sheet != nil || router.nearby != nil
    }

    /// A tile is at least half visible, or no longer is. Logged once the
    /// reveal has settled and nothing covers it.
    func alternative(_ dishId: String, isVisible: Bool, on shown: Int) {
        guard isShowing(shown) else { return }
        guard isVisible else {
            visibleAlternatives.remove(dishId)
            return
        }
        visibleAlternatives.insert(dishId)
        guard takesActs, case let .revealed(reveal) = state,
              Self.tileIds(reveal).contains(dishId) else { return }
        if logImpression(dishId) { saveSnapshot() }
    }

    /// "I'm having this": records the meal, then opens Nearby (D12). The
    /// store keeps one entry per session and dish
    /// (`MealHistoryRepository.recordOnce`), so a tap after Nearby closed
    /// reopens it over the same entry and sends nothing again. `failed`
    /// when the write failed; the reveal then stays, so a second tap tries
    /// again.
    @discardableResult
    func havingThis(on shown: Int) -> DecideActResult {
        guard takesAct(on: shown), let live, let mode, case let .revealed(reveal) = state else {
            return .refused
        }
        guard mayWrite() else { return .failed }
        markPrimaryShown(reveal)
        let pick = reveal.recommendation.primary
        let recorded: (entry: MealHistoryEntry, isNew: Bool)
        do {
            recorded = try deps.store.history.recordOnce(dishId: pick.dish.id, sessionId: live.id, mode: mode)
        } catch {
            Self.logger.error("history write failed: \(String(describing: error), privacy: .public)")
            return .failed
        }
        if recorded.isNew {
            send(.dishAccepted, dishId: pick.dish.id, mode: mode)
            if mode == .guided, !sentGuidedCompleted {
                send(.guidedCompleted, mode: mode)
                sentGuidedCompleted = true
            }
        }
        saveSnapshot()
        router.openNearby(NearbyRoute(
            dish: pick.dish, qualifiers: pick.search.qualifiers, entry: recorded.entry, sessionId: live.id, mode: mode,
            historyMark: live.mark))
        return .done
    }

    /// The bookmark on the reveal (no place). `failed` when the write failed;
    /// the toggle then stays as it was. A good write sets the toggle
    /// itself, with no read after it that could fail.
    @discardableResult
    func toggleSave(on shown: Int) -> DecideActResult {
        guard takesAct(on: shown), let mode, case let .revealed(reveal) = state else { return .refused }
        guard mayWrite() else { return .failed }
        let dishId = reveal.recommendation.primary.dish.id
        markPrimaryShown(reveal)
        let wasSaved = isPrimarySaved
        do {
            if wasSaved {
                _ = try deps.store.savedMeals.remove(dishId: dishId, place: nil)
            } else {
                let saved = try deps.store.savedMeals.save(dishId: dishId, sessionId: sessionId, mode: mode)
                if saved.isNew { send(.mealSaved, dishId: dishId, mode: mode) }
            }
        } catch {
            Self.logger.error("bookmark write failed: \(String(describing: error), privacy: .public)")
            return .failed
        }
        isPrimarySaved = !wasSaved
        events.mealsChanged += 1
        saveSnapshot()
        return .done
    }

    /// Rereads the bookmark after Meals changed. A failed read keeps the
    /// toggle as it is, so it never turns off a save that worked.
    func refreshSaved() {
        guard case let .revealed(reveal) = state else {
            isPrimarySaved = false
            return
        }
        let dishId = reveal.recommendation.primary.dish.id
        do {
            isPrimarySaved = try deps.store.savedMeals.meal(dishId: dishId, place: nil) != nil
        } catch {
            Self.logger.error("bookmark read failed: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: Snapshot (2.5)

    /// Saves the acts under the epoch the shell's reader gives. The shell
    /// calls it when the app goes to the background; the model calls it
    /// after each act, once the act has shown, so a failed save never
    /// blocks one. Each save names the live session's mark, which the
    /// store keeps in the row beside the bytes. After Delete everything
    /// the reader or the save throws `staleEpoch`, and after a newer live
    /// start the save throws `endedSession`; either way nothing is written,
    /// which is expected.
    func saveSnapshot() {
        guard let live, let start, let epoch = writableEpoch() else { return }
        let snapshot = DecideSnapshot(
            version: DecideSnapshot.currentVersion, start: start, acts: acts, appliedLive: appliedLive,
            sessionId: live.id, impressions: impressions.sorted(), primaries: primaries,
            sentGuidedCompleted: sentGuidedCompleted)
        do {
            try deps.store.sessionSnapshot.save(try JSONEncoder().encode(snapshot), epoch: epoch, mark: live.mark)
        } catch SessionSnapshotRepository.SaveError.staleEpoch, SessionSnapshotRepository.SaveError.endedSession {
            return
        } catch {
            Self.logger.error("snapshot save failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// The Nearby route to reopen after a relaunch: the shell passes the
    /// history entry from Nearby's own saved slot (2.5). Only when the
    /// restored state is a reveal, and that entry is this session's
    /// "I'm having this" for the dish on screen and still exists; nil
    /// otherwise, and the person sees the reveal.
    func restoredRoute(for historyEntryId: NearbyRoute.ID) -> NearbyRoute? {
        guard let live, let mode, case let .revealed(reveal) = state else { return nil }
        let pick = reveal.recommendation.primary
        let entry: MealHistoryEntry?
        do {
            entry = try deps.store.history.entry(historyEntryId)
        } catch {
            Self.logger.error("history read failed: \(String(describing: error), privacy: .public)")
            return nil
        }
        guard let entry, entry.sessionId == live.id, entry.dishId == pick.dish.id else { return nil }
        return NearbyRoute(
            dish: pick.dish, qualifiers: pick.search.qualifiers, entry: entry, sessionId: live.id, mode: mode,
            historyMark: live.mark)
    }

    /// At launch: the saved session when it is younger than D5's window,
    /// remade by `replay` through the mark the store kept in the row (the
    /// bytes hold none). An older or unreadable snapshot, or one whose
    /// history this build reads by another rule (`readRuleChanged`), is
    /// cleared; a failed store read keeps it for the next launch. An
    /// expired guided one with no reveal sends `guided_abandoned`.
    func restore() {
        let loaded: SessionSnapshot?
        do {
            loaded = try deps.store.sessionSnapshot.load()
        } catch {
            Self.logger.error("snapshot load failed: \(String(describing: error), privacy: .public)")
            return
        }
        guard let loaded else { return }
        guard let snapshot = try? JSONDecoder().decode(DecideSnapshot.self, from: loaded.data),
              snapshot.version == DecideSnapshot.currentVersion,
              snapshot.appliedLive.count == snapshot.acts.count else {
            if mayWrite() { write("snapshot clear") { try deps.store.sessionSnapshot.clear() } }
            return
        }
        let age = deps.clock.now().timeIntervalSince(loaded.savedAt)
        guard age >= 0, age < Self.restoreWindow else {
            if snapshot.start.mode == .guided, snapshot.primaries.isEmpty {
                send(.guidedAbandoned, mode: .guided)
            }
            if mayWrite() { write("snapshot clear") { try deps.store.sessionSnapshot.clear() } }
            return
        }
        start = snapshot.start
        acts = snapshot.acts
        appliedLive = snapshot.appliedLive
        impressions = Set(snapshot.impressions)
        primaries = snapshot.primaries
        sentGuidedCompleted = snapshot.sentGuidedCompleted
        let replayed: (live: LiveSession, dropped: Bool)?
        do {
            replayed = try replay(id: snapshot.sessionId, mark: loaded.mark)
        } catch {
            // `readRuleChanged`: an update since the start; start fresh, as
            // for a snapshot of another version.
            endSession()
            if mayWrite() { write("snapshot clear") { try deps.store.sessionSnapshot.clear() } }
            return
        }
        guard let replayed else {
            endSession()
            return
        }
        show(replayed.live, notice: replayed.dropped ? .updatedForRestrictions : nil, plays: false)
    }

    // MARK: Telemetry

    private func send(
        _ type: TelemetryEventType, dishId: String? = nil, mode: SessionMode? = nil,
        milliseconds: Int? = nil, questions: Int? = nil, first: Bool? = nil
    ) {
        guard let event = TelemetryEvent(
            type, at: deps.clock.now(), dishID: dishId.flatMap { deps.knownDishIDs.id($0) },
            mode: mode.flatMap { TelemetryMode(rawValue: $0.rawValue) },
            milliseconds: milliseconds, questions: questions, first: first)
        else {
            assertionFailure("Decide built a telemetry event the schema refuses: \(type.rawValue)")
            return
        }
        deps.telemetry.record(event)
    }

    /// Milliseconds from the session's start to now, or nil outside the
    /// range telemetry takes.
    private func millisecondsSinceStart() -> Int? {
        guard let live else { return nil }
        let seconds = deps.clock.now().timeIntervalSince(live.mark.startedAt)
        // A unit conversion, not a literal: the design lint refuses a bare
        // number that reaches telemetry.
        let milliseconds = Measurement(value: seconds, unit: UnitDuration.seconds).converted(to: .milliseconds).value
        guard milliseconds >= 0, milliseconds <= Double(TelemetryEvent.maxMilliseconds) else { return nil }
        return Int(milliseconds.rounded())
    }

    // MARK: Private

    /// A new session in `mode`, started live with a fresh id and logs:
    /// the only `startSession` call. In one transaction the store trims the
    /// event log, ends every earlier session and reads the context; the
    /// mark it returns is what `replay` reads through and every save names.
    /// The caller shows it, then saves. A write, so fenced: nil, and
    /// nothing starts, when the epoch cannot be read or the store fails.
    private func beginSession(_ mode: SessionMode) -> LiveSession? {
        guard mayWrite() else { return nil }
        let seed = deps.seed()
        let input: SessionInput
        do {
            input = try deps.store.startSession(timeZone: deps.timeZone, seed: seed)
        } catch {
            Self.logger.error("session start failed: \(String(describing: error), privacy: .public)")
            return nil
        }
        endSession()
        start = SessionStart(
            mode: mode, seed: seed, previousOpener: input.context.previousOpener,
            timeZoneId: deps.timeZone.identifier, temperatureC: input.context.temperatureC)
        return LiveSession(id: UUID().uuidString.lowercased(), input: input, engine: deps.engine)
    }

    /// The session's mode: the act that began it (2.4).
    var mode: SessionMode? { start?.mode }

    /// Clears the session.
    private func endSession() {
        live = nil
        start = nil
        acts = []
        appliedLive = []
        applied = []
        impressions = []
        settledUnderCover = nil
        primaries = []
        sentGuidedCompleted = false
        visibleAlternatives = []
        settledRevision = nil
        refusedRefinements = []
        owesAnnouncement = false
        isPrimarySaved = false
    }

    /// A live act that changed the session: kept, shown and saved.
    private func record(_ act: SessionAction, _ next: LiveSession) {
        acts.append(act)
        appliedLive.append(true)
        applied.append(true)
        show(next)
        saveSnapshot()
    }

    /// Puts `next` on screen. It takes the whole live value, which only a
    /// start, a step of the live one, a rebuild or a restore can make, so
    /// it needs no check that `next` belongs to the live start.
    private func show(_ next: LiveSession, notice: RevealNotice? = nil, plays: Bool = true) {
        live = next
        playsReveal = plays
        revision += 1
        settledRevision = nil
        refusedRefinements = []
        owesAnnouncement = plays || owesAnnouncement
        // Each revision is a new view, whose tiles report from unseen.
        visibleAlternatives = []
        // A new dish starts unsaved; a failed read keeps it so.
        isPrimarySaved = false
        switch next.session.nextStep {
        case let .ask(question):
            state = .asking(question)
        case let .recommend(recommendation):
            state = .revealed(RevealState(recommendation: recommendation, notice: notice))
        case let .noDishes(none):
            state = .noDishes(none, canUndo: !next.session.actions.isEmpty)
        }
        refreshSaved()
    }

    /// The dishes shown as tiles: the alternatives, and the closest dish
    /// of a refine that found nothing better.
    static func tileIds(_ reveal: RevealState) -> Set<String> {
        Set((reveal.alternatives + [reveal.closest].compactMap(\.self)).map(\.dish.id))
    }

    /// The primary is on screen: its reveal has settled. Logs the
    /// impression and, once per dish per session, `dish_shown`. An act on
    /// the reveal calls it again, to retry an impression that failed to
    /// write.
    private func markPrimaryShown(_ reveal: RevealState) {
        guard let mode else { return }
        let dishId = reveal.recommendation.primary.dish.id
        logImpression(dishId)
        guard !primaries.contains(dishId) else { return }
        send(.dishShown, dishId: dishId, mode: mode,
             milliseconds: millisecondsSinceStart(), first: primaries.isEmpty)
        primaries.append(dishId)
    }

    /// Logs an impression once per dish per session. True when it wrote.
    @discardableResult
    private func logImpression(_ dishId: String) -> Bool {
        guard let mode, !impressions.contains(dishId), mayWrite() else { return false }
        do {
            try deps.store.events.record(.impression, dishId: dishId, sessionId: sessionId, mode: mode)
        } catch {
            Self.logger.error("impression write failed: \(String(describing: error), privacy: .public)")
            return false
        }
        impressions.insert(dishId)
        return true
    }

    /// Whether a write may go ahead: false once Delete everything has run
    /// since the shell made this model, or while the epoch cannot be read.
    private func mayWrite() -> Bool {
        writableEpoch() != nil
    }

    /// The epoch from the shell's reader, read before each write and never
    /// kept. Nil after a wipe (`staleEpoch`, for ever) or a failed read
    /// (the reader reads again next time, so one failure costs one write).
    private func writableEpoch() -> SessionSnapshotRepository.Epoch? {
        do {
            return try readEpoch()
        } catch SessionSnapshotRepository.SaveError.staleEpoch {
            return nil
        } catch {
            Self.logger.error("epoch read failed: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// A write whose failure is logged and never blocks the screen (2.4).
    private func write(_ what: String, _ body: () throws -> Void) {
        do {
            try body()
        } catch {
            Self.logger.error("\(what, privacy: .public) write failed: \(String(describing: error), privacy: .public)")
        }
    }

    #if DEBUG
    /// Fixtures show the reveal still, so the tour's screenshots and audit
    /// see the whole card at once.
    func showStill() {
        playsReveal = false
    }
    #endif

    // MARK: Names

    /// The state in the words of 4.2. Tests and the tour read it.
    var stateName: String {
        switch state {
        case let .home(firstLaunch): firstLaunch ? "home(firstLaunch)" : "home"
        case let .asking(question): "asking: question \(question.number)"
        case let .revealed(reveal):
            "revealed, \(mode?.rawValue ?? "")" + (reveal.notice.map { ", \(Self.name(of: $0))" } ?? "")
        case let .noDishes(_, canUndo): canUndo ? "noDishes(canUndo)" : "noDishes"
        }
    }

    private static func name(of notice: RevealNotice) -> String {
        switch notice {
        case .noStrictImprovement: "no strict improvement"
        case .updatedForRestrictions: "updated for restrictions"
        }
    }
}

/// The session on screen with its id and the live start it came from
/// (docs/app-spec.md, 2.5). Only this file sees the type, and it has two
/// ways in: a store `SessionInput` (a live start, a rebuild or a restore,
/// each with the mark the store handed back), or a step of a value that
/// already exists, which keeps its id and mark. So a session that is not
/// the live start's cannot reach `show`, a save or a log, and no runtime
/// check is needed.
private struct LiveSession {
    let id: String
    let mark: HistoryMark
    let session: Session

    /// The engine session `input` starts, under `input`'s mark.
    init(id: String, input: SessionInput, engine: Engine) {
        self.init(id: id, mark: input.mark, session: engine.startSession(context: input.context))
    }

    private init(id: String, mark: HistoryMark, session: Session) {
        self.id = id
        self.mark = mark
        self.session = session
    }

    /// `act` on this session, or nil when it changes nothing (2.5, step 4).
    func applying(_ act: SessionAction) -> LiveSession? {
        DecideModel.apply(act, to: session).map { LiveSession(id: id, mark: mark, session: $0) }
    }

    enum Refined {
        case refined(LiveSession)
        /// Nothing fits better; the session stays as it is.
        case noStrictImprovement(closest: DishPick?)
    }

    /// A refine of this session, with the closest dish when nothing fits
    /// better.
    func refining(_ refinement: Refinement) -> Refined {
        switch session.refining(refinement) {
        case let .refined(next): .refined(LiveSession(id: id, mark: mark, session: next))
        case let .noStrictImprovement(closest): .noStrictImprovement(closest: closest)
        }
    }
}
