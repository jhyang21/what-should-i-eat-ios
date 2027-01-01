#if DEBUG
import DishEngine
import Foundation
import Synchronization
import Testing
import WSIEData
@testable import WSIEFeatures
@testable import WSIEServices

extension MainActorTests {
    /// The Meals model (docs/app-spec.md 2.2 and 2.4, 6.3, D9): each Meals row
    /// of the act table, the place lookup rules and the lookup's cancellation
    /// (2.1).
    @MainActor
    @Suite(.timeLimit(.minutes(1)))
    struct MealsModelTests {
        // MARK: Place lookups (6.3, D9, 2.1)

        /// Until the lookup resumed, a row shows its dish and asks nothing.
        @Test func aRowAsksNothingBeforeTheLookupResumed() async throws {
            let lookup = ScriptedLookup()
            let ref = try #require(PlaceFixtures.yelp.first).ref
            let meals = try await Meals(lookup: lookup, opens: false) { try save($0, places: [ref]) }
            meals.model.load()
            await meals.model.lookUp(ref)
            #expect(lookup.steps.isEmpty, "a row asked before the lookup resumed")
            #expect(meals.model.places.isEmpty)
        }

        /// The sheet closes while its rows ask: no further ref is asked for.
        @Test func aCancelledLookupAsksForNoFurtherRef() async throws {
            let lookup = CancellingLookup()
            let meals = try await Meals(lookup: lookup) { try save($0, places: PlaceFixtures.yelp.prefix(2).map(\.ref)) }
            #expect(meals.model.placeRefs.count == 2)
            await Task { await meals.model.lookUpPlaces() }.value
            #expect(lookup.lookups.count == 1)
        }

        /// A row that leaves the screen while its ask waits files nothing, and
        /// asks again when it shows.
        @Test func aRowCancelledWhileItWaitsFilesNothingAndAsksAgain() async throws {
            let lookup = ScriptedLookup(holdsFirst: true)
            defer { lookup.release() }
            let ref = try #require(PlaceFixtures.yelp.first).ref
            let meals = try await Meals(lookup: lookup) { try save($0, places: [ref]) }
            let row = Task { await meals.model.lookUp(ref) }
            try await Wait.until("the row asks") { lookup.placeAsks.count == 1 }
            row.cancel()
            // The held ask ends on the cancellation and answers the place anyway.
            await row.value
            #expect(meals.model.places.isEmpty, "a cancelled row filed its answer")
            await meals.model.lookUp(ref)
            #expect(lookup.placeAsks.count == 2, "the row did not ask again")
            #expect(meals.model.places[ref]?.name == PlaceFixtures.yelp.first?.name)
        }

        /// A row shows again while its cancelled ask still waits in the
        /// provider: its new call reaches the lookup and gets the place. Over
        /// the live lookup: ask A was the only waiter on its ask, so leaving
        /// cancels that ask, and ask B starts a second one (R4).
        @Test func aRowAskingAgainWhileItsCancelledAskWaitsGetsItsPlace() async throws {
            let provider = HeldProvider()
            defer { provider.open() }
            let lookup = LivePlaceLookup(providers: [provider], cache: PlaceCache(), activity: SearchActivity())
            let ref = try #require(PlaceFixtures.yelp.first).ref
            let meals = try await Meals(lookup: lookup) { try save($0, places: [ref]) }
            let first = Task { await meals.model.lookUp(ref) }
            try await Wait.until("ask A reaches the provider") { provider.requests == 1 }
            first.cancel()
            try await Wait.until("ask A leaves its ask") { await lookup.lookupsWaiting(on: ref) == 0 }
            let second = Task { await meals.model.lookUp(ref) }
            try await Wait.until("ask B starts a second ask") { await lookup.asksStarted == 2 }
            provider.open()
            await first.value
            await second.value
            #expect(meals.model.places[ref]?.name == PlaceFixtures.yelp.first?.name, "the row stayed dish-only")
            // The cancelled ask's provider call still answered and filed the
            // place in the cache; the second ask reads the cache in its turn
            // and sends nothing. One request.
            #expect(provider.requests == 1)
        }

        /// Rows ask once per load, however often they show; a new load asks
        /// again. A ref two meals share is asked for once.
        @Test func eachSavedPlaceIsAskedOncePerLoad() async throws {
            let lookup = ScriptedLookup()
            let refs = PlaceFixtures.yelp.prefix(2).map(\.ref)
            let meals = try await Meals(lookup: lookup) { try save($0, places: [refs[0], refs[1], refs[0]]) }
            await meals.model.lookUpPlaces()
            await meals.model.lookUpPlaces()
            #expect(lookup.placeAsks == ["place \(refs[0].id)", "place \(refs[1].id)"])
            #expect(Set(meals.model.places.keys) == Set(refs))
            meals.model.load()
            await meals.model.lookUp(refs[1])
            #expect(lookup.placeAsks.count == 3)
        }

