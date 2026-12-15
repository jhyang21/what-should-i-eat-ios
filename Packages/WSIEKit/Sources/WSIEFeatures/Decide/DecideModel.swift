import DishEngine
import Foundation
import Observation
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

/// The Decide flow's model. Phase 8 placeholder (owner: branch A, which
/// replaces the bodies): it holds the real state and steps the real
/// engine, with none of 2.4's logging or 2.5's rebuild yet.
@Observable
final class DecideModel {
    var state: DecideState
    /// The live session, nil on the home screen.
    var session: Session?
    /// A lowercase UUID per engine session (2.4).
    var sessionId = ""
    /// The live session's mark from its live start (2.5); its saves carry
    /// it.
    var historyMark: HistoryMark?
    let deps: FeatureDependencies
    let router: AppRouter
    let events: StoreEvents

    init(deps: FeatureDependencies, router: AppRouter, events: StoreEvents, state: DecideState) {
        self.deps = deps
        self.router = router
        self.events = events
        self.state = state
    }

    /// A new session from the store, as of the store's clock, with the
    /// mark its saves carry.
    func newSession() throws -> Session {
        let (context, mark) = try deps.store.startSession(timeZone: deps.timeZone, seed: deps.seed())
        historyMark = mark
        sessionId = UUID().uuidString.lowercased()
        return deps.engine.startSession(context: context)
    }

    /// Shows `session`'s next step.
    func show(_ session: Session, canUndo: Bool) {
        self.session = session
        switch session.nextStep {
        case let .ask(question): state = .asking(question)
        case let .recommend(recommendation): state = .revealed(RevealState(recommendation: recommendation))
        case let .noDishes(none): state = .noDishes(none, canUndo: canUndo)
        }
    }

    func helpMeChoose() {
        guard let session = try? newSession() else { return }
        show(session, canUndo: false)
    }

    func justTellMe() {
        guard let session = session ?? (try? newSession()) else { return }
        show(session.recommendNow(), canUndo: !session.actions.isEmpty)
    }

    func startOver() {
        session = nil
        state = Self.homeState(deps)
    }

    /// "Nothing to avoid" on the first-launch card: the card goes until
    /// Delete everything (D11).
    func dismissIntro() {
        try? deps.store.settings.setIntroDone()
        state = Self.homeState(deps)
    }

    /// Home, with the first-launch card while the data layer's intro flag
    /// is unset (D11). A failed read shows the plain home; branch A decides
    /// whether it shows an error.
    static func homeState(_ deps: FeatureDependencies) -> DecideState {
        .home(firstLaunch: (try? deps.store.settings.introDone()) == false)
    }

    /// "I'm having this": records the meal, then opens Nearby (D12).
    func havingThis() {
        guard case let .revealed(reveal) = state, let session, let historyMark else { return }
        let pick = reveal.recommendation.primary
        guard let entry = try? deps.store.history.record(dishId: pick.dish.id, sessionId: sessionId, mode: session.mode)
        else { return }
        router.openNearby(NearbyRoute(
            dish: pick.dish, qualifiers: pick.search.qualifiers, entry: entry, sessionId: sessionId, mode: session.mode,
            historyMark: historyMark))
    }

    /// Saves the session snapshot (2.5) to `deps.store.sessionSnapshot`,
    /// under the epoch the session started with. The shell calls it when
    /// the app goes to the background; branch A also calls it on each act.
    /// Placeholder: A owns the bytes' format and writes the body; until
    /// then nothing is saved and a relaunch starts at home.
    func saveSnapshot() {}

    /// The Nearby cover to reopen at launch (2.5, "Nearby's slot"): the
    /// route over this model's restored reveal, if it has one and that
    /// reveal's "I'm having this" made `historyEntryId`; else nil. Its
    /// `historyMark` is the restored session's. The shell calls it once, just after `DecideArea.makeModel`, and checks
    /// the session and dish itself. Placeholder: A writes the body; until
    /// then nothing is restored and the cover stays closed.
    func restoredRoute(for historyEntryId: NearbyRoute.ID) -> NearbyRoute? {
        nil
    }

    /// The heading the placeholder shows: the state, in the words of 4.2.
    var stateName: String {
        switch state {
        case let .home(firstLaunch): firstLaunch ? "home(firstLaunch)" : "home"
        case let .asking(question): "asking: question \(question.number)"
        case let .revealed(reveal):
            "revealed, \(reveal.recommendation.mode.rawValue)" + (reveal.notice.map { ", \(Self.name(of: $0))" } ?? "")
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
