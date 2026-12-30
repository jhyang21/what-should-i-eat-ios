#if DEBUG
import Foundation
import Testing
@testable import WSIEData
import WSIEDesign
@testable import WSIEServices
@testable import WSIEFeatures

extension MainActorTests {
    /// The Nearby model (docs/app-spec.md, 2.2 and 2.4) over fixture
    /// providers, a fixed location and an in-memory store. No network.
    @MainActor
    @Suite(.timeLimit(.minutes(1)))
    struct NearbyModelTests {
        // MARK: Cancelling

        @Test func closingTheCoverCancelsTheSearchAndAsksNoMore() async throws {
            let (model, parts, shell) = try Self.make { $0.yelp = .yelp(.waitsUntilCancelled) }
            let search = Task { await model.start() }
            try await Self.yelpIsAsked(parts.yelp)
            model.close()
            await search.value
            #expect(parts.yelp.queries.count == 1)
            #expect(parts.apple.queries.isEmpty, "a cancelled search fell back to Apple")
            #expect(shell.router.nearby == nil)
            #expect(model.isSearching, "a cancelled search showed a state")
        }

        @Test func cancellingTheCallerCancelsTheSearch() async throws {
            let (model, parts, _) = try Self.make { $0.yelp = .yelp(.waitsUntilCancelled) }
            let search = Task { await model.start() }
            try await Self.yelpIsAsked(parts.yelp)
            search.cancel()
            await search.value
            #expect(parts.yelp.queries.count == 1)
            #expect(parts.apple.queries.isEmpty)
            #expect(model.isSearching)
        }

        @Test func aCancelledSearchShowsNoState() async throws {
            let (model, parts, _) = try Self.make { $0.yelp = .yelp(.waitsUntilCancelled) }
            let first = Task { await model.start() }
            try await Self.yelpIsAsked(parts.yelp)
            model.cancelSearch()
            await first.value
            #expect(model.isSearching)
            #expect(parts.apple.queries.isEmpty)
        }

        /// A second tap while a search runs keeps the screen the first one
        /// started from behind the spinner (docs/app-spec.md, 2.2).
        @Test func aSecondSearchKeepsTheScreenTheFirstStartedFrom() async throws {
            let (model, parts, _) = try Self.make {
                $0.location = FixedLocationService(authorization: .denied)
                $0.yelp = .yelp(.waitsUntilCancelled)
            }
            await model.start()
            let first = Task { await model.searchTyped("san francisco") }
            try await Self.yelpIsAsked(parts.yelp)
            let second = Task { await model.retry() }
            try await Self.yelpIsAsked(parts.yelp, times: 2)
            let phase = model.phase
            let name = model.stateName
            model.cancelSearch()
            await first.value
            await second.value
            guard case .searching(previous: .locationNeeded(.denied)?) = phase else {
                Issue.record("the screen behind the spinner went: \(name)")
                return
            }
        }

        // MARK: Location

        @Test func deniedAsksNoProviderAndNoPrompt() async throws {
            let (model, parts, _) = try Self.make { $0.location = FixedLocationService(authorization: .denied) }
            await model.start()
            guard case .shown(.locationNeeded(.denied)) = model.phase else {
                Issue.record("got \(model.stateName)")
                return
            }
            #expect(parts.yelp.queries.isEmpty)
            #expect(parts.apple.queries.isEmpty)
            #expect(parts.location.promptCount == 0)
            #expect(model.errorKey == "denied")
        }

        @Test func neverAskedShowsTheAskThenPromptsOnce() async throws {
            let (model, parts, _) = try Self.make { $0.location = FixedLocationService(authorization: .notDetermined) }
            await model.start()
            guard case .asking(.notDetermined) = model.phase else {
                Issue.record("got \(model.stateName)")
                return
            }
            #expect(parts.location.promptCount == 0, "start prompted before the ask")
            #expect(parts.yelp.queries.isEmpty)
            await model.useMyLocation()
            #expect(parts.location.promptCount == 1)
            #expect(model.shownResults?.source == .yelp)
        }

        /// Back from Settings with location now allowed, the search runs; still
        /// denied, nothing runs and the state stays.
        @Test func comingBackWithLocationAllowedSearchesAgain() async throws {
            let location = SettableLocation(.denied)
            let (model, parts, _) = try Self.make(location: location)
            await model.start()
            guard case .shown(.locationNeeded(.denied)) = model.phase else {
                Issue.record("got \(model.stateName)")
                return
            }
            await model.becameActive()
            guard case .shown(.locationNeeded(.denied)) = model.phase else {
                Issue.record("still denied, yet the state changed: \(model.stateName)")
                return
            }
            #expect(parts.yelp.queries.isEmpty)
            await location.set(.authorized)
            await model.becameActive()
            #expect(model.shownResults?.source == .yelp, "got \(model.stateName)")
            #expect(parts.yelp.queries.count == 1)
        }

