import DishEngine
import Foundation
import Observation
import os
import WSIEData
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
}

enum RevealNotice {
    /// A refine found no strictly better dish; `closest` shows as a tile.
    case noStrictImprovement(closest: DishPick?)
    /// A rebuild dropped acts the new restrictions no longer allow (D4).
    case updatedForRestrictions
}

/// The Decide flow's model: it steps the engine, logs the learning events
/// of 2.4, and keeps the acts that `rebuild()` replays (2.5).
///
/// Every data write first asks the shell's epoch reader (`mayWrite()`):
/// once "Delete everything" has run, the reader of a model made before it
/// throws for ever, so that model writes nothing, the snapshot, its clear
/// and the intro flag included (2.5, "Epoch"). The model keeps no epoch of
/// its own.
@Observable
final class DecideModel {
    private(set) var state: DecideState
    /// The live session, nil on the home screen.
    private(set) var session: Session?
    /// A lowercase UUID per engine session (2.4).
    private(set) var sessionId = ""
    /// Counts every screen the model shows. The reveal passes it back to
    /// `dishDidAppear(revision:)`, so an animation that finishes after a
    /// rebuild, an undo or a new act logs nothing.
    private(set) var revision = 0
    /// Whether the dish on the reveal is bookmarked (no place).
    private(set) var isPrimarySaved = false
    /// Whether the screen shown plays the reveal. A live act, and a
    /// rebuild that drops an act, play it; a restored session, and a
    /// rebuild that drops none, show the dish still.
    private(set) var playsReveal = true

    let deps: FeatureDependencies
    let router: AppRouter
    let events: StoreEvents
    /// The shell's epoch reader for this model: it reads again after a
    /// failed read, and throws `staleEpoch` for ever once Delete
    /// everything has run.
    let readEpoch: SnapshotEpochReader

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
    @ObservationIgnored private var impressions: Set<String> = []
    /// Dish ids sent as `dish_shown`, in order.
    @ObservationIgnored private var primaries: [String] = []
    /// Alternative tiles the view reports at least half visible.
    @ObservationIgnored private var visibleAlternatives: Set<String> = []
    /// The revision whose reveal has finished, if the current one has.
    @ObservationIgnored private var settledRevision: Int?
    /// Telemetry records run one after another, in the order sent.
    @ObservationIgnored private var telemetryTail: Task<Void, Never>?

    private static let logger = Logger(subsystem: "com.immform.whatshouldieat", category: "decide")

    /// D5's restore window. Owner: app shell (D5); it lives here because
    /// only Decide reads the snapshot. Changes only from TestFlight feedback.
    static let restoreWindow: TimeInterval = 3 * 60 * 60
    /// `TelemetryEvent`'s upper bound on `milliseconds`, which WSIEServices
    /// keeps internal. Owner: services. The Nearby branch makes that bound
    /// public; once it is in main, use it and delete this copy.
    static let maxTelemetryMilliseconds: Double = 86_400_000

    init(
        deps: FeatureDependencies, router: AppRouter, events: StoreEvents,
        readEpoch: @escaping SnapshotEpochReader, state: DecideState
    ) {
        self.deps = deps
        self.router = router
        self.events = events
        self.readEpoch = readEpoch
        self.state = state
    }

    /// Home, with the first-launch card while the data layer's intro flag
    /// is unset (D11). A failed read shows the plain home.
    static func homeState(_ deps: FeatureDependencies) -> DecideState {
        .home(firstLaunch: (try? deps.store.settings.introDone()) == false)
    }

    // MARK: Starting and leaving

    /// "Help me choose": a new session that asks.
    func helpMeChoose() {
        guard let fresh = beginSession(.guided) else { return }
        if case let .ask(question) = fresh.nextStep, mayWrite() {
            // After `SessionStart` has read the old opener (2.5).
            write("previous opener") { try deps.store.settings.setPreviousOpener(question.question.id) }
        }
        send(.sessionStarted, mode: .guided)
        show(fresh)
        saveSnapshot()
    }

    /// "Just tell me": from home a new instant session, or from a question
    /// a recommendation from the answers so far.
    func justTellMe() {
        if let session, case .ask = session.nextStep {
            if let next = Self.apply(.recommendNow, to: session) { record(.recommendNow, next) }
            return
        }
        guard let fresh = beginSession(.instant) else { return }
        // The opening "Just tell me" is kept even when it changes nothing
        // (one dish passes, or none): once the restrictions change, the
        // rebuild gives the dish it asked for. The session is instant
        // either way; the mode is the person's act, not the engine's step.
        let next = Self.apply(.recommendNow, to: fresh)
        acts = [.recommendNow]
        appliedLive = [next != nil]
        applied = appliedLive
        send(.sessionStarted, mode: .instant)
        show(next ?? fresh)
        saveSnapshot()
    }

