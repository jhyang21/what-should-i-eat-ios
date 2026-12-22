#if DEBUG
import DishEngine
import Foundation
import Synchronization
import Testing
import WSIEData
import WSIEServices
@testable import WSIEFeatures

/// The Meals model (docs/app-spec.md 2.2 and 2.4, 6.3, D9): each Meals row
/// of the act table, the place lookup rules and the lookup's cancellation
/// (2.1).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MealsModelTests {
    // MARK: Place lookups (6.3, D9, 2.1)

    @Test func aCancelledLookupAsksForNoFurtherRef() async throws {
        let fixture = try FeatureDependencies.fixture()
        let lookup = CancellingLookup()
        let deps = fixture.replacingInstallBound(
            places: fixture.places, placeLookup: lookup, telemetry: fixture.telemetry)
        let refs = PlaceFixtures.yelp.prefix(2).map(\.ref)
        for (dish, ref) in zip(deps.catalogue.dishes.prefix(2), refs) {
            try deps.store.savedMeals.save(dishId: dish.id, place: ref, sessionId: nil, mode: .guided)
        }
        let shell = AppShell(fixture: deps)
        let model = MealsModel(deps: deps, router: shell.router, events: shell.events)
        model.load()
        #expect(model.saved.compactMap(\.place).count == 2)
        await Task { await model.lookUpPlaces() }.value
        #expect(lookup.lookups.count == 1)
    }

    /// Closing the sheet cancels the rows' tasks while a live lookup's
    /// request is in flight: the answer is dropped and no further ref is
    /// asked for.
    @Test func closingTheSheetCancelsALookupOverAHeldTransport() async throws {
        let transport = HeldTransport()
        defer { transport.release() }
        let yelp = YelpEdgeProvider(
            config: try #require(EdgeConfig(baseURL: try #require(URL(string: "https://example.invalid")),
                                            anonKey: "test-anon-key")),
            installID: try #require(InstallID(FixtureParts.installId)),
            transport: transport)
        let lookup = LivePlaceLookup(providers: [yelp], cache: PlaceCache(), activity: SearchActivity())
        let meals = try Meals(lookup: lookup) { deps in
            try save(deps, places: PlaceFixtures.yelp.prefix(2).map(\.ref))
        }
        let sheet = Task { await meals.model.lookUpPlaces() }
        await transport.waitUntilStarted()
        sheet.cancel()
        transport.release()
        await sheet.value
        #expect(transport.callCount == 1, "a ref was asked for after the sheet closed")
        #expect(meals.model.places.isEmpty)
        #expect(meals.model.failure == nil)
    }

    /// Rows ask once per load, however often they show; a new load asks
    /// again. A ref two meals share is asked for once.
    @Test func eachSavedPlaceIsAskedOncePerLoad() async throws {
        let lookup = ScriptedLookup()
        let refs = PlaceFixtures.yelp.prefix(2).map(\.ref)
        let meals = try Meals(lookup: lookup) { deps in
            try save(deps, places: [refs[0], refs[1], refs[0]])
        }
        await meals.model.lookUpPlaces()
        await meals.model.lookUpPlaces()
        #expect(lookup.steps == ["place \(refs[0].id)", "place \(refs[1].id)"])
        #expect(Set(meals.model.places.keys) == Set(refs))
        meals.model.load()
        await meals.model.lookUp(refs[1])
        #expect(lookup.steps.count == 3)
    }

    /// A failure is no error state: the row stays dish-only (D9).
    @Test func aLookupThatThrowsLeavesADishOnlyRow() async throws {
        let ref = try #require(PlaceFixtures.yelp.first).ref
        let meals = try Meals(lookup: FixturePlaceLookup(.failure(.unavailable))) { deps in
            try save(deps, places: [ref])
        }
        await meals.model.lookUpPlaces()
        #expect(meals.model.saved.count == 1)
        #expect(meals.model.places.isEmpty)
        #expect(meals.model.failure == nil)
    }

    /// A place the source no longer has: a dish-only row too.
    @Test func aLookupThatFindsNothingLeavesADishOnlyRow() async throws {
        let ref = try PlaceRef(source: .yelp, id: "no-such-fixture-place")
        let lookup = FixturePlaceLookup()
        let meals = try Meals(lookup: lookup) { deps in try save(deps, places: [ref]) }
        await meals.model.lookUpPlaces()
        #expect(lookup.lookups == [ref])
        #expect(meals.model.places.isEmpty)
        #expect(meals.model.failure == nil)
    }

    /// An answer that arrives after the store was read again is dropped;
    /// the row asks again under the new load.
    @Test func anAnswerFromAnEarlierLoadIsDropped() async throws {
        let lookup = ScriptedLookup(holdsFirst: true)
        defer { lookup.release() }
        let ref = try #require(PlaceFixtures.yelp.first).ref
        let meals = try Meals(lookup: lookup) { deps in try save(deps, places: [ref]) }
        let row = Task { await meals.model.lookUp(ref) }
        try await Wait.until("the first ask") { lookup.steps.count == 1 }
        meals.model.load()
        lookup.release()
        await row.value
        #expect(meals.model.places.isEmpty, "an answer from the earlier load was kept")
        await meals.model.lookUp(ref)
        #expect(lookup.steps.count == 2)
        #expect(meals.model.places[ref]?.name == PlaceFixtures.yelp.first?.name)
    }

    /// Meals calls `resume()` on open and on return to the foreground
    /// (6.3; 5, R2): the lookup resumes first, then each row asks again.
    @Test func resumeResumesTheLookupThenEachRowAsksAgain() async throws {
        let lookup = ScriptedLookup()
        let ref = try #require(PlaceFixtures.yelp.first).ref
        let meals = try Meals(lookup: lookup) { deps in try save(deps, places: [ref]) }
        await meals.model.lookUpPlaces()
        await meals.model.resume()
        await meals.model.lookUpPlaces()
        #expect(lookup.steps == ["place \(ref.id)", "resume", "place \(ref.id)"])
        #expect(meals.model.places[ref] != nil)
    }

    /// Another area saved a meal and bumped `mealsChanged`: the next load
    /// shows it, and its row asks for its place.
    @Test func aReloadShowsAnotherAreasSaveAndAsksForItsPlace() async throws {
        let lookup = ScriptedLookup()
        let meals = try Meals(lookup: lookup)
        #expect(meals.model.saved.isEmpty)
        let ref = try #require(PlaceFixtures.yelp.first).ref
        try save(meals.deps, places: [ref])
        meals.events.mealsChanged += 1
        meals.model.load()
        await meals.model.lookUpPlaces()
        #expect(meals.model.saved.count == 1)
        #expect(lookup.steps == ["place \(ref.id)"])
    }

    // MARK: Acts (2.4)

    /// Unsave removes the meal and its looked-up place; its `saved`
    /// event stays.
    @Test func unsaveRemovesTheMealAndKeepsItsSavedEvent() async throws {
        let ref = try #require(PlaceFixtures.yelp.first).ref
        let meals = try Meals { deps in try save(deps, places: [ref]) }
        await meals.model.lookUpPlaces()
        let meal = try #require(meals.model.saved.first)
        meals.model.remove(meal)
        #expect(try meals.deps.store.savedMeals.all().isEmpty)
        #expect(meals.model.saved.isEmpty)
        #expect(meals.model.places.isEmpty)
        #expect(try kinds(meals.deps, meal.dishId) == [.saved])
        #expect(meals.model.failure == nil)
    }

    /// Remove on a history row: the entry goes, its taste events stay.
    @Test func removingAHistoryEntryKeepsItsTasteEvents() throws {
        let meals = try Meals { deps in try record(deps, count: 2) }
        let entry = try #require(meals.model.history.first)
        meals.model.remove(entry)
        #expect(try meals.deps.store.history.all().map(\.id) == meals.model.history.map(\.id))
        #expect(meals.model.history.count == 1)
        #expect(!meals.model.history.contains { $0.id == entry.id })
        #expect(try kinds(meals.deps, entry.dishId) == [.accepted])
    }

    /// Yes: the entry is eaten, `confirmedEaten` is logged and
    /// `meal_confirmed` goes once, with the dish and the mode.
    @Test func yesConfirmsAndSendsMealConfirmed() async throws {
        let meals = try Meals { deps in try record(deps, count: 1) }
        let entry = try #require(meals.model.history.first)
        await meals.model.answer(entry, ate: true)
        await meals.model.answer(entry, ate: true)
        #expect(meals.model.history.first?.confirmation == .eaten)
        #expect(try kinds(meals.deps, entry.dishId) == [.accepted, .confirmedEaten])
        let sent = await meals.telemetry.events
        #expect(sent.map(\.type) == [.mealConfirmed], "an answered entry sent again")
        #expect(sent.first?.dishID == meals.deps.knownDishIDs.id(entry.dishId))
        #expect(sent.first?.mode == .guided)
    }

    /// No: the entry is not eaten; nothing to learn from, nothing sent.
    @Test func noConfirmsWithoutALearningEventOrTelemetry() async throws {
        let meals = try Meals { deps in try record(deps, count: 1) }
        let entry = try #require(meals.model.history.first)
        await meals.model.answer(entry, ate: false)
        #expect(meals.model.history.first?.confirmation == .notEaten)
        #expect(try kinds(meals.deps, entry.dishId) == [.accepted])
        #expect(await meals.telemetry.events.isEmpty)
    }

    /// Forget, confirmed: the dish's taste events and the session snapshot
    /// go and Decide hears `tasteErased`; other dishes' events, and the
    /// dish's own history, stay.
    @Test func forgetClearsTheDishsEventsAndTheSnapshotAndBumpsTasteErased() throws {
        let meals = try Meals { deps in
            try record(deps, count: 2)
            try deps.store.sessionSnapshot.save(Data("{}".utf8), epoch: deps.store.sessionSnapshot.epoch())
        }
        let forgotten = try #require(meals.model.history.first).dishId
        let kept = try #require(meals.model.history.last).dishId
        meals.model.askToForget(forgotten)
        #expect(meals.model.forgetting?.dishId == forgotten)
        #expect(meals.events.tasteErased == 0, "Forget ran before it was confirmed")
        meals.model.forget(forgotten)
        #expect(try kinds(meals.deps, forgotten).isEmpty)
        #expect(try kinds(meals.deps, kept) == [.accepted])
        #expect(try meals.deps.store.sessionSnapshot.load() == nil)
        #expect(meals.events.tasteErased == 1)
        #expect(meals.model.forgetting == nil)
        #expect(try meals.deps.store.history.all().count == 2)
    }

    /// Directions from a saved meal: Apple Maps opens and
    /// `directions_opened` goes, with no taste event and no history change.
    @Test func directionsSendDirectionsOpenedAndChangeNoHistory() async throws {
        let ref = try #require(PlaceFixtures.yelp.first).ref
        let meals = try Meals { deps in
            try save(deps, places: [ref])
            try record(deps, count: 1)
        }
        await meals.model.lookUpPlaces()
        let place = try #require(meals.model.places[ref])
        let dishId = try #require(meals.model.saved.first).dishId
        let events = try meals.deps.store.events.engineHistory()
        let history = try meals.deps.store.history.all()
        #expect(await meals.model.openDirections(to: place, dishId: dishId))
        #expect(meals.directions.urls == [DirectionsLink.url(for: place)].compactMap { $0 })
        #expect(try meals.deps.store.events.engineHistory() == events)
        #expect(try meals.deps.store.history.all() == history)
        let sent = await meals.telemetry.events
        #expect(sent.map(\.type) == [.directionsOpened])
        #expect(sent.first?.source == .yelp)
        #expect(sent.first?.dishID == meals.deps.knownDishIDs.id(dishId))
    }

    @Test func aProviderLinkSendsPlaceOpened() async throws {
        let meals = try Meals { deps in try save(deps, places: [nil]) }
        let dishId = try #require(meals.model.saved.first).dishId
        await meals.model.providerLinkOpened(.yelp, dishId: dishId)
        let sent = await meals.telemetry.events
        #expect(sent.map(\.type) == [.placeOpened])
        #expect(sent.first?.source == .yelp)
    }

    // MARK: Helpers

    /// A loaded model over fixture dependencies, after `write`, with the
    /// fixture's telemetry and directions recorders.
    private struct Meals {
        let model: MealsModel
        let deps: FeatureDependencies
        let events: StoreEvents
        let telemetry: RecordingTelemetry
        let directions: RecordingURLOpener

        @MainActor
        init(lookup: (any PlaceLookup)? = nil, write: (FeatureDependencies) throws -> Void = { _ in }) throws {
            let parts = FixtureParts()
            var deps = try FeatureDependencies.fixture(parts)
            if let lookup {
                deps = deps.replacingInstallBound(places: deps.places, placeLookup: lookup, telemetry: deps.telemetry)
            }
            try write(deps)
            let shell = AppShell(fixture: deps)
            model = MealsModel(deps: deps, router: shell.router, events: shell.events)
            model.load()
            self.deps = deps
            events = shell.events
            telemetry = parts.telemetry
            directions = parts.directions
        }
    }

    /// One saved meal per place, each for the next catalogue dish.
    private func save(_ deps: FeatureDependencies, places: [PlaceRef?]) throws {
        for (dish, place) in zip(deps.catalogue.dishes, places) {
            try deps.store.savedMeals.save(dishId: dish.id, place: place, sessionId: nil, mode: .guided)
        }
    }

    /// `count` pending history entries, one per catalogue dish, guided.
    private func record(_ deps: FeatureDependencies, count: Int) throws {
        for dish in deps.catalogue.dishes.prefix(count) {
            try deps.store.history.record(dishId: dish.id, sessionId: nil, mode: .guided)
        }
    }

    /// The taste events logged for a dish, oldest first.
    private func kinds(_ deps: FeatureDependencies, _ dishId: String) throws -> [HistoryEvent.Kind] {
        try deps.store.events.engineHistory().filter { $0.dishId == dishId }.map(\.type)
    }
}