        /// The system prompt sends the app inactive, then active again. From
        /// the ask screen that return searches nothing; "Use my location"
        /// starts the one search.
        @Test func thePromptsReturnStartsOneSearchNotTwo() async throws {
            let location = SettableLocation(.notDetermined)
            let (model, parts, _) = try Self.make(location: location)
            await model.start()
            guard case .asking = model.phase else {
                Issue.record("got \(model.stateName)")
                return
            }
            await location.set(.authorized)
            await model.becameActive()
            guard case .asking = model.phase else {
                Issue.record("the return left the ask screen: \(model.stateName)")
                return
            }
            #expect(parts.yelp.queries.isEmpty)
            await model.useMyLocation()
            await model.becameActive()
            #expect(model.shownResults?.source == .yelp, "got \(model.stateName)")
            #expect(parts.yelp.queries.count == 1)
        }

        @Test func comingBackToResultsSearchesNothing() async throws {
            let (model, parts, _) = try Self.make()
            await model.start()
            await model.becameActive()
            #expect(parts.yelp.queries.count == 1)
            #expect(model.shownResults != nil)
        }

        @Test func aPlaceNotFoundKeepsTheTextAndReopensTheSheet() async throws {
            let (model, _, _) = try Self.make { $0.geocoder = FixedGeocoder([:]) }
            await model.start()
            await model.searchTyped("Nowhereville")
            guard case .shown(.locationNeeded(.placeNotFound)) = model.phase else {
                Issue.record("got \(model.stateName)")
                return
            }
            #expect(model.sheet == .typePlace)
            #expect(model.typedText == "Nowhereville")
        }

        /// The type-a-place sheet stays up, its button busy, while its search
        /// runs (docs/app-spec.md, 2.2).
        @Test func theSheetStaysUpWhileATypedSearchRuns() async throws {
            let (model, parts, _) = try Self.make {
                $0.location = FixedLocationService(authorization: .denied)
                $0.yelp = .yelp(.waitsUntilCancelled)
            }
            await model.start()
            model.sheet = .typePlace
            let search = Task { await model.searchTyped("san francisco") }
            try await Self.yelpIsAsked(parts.yelp)
            #expect(model.sheet == .typePlace)
            #expect(model.isFindingTypedPlace)
            model.cancelSearch()
            await search.value
        }

        @Test func aPlaceNotFoundKeepsTheSheetUp() async throws {
            let (model, _, _) = try Self.make { $0.location = FixedLocationService(authorization: .denied) }
            await model.start()
            model.sheet = .typePlace
            await model.searchTyped("Nowhereville")
            guard case .shown(.locationNeeded(.placeNotFound)) = model.phase else {
                Issue.record("got \(model.stateName)")
                return
            }
            #expect(model.sheet == .typePlace)
            #expect(!model.isFindingTypedPlace)
        }

        @Test func aFailedLookupKeepsTheSheetUp() async throws {
            let (model, _, _) = try Self.make {
                $0.location = FixedLocationService(authorization: .denied)
                $0.geocoder = FixedGeocoder([:], failure: .unavailable)
            }
            await model.start()
            model.sheet = .typePlace
            await model.searchTyped("san francisco")
            guard case .shown(.locationNeeded(.placeLookupFailed)) = model.phase else {
                Issue.record("got \(model.stateName)")
                return
            }
            #expect(model.sheet == .typePlace)
            #expect(model.typedText == "san francisco")
        }

        /// A typed place from before a relaunch that is not found opens the
        /// sheet with the text kept, as it was when the person left.
        @Test func aRestoredPlaceNotFoundOpensTheSheet() async throws {
            let (model, _, _) = try Self.make(restored: NearbySaved(typedOrigin: "Nowhereville")) {
                $0.geocoder = FixedGeocoder([:])
            }
            await model.start()
            guard case .shown(.locationNeeded(.placeNotFound)) = model.phase else {
                Issue.record("got \(model.stateName)")
                return
            }
            #expect(model.sheet == .typePlace)
            #expect(model.typedText == "Nowhereville")
        }

