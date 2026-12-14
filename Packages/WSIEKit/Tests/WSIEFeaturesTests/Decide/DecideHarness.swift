#if DEBUG
import DishCatalogue
import DishEngine
import Foundation
import Synchronization
import WSIEData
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

/// Throws on the first `count` calls, then never.
final class FailingReads: Sendable {
    struct Failed: Error {}
    private let left: Mutex<Int>

    init(_ count: Int) {
        left = Mutex(count)
    }

    func next() throws {
        let fails = left.withLock { left in
            defer { left = max(0, left - 1) }
            return left > 0
        }
        if fails { throw Failed() }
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

    /// A model at home, as the shell makes it at launch (restore included).
    func model(readEpoch: (() throws -> SessionSnapshotRepository.Epoch)? = nil) -> DecideModel {
        let model = DecideModel(
            deps: deps, router: router, events: events, state: DecideModel.homeState(deps), readEpoch: readEpoch)
        model.restore()
        return model
    }

    /// Saves `settings` and rebuilds `model`, as the Restrictions sheet and
    /// the root's `restrictionsChanged` watch do.
    func restrict(_ model: DecideModel, _ settings: RestrictionSettings) throws {
        try deps.store.restrictions.save(settings)
        model.rebuild()
    }

    /// Telemetry event types in the order recorded, once all are in.
    func sent(_ model: DecideModel) async -> [TelemetryEventType] {
        await model.telemetrySent()
        return await telemetry.events.map(\.type)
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
}

/// Whether `dishId` passes `settings`, asked of the engine itself: a new
/// instant session under them shows it, or may lead with it.
@MainActor
func passes(_ dishId: String, _ settings: RestrictionSettings, _ deps: FeatureDependencies) throws -> Bool {
    let context = try deps.store.sessionContext(timeZone: deps.timeZone, seed: 1)
    var restricted = context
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
    var context = try deps.store.sessionContext(timeZone: deps.timeZone, seed: 1)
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
#endif