        /// A row asks only while it is on screen and the lookup has resumed,
        /// and under a new key after each load.
        @Test func aRowHasAKeyToAskUnderOnlyOnScreenAndOnceTheLookupResumed() async throws {
            let ref = try #require(PlaceFixtures.yelp.first).ref
            let meals = try await Meals(opens: false) { try save($0, places: [ref, nil]) }
            meals.model.load()
            let placed = try #require(meals.model.saved.first { $0.place == ref })
            let dishOnly = try #require(meals.model.saved.first { $0.place == nil })
            #expect(meals.model.lookupKey(for: placed, onScreen: true) == nil, "asked before the lookup resumed")
            await meals.model.resume()
            #expect(meals.model.lookupKey(for: placed, onScreen: false) == nil, "a row off screen asked")
            #expect(meals.model.lookupKey(for: dishOnly, onScreen: true) == nil)
            let key = try #require(meals.model.lookupKey(for: placed, onScreen: true))
            #expect(key.ref == ref)
            meals.model.load()
            let next = try #require(meals.model.lookupKey(for: placed, onScreen: true))
            #expect(next != key, "a new load gave no new key, so the row would not ask again")
        }

        /// A failure is no error state: the row stays dish-only (D9).
        @Test func aLookupThatThrowsLeavesADishOnlyRow() async throws {
            let ref = try #require(PlaceFixtures.yelp.first).ref
            let meals = try await Meals(lookup: FixturePlaceLookup(.failure(.unavailable))) { try save($0, places: [ref]) }
            await meals.model.lookUpPlaces()
            #expect(meals.model.saved.count == 1)
            #expect(meals.model.places.isEmpty)
            #expect(meals.model.lastFailure == nil)
        }

        /// A place the source no longer has: a dish-only row too.
        @Test func aLookupThatFindsNothingLeavesADishOnlyRow() async throws {
            let ref = try PlaceRef(source: .yelp, id: "no-such-fixture-place")
            let lookup = FixturePlaceLookup()
            let meals = try await Meals(lookup: lookup) { try save($0, places: [ref]) }
            await meals.model.lookUpPlaces()
            #expect(lookup.lookups == [ref])
            #expect(meals.model.places.isEmpty)
            #expect(meals.model.lastFailure == nil)
        }