        @Test func aTypedSearchThatEndsOfflineClosesTheSheet() async throws {
            let (model, _, _) = try Self.make { $0.reachability = FixedReachability(online: false) }
            await model.start()
            model.sheet = .typePlace
            await model.searchTyped("san francisco")
            guard case .shown(.offline) = model.phase else {
                Issue.record("got \(model.stateName)")
                return
            }
            #expect(model.sheet == nil)
        }

        /// "Change" opened the sheet while a refinement ran: the refinement's
        /// results leave it up.
        @Test func aSearchNotTypedLeavesTheSheetAlone() async throws {
            let (model, _, _) = try Self.make()
            await model.start()
            model.sheet = .typePlace
            await model.refine(.closer)
            #expect(model.shownResults != nil)
            #expect(model.sheet == .typePlace)
            #expect(!model.isFindingTypedPlace)
        }

        @Test func aTypedPlaceSearchesNearIt() async throws {
            let (model, parts, _) = try Self.make { $0.location = FixedLocationService(authorization: .denied) }
            await model.start()
            model.sheet = .typePlace
            await model.searchTyped("san francisco")
            #expect(model.sheet == nil)
            let results = try #require(model.shownResults)
            #expect(results.origin.kind == .typed)
            #expect(parts.yelp.queries.count == 1)
        }

        // MARK: Results and telemetry

        @Test func resultsFocusTheFirstPlaceAndSendPlacesShown() async throws {
            let (model, parts, _) = try Self.make()
            await model.start()
            let results = try #require(model.shownResults)
            #expect(model.focus == results.places.first?.id)
            #expect(model.rows(of: results).count == min(WSIEPlaceRowSkeleton.rowCount, results.places.count))
            let shown = parts.telemetry.events.filter { $0.type == .placesShown }
            #expect(shown.count == 1)
            #expect(shown.first?.source == .yelp)
            #expect(shown.first?.rung == results.rung)
            #expect(shown.first?.mode == .guided)
            #expect(shown.first?.dishID != nil)
            #expect(shown.first?.milliseconds == 0, "the fixed clock does not move")
        }

        @Test func aRefinementSearchesTheSamePlaceWithoutTheLocation() async throws {
            let (model, parts, _) = try Self.make()
            await model.start()
            guard case .resolved = model.request.origin else {
                Issue.record("results did not pin the origin: \(model.request.origin)")
                return
            }
            await model.refine(.closer)
            #expect(model.request.filters.sort == .distance)
            #expect(parts.yelp.queries.count == 2)
            #expect(parts.yelp.queries.last?.origin == PlaceFixtures.origin)
        }

        @Test func undoRestoresTheSearchBeforeARefinement() async throws {
            let (model, _, _) = try Self.make()
            await model.start()
            let before = model.request
            await model.refine(.cheaper)
            #expect(model.request != before)
            #expect(model.undoStack.count == 1)
            await model.undo()
            #expect(model.request == before)
            #expect(model.undoStack.isEmpty)
        }

        @Test func openNowTurnsOnThenOff() async throws {
            let (model, _, _) = try Self.make()
            await model.start()
            await model.refine(.openNow)
            #expect(model.request.filters.openNow)
            let results = try #require(model.shownResults)
            #expect(model.chips(for: results).first { $0.id == NearbyChipKind.refine(.openNow).id }?.isSelected == true)
            await model.refine(.openNow)
            #expect(!model.request.filters.openNow)
            #expect(model.undoStack.count == 2)
        }

        /// Each refine chip shows only while the provider that answered can
        /// apply it: Yelp all three, Apple Closer alone. Only Open now is a
        /// toggle; the others have no "On" or "Off" for VoiceOver to read.
        @Test(arguments: [true, false])
        func onlyWhatTheProviderCanApplyIsOffered(asksYelp: Bool) async throws {
            let (model, _, _) = try Self.make { $0.asksYelp = asksYelp }
            await model.start()
            let results = try #require(model.shownResults)
            #expect(results.source == (asksYelp ? .yelp : .apple))
            #expect(!results.isFallback)
            let chips = model.chips(for: results)
            #expect(chips.map(\.title) == (asksYelp ? ["Closer", "Cheaper", "Open now"] : ["Closer"]))
            #expect(chips.map(\.isSelected) == (asksYelp ? [nil, nil, false] : [nil]))
        }

        @Test func aRefinementTheProviderCannotApplySearchesNothing() async throws {
            let (model, parts, _) = try Self.make { $0.asksYelp = false }
            await model.start()
            await model.refine(.cheaper)
            await model.refine(.openNow)
            #expect(model.undoStack.isEmpty)
            #expect(parts.apple.queries.count == 1)
            await model.refine(.closer)
            #expect(model.undoStack.count == 1)
            #expect(parts.apple.queries.count == 2)
        }

