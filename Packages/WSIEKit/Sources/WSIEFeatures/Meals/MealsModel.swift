import DishEngine
import Foundation
import Observation
import os
import WSIEData
import WSIEDesign
import WSIEServices

nonisolated enum MealsSegment: Hashable {
    case saved
    case history
}

/// What did not go through; the rows stay as they were (docs/app-spec.md,
/// 2.4).
nonisolated enum MealsFailure: Hashable {
    /// The store could not be read: Meals shows no rows it would have to
    /// guess, and offers "Try again".
    case load
    case remove
    case answer
    case forget
}

/// A dish waiting for the "Forget this dish" confirmation.
nonisolated struct MealsForgetting: Hashable, Identifiable {
    let dishId: String
    let name: String

    var id: String { dishId }
}

/// When a row asks for its place: the ref, in one load of the store. A new
/// load makes a new key, so each row on screen asks once per load.
nonisolated struct MealsLookupKey: Hashable {
    let ref: PlaceRef
    let load: Int
}

/// What a saved meal's row shows under the dish (D9; app-spec 5, Yelp
/// terms). The one place this is decided.
nonisolated enum MealsPlaceLine: Hashable {
    /// No place line: none saved, none found, the lookup failed, the
    /// place cannot carry its source's attribution, or it is a Yelp place
    /// and the Yelp switch is off.
    case dishOnly
    /// A Yelp place with Yelp's full attribution: the logo linking to the
    /// business page, the stars and the review count.
    case yelp(WSIEYelpBusinessLink, stars: Double, reviewCount: Int)
    /// An Apple Maps place, with the "Apple Maps" tag.
    case apple

    /// A Yelp place shows only with all of Yelp's attribution: a link that
    /// parses as a Yelp business page, a rating and a review count. Missing
    /// any one, the row is dish-only, as for a failed lookup. With the Yelp
    /// switch off no Yelp place shows, whatever it has: nothing on screen
    /// may name or credit Yelp (docs/app-spec.md, 2.1). A source with no
    /// attribution rule here is dish-only too, so a new provider shows
    /// nothing until its rule is written.
    static func of(_ place: Place?, asksYelp: Bool) -> MealsPlaceLine {
        guard let place else { return .dishOnly }
        switch place.source {
        case .yelp:
            guard asksYelp, let business = place.link.flatMap(WSIEYelpBusinessLink.init),
                  let rating = place.rating, let count = rating.reviewCount
            else { return .dishOnly }
            return .yelp(business, stars: rating.stars, reviewCount: count)
        case .apple:
            return .apple
        default:
            return .dishOnly
        }
    }
}