        /// A row off screen never asks again, so the load itself drops a place
        /// past the cache's lifetime, even when the read fails; a younger one
        /// stays on screen (Yelp's 24 hours, app-spec 5). The row then asks
        /// again.
        @Test(arguments: [false, true])
        func aLoadDropsAPlacePastTheCachesLifetime(readFails: Bool) async throws {
            let clock = FixedElapsedClock()
            let ref = try #require(PlaceFixtures.yelp.first).ref
            let meals = try await Meals(lookup: ScriptedLookup(), elapsed: clock) { try save($0, places: [ref]) }
            await meals.model.lookUpPlaces()
            clock.advance(by: PlaceCache.defaultLifetime - 1)
            meals.model.load()
            #expect(meals.model.places[ref] != nil, "a fresh place left the screen")
            clock.advance(by: 1)
            if readFails { try #require(meals.deps.store.faults).arm(.read) }
            let loads = meals.model.loadCount
            meals.model.load()
            #expect(meals.model.loadFailed == readFails)
            // Each row's task runs again only under a new number.
            #expect(meals.model.loadCount == loads + 1, "the rows on screen have no new load to ask under")
            #expect(meals.model.places.isEmpty)
            #expect(meals.model.saved.map(\.place) == [ref])
            await meals.model.lookUp(ref)
            #expect(meals.model.places[ref] != nil, "the row did not ask again")
        }

        /// An answer that arrives after the store was read again is dropped;
        /// the row asks again under the new load.
        @Test func anAnswerFromAnEarlierLoadIsDropped() async throws {
            let lookup = ScriptedLookup(holdsFirst: true)
            defer { lookup.release() }
            let ref = try #require(PlaceFixtures.yelp.first).ref
            let meals = try await Meals(lookup: lookup) { try save($0, places: [ref]) }
            let row = Task { await meals.model.lookUp(ref) }
            try await Wait.until("the first ask") { lookup.placeAsks.count == 1 }
            meals.model.load()
            lookup.release()
            await row.value
            #expect(meals.model.places.isEmpty, "an answer from the earlier load was kept")
            await meals.model.lookUp(ref)
            #expect(lookup.placeAsks.count == 2)
            #expect(meals.model.places[ref]?.name == PlaceFixtures.yelp.first?.name)
        }

        /// Meals opening (6.3; R2): the rows show from the store at once, and
        /// may ask only once the lookup resumed.
        @Test func openingShowsTheRowsThenResumesTheLookupBeforeTheyAsk() async throws {
            let lookup = ScriptedLookup()
            defer { lookup.release() }
            let ref = try #require(PlaceFixtures.yelp.first).ref
            let meals = try await Meals(lookup: lookup, opens: false) { try save($0, places: [ref]) }
            lookup.holdResumes()
            let opening = Task { await meals.model.resume() }
            try await Wait.until("the lookup resumes") { lookup.steps == ["resume"] }
            #expect(meals.model.saved.count == 1, "the rows waited for the lookup")
            #expect(!meals.model.lookupsOpen, "rows may ask a source still paused")
            lookup.release()
            await opening.value
            #expect(meals.model.lookupsOpen)
            #expect(meals.model.loadCount == 1, "opening read the store twice")
        }

        /// Back in the foreground (6.3; R2): the lookup resumes before the
        /// store is read again, so the rows' new asks reach a source no old
        /// failure pauses.
        @Test func aReturnResumesTheLookupBeforeReadingTheStore() async throws {
            let lookup = ScriptedLookup()
            defer { lookup.release() }
            let ref = try #require(PlaceFixtures.yelp.first).ref
            let meals = try await Meals(lookup: lookup) { try save($0, places: [ref]) }
            let loads = meals.model.loadCount
            lookup.holdResumes()
            let returning = Task { await meals.model.resume() }
            try await Wait.until("the lookup resumes again") { lookup.steps.count(where: { $0 == "resume" }) == 2 }
            #expect(meals.model.loadCount == loads, "the store was read before the lookup resumed")
            lookup.release()
            await returning.value
            #expect(meals.model.loadCount == loads + 1)
        }

        /// Back after a long suspension: a place past the cache's lifetime is
        /// off the screen before the lookup resumed (Yelp's 24 hours,
        /// app-spec 5); a younger one stays.
        @Test func aReturnDropsAgedPlacesBeforeTheLookupResumes() async throws {
            let lookup = ScriptedLookup()
            defer { lookup.release() }
            let clock = FixedElapsedClock()
            let refs = PlaceFixtures.yelp.prefix(2).map(\.ref)
            try #require(refs.count == 2)
            let meals = try await Meals(lookup: lookup, elapsed: clock) { try save($0, places: refs) }
            await meals.model.lookUp(refs[0])
            clock.advance(by: 1)
            await meals.model.lookUp(refs[1])
            clock.advance(by: PlaceCache.defaultLifetime - 1)
            #expect(Set(meals.model.places.keys) == Set(refs))
            lookup.holdResumes()
            let returning = Task { await meals.model.resume() }
            try await Wait.until("the lookup resumes again") { lookup.steps.count(where: { $0 == "resume" }) == 2 }
            #expect(Array(meals.model.places.keys) == [refs[1]])
            lookup.release()
            await returning.value
        }

        /// One rule decides a saved place's line. A Yelp place needs a Yelp
        /// business link, stars and a review count; missing any one, the row
        /// is dish-only (app-spec 5, D9).
        @Test func aYelpPlaceShowsOnlyWithAllOfItsAttribution() throws {
            let yelp = try PlaceRef(source: .yelp, id: "synthPho0000000000001a")
            let link = try #require(URL(string: "https://www.yelp.com/biz/synthPho0000000000001a"))
            func place(_ ref: PlaceRef, link: URL?, stars: Double?, count: Int?) -> Place {
                Place(ref: ref, name: "Pho Synthetic One", address: "100 Example St", rating: stars,
                      reviewCount: count, link: link)
            }
            func line(_ place: Place?) -> MealsPlaceLine { MealsPlaceLine.of(place, asksYelp: true) }
            let full = line(place(yelp, link: link, stars: 4.5, count: 812))
            guard case let .yelp(business, stars, count) = full else {
                Issue.record("a full Yelp place showed \(full)")
                return
            }
            #expect(business.url == link)
            #expect(stars == 4.5)
            #expect(count == 812)
            let notYelps = try #require(URL(string: "https://example.com/biz/synthPho0000000000001a"))
            #expect(line(place(yelp, link: nil, stars: 4.5, count: 812)) == .dishOnly, "no link")
            #expect(line(place(yelp, link: notYelps, stars: 4.5, count: 812)) == .dishOnly, "not Yelp's link")
            #expect(line(place(yelp, link: link, stars: nil, count: 812)) == .dishOnly, "no stars")
            #expect(line(place(yelp, link: link, stars: 4.5, count: nil)) == .dishOnly, "no count")
            #expect(line(nil) == .dishOnly, "no place")
            let apple = try PlaceRef(source: .apple, id: "I0000000000000A01")
            #expect(line(place(apple, link: nil, stars: nil, count: nil)) == .apple)
            let other = try PlaceRef(source: PlaceSource(rawValue: "other"), id: "1")
            #expect(line(place(other, link: link, stars: 4.5, count: 812)) == .dishOnly,
                    "a source with no attribution rule showed a place")
        }

        /// With the Yelp switch off, a Yelp place with all of its attribution
        /// still shows nothing, and an Apple place shows as before (app-spec
        /// 2.1, "The Yelp switch").
        @Test(arguments: [true, false])
        func noYelpPlaceShowsWithYelpOff(asksYelp: Bool) async throws {
            let yelp = try #require(PlaceFixtures.yelp.first)
            let apple = try #require(PlaceFixtures.apple.first)
            let meals = try await Meals(asksYelp: asksYelp)
            #expect((meals.model.placeLine(yelp) == .dishOnly) == !asksYelp)
            #expect(meals.model.placeLine(apple) == .apple)
        }

