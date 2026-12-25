#if DEBUG
import DishCatalogue
// `HardFilter`, `Engine.core` and `CatalogueIndex.indexById` are internal:
// the oracle in `passes` filters with them directly.
@testable import DishEngine
import Foundation
import Synchronization
// `engineHistory()` is internal: a read with no mark, for checks only.
@testable import WSIEData
import WSIEServices
@testable import WSIEFeatures

/// A clock the test moves by hand. The store and the model read the same
/// one, so a snapshot's age and a `dish_shown` time are the test's to set.
final class MovingClock: Sendable {
    private let date: Mutex<Date>

    init(start: Date) {
        date = Mutex(start)
    }

    var now: Date { date.withLock { $0 } }

    func advance(_ seconds: TimeInterval) {
        date.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}

/// The seed each new session reads, set by the test.
final class SeedBox: Sendable {
    private let stored = Mutex<UInt64>(1)

    var value: UInt64 {
        get { stored.withLock { $0 } }
        set { stored.withLock { $0 = newValue } }
    }
}

/// Decide's dependencies built by hand from the fixture's fakes, with a
/// moving clock and a settable seed, and the models on them. Two models
/// on one harness share the store, as a relaunch does.
@MainActor
final class DecideHarness {
    let clock = MovingClock(start: FixtureParts.now)
    let seed = SeedBox()
    let telemetry = RecordingTelemetry()
    let deps: FeatureDependencies
    let router = AppRouter()
    let events = StoreEvents()
    /// Epoch reads that fail, for every reader, before one succeeds.
    var failingEpochReads = 0
    /// What the harness's models said to VoiceOver, in order.
    private(set) var announced: [String] = []
    /// Wipes so far through `wipe()`.
    private var wipes = 0

    struct EpochReadFailed: Error {}

    init(introDone: Bool = true) throws {
        let base = try FeatureDependencies.fixture()
        let clock = clock
        let wall = WallClock { clock.now }
        let installId = FixtureParts.installId
        let store = try DataStore.inMemory(
            clock: wall, config: base.engine.config, makeInstallId: { installId })
        if introDone { try store.settings.setIntroDone() }
        let seed = seed
        deps = FeatureDependencies(
            catalogue: base.catalogue, engine: base.engine, store: store, knownDishIDs: base.knownDishIDs,
            places: base.places, placeLookup: base.placeLookup, location: base.location,
            directions: base.directions, telemetry: telemetry, clock: wall, timeZone: base.timeZone,
            seed: { seed.value })
    }

    /// A model at home, as `DecideArea.makeModel` makes it at launch
    /// (restore included), but heard by `announced`.
    func model() -> DecideModel {
        let model = DecideModel(
            deps: deps, router: router, events: events, readEpoch: epochReader(),
            state: DecideModel.homeState(deps), announce: { [self] in announced.append($0) })
        model.restore()
        return model
    }

    /// Stands in for the shell's epoch reader (app-spec 2.5, "Epoch"): a
    /// reader handed out before `wipe()` throws `staleEpoch` for ever, even
    /// one that never read, and a failed read is tried again next call.
    func epochReader() -> SnapshotEpochReader {
        let handedOut = wipes
        return { [self] in
            guard wipes == handedOut else { throw SessionSnapshotRepository.SaveError.staleEpoch }
            if failingEpochReads > 0 {
                failingEpochReads -= 1
                throw EpochReadFailed()
            }
            return try deps.store.sessionSnapshot.epoch()
        }
    }

    /// Delete everything, as the shell runs it: the store's erase, and
    /// every reader handed out so far goes stale.
    func wipe() throws {
        try deps.store.deleteEverything()
        wipes += 1
    }

    /// Saves `settings` and rebuilds `model`, as the Restrictions sheet and
    /// the root's `restrictionsChanged` watch do.
    func restrict(_ model: DecideModel, _ settings: RestrictionSettings) throws {
        try deps.store.restrictions.save(settings)
        model.rebuild()
    }

    /// Telemetry event types in the order recorded. No `await`, on
    /// purpose: an act has recorded its events when it returns, so an event
    /// sent from a `Task` would be missing here.
    func sent() -> [TelemetryEventType] {
        telemetry.events.map(\.type)
    }

    /// How many times `type` was sent.
    func sentCount(_ type: TelemetryEventType) -> Int {
        sent().filter { $0 == type }.count
    }

    /// Impressions in the event log.
    func impressions() throws -> [String] {
        try deps.store.events.engineHistory().filter { $0.type == .impression }.map(\.dishId)
    }
}

extension DecideModel {
    /// The recommendation on screen, or nil.
    var shown: Recommendation? {
        if case let .revealed(reveal) = state { reveal.recommendation } else { nil }
    }

    var notice: RevealNotice? {
        if case let .revealed(reveal) = state { reveal.notice } else { nil }
    }

    /// The reveal's timeline has ended for the screen showing now.
    func settle() {
        dishDidAppear(revision: revision)
    }