        /// A relaunch at the smallest radius with Apple alone leaves no chip and
        /// no Undo, so the card shows no chip row (`NearbyResultsCard`); the
        /// Closer tag is the way off.
        @Test func appleAtTheSmallestRadiusOffersNoChip() async throws {
            var filters = PlaceFilters.default
            while filters != filters.refined(.closer) { filters = filters.refined(.closer) }
            let (model, _, _) = try Self.make(restored: NearbySaved(typedOrigin: nil, filters: filters)) {
                $0.asksYelp = false
            }
            await model.start()
            let results = try #require(model.shownResults)
            #expect(model.chips(for: results).isEmpty)
            #expect(model.undoStack.isEmpty)
            #expect(Self.removable(in: model) == [.closer])
        }

        /// Yelp goes down with Cheaper on: Apple answers, the Cheaper chip
        /// goes, and the results still say it was not applied.
        @Test func aRefinementAFallbackDropsLosesItsChipNotItsMark() async throws {
            let cheaper = NearbySaved(typedOrigin: nil, filters: PlaceFilters.default.refined(.cheaper))
            let (model, _, _) = try Self.make(restored: cheaper) { $0.yelp = .yelp(.failure(.unavailable)) }
            await model.start()
            let results = try #require(model.shownResults)
            try #require(results.source == .apple && results.isFallback)
            #expect(results.unappliedRefinements == [.cheaper])
            #expect(model.chips(for: results).map(\.title) == ["Closer"])
        }

        /// A way a search can end, and who answered it.
        enum Outcome: CaseIterable {
            case yelpPlaces, applePlaces, applePlacesForYelp
            case yelpEmpty, appleEmpty
            case offline, denied, providersDown

            @MainActor func set(_ parts: inout FixtureParts) {
                switch self {
                case .yelpPlaces: break
                case .applePlaces: parts.asksYelp = false
                case .applePlacesForYelp: parts.yelp = .yelp(.failure(.unavailable))
                case .yelpEmpty:
                    parts.yelp = .yelp(.empty)
                    parts.apple = .apple(.empty)
                case .appleEmpty:
                    parts.asksYelp = false
                    parts.apple = .apple(.empty)
                case .offline: parts.reachability = FixedReachability(online: false)
                case .denied: parts.location = FixedLocationService(authorization: .denied)
                case .providersDown:
                    parts.yelp = .yelp(.failure(.unavailable))
                    parts.apple = .apple(.failure(.unavailable))
                }
            }

            /// The state's name (`NearbyModel.stateName`).
            var stateName: String {
                switch self {
                case .yelpPlaces: "results from yelp"
                case .applePlaces: "results from apple"
                case .applePlacesForYelp: "results from apple, fallback"
                case .yelpEmpty, .appleEmpty: "empty"
                case .offline: "offline"
                case .denied: "locationNeeded(denied)"
                case .providersDown: "providerDown"
                }
            }

            /// What the provider that answered cannot apply; nothing when none did.
            var dropped: Set<PlaceRefinement> {
                switch self {
                case .applePlaces, .applePlacesForYelp, .appleEmpty: [.cheaper, .openNow]
                case .yelpPlaces, .yelpEmpty, .offline, .denied, .providersDown: []
                }
            }
        }