    func startOver() {
        if let start, start.mode == .guided, primaries.isEmpty {
            send(.guidedAbandoned, mode: .guided)
        }
        if mayWrite() { write("snapshot clear") { try deps.store.sessionSnapshot.clear() } }
        endSession()
        state = Self.homeState(deps)
    }

    /// "Nothing to avoid" on the first-launch card: the card goes until
    /// Delete everything (D11).
    func dismissIntro() {
        if mayWrite() { write("intro flag") { try deps.store.settings.setIntroDone() } }
        state = Self.homeState(deps)
    }

    // MARK: Acts

    func answer(_ optionId: String) {
        guard let session, case let .ask(question) = session.nextStep else { return }
        let answer = question.answer(optionId)
        let next = session.answering(answer)
        guard next.actions.count > session.actions.count else { return }
        send(.questionAnswered, mode: mode, questions: next.questionsAnswered)
        record(.answer(answer), next)
    }

    /// A refine chip on the reveal. The refine names the dish on screen,
    /// so a replay refines the same dish whatever came before it. False
    /// when nothing fits better, so the dish stays: the view then hides
    /// the chip, which can change nothing more for this dish.
    @discardableResult
    func refine(_ kind: Refinement.Kind) -> Bool {
        guard let session, let mode, case let .revealed(reveal) = state else { return true }
        let dishId = reveal.recommendation.primary.dish.id
        markPrimaryShown(reveal)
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
        switch session.refining(refinement) {
        case let .refined(next):
            record(.refine(refinement), next)
            return true
        case let .noStrictImprovement(closest):
            // Same dish, so no new revision: the reveal does not replay.
            state = .revealed(RevealState(recommendation: reveal.recommendation, notice: .noStrictImprovement(closest: closest)))
            saveSnapshot()
            return false
        }
    }

    /// A tile tap: `dishId` leads (D16).
    func choose(_ dishId: String) {
        guard let session, case let .revealed(reveal) = state, let next = session.choosing(dishId) else { return }
        markPrimaryShown(reveal)
        record(.choose(dishId: dishId), next)
    }