        /// The line under a place's name: price and category, else the address,
        /// else no line at all, never an empty one.
        @Test func aPlaceWithNothingKnownHasNoMetaLine() throws {
            let ref = try PlaceRef(source: .apple, id: "I0000000000000A01")
            let bare = Place(ref: ref, name: "Pho Synthetic One")
            #expect(MealsCopy.meta(bare).isEmpty)
            #expect(MealsCopy.spokenMeta(bare) == nil)
            let addressed = Place(ref: ref, name: "Pho Synthetic One", address: "100 Example St")
            #expect(MealsCopy.meta(addressed) == ["100 Example St"])
            #expect(MealsCopy.spokenMeta(addressed) == "100 Example St")
            let full = Place(ref: ref, name: "Pho Synthetic One", address: "100 Example St", priceLevel: 2,
                             categories: ["Thai"])
            #expect(MealsCopy.meta(full) == ["$\u{2060}$", "Thai"])
            #expect(MealsCopy.spokenMeta(full) == "Price 2 of 4, Thai")
        }

        /// Blank text from a provider counts as none: no empty line, and no
        /// separator with nothing after it.
        @Test(arguments: ["", " \n"])
        func blankTextNeverMakesAMetaLine(_ blank: String) throws {
            let ref = try PlaceRef(source: .apple, id: "I0000000000000A01")
            let bare = Place(ref: ref, name: "Pho Synthetic One", address: blank, categories: [blank])
            #expect(MealsCopy.meta(bare).isEmpty)
            #expect(MealsCopy.spokenMeta(bare) == nil)
            let addressed = Place(ref: ref, name: "Pho Synthetic One", address: "100 Example St", categories: [blank])
            #expect(MealsCopy.meta(addressed) == ["100 Example St"])
            #expect(MealsCopy.spokenMeta(addressed) == "100 Example St")
            let priced = Place(ref: ref, name: "Pho Synthetic One", priceLevel: 2, categories: [blank])
            #expect(MealsCopy.meta(priced) == ["$\u{2060}$"])
            #expect(MealsCopy.spokenMeta(priced) == "Price 2 of 4")
        }

        // MARK: The window (2.2)

        /// A list opens with one page built, or all of it when it is shorter,
        /// and only a list with rows left is cut after its last built row.
        @Test(arguments: [0, 1, MealsWindow.rowsPerPage, MealsWindow.rowsPerPage + 1])
        func aListOpensWithOnePageBuilt(count: Int) async throws {
            let meals = try await Meals { try record($0, count: count) }
            #expect(meals.model.history.count == count)
            #expect(Array(meals.model.builtHistory) == Array(meals.model.history.prefix(MealsWindow.rowsPerPage)))
            let cuts = meals.model.history.filter { meals.model.isCut(after: $0) }
            #expect(cuts == (count > MealsWindow.rowsPerPage ? [meals.model.history[MealsWindow.rowsPerPage - 1]] : []))
        }

        @Test func aListGrowsByAPageAndStopsAtItsEnd() async throws {
            let count = MealsWindow.rowsPerPage * 2 + 1
            let meals = try await Meals { try record($0, count: count) }
            meals.model.buildMoreHistory()
            #expect(meals.model.builtHistory.count == MealsWindow.rowsPerPage * 2)
            #expect(meals.model.isCut(after: meals.model.history[MealsWindow.rowsPerPage * 2 - 1]))
            meals.model.buildMoreHistory()
            #expect(Array(meals.model.builtHistory) == meals.model.history)
            let last = try #require(meals.model.history.last)
            #expect(!meals.model.isCut(after: last))
        }

        @Test func eachSegmentGrowsAlone() async throws {
            let count = MealsWindow.rowsPerPage + 1
            let meals = try await Meals { deps in
                try save(deps, places: Array(repeating: nil, count: count))
                try record(deps, count: count)
            }
            meals.model.buildMoreHistory()
            #expect(meals.model.builtHistory.count == count)
            #expect(meals.model.builtSaved.count == MealsWindow.rowsPerPage)
            meals.model.buildMoreSaved()
            #expect(meals.model.builtSaved.count == count)
        }

        /// Every Remove and answer reloads, so a reload that went back to one
        /// page would take the row under the person's finger away.
        @Test func aReloadKeepsTheRowsBuilt() async throws {
            let meals = try await Meals { try record($0, count: MealsWindow.rowsPerPage * 3) }
            meals.model.buildMoreHistory()
            meals.model.load()
            #expect(meals.model.builtHistory.count == MealsWindow.rowsPerPage * 2)
        }