/// A lookup that logs each ref and cancels the task it runs in, as closing
/// the sheet or "Delete everything" would. It answers nil without
/// throwing, so only the model's own check can stop the loop.
final class CancellingLookup: PlaceLookup {
    private let asked = Mutex<[PlaceRef]>([])
    var lookups: [PlaceRef] { asked.withLock { $0 } }

    func place(_ ref: PlaceRef) async throws -> Place? {
        asked.withLock { $0.append(ref) }
        withUnsafeCurrentTask { $0?.cancel() }
        return nil
    }

    /// Nothing to resume: it never pauses.
    func resume() async {}
}

/// A lookup that answers the fixture places and logs each ask and each
/// `resume()` in order. With `holdsFirst`, the first ask waits until
/// `release()` (or until its task is cancelled).
final class ScriptedLookup: PlaceLookup {
    private let log = Mutex<[String]>([])
    private let holdsFirst: Bool
    private let gate: AsyncStream<Void>
    private let gateSignal: AsyncStream<Void>.Continuation
    private let places: [PlaceRef: Place]

    init(holdsFirst: Bool = false) {
        self.holdsFirst = holdsFirst
        let pair = AsyncStream<Void>.makeStream()
        gate = pair.stream
        gateSignal = pair.continuation
        places = Dictionary(PlaceFixtures.yelp.map { ($0.ref, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// "place <id>" per ask and "resume" per `resume()`, in order.
    var steps: [String] { log.withLock { $0 } }

    func release() {
        gateSignal.finish()
    }

    func place(_ ref: PlaceRef) async throws -> Place? {
        let first = log.withLock { steps -> Bool in
            steps.append("place \(ref.id)")
            return steps.count(where: { $0.hasPrefix("place ") }) == 1
        }
        if first && holdsFirst {
            for await _ in gate {}
        }
        return places[ref]
    }

    func resume() async {
        log.withLock { $0.append("resume") }
    }
}
#endif