/// The Meals sheet's model (docs/app-spec.md, 2.2 and 2.4): saved meals and
/// history from the store, each saved place looked up again by its ref
/// (D9), and the acts on a row.
///
/// Store calls are synchronous GRDB calls on the main actor, like every
/// feature's (2.3). History is bounded by `MealHistoryRepository.defaultLimit`.
/// Saved meals have no cap. Each is one the person saved by hand, so expect
/// tens, not thousands; the window builds at most one page past the furthest
/// row reached.
@Observable
final class MealsModel {
    var segment: MealsSegment = .saved
    private(set) var saved: [SavedMeal] = []
    private(set) var history: [MealHistoryEntry] = []
    /// How far each list is built. A reload keeps both, since every Remove
    /// and answer reloads.
    private var savedWindow = MealsWindow()
    private var historyWindow = MealsWindow()
    /// Saved meals' places by ref, from `deps.placeLookup` (D9). In memory
    /// only: never written to the store, a log or telemetry (Yelp terms).
    /// A ref with no entry shows a dish-only row: the lookup answered nil,
    /// threw, or has not answered yet.
    private(set) var places: [PlaceRef: Place] = [:]
    /// When each of `places` was filed, on `elapsed` (`dropAgedPlaces`).
    @ObservationIgnored private var filedAt: [PlaceRef: TimeInterval] = [:]
    /// False until a read of the store went through; nothing that shows a
    /// stored row appears before then.
    private(set) var loaded = false
    /// The newest read failed, so the rows may be old. Only `load()` sets
    /// or clears it: no act may take the error and its "Try again" away.
    private(set) var loadFailed = false
    /// The act that failed, until the next act starts. Never `.load`.
    private(set) var actFailure: MealsFailure?
    /// The failure recorded last, for the view to speak.
    private(set) var lastFailure: MealsFailure?
    /// One more each time a failure is recorded, a repeat included, so the
    /// view plays the error haptic and speaks the line every time.
    private(set) var failureCount = 0
    /// One more per load, a failed read included. A lookup answer from an
    /// earlier load is dropped, and rows ask again under the new number
    /// (`MealsLookupKey`).
    private(set) var loadCount = 0
    /// False until the first `resume()` let the lookup's paused sources
    /// ask again; until then rows show their dishes and ask nothing.
    private(set) var lookupsOpen = false
    var forgetting: MealsForgetting?
    /// `events.mealsChanged` at the newest read.
    @ObservationIgnored private var changesRead = 0
    /// Refs whose lookup finished un-cancelled in this load; each is asked
    /// at most once per load. Calls that overlap all reach the lookup,
    /// which joins them into one ask per ref (`LivePlaceLookup`, R4).
    @ObservationIgnored private var asked: Set<PlaceRef> = []
    /// Places whose `openDirections` is waiting for Apple Maps to open.
    @ObservationIgnored private var openingDirections: Set<PlaceRef> = []
    /// Built on first use, so only the model the sheet keeps builds it
    /// (`MealsArea.sheet` makes a model on each evaluation; `@State` keeps
    /// the first).
    @ObservationIgnored private lazy var dishNames: [String: String] = Dictionary(
        deps.catalogue.dishes.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    let deps: FeatureDependencies
    let router: AppRouter
    let events: StoreEvents
    /// Moving the phone's clock back cannot keep a place, as in `PlaceCache`.
    private let elapsed: any ElapsedClock

    private static let log = Logger(subsystem: "com.immform.whatshouldieat", category: "meals")

    init(
        deps: FeatureDependencies, router: AppRouter, events: StoreEvents,
        elapsed: any ElapsedClock = SystemElapsedClock()
    ) {
        self.elapsed = elapsed
        self.deps = deps
        self.router = router
        self.events = events
    }

    // MARK: Reading

    /// Reads saved meals and history. A failed read keeps what was shown and
    /// says so; before the first read went through, Meals shows only the
    /// error and "Try again". Places no saved meal names any more are
    /// dropped; the rest stay on screen while their rows ask again. A
    /// place past the cache's lifetime goes first, even if the read fails:
    /// a row off screen does not ask again, so its place would stay
    /// (Yelp's 24 hours, app-spec 5). Rows ask again after a failed read
    /// too, so a place dropped then comes back.
    func load() {
        dropAgedPlaces()
        changesRead = events.mealsChanged
        loadCount += 1
        asked = []
        do {
            let newSaved = try deps.store.savedMeals.all()
            let newHistory = try deps.store.history.all()
            saved = newSaved
            history = newHistory
            savedWindow.clamp(toFit: saved.count)
            historyWindow.clamp(toFit: history.count)
            loaded = true
            loadFailed = false
        } catch {
            Self.log.error("meals not read: \(String(describing: error))")
            fail(.load)
            return
        }
        let refs = Set(saved.compactMap(\.place))
        places = places.filter { refs.contains($0.key) }
    }

    /// `events.mealsChanged` rose. Reads the store unless a read since the
    /// rise already ran: each act reads for itself, and a second read would
    /// say a failure twice and send the rows to ask again.
    func mealsDidChange() {
        guard changesRead != events.mealsChanged else { return }
        load()
    }

    var builtSaved: ArraySlice<SavedMeal> { savedWindow.built(saved) }
    var builtHistory: ArraySlice<MealHistoryEntry> { historyWindow.built(history) }

    func isCut(after meal: SavedMeal) -> Bool { savedWindow.isCut(after: meal, in: saved) }
    func isCut(after entry: MealHistoryEntry) -> Bool { historyWindow.isCut(after: entry, in: history) }

    func buildMoreSaved() { savedWindow.grow(toFit: saved.count) }
    func buildMoreHistory() { historyWindow.grow(toFit: history.count) }

    /// Takes places older than `PlaceCache.defaultLifetime` off the screen.
    private func dropAgedPlaces() {
        let now = elapsed.elapsed()
        filedAt = filedAt.filter { now - $0.value < PlaceCache.defaultLifetime }
        places = places.filter { filedAt[$0.key] != nil }
    }

    /// When Meals opens and each time its scene becomes active again
    /// (docs/app-spec.md, 6.3). Until a read went through, the store is
    /// read first, so the rows show at once and ask nothing yet. Then the
    /// lookup's paused sources may ask again, and only after that do rows
    /// ask: on open `lookupsOpen` starts them, later a new read does. The
    /// other order would let rows ask a source still paused by an old
    /// failure and stay dish-only for the whole load. One read per call,
    /// so a store that fails shows its error once. Aged places go before
    /// the wait for the lookup, so none shows while it resumes.
    func resume() async {
        let opening = !loaded
        if opening { load() } else { dropAgedPlaces() }
        await deps.placeLookup.resume()
        lookupsOpen = true
        if !opening { load() }
    }

    /// What a row asks under now; nil while it has nothing to ask: no
    /// place saved, off screen, or the lookup not resumed yet (6.3).
    func lookupKey(for meal: SavedMeal, onScreen: Bool) -> MealsLookupKey? {
        guard onScreen, lookupsOpen, let ref = meal.place else { return nil }
        return MealsLookupKey(ref: ref, load: loadCount)
    }

    /// Asks the lookup for one saved place, at most once per load. The
    /// row on screen calls it (6.3: look up only rows on screen). A nil
    /// answer or any failure leaves a dish-only row, with no error state
    /// (D9). A ref counts as asked only once a lookup for it finished
    /// un-cancelled. A cancelled call (the row left the screen or the
    /// sheet closed) asks nothing if cancelled first and files nothing if
    /// cancelled while it waited, so the row asks again when it shows. An
    /// answer from an earlier load is dropped.
    func lookUp(_ ref: PlaceRef) async {
        guard lookupsOpen, !Task.isCancelled, !asked.contains(ref), saved.contains(where: { $0.place == ref })
        else { return }
        let load = loadCount
        // A failure is no error state: the row stays dish-only (D9). Its
        // text may name the place, so it is not logged.
        let place = try? await deps.placeLookup.place(ref)
        guard load == loadCount, !Task.isCancelled else { return }
        asked.insert(ref)
        places[ref] = place
        filedAt[ref] = elapsed.elapsed()
    }

    /// Asks for every saved place in turn, as rows would. Once its task is
    /// cancelled, `lookUp` asks for no further ref. Fixtures and tests
    /// call it.
    func lookUpPlaces() async {
        for ref in placeRefs {
            await lookUp(ref)
        }
    }

    /// Saved places, each once, in row order.
    var placeRefs: [PlaceRef] {
        var seen = Set<PlaceRef>()
        return saved.compactMap(\.place).filter { seen.insert($0).inserted }
    }

    /// The catalogue's name for a dish; a dish the catalogue dropped shows
    /// by its id.
    func dishName(_ dishId: String) -> String {
        dishNames[dishId] ?? dishId
    }

    /// What a found place shows, under this build's Yelp switch. A second
    /// barrier: with the switch off the live lookup already answers no Yelp
    /// place, so today this decides only for fixtures. It stays because the
    /// rule that nothing on screen names Yelp then (docs/app-spec.md, 2.1)
    /// must not depend on how the lookup is wired.
    func placeLine(_ place: Place) -> MealsPlaceLine {
        MealsPlaceLine.of(place, asksYelp: deps.asksYelp)
    }

    func close() {
        router.dismissSheet()
    }

    // MARK: Acts (docs/app-spec.md, 2.4)

    /// Unsave. No undo: saving again makes a new meal and logs a new
    /// `saved` event, so it cannot restore the row as it was.
    func remove(_ meal: SavedMeal) {
        actFailure = nil
        do {
            try deps.store.savedMeals.remove(dishId: meal.dishId, place: meal.place)
        } catch {
            Self.log.error("saved meal not removed: \(String(describing: error))")
            fail(.remove)
            return
        }
        events.mealsChanged += 1
        load()
    }

    /// Removes one history entry; its taste events stay ("Forget this dish"
    /// clears those).
    func remove(_ entry: MealHistoryEntry) {
        actFailure = nil
        do {
            try deps.store.history.remove(entry.id)
        } catch {
            Self.log.error("history entry not removed: \(String(describing: error))")
            fail(.remove)
            return
        }
        events.mealsChanged += 1
        load()
    }

    /// "Did you eat it?". Yes logs `confirmedEaten` (the store decides,
    /// `mayLearn`) and sends `meal_confirmed`; No logs nothing to learn
    /// from. A failed write leaves the question as it was.
    func answer(_ entry: MealHistoryEntry, ate: Bool) {
        actFailure = nil
        let took: Bool
        do {
            took = try deps.store.history.confirm(entry.id, ate: ate)
        } catch {
            Self.log.error("answer not saved: \(String(describing: error))")
            fail(.answer)
            return
        }
        events.mealsChanged += 1
        load()
        if took && ate {
            record(.mealConfirmed, dishId: entry.dishId, mode: entry.mode)
        }
    }

    /// Opens the confirmation for "Forget this dish".
    func askToForget(_ dishId: String) {
        actFailure = nil
        forgetting = MealsForgetting(dishId: dishId, name: dishName(dishId))
    }

    /// "Forget this dish", confirmed: the dish's taste events go and the
    /// session snapshot is cleared, in one transaction; Decide hears it
    /// through `tasteErased`. The dish's saved meals and history stay.
    func forget(_ dishId: String) {
        forgetting = nil
        do {
            try deps.store.events.forgetDish(dishId)
        } catch {
            Self.log.error("dish not forgotten: \(String(describing: error))")
            fail(.forget)
            return
        }
        events.tasteErased += 1
    }

    /// Directions to a saved meal's place in Apple Maps. Not a session
    /// choice: no taste event and no history change. `directions_opened`
    /// goes only when Apple Maps opened. False when nothing opened, and for
    /// a tap while an earlier one for the same place is still opening, so a
    /// double tap opens and records once. The row offers it only when
    /// `DirectionsLink.url(for:)` has a URL.
    func openDirections(to place: Place, dishId: String) async -> Bool {
        guard let url = DirectionsLink.url(for: place), openingDirections.insert(place.ref).inserted
        else { return false }
        defer { openingDirections.remove(place.ref) }
        guard await deps.directions.open(url) else { return false }
        record(.directionsOpened, dishId: dishId, source: place.source)
        return true
    }

    /// A provider link was opened (the Yelp logo or link).
    func providerLinkOpened(_ source: PlaceSource, dishId: String) {
        record(.placeOpened, dishId: dishId, source: source)
    }

    /// Shows `failure`'s line and counts it, so the view plays the error
    /// haptic and speaks the line. The caller logs the error.
    private func fail(_ failure: MealsFailure) {
        if failure == .load { loadFailed = true } else { actFailure = failure }
        lastFailure = failure
        failureCount += 1
    }

    /// A nil event is a bug (docs/app-spec.md, 2.4).
    private func record(
        _ type: TelemetryEventType, dishId: String, mode: SessionMode? = nil, source: PlaceSource? = nil
    ) {
        guard let event = TelemetryEvent(
            type, at: deps.clock.now(), dishID: deps.knownDishIDs.id(dishId),
            mode: mode.flatMap { TelemetryMode(rawValue: $0.rawValue) }, source: source
        ) else {
            assertionFailure("Meals built a \(type.rawValue) event the server refuses")
            return
        }
        deps.telemetry.record(event)
    }

    /// What a fixture reached, for `FixtureMissedState`.
    var stateName: String {
        guard loaded else { return loadFailed ? "load failed" : "not loaded" }
        let list = switch segment {
        case .saved: saved.isEmpty ? "saved, empty" : "saved, \(saved.count) meals, \(places.count) places found"
        case .history: history.isEmpty ? "history, empty" : "history, \(history.count) entries"
        }
        let asking = forgetting.map { ", forget \($0.dishId) asked" } ?? ""
        let reload = loadFailed ? ", reload failed" : ""
        let failed = actFailure.map { ", \($0) failed" } ?? ""
        return list + asking + reload + failed
    }
}