    // Taps on the screen showing now; true when the act took. A test of a
    // late tap names the screen itself (`on:`).
    @discardableResult func helpMeChoose() -> Bool { helpMeChoose(on: revision) == .done }
    @discardableResult func justTellMe() -> Bool { justTellMe(on: revision) == .done }
    @discardableResult func dismissIntro() -> Bool { dismissIntro(on: revision) == .done }
    @discardableResult func answer(_ optionId: String) -> Bool { answer(optionId, on: revision) }
    @discardableResult func refine(_ kind: Refinement.Kind) -> Bool { refine(kind, on: revision) == .done }
    @discardableResult func undo() -> Bool { undo(on: revision) }
    @discardableResult func havingThis() -> Bool { havingThis(on: revision) == .done }
    @discardableResult func toggleSave() -> Bool { toggleSave(on: revision) == .done }
    func startOver() { startOver(on: revision) }
    func choose(_ dishId: String) { choose(dishId, on: revision) }
    func alternative(_ dishId: String, isVisible: Bool) { alternative(dishId, isVisible: isVisible, on: revision) }
}

/// The context a live start would read now, without its writes: the
/// store's restrictions, event log and opener at the clock's time. For
/// questions put to the engine directly; `startSession` would trim the log
/// and clear the snapshot under the test.
@MainActor
func freshContext(_ deps: FeatureDependencies, seed: UInt64) throws -> SessionContext {
    SessionContext(
        restrictions: try deps.store.restrictions.load(), now: deps.store.clock.now(), timeZone: deps.timeZone,
        history: try deps.store.events.engineHistory(), seed: seed,
        previousOpener: try deps.store.settings.previousOpener())
}

/// Whether `dishId` passes `settings` by the hard filter itself (the
/// predicate every session applies before anything shows), not by a
/// session's choosing: the oracle for "no dish on screen breaks the
/// restrictions". An unknown id fails.
@MainActor
func passes(_ dishId: String, _ settings: RestrictionSettings, _ deps: FeatureDependencies) -> Bool {
    let core = deps.engine.core
    guard let index = core.indexById[dishId] else { return false }
    return HardFilter(settings, core: core).allows(index, core)
}

/// One custom entry, an ingredient of `dish`, that takes it out by the hard
/// filter. Nil when none does.
@MainActor
func restrictionsHiding(_ dish: Dish, _ deps: FeatureDependencies) -> RestrictionSettings? {
    dish.ingredients
        .map { RestrictionSettings(custom: [$0.replacingOccurrences(of: "_", with: " ")]) }
        .first { !passes(dish.id, $0, deps) }
}

/// Whether a new instant session under `settings` shows `dishId` or may
/// lead with it, asked of the engine: for the choose act, which may also
/// refuse a dish the filter passes.
@MainActor
func canLead(_ dishId: String, _ settings: RestrictionSettings, _ deps: FeatureDependencies) throws -> Bool {
    var restricted = try freshContext(deps, seed: 1)
    restricted.restrictions = settings
    let session = deps.engine.startSession(context: restricted).recommendNow()
    guard case let .recommend(recommendation) = session.nextStep else { return false }
    return recommendation.primary.dish.id == dishId || session.choosing(dishId) != nil
}

/// Every preset, then the first ingredient of each dish still shown as a
/// custom entry, until no dish passes: built from the catalogue, so it
/// holds for any catalogue.
@MainActor
func emptyingRestrictions(_ deps: FeatureDependencies) throws -> RestrictionSettings {
    var settings = RestrictionSettings(presets: deps.catalogue.vocabulary.restrictions.map(\.id))
    var context = try freshContext(deps, seed: 1)
    for _ in deps.catalogue.dishes {
        context.restrictions = settings
        let session = deps.engine.startSession(context: context).recommendNow()
        guard case let .recommend(recommendation) = session.nextStep,
              let next = recommendation.primary.dish.ingredients
                  .map({ $0.replacingOccurrences(of: "_", with: " ") })
                  .first(where: { !settings.custom.contains($0) })
        else { break }
        settings.custom.append(next)
    }
    return settings
}

/// Restrictions under which exactly one dish passes the hard filter, built
/// from the catalogue: the emptying set less its last entry, then for each
/// other dish an ingredient the kept dish lacks. The kept dish is never a
/// held-back course. Nil when no dish can be kept alone that way.
@MainActor
func onlyOneDishPasses(_ deps: FeatureDependencies) throws -> RestrictionSettings? {
    var base = try emptyingRestrictions(deps)
    guard base.custom.popLast() != nil else { return nil }
    let dishes = deps.catalogue.dishes
    let passing = dishes.filter { passes($0.id, base, deps) }
    let core = deps.engine.core
    // A held-back course is never the primary, so it cannot be the one left.
    for kept in passing where core.indexById[kept.id].map({ !core.isHeld[$0] }) ?? false {
        var settings = base
        for other in passing where other.id != kept.id {
            guard let entry = other.ingredients.first(where: { !kept.ingredients.contains($0) }) else { break }
            settings.custom.append(entry.replacingOccurrences(of: "_", with: " "))
        }
        if dishes.filter({ passes($0.id, settings, deps) }).map(\.id) == [kept.id] { return settings }
    }
    return nil
}
#endif