        /// After a removal the window holds the rows left. A meal added later
        /// is then past it, and the last built row, already on screen, is cut:
        /// that turns true under the row, so the list still grows.
        @Test func aRemovalClampsTheWindowAndALaterMealStillGrowsIt() async throws {
            let count = MealsWindow.rowsPerPage + 1
            let meals = try await Meals { try save($0, places: Array(repeating: nil, count: count)) }
            meals.model.buildMoreSaved()
            meals.model.remove(try #require(meals.model.saved.first))
            #expect(Array(meals.model.builtSaved) == meals.model.saved)
            let dish = try #require(meals.deps.catalogue.dishes.dropFirst(count).first)
            try meals.deps.store.savedMeals.save(dishId: dish.id, place: nil, sessionId: nil, mode: .guided)
            meals.model.load()
            #expect(meals.model.builtSaved.count == MealsWindow.rowsPerPage)
            #expect(meals.model.isCut(after: meals.model.saved[MealsWindow.rowsPerPage - 1]))
        }

        // MARK: Failures (2.4)

        /// Meals' first read fails: no rows, the error once, and nothing asked;
        /// "Try again" reads again.
        @Test func aFailedFirstReadShowsOnlyTheErrorAndTryAgainLoads() async throws {
            let lookup = ScriptedLookup()
            let ref = try #require(PlaceFixtures.yelp.first).ref
            let meals = try await Meals(lookup: lookup, opens: false) { try save($0, places: [ref]) }
            let faults = try #require(meals.deps.store.faults)
            faults.arm(.read)
            await meals.model.resume()
            #expect(!meals.model.loaded)
            #expect(meals.model.loadFailed)
            #expect(meals.model.lastFailure == .load)
            #expect(meals.model.failureCount == 1, "one failed open spoke its error twice")
            #expect(meals.model.saved.isEmpty)
            #expect(faults.thrown == 1)
            await meals.model.lookUpPlaces()
            #expect(lookup.placeAsks.isEmpty)
            meals.model.load()
            #expect(meals.model.loaded)
            #expect(!meals.model.loadFailed)
            #expect(meals.model.saved.count == 1)
        }

        /// A read after the first one fails: the rows shown stay, the error
        /// line shows, and "Try again" loads.
        @Test func tryAgainAfterAFailedReloadLoads() async throws {
            let meals = try await Meals { deps in
                try save(deps, places: [nil])
                try record(deps, count: 1)
            }
            let saved = meals.model.saved
            let history = meals.model.history
            let faults = try #require(meals.deps.store.faults)
            faults.arm(.read)
            meals.model.load()
            #expect(meals.model.loaded)
            #expect(meals.model.loadFailed)
            #expect(meals.model.failureCount == 1)
            #expect(meals.model.saved == saved)
            #expect(meals.model.history == history)
            #expect(faults.thrown == 1)
            meals.model.load()
            #expect(!meals.model.loadFailed)
            #expect(meals.model.saved == saved)
        }

        /// The rows are old until a read goes through, so no act takes the
        /// failed read's line and its "Try again" away: not Forget asked for
        /// and cancelled, and not an act that fails, whose own line shows too.
        @Test(arguments: MealsAct.allCases)
        func aFailedReloadStaysSaidUntilAReadGoesThrough(_ act: MealsAct) async throws {
            let meals = try await Meals { deps in
                try save(deps, places: [nil])
                try record(deps, count: 1)
            }
            let meal = try #require(meals.model.saved.first)
            let entry = try #require(meals.model.history.first)
            let faults = try #require(meals.deps.store.faults)
            faults.arm(.read)
            meals.model.load()
            #expect(meals.model.loadFailed)
            #expect(meals.model.actFailure == nil)
            meals.model.askToForget(entry.dishId)
            meals.model.forgetting = nil
            #expect(meals.model.loadFailed, "Forget, cancelled, took the read error away")
            faults.arm(.write)
            act.perform(on: meals.model, meal: meal, entry: entry)
            #expect(meals.model.loadFailed, "a failed act took the read error away")
            #expect(meals.model.actFailure == act.failure)
            #expect(meals.model.lastFailure == act.failure, "the view would speak the older failure")
            meals.model.load()
            #expect(!meals.model.loadFailed)
        }

        /// Each act whose write throws: the store and the rows stay as they
        /// were, one line names the act (the view plays the error haptic and
        /// speaks it on `failureCount`), and nothing is sent. The same act
        /// again goes through and clears the line.
        @Test(arguments: MealsAct.allCases)
        func aFailedWriteChangesNothingAndSaysSo(_ act: MealsAct) async throws {
            let lookup = ScriptedLookup()
            let ref = try #require(PlaceFixtures.yelp.first).ref
            let meals = try await Meals(lookup: lookup) { deps in
                try save(deps, places: [ref])
                try record(deps, count: 1)
            }
            await meals.model.lookUpPlaces()
            let meal = try #require(meals.model.saved.first)
            let entry = try #require(meals.model.history.first)
            let store = try (meals.deps.store.savedMeals.all(), meals.deps.store.history.all(),
                             tasteLog(meals.deps))
            let places = meals.model.places
            let faults = try #require(meals.deps.store.faults)
            faults.arm(.write)
            act.perform(on: meals.model, meal: meal, entry: entry)
            #expect(meals.model.actFailure == act.failure)
            #expect(!meals.model.loadFailed)
            #expect(meals.model.failureCount == 1)
            #expect(faults.thrown == 1)
            #expect(try meals.deps.store.savedMeals.all() == store.0)
            #expect(try meals.deps.store.history.all() == store.1)
            #expect(try tasteLog(meals.deps) == store.2)
            #expect(meals.model.saved == store.0)
            #expect(meals.model.history == store.1)
            #expect(meals.model.places == places)
            #expect(meals.model.forgetting == nil)
            #expect(meals.events.tasteErased == 0)
            #expect(meals.events.mealsChanged == 0, "an act that threw told Decide")
            #expect(meals.telemetry.events.isEmpty)
            act.perform(on: meals.model, meal: meal, entry: entry)
            #expect(meals.model.actFailure == nil, "the next act left the error line")
            #expect(meals.model.failureCount == 1)
        }

        // MARK: Acts (2.4)

        /// Unsave removes the meal and its looked-up place; its `saved`
        /// event stays, and a row still on its way out asks for nothing.
        @Test func unsaveRemovesTheMealAndKeepsItsSavedEvent() async throws {
            let lookup = ScriptedLookup()
            let ref = try #require(PlaceFixtures.yelp.first).ref
            let meals = try await Meals(lookup: lookup) { try save($0, places: [ref]) }
            await meals.model.lookUpPlaces()
            let meal = try #require(meals.model.saved.first)
            meals.model.remove(meal)
            #expect(try meals.deps.store.savedMeals.all().isEmpty)
            #expect(meals.model.saved.isEmpty)
            #expect(meals.model.places.isEmpty)
            #expect(try kinds(meals.deps, meal.dishId) == [.saved])
            #expect(meals.model.lastFailure == nil)
            await meals.model.lookUp(ref)
            #expect(lookup.placeAsks.count == 1, "a ref no saved meal names was asked for")
        }

        /// Each act that changes a meal or its history raises `mealsChanged`
        /// once and reads the store once, the watcher's call included; Forget
        /// does neither (docs/app-spec.md, 1.4).
        @Test(arguments: MealsAct.allCases)
        func anActRaisesMealsChangedOnceAndLoadsOnce(_ act: MealsAct) async throws {
            let meals = try await Meals { deps in
                try save(deps, places: [nil])
                try record(deps, count: 1)
            }
            let meal = try #require(meals.model.saved.first)
            let entry = try #require(meals.model.history.first)
            let loads = meals.model.loadCount
            act.perform(on: meals.model, meal: meal, entry: entry)
            meals.model.mealsDidChange()
            #expect(meals.model.lastFailure == nil)
            #expect(meals.events.mealsChanged == (act == .forget ? 0 : 1))
            #expect(meals.model.loadCount == loads + (act == .forget ? 0 : 1))
        }

        /// Decide and Meals on one store: Remove in Meals turns Decide's
        /// bookmark off, and the next tap on it saves the dish again.
        @Test func unsaveTurnsDecidesBookmarkOffAndTheNextTapSaves() throws {
            let harness = try DecideHarness()
            let decide = harness.model()
            decide.justTellMe()
            decide.settle()
            #expect(decide.toggleSave())
            let meals = MealsModel(deps: harness.deps, router: harness.router, events: harness.events)
            meals.load()
            let meal = try #require(meals.saved.first)
            let before = harness.events.mealsChanged
            meals.remove(meal)
            #expect(harness.events.mealsChanged == before + 1)
            decide.refreshSaved()
            #expect(!decide.isPrimarySaved)
            #expect(decide.toggleSave())
            #expect(try harness.deps.store.savedMeals.meal(dishId: meal.dishId, place: nil) != nil)
        }

        /// A change another area makes is read once.
        @Test func aChangeFromAnotherAreaIsReadOnce() async throws {
            let meals = try await Meals()
            let loads = meals.model.loadCount
            meals.events.mealsChanged += 1
            meals.model.mealsDidChange()
            meals.model.mealsDidChange()
            #expect(meals.model.loadCount == loads + 1)
        }

        /// Remove on a history row: the entry goes, its taste events stay.
        @Test func removingAHistoryEntryKeepsItsTasteEvents() async throws {
            let meals = try await Meals { deps in try record(deps, count: 2) }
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
            let meals = try await Meals { deps in try record(deps, count: 1) }
            let entry = try #require(meals.model.history.first)
            meals.model.answer(entry, ate: true)
            meals.model.answer(entry, ate: true)
            #expect(meals.model.history.first?.confirmation == .eaten)
            #expect(try kinds(meals.deps, entry.dishId) == [.accepted, .confirmedEaten])
            let sent = meals.telemetry.events
            #expect(sent.map(\.type) == [.mealConfirmed], "an answered entry sent again")
            #expect(sent.first?.dishID == meals.deps.knownDishIDs.id(entry.dishId))
            #expect(sent.first?.mode == .guided)
        }

        /// No: the entry is not eaten; nothing to learn from, nothing sent.
        @Test func noConfirmsWithoutALearningEventOrTelemetry() async throws {
            let meals = try await Meals { deps in try record(deps, count: 1) }
            let entry = try #require(meals.model.history.first)
            meals.model.answer(entry, ate: false)
            #expect(meals.model.history.first?.confirmation == .notEaten)
            #expect(try kinds(meals.deps, entry.dishId) == [.accepted])
            #expect(meals.telemetry.events.isEmpty)
        }

        /// Forget, confirmed: the dish's taste events and the session snapshot
        /// go and `tasteErased` goes up by one; other dishes' events, and the
        /// dish's own history, stay.
        @Test func forgetClearsTheDishsEventsAndTheSnapshotAndBumpsTasteErased() async throws {
            let meals = try await Meals { deps in try record(deps, count: 2) }
            let store = meals.deps.store
            let mark = try store.startSession(timeZone: .gmt, seed: 0).mark
            try store.sessionSnapshot.save(Data("{}".utf8), epoch: store.sessionSnapshot.epoch(), mark: mark)
            #expect(try store.sessionSnapshot.load() != nil)
            let forgotten = try #require(meals.model.history.first).dishId
            let kept = try #require(meals.model.history.last).dishId
            meals.model.askToForget(forgotten)
            #expect(meals.model.forgetting?.dishId == forgotten)
            #expect(meals.events.tasteErased == 0, "Forget ran before it was confirmed")
            meals.model.forget(forgotten)
            #expect(try meals.deps.store.sessionSnapshot.load() == nil)
            #expect(try kinds(meals.deps, forgotten).isEmpty)
            #expect(try kinds(meals.deps, kept) == [.accepted])
            #expect(meals.events.tasteErased == 1)
            #expect(meals.model.forgetting == nil)
            #expect(try meals.deps.store.history.all().count == 2)
        }

        /// Directions from a saved meal: Apple Maps opens and
        /// `directions_opened` goes, with no taste event and no history change.
        @Test func directionsSendDirectionsOpenedAndChangeNoHistory() async throws {
            let ref = try #require(PlaceFixtures.yelp.first).ref
            let meals = try await Meals { deps in
                try save(deps, places: [ref])
                try record(deps, count: 1)
            }
            await meals.model.lookUpPlaces()
            let place = try #require(meals.model.places[ref])
            let dishId = try #require(meals.model.saved.first).dishId
            let events = try tasteLog(meals.deps)
            let history = try meals.deps.store.history.all()
            #expect(await meals.model.openDirections(to: place, dishId: dishId))
            #expect(meals.directions.urls == [DirectionsLink.url(for: place)].compactMap { $0 })
            #expect(try tasteLog(meals.deps) == events)
            #expect(try meals.deps.store.history.all() == history)
            let sent = meals.telemetry.events
            #expect(sent.map(\.type) == [.directionsOpened])
            #expect(sent.first?.source == .yelp)
            #expect(sent.first?.dishID == meals.deps.knownDishIDs.id(dishId))
        }

        /// A fast double tap on Directions: the second tap, while Apple Maps is
        /// still opening, opens and records nothing. A later tap opens again.
        @Test func aDoubleTapOnDirectionsOpensAndRecordsOnce() async throws {
            let opener = HeldOpener()
            defer { opener.release() }
            let ref = try #require(PlaceFixtures.yelp.first).ref
            let meals = try await Meals(opener: opener) { try save($0, places: [ref]) }
            await meals.model.lookUpPlaces()
            let place = try #require(meals.model.places[ref])
            let dishId = try #require(meals.model.saved.first).dishId
            let first = Task { await meals.model.openDirections(to: place, dishId: dishId) }
            try await Wait.until("the first tap opens Apple Maps") { opener.opens == 1 }
            #expect(await !meals.model.openDirections(to: place, dishId: dishId), "the second tap opened too")
            opener.release()
            #expect(await first.value)
            #expect(opener.opens == 1)
            #expect(meals.telemetry.events.map(\.type) == [.directionsOpened])
            #expect(await meals.model.openDirections(to: place, dishId: dishId), "a later tap opened nothing")
            #expect(opener.opens == 2)
        }

        /// Directions to one place while another's is still opening: both open.
        @Test func directionsToAnotherPlaceOpenWhileOneIsOpening() async throws {
            let opener = HeldOpener()
            defer { opener.release() }
            let places = Array(PlaceFixtures.yelp.prefix(2))
            try #require(places.count == 2)
            let meals = try await Meals(opener: opener) { try save($0, places: places.map(\.ref)) }
            let dishId = try #require(meals.model.saved.first).dishId
            let first = Task { await meals.model.openDirections(to: places[0], dishId: dishId) }
            try await Wait.until("the first place opens Apple Maps") { opener.opens == 1 }
            #expect(await meals.model.openDirections(to: places[1], dishId: dishId), "the other place opened nothing")
            opener.release()
            #expect(await first.value)
        }

        /// Apple Maps did not open: nothing recorded, and a retry opens.
        @Test func directionsThatDidNotOpenCanBeTriedAgain() async throws {
            let opener = HeldOpener(firstAnswer: false)
            opener.release()
            let place = try #require(PlaceFixtures.yelp.first)
            let meals = try await Meals(opener: opener) { try save($0, places: [place.ref]) }
            let dishId = try #require(meals.model.saved.first).dishId
            #expect(await !meals.model.openDirections(to: place, dishId: dishId))
            #expect(meals.telemetry.events.isEmpty)
            #expect(await meals.model.openDirections(to: place, dishId: dishId), "the retry opened nothing")
            #expect(meals.telemetry.events.map(\.type) == [.directionsOpened])
        }

        @Test func aProviderLinkSendsPlaceOpened() async throws {
            let meals = try await Meals { deps in try save(deps, places: [nil]) }
            let dishId = try #require(meals.model.saved.first).dishId
            meals.model.providerLinkOpened(.yelp, dishId: dishId)
            let sent = meals.telemetry.events
            #expect(sent.map(\.type) == [.placeOpened])
            #expect(sent.first?.source == .yelp)
        }

        // MARK: Helpers

        /// A model over fixture dependencies, after `write`, with the fixture's
        /// telemetry and directions recorders. `opener` takes the place of the
        /// directions recorder. `opens`: Meals opened it (`resume()`), so it
        /// read the store and its rows may ask.
        private struct Meals {
            let model: MealsModel
            let deps: FeatureDependencies
            let events: StoreEvents
            let telemetry: RecordingTelemetry
            let directions: RecordingURLOpener

            @MainActor
            init(
                lookup: (any PlaceLookup)? = nil, elapsed: any ElapsedClock = FixedElapsedClock(),
                opener: (any DirectionsOpening)? = nil, asksYelp: Bool = true, opens: Bool = true,
                write: (FeatureDependencies) throws -> Void = { _ in }
            ) async throws {
                var parts = FixtureParts()
                parts.asksYelp = asksYelp
                var deps = try FeatureDependencies.fixture(parts)
                if let lookup {
                    deps = deps.replacingInstallBound(places: deps.places, placeLookup: lookup, telemetry: deps.telemetry)
                }
                if let opener {
                    deps = FeatureDependencies(
                        catalogue: deps.catalogue, engine: deps.engine, store: deps.store,
                        knownDishIDs: deps.knownDishIDs, places: deps.places, placeLookup: deps.placeLookup,
                        location: deps.location, directions: opener, map: deps.map, telemetry: deps.telemetry,
                        clock: deps.clock, timeZone: deps.timeZone, seed: deps.seed)
                }
                try write(deps)
                let shell = AppShell(fixture: deps)
                model = MealsModel(deps: deps, router: shell.router, events: shell.events, elapsed: elapsed)
                self.deps = deps
                events = shell.events
                telemetry = parts.telemetry
                directions = parts.directions
                if opens { await model.resume() }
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
            try tasteLog(deps).filter { $0.dishId == dishId }.map(\.type)
        }

        /// The taste log as a session starting now reads it, the only read of
        /// it WSIEData makes public. The start drops a saved snapshot, so a test
        /// about one reads the snapshot first.
        private func tasteLog(_ deps: FeatureDependencies) throws -> [HistoryEvent] {
            try deps.store.startSession(timeZone: .gmt, seed: 0).context.history
        }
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
/// `release()` (or until its task is cancelled); after `holdResumes()`,
/// each `resume()` does too.
final class ScriptedLookup: PlaceLookup {
    private let log = Mutex<[String]>([])
    private let holdsFirst: Bool
    private let holdingResumes = Mutex(false)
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

    /// The asks alone, in order.
    var placeAsks: [String] { steps.filter { $0.hasPrefix("place ") } }

    func holdResumes() {
        holdingResumes.withLock { $0 = true }
    }

    /// Ends every hold, now and later.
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
        if holdingResumes.withLock({ $0 }) {
            for await _ in gate {}
        }
    }
}

/// An opener whose first open waits until `release()`, as Apple Maps
/// takes a moment to open, then answers `firstAnswer`; later opens answer
/// true at once. Counts the opens.
final class HeldOpener: DirectionsOpening {
    private let count = Mutex(0)
    private let firstAnswer: Bool
    private let gate: AsyncStream<Void>
    private let gateSignal: AsyncStream<Void>.Continuation

    init(firstAnswer: Bool = true) {
        self.firstAnswer = firstAnswer
        let pair = AsyncStream<Void>.makeStream()
        gate = pair.stream
        gateSignal = pair.continuation
    }

    var opens: Int { count.withLock { $0 } }

    func release() {
        gateSignal.finish()
    }

    func open(_ url: URL) async -> Bool {
        let first = count.withLock { count -> Bool in
            count += 1
            return count == 1
        }
        guard first else { return true }
        for await _ in gate {}
        return firstAnswer
    }
}

/// A Yelp provider for the live lookup that holds every request until
/// `open()`, through cancellation, as a request already on the wire would;
/// then answers the fixture place. Counts the requests.
final class HeldProvider: ProviderPlaceLookup {
    private struct State {
        var isOpen = false
        var waiting: [CheckedContinuation<Void, Never>] = []
        var requests = 0
    }

    let source = PlaceSource.yelp
    private let state = Mutex(State())

    var requests: Int { state.withLock { $0.requests } }

    func open() {
        let waiting = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.isOpen = true
            defer { state.waiting = [] }
            return state.waiting
        }
        for request in waiting { request.resume() }
    }

    func place(_ ref: PlaceRef) async throws -> Place? {
        await withCheckedContinuation { request in
            let answers = state.withLock { state -> Bool in
                state.requests += 1
                if !state.isOpen { state.waiting.append(request) }
                return state.isOpen
            }
            if answers { request.resume() }
        }
        return PlaceFixtures.yelp.first { $0.ref == ref }
    }
}

/// The Meals acts that write.
enum MealsAct: CaseIterable, Sendable {
    case removeSaved
    case removeHistory
    case yes
    case no
    case forget

    var failure: MealsFailure {
        switch self {
        case .removeSaved, .removeHistory: .remove
        case .yes, .no: .answer
        case .forget: .forget
        }
    }

    @MainActor
    func perform(on model: MealsModel, meal: SavedMeal, entry: MealHistoryEntry) {
        switch self {
        case .removeSaved: model.remove(meal)
        case .removeHistory: model.remove(entry)
        case .yes: model.answer(entry, ate: true)
        case .no: model.answer(entry, ate: false)
        case .forget:
            model.askToForget(entry.dishId)
            model.forget(entry.dishId)
        }
    }
}
#endif