        /// Every refinement set, then a relaunch, for each way the search can
        /// end: each has its tag, struck when the provider dropped it. A tap
        /// takes that one off, in the search and in what the shell keeps for
        /// the next launch, leaves the others on, and can be undone.
        @Test(arguments: Outcome.allCases, PlaceRefinement.allCases)
        func everyRefinementHasATagThatTakesItOff(_ outcome: Outcome, _ refinement: PlaceRefinement) async throws {
            let all = Set(PlaceRefinement.allCases)
            let set = SaveLog()
            let (first, _, _) = try Self.make(saves: set)
            await first.start()
            for refinement in PlaceRefinement.allCases { await first.refine(refinement) }

            let taken = SaveLog()
            let (second, _, _) = try Self.make(restored: try #require(set.values.last), saves: taken) { outcome.set(&$0) }
            await second.start()
            try #require(second.stateName == outcome.stateName)
            #expect(second.undoStack.isEmpty)
            #expect(Self.removable(in: second) == all)
            #expect(Self.removable(in: second, struck: true) == outcome.dropped)

            let others = all.subtracting([refinement])
            await second.remove(refinement)
            #expect(second.stateName == outcome.stateName)
            #expect(second.request.filters.requestedRefinements == others)
            #expect(Self.removable(in: second) == others)
            #expect(second.undoStack.count == 1)
            #expect(taken.values.last?.filters.requestedRefinements == others)

            await second.undo()
            #expect(Self.removable(in: second) == all)
        }

        /// The refinements the tags on screen take off; with `struck`, only
        /// those the provider dropped.
        private static func removable(in model: NearbyModel, struck: Bool = false) -> Set<PlaceRefinement> {
            Set(model.tags.filter { $0.isStruck || !struck }.compactMap(\.removes))
        }

        @Test func aRefinementNotInForceHasNothingToRemove() async throws {
            let (model, parts, _) = try Self.make()
            await model.start()
            await model.remove(.openNow)
            #expect(model.undoStack.isEmpty)
            #expect(parts.yelp.queries.count == 1)
        }

        @Test func anotherPlaceMovesTheFocusAndUndoMovesItBack() async throws {
            let (model, parts, _) = try Self.make { $0.yelp = .yelp(.places(NearbyFixtures.longNamePlaces, rung: 0)) }
            await model.start()
            let results = try #require(model.shownResults)
            #expect(model.chips(for: results).contains { $0.id == NearbyChipKind.anotherPlace.id })
            let first = model.focus
            model.anotherPlace()
            #expect(model.focus == results.places[1].id)
            #expect(model.rows(of: results).first?.id == results.places[1].id)
            await model.undo()
            #expect(model.focus == first)
            #expect(parts.yelp.queries.count == 1, "undoing another place searched again")
        }

        @Test func threePlacesShowNoAnotherPlaceChip() async throws {
            let (model, _, _) = try Self.make()
            await model.start()
            let results = try #require(model.shownResults)
            #expect(results.places.count <= WSIEPlaceRowSkeleton.rowCount)
            #expect(!model.chips(for: results).contains { $0.id == NearbyChipKind.anotherPlace.id })
        }

        /// A tap finds its chip again from the id the chip row hands back.
        @Test func everyChipKindComesBackFromItsID() {
            let all = NearbyChipKind.all
            #expect(all.count == PlaceRefinement.allCases.count + 1)
            #expect(Set(all.map(\.id)).count == all.count, "two chips share an id")
            for kind in all {
                #expect(NearbyChipKind(id: kind.id) == kind)
            }
            #expect(NearbyChipKind(id: "undo") == nil)
        }

        @Test func aRefinementThatChangesNothingDoesNotSearch() async throws {
            let (model, parts, _) = try Self.make()
            await model.start()
            await model.refine(.closer)
            await model.refine(.closer)
            await model.refine(.closer)
            await model.refine(.closer)
            await model.refine(.closer)
            let queries = parts.yelp.queries.count
            let steps = model.undoStack.count
            await model.refine(.closer)
            #expect(parts.yelp.queries.count == queries)
            #expect(model.undoStack.count == steps)
            let results = try #require(model.shownResults)
            #expect(!model.chips(for: results).contains { $0.id == NearbyChipKind.refine(.closer).id })
        }

        /// Yelp and Apple ratings never meet: the model keeps places only in
        /// its phase, one `NearbyState` at a time (docs/app-spec.md, 5).
        @Test func theModelHoldsPlacesOnlyInItsPhase() async throws {
            let (model, _, _) = try Self.make()
            await model.start()
            await model.refine(.closer)
            let holders = Mirror(reflecting: model).children.filter { child in
                let type = String(describing: Swift.type(of: child.value))
                return ["Place", "NearbyState", "NearbyPhase"].contains { type.contains($0) }
                    && !type.contains("PlaceRef") && !type.contains("NearbyStep") && !type.contains("Task<")
            }
            #expect(holders.count == 1, "\(holders.map { $0.label ?? "?" })")
            #expect(holders.first?.label?.hasSuffix("phase") == true)
        }

        // MARK: Saving and directions

        @Test func saveThenUnsave() async throws {
            let (model, parts, _) = try Self.make()
            await model.start()
            let place = try #require(model.shownResults?.places.first)
            let ref = try #require(place.savableRef)
            #expect(model.toggleSave(place))
            #expect(model.saved.contains(ref))
            #expect(try model.deps.store.savedMeals.meal(dishId: model.route.dishId, place: ref) != nil)
            #expect(model.toggleSave(place))
            #expect(!model.saved.contains(ref))
            #expect(try model.deps.store.savedMeals.meal(dishId: model.route.dishId, place: ref) == nil)
            let saves = parts.telemetry.events.filter { $0.type == .mealSaved }
            #expect(saves.count == 1)
        }

        /// Meals hears of a save or unsave once it is in the store
        /// (docs/app-spec.md, 3.2, row B).
        @Test func aSaveOrUnsaveTellsMealsOnceItIsWritten() async throws {
            let (model, _, shell) = try Self.make()
            await model.start()
            let place = try #require(model.shownResults?.places.first)
            let ref = try #require(place.savableRef)
            #expect(shell.events.mealsChanged == 0)
            #expect(model.toggleSave(place))
            #expect(try model.deps.store.savedMeals.meal(dishId: model.route.dishId, place: ref) != nil)
            #expect(shell.events.mealsChanged == 1)
            #expect(model.toggleSave(place))
            #expect(shell.events.mealsChanged == 2)
        }

        @Test func aSaveOrUnsaveThatThrowsTellsMealsNothing() async throws {
            let (model, _, shell) = try Self.make()
            await model.start()
            let place = try #require(model.shownResults?.places.first)
            let ref = try #require(place.savableRef)
            try Self.refuse(model, "INSERT")
            #expect(model.toggleSave(place) == false)
            #expect(!model.saved.contains(ref))
            #expect(shell.events.mealsChanged == 0, "a save that threw told Meals")
            try Self.allow(model, "INSERT")
            #expect(model.toggleSave(place))
            #expect(shell.events.mealsChanged == 1)
            try Self.refuse(model, "DELETE")
            #expect(model.toggleSave(place) == false)
            #expect(model.saved.contains(ref))
            #expect(shell.events.mealsChanged == 1, "an unsave that threw told Meals")
        }

        @Test func aPlaceSavedBeforeShowsSaved() async throws {
            let (model, _, _) = try Self.make()
            let ref = try #require(PlaceFixtures.yelp.first?.savableRef)
            _ = try model.deps.store.savedMeals.save(dishId: model.route.dishId, place: ref, sessionId: nil, mode: .guided)
            await model.start()
            #expect(model.saved.contains(ref))
        }

        @Test func directionsLogAttachAndOpen() async throws {
            let (model, parts, _) = try Self.make()
            await model.start()
            let place = try #require(model.shownResults?.places.first)
            let events = try model.deps.store.events.count()
            #expect(await model.openDirections(place))
            #expect(parts.directions.urls.count == 1)
            #expect(parts.directions.urls.first == DirectionsLink.url(for: place, mode: .walking))
            #expect(try model.deps.store.events.count() == events + 1)
            #expect(try model.deps.store.history.entry(model.route.historyEntryId)?.place == place.savableRef)
            let opened = parts.telemetry.events.filter { $0.type == .directionsOpened }
            #expect(opened.count == 1)
            #expect(opened.first?.source == .yelp)
        }

        @Test func directionsThatDoNotOpenSendNoDirectionsOpened() async throws {
            let (model, parts, _) = try Self.make(directions: RefusingOpener())
            await model.start()
            let place = try #require(model.shownResults?.places.first)
            #expect(await model.openDirections(place) == false)
            let opened = parts.telemetry.events.filter { $0.type == .directionsOpened }
            #expect(opened.isEmpty, "directions_opened went for a link that did not open")
        }

        @Test func aYelpLinkSendsPlaceOpened() throws {
            let (model, parts, _) = try Self.make()
            model.providerLinkOpened(.yelp)
            let opened = parts.telemetry.events.filter { $0.type == .placeOpened }
            #expect(opened.count == 1)
            #expect(opened.first?.source == .yelp)
        }

        // MARK: Nearby's slot (docs/app-spec.md, 2.5)

        @Test func aRestoredValueSearchesItsOriginAndFilters() async throws {
            let saves = SaveLog()
            let restored = NearbySaved(typedOrigin: "san francisco", filters: PlaceFilters.default.refined(.openNow))
            // Never asked: a typed origin needs no location, so no ask screen.
            let (model, parts, _) = try Self.make(restored: restored, saves: saves) {
                $0.location = FixedLocationService(authorization: .notDetermined)
            }
            #expect(model.typedText == "san francisco")
            await model.start()
            let results = try #require(model.shownResults, "got \(model.stateName)")
            #expect(results.origin.kind == .typed)
            #expect(parts.yelp.queries.count == 1)
            #expect(parts.yelp.queries.first?.filters == restored.filters)
            #expect(parts.location.promptCount == 0)
            #expect(saves.values.isEmpty, "a restored search saved its own value again")
            #expect(model.savedValue == restored)
        }

        @Test func eachChangeSavesOnce() async throws {
            let saves = SaveLog()
            let (model, _, _) = try Self.make(saves: saves)
            await model.start()
            #expect(saves.values == [NearbySaved(typedOrigin: nil)], "a new cover did not save its start")
            await model.refine(.closer)
            #expect(saves.values.count == 2)
            #expect(saves.values.last?.sort == PlaceSort.distance.rawValue)
            await model.undo()
            #expect(saves.values.count == 3)
            #expect(saves.values.last == NearbySaved(typedOrigin: nil))
            await model.searchTyped("94102")
            #expect(saves.values.count == 4)
            #expect(saves.values.last == NearbySaved(typedOrigin: "94102"))
            await model.useMyLocation()
            #expect(saves.values.count == 5)
            #expect(saves.values.last == NearbySaved(typedOrigin: nil))
        }

        @Test func nothingChangedSavesNothing() async throws {
            let saves = SaveLog()
            let (model, parts, _) = try Self.make(restored: NearbySaved(typedOrigin: nil), saves: saves) {
                $0.yelp = .yelp(.places(NearbyFixtures.longNamePlaces, rung: 0))
            }
            await model.start()
            await model.retry()
            model.anotherPlace()
            await model.undo()
            // The results pinned the resolved point; the value is unchanged.
            #expect(model.savedValue == NearbySaved(typedOrigin: nil))
            #expect(saves.values.isEmpty, "saved \(saves.values)")
            // The retry asks the same query, so the cache answers it.
            #expect(parts.yelp.queries.count == 1)
        }

        /// "Try again" on service down asks the providers again: a failure is
        /// never cached (docs/app-spec.md, 2.2).
        @Test func tryAgainOnServiceDownAsksAgain() async throws {
            let (model, parts, _) = try Self.make {
                $0.yelp = .yelp(.failure(.unavailable))
                $0.apple = .apple(.failure(.unavailable))
            }
            await model.start()
            guard case .shown(.providerDown) = model.phase else {
                Issue.record("got \(model.stateName)")
                return
            }
            await model.retry()
            #expect(parts.yelp.queries.count == 2)
            #expect(parts.apple.queries.count == 2)
        }

        // MARK: States

        @Test func errorsPlayButEmptyDoesNot() async throws {
            let (offline, _, _) = try Self.make { $0.reachability = FixedReachability(online: false) }
            await offline.start()
            #expect(offline.errorKey == "offline")
            let (down, _, _) = try Self.make {
                $0.yelp = .yelp(.failure(.unavailable))
                $0.apple = .apple(.failure(.unavailable))
            }
            await down.start()
            #expect(down.errorKey == "providerDown")
            let (fallback, _, _) = try Self.make { $0.yelp = .yelp(.failure(.unavailable)) }
            await fallback.start()
            #expect(fallback.shownResults?.source == .apple)
            #expect(fallback.errorKey == nil, "a fallback with places is not an error to the user")
            let (empty, _, _) = try Self.make {
                $0.yelp = .yelp(.empty)
                $0.apple = .apple(.empty)
            }
            await empty.start()
            #expect(empty.errorKey == nil)
            let (yelp, _, _) = try Self.make()
            await yelp.start()
            #expect(yelp.errorKey == nil)
        }

        /// The build's Yelp switch off (docs/app-spec.md, 2.1): Yelp is never
        /// asked, and Apple's places are the answer, not a fallback.
        @Test func withTheYelpSwitchOffAppleIsTheOneSource() async throws {
            let (model, parts, _) = try Self.make { $0.asksYelp = false }
            await model.start()
            let results = try #require(model.shownResults)
            #expect(results.source == .apple)
            #expect(!results.places.isEmpty)
            #expect(results.fallbacks.isEmpty)
            #expect(parts.yelp.queries.isEmpty)
        }

        /// A build that asks Yelp, and a server with no Yelp key
        /// (`supabase/README.md`, `YELP_API_KEY`): Apple's places, with no error.
        @Test func aNotConfiguredYelpFallsBackToApplesPlaces() async throws {
            let (model, _, _) = try Self.make { $0.yelp = .yelp(.failure(.notConfigured)) }
            await model.start()
            let results = try #require(model.shownResults)
            #expect(results.source == .apple && results.isFallback)
            #expect(!results.places.isEmpty)
            #expect(results.places.allSatisfy { $0.source == .apple && $0.rating == nil })
            #expect(model.errorKey == nil)
        }

        /// A search keeps the key of the state it started from, so a retry or
        /// chip on the same problem plays `errorShown` once, not again.
        @Test func aSearchKeepsTheErrorItStartedFrom() {
            #expect(NearbyModel.errorKey(of: .searching(previous: .offline)) == "offline")
            #expect(NearbyModel.errorKey(of: .searching(previous: .locationNeeded(.denied))) == "denied")
            #expect(NearbyModel.errorKey(of: .searching(previous: nil)) == nil)
            #expect(NearbyModel.errorKey(of: .asking(.notDetermined)) == nil)
        }

        // MARK: Helpers

        /// What the model handed to `save`, in order.
        final class SaveLog {
            var values: [NearbySaved] = []
        }

        /// A model for `NearbyFixtures.dishId` with its history entry, the
        /// cover open, started from `restored`, saving into `saves`.
        /// `location` and `directions` replace the fixture's fakes when given.
        static func make(
            restored: NearbySaved? = nil,
            saves: SaveLog = SaveLog(),
            location: (any LocationProviding)? = nil,
            directions: (any DirectionsOpening)? = nil,
            _ change: (inout FixtureParts) -> Void = { _ in }
        ) throws -> (NearbyModel, FixtureParts, AppShell) {
            var parts = FixtureParts()
            change(&parts)
            var fixture = try FeatureDependencies.fixture(parts)
            if location != nil || directions != nil {
                let location = location ?? parts.location
                fixture = FeatureDependencies(
                    catalogue: fixture.catalogue, engine: fixture.engine, store: fixture.store,
                    knownDishIDs: fixture.knownDishIDs,
                    places: RestaurantSearchCoordinator(
                        providers: parts.asksYelp ? [parts.yelp, parts.apple] : [parts.apple], location: location, geocoder: parts.geocoder,
                        reachability: parts.reachability, cache: PlaceCache(), activity: SearchActivity()),
                    placeLookup: fixture.placeLookup, location: location, directions: directions ?? parts.directions,
                    map: fixture.map, telemetry: fixture.telemetry, clock: fixture.clock, timeZone: fixture.timeZone, seed: fixture.seed)
            }
            let shell = AppShell(fixture: fixture)
            let deps = shell.deps
            let dish = try #require(deps.catalogue.dishes.first { $0.id == NearbyFixtures.dishId })
            let sessionId = "00000000-0000-4000-8000-0000000000b1"
            let mark = try deps.store.startSession(timeZone: .gmt, seed: 0).mark
            let entry = try deps.store.history.record(dishId: dish.id, sessionId: sessionId, mode: .guided)
            let route = NearbyRoute(
                dish: dish, qualifiers: [], entry: entry, sessionId: sessionId, mode: .guided, historyMark: mark)
            shell.router.openNearby(route)
            let model = NearbyModel(
                route: route, deps: deps, router: shell.router, events: shell.events,
                restored: restored, save: { saves.values.append($0) })
            return (model, parts, shell)
        }

        /// Makes every `statement` ("INSERT" or "DELETE") on `saved_meal` throw.
        static func refuse(_ model: NearbyModel, _ statement: String) throws {
            try model.deps.store.database.write { db in
                try db.execute(sql: """
                    CREATE TEMP TRIGGER refuse_\(statement) BEFORE \(statement) ON saved_meal
                    BEGIN SELECT RAISE(ABORT, 'refused'); END
                    """)
            }
        }

        static func allow(_ model: NearbyModel, _ statement: String) throws {
            try model.deps.store.database.write { db in
                try db.execute(sql: "DROP TRIGGER refuse_\(statement)")
            }
        }

        /// Returns once `yelp` has been asked `times` queries (`Wait.until`).
        static func yelpIsAsked(
            _ yelp: FixtureProvider, times: Int = 1, sourceLocation: SourceLocation = #_sourceLocation
        ) async throws {
            try await Wait.until("Yelp query \(times)", sourceLocation: sourceLocation) { yelp.queries.count == times }
        }
    }
}

/// A location whose permission the test changes, as Settings would.
actor SettableLocation: LocationProviding {
    private var answer: LocationAuthorization

    init(_ answer: LocationAuthorization) {
        self.answer = answer
    }

    func set(_ answer: LocationAuthorization) {
        self.answer = answer
    }

    func authorization() async -> LocationAuthorization { answer }

    func requestAuthorization() async -> LocationAuthorization { answer }

    func currentLocation() async throws -> GeoPoint {
        switch answer {
        case .authorized: PlaceFixtures.origin
        case .notDetermined: throw LocationFailure.notDetermined
        case .denied: throw LocationFailure.denied
        case .restricted: throw LocationFailure.restricted
        }
    }
}

/// Apple Maps that never opens.
struct RefusingOpener: DirectionsOpening {
    func open(_ url: URL) async -> Bool { false }
}

#endif