    /// Undo pops the last act that applied, and any dropped acts after it.
    /// An act dropped before that one still shows the notice.
    func undo() {
        guard session != nil, let last = applied.lastIndex(of: true) else { return }
        let kept = (acts, appliedLive, applied)
        acts.removeSubrange(last...)
        appliedLive.removeSubrange(last...)
        applied.removeSubrange(last...)
        // Within one run the read rule cannot change, so a throw is a
        // failed read like any other.
        guard let replayed = try? replay() else {
            (acts, appliedLive, applied) = kept
            return
        }
        show(replayed.session, notice: replayed.dropped ? .updatedForRestrictions : nil)
        saveSnapshot()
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
    func rebuild() {
        guard session != nil else {
            if case .home = state { state = Self.homeState(deps) }
            return
        }
        guard let replayed = try? replay() else { return }
        show(replayed.session, notice: replayed.dropped ? .updatedForRestrictions : nil, plays: replayed.dropped)
        saveSnapshot()
    }

    /// The session remade from `start` and `acts` with the store's current
    /// restrictions, and its history as of the session's start: the same
    /// read the live start made (2.5, steps 1 to 4). Sets `applied`.
    /// `dropped` when an act that changed the session when made changes
    /// nothing now. Nil when the store cannot be read; the session on
    /// screen then stays as it is. Throws `readRuleChanged` when this build
    /// reads history by another rule than the one the session started
    /// under (an update since): no rebuild can match the start then.
    private func replay() throws -> (session: Session, dropped: Bool)? {
        guard let start else { return nil }
        let timeZone = TimeZone(identifier: start.timeZoneId) ?? deps.timeZone
        var context: SessionContext
        do {
            context = try deps.store.sessionContext(
                asOf: start.historyMark, timeZone: timeZone, seed: start.seed, temperatureC: start.temperatureC)
        } catch HistoryMark.RebuildError.readRuleChanged {
            throw HistoryMark.RebuildError.readRuleChanged
        } catch {
            Self.logger.error("rebuild could not read the store: \(String(describing: error), privacy: .public)")
            return nil
        }
        // The opener this session stored has replaced the one it read.
        context.previousOpener = start.previousOpener
        var session = deps.engine.startSession(context: context)
        applied = []
        for act in acts {
            let next = Self.apply(act, to: session)
            applied.append(next != nil)
            if let next { session = next }
        }
        let dropped = zip(appliedLive, applied).contains { live, now in live && !now }
        return (session, dropped)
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
    /// visible. Nothing else logs an impression first.
    /// A reveal that ends under a sheet or the Nearby cover waits for
    /// `coverDidClose()`.
    func dishDidAppear(revision shown: Int) {
        guard shown == revision, case let .revealed(reveal) = state else { return }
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
    }

    /// The sheet or the Nearby cover over Decide has gone, so a reveal that
    /// ended under it is now on screen. The root calls it when `isCovered`
    /// changes; `dishDidAppear` waits again while still covered.
    func coverDidClose() {
        if let pending = settledUnderCover { dishDidAppear(revision: pending) }
    }

    /// A sheet or the Nearby cover is over Decide.
    var isCovered: Bool {
        router.sheet != nil || router.nearby != nil
    }

    /// A tile is at least half visible, or no longer is. Logged once the
    /// reveal has settled.
    func alternative(_ dishId: String, isVisible: Bool) {
        guard isVisible else {
            visibleAlternatives.remove(dishId)
            return
        }
        visibleAlternatives.insert(dishId)
        guard settledRevision == revision, case let .revealed(reveal) = state,
              Self.tileIds(reveal).contains(dishId) else { return }
        if logImpression(dishId) { saveSnapshot() }
    }

    /// "I'm having this": records the meal, then opens Nearby (D12). False
    /// when nothing was recorded; the reveal then stays, so a second tap
    /// tries again.
    @discardableResult
    func havingThis() -> Bool {
        guard let mode, case let .revealed(reveal) = state, mayWrite() else { return false }
        markPrimaryShown(reveal)
        let pick = reveal.recommendation.primary
        let entry: MealHistoryEntry
        do {
            entry = try deps.store.history.record(dishId: pick.dish.id, sessionId: sessionId, mode: mode)
        } catch {
            Self.logger.error("history write failed: \(String(describing: error), privacy: .public)")
            return false
        }
        send(.dishAccepted, dishId: pick.dish.id, mode: mode)
        if mode == .guided { send(.guidedCompleted, mode: mode) }
        saveSnapshot()
        router.openNearby(NearbyRoute(
            dish: pick.dish, qualifiers: pick.search.qualifiers, entry: entry, sessionId: sessionId, mode: mode))
        return true
    }

    /// The bookmark on the reveal (no place). False when the write failed;
    /// the toggle then stays as it was.
    @discardableResult
    func toggleSave() -> Bool {
        guard let mode, case let .revealed(reveal) = state, mayWrite() else { return false }
        let dishId = reveal.recommendation.primary.dish.id
        markPrimaryShown(reveal)
        do {
            if isPrimarySaved {
                _ = try deps.store.savedMeals.remove(dishId: dishId, place: nil)
            } else {
                let saved = try deps.store.savedMeals.save(dishId: dishId, sessionId: sessionId, mode: mode)
                if saved.isNew { send(.mealSaved, dishId: dishId, mode: mode) }
            }
        } catch {
            Self.logger.error("bookmark write failed: \(String(describing: error), privacy: .public)")
            return false
        }
        events.mealsChanged += 1
        refreshSaved()
        saveSnapshot()
        return true
    }

    /// Rereads the bookmark after Meals changed.
    func refreshSaved() {
        guard case let .revealed(reveal) = state else {
            isPrimarySaved = false
            return
        }
        let dishId = reveal.recommendation.primary.dish.id
        isPrimarySaved = (try? deps.store.savedMeals.meal(dishId: dishId, place: nil)) != nil
    }

    // MARK: Snapshot (2.5)

    /// Saves the acts under the epoch the shell's reader gives. The shell
    /// calls it when the app goes to the background; the model calls it
    /// after each act, once the act has shown, so a failed save never
    /// blocks one. Each save names the session's `HistoryMark`. After
    /// Delete everything the reader or the save throws `staleEpoch`, and
    /// after a newer live start the save throws `endedSession`; either way
    /// nothing is written, which is expected.
    func saveSnapshot() {
        guard session != nil, let start, let epoch = writableEpoch() else { return }
        let snapshot = DecideSnapshot(
            version: DecideSnapshot.currentVersion, start: start, acts: acts, appliedLive: appliedLive,
            sessionId: sessionId, impressions: impressions.sorted(), primaries: primaries)
        do {
            try deps.store.sessionSnapshot.save(
                try JSONEncoder().encode(snapshot), epoch: epoch, mark: start.historyMark)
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
        guard let mode, case let .revealed(reveal) = state else { return nil }
        let pick = reveal.recommendation.primary
        let entry: MealHistoryEntry?
        do {
            entry = try deps.store.history.entry(historyEntryId)
        } catch {
            Self.logger.error("history read failed: \(String(describing: error), privacy: .public)")
            return nil
        }
        guard let entry, entry.sessionId == sessionId, entry.dishId == pick.dish.id else { return nil }
        return NearbyRoute(
            dish: pick.dish, qualifiers: pick.search.qualifiers, entry: entry, sessionId: sessionId, mode: mode)
    }

    /// At launch: the saved session when it is younger than D5's window,
    /// remade by `replay()`. An older or unreadable snapshot, or one whose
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
        sessionId = snapshot.sessionId
        impressions = Set(snapshot.impressions)
        primaries = snapshot.primaries
        let replayed: (session: Session, dropped: Bool)?
        do {
            replayed = try replay()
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
        show(replayed.session, notice: replayed.dropped ? .updatedForRestrictions : nil, plays: false)
    }

    // MARK: Telemetry

    /// Waits until every event sent so far is recorded. For tests.
    func telemetrySent() async {
        await telemetryTail?.value
    }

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
        let previous = telemetryTail
        let telemetry = deps.telemetry
        telemetryTail = Task {
            await previous?.value
            await telemetry.record(event)
        }
    }

    /// Milliseconds from the session's start to now, or nil outside the
    /// range telemetry takes.
    private func millisecondsSinceStart() -> Int? {
        guard let start else { return nil }
        let seconds = deps.clock.now().timeIntervalSince(start.historyMark.startedAt)
        // A unit conversion, not a literal: the design lint refuses a bare
        // number that reaches telemetry.
        let milliseconds = Measurement(value: seconds, unit: UnitDuration.seconds).converted(to: .milliseconds).value
        guard milliseconds >= 0, milliseconds <= Self.maxTelemetryMilliseconds else { return nil }
        return Int(milliseconds.rounded())
    }

    // MARK: Private

    /// A new session in `mode`, started live with a fresh id and logs:
    /// the only `startSession` call. In one transaction the store trims the
    /// event log, clears any earlier snapshot and reads the context; the
    /// mark it returns is what `replay()` reads through. The caller saves
    /// after it. A write, so fenced: nil, and nothing starts, when the
    /// epoch cannot be read or the store fails.
    private func beginSession(_ mode: SessionMode) -> Session? {
        guard mayWrite() else { return nil }
        let seed = deps.seed()
        let started: (context: SessionContext, mark: HistoryMark)
        do {
            started = try deps.store.startSession(timeZone: deps.timeZone, seed: seed)
        } catch {
            Self.logger.error("session start failed: \(String(describing: error), privacy: .public)")
            return nil
        }
        let context = started.context
        endSession()
        start = SessionStart(
            historyMark: started.mark, mode: mode, seed: seed, previousOpener: context.previousOpener,
            timeZoneId: deps.timeZone.identifier, temperatureC: context.temperatureC)
        sessionId = UUID().uuidString.lowercased()
        return deps.engine.startSession(context: context)
    }

    /// The session's mode: the act that began it (2.4).
    var mode: SessionMode? { start?.mode }

    /// Clears the session.
    private func endSession() {
        session = nil
        start = nil
        sessionId = ""
        acts = []
        appliedLive = []
        applied = []
        impressions = []
        settledUnderCover = nil
        primaries = []
        visibleAlternatives = []
        settledRevision = nil
        isPrimarySaved = false
    }

    /// A live act that changed the session: kept, shown and saved.
    private func record(_ act: SessionAction, _ next: Session) {
        acts.append(act)
        appliedLive.append(true)
        applied.append(true)
        show(next)
        saveSnapshot()
    }

    private func show(_ next: Session, notice: RevealNotice? = nil, plays: Bool = true) {
        session = next
        playsReveal = plays
        revision += 1
        settledRevision = nil
        switch next.nextStep {
        case let .ask(question):
            state = .asking(question)
        case let .recommend(recommendation):
            let reveal = RevealState(recommendation: recommendation, notice: notice)
            state = .revealed(reveal)
            visibleAlternatives.formIntersection(Self.tileIds(reveal))
        case let .noDishes(none):
            state = .noDishes(none, canUndo: !next.actions.isEmpty)
        }
        refreshSaved()
    }

    /// The dishes shown as tiles: the alternatives, and the closest dish
    /// of a refine that found nothing better.
    static func tileIds(_ reveal: RevealState) -> Set<String> {
        var ids = Set(reveal.recommendation.alternatives.map(\.dish.id))
        if case let .noStrictImprovement(closest?) = reveal.notice { ids.insert(closest.dish.id) }
        return ids
    }

    /// The primary is on screen: its timeline ended, or the user acted on
    /// it. Logs the impression and, once per dish per session, `dish_shown`.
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
