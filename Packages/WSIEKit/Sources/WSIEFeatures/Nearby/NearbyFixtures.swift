#if DEBUG
import DishEngine
import SwiftUI
import WSIEData
import WSIEServices

/// Nearby's named states (docs/app-spec.md, 4.2). Each runs the real
/// coordinator over fixture providers, a fixed location and a fixed
/// geocoder, checks the model's phase, then shows it in the cover over
/// Decide.
enum NearbyFixtures {
    /// The dish every Nearby fixture searches for: the fixture places are
    /// pho shops (`PlaceFixtures`). Owner: branch B.
    static let dishId = "pho-ga"

    static let all: [FeatureFixture] = [
        nearby("nearby-yelp", wanted: "results from yelp", parts: { _ in }, reached: {
            guard case let .shown(.results(results)) = $0.phase else { return false }
            return results.source == .yelp
        }),
        nearby("nearby-yelp-down", wanted: "results from apple, fallback", parts: {
            $0.yelp = .yelp(.failure(.unavailable))
        }, reached: {
            guard case let .shown(.results(results)) = $0.phase else { return false }
            return results.source == .apple && results.isFallback
        }),
        nearby("nearby-fallback-rung", wanted: "results on rung 2", parts: {
            $0.yelp = .yelp(.places(PlaceFixtures.yelp, rung: 2)) // design-lint: allow fixture data: the ladder rung 4.2 names, not a size
        }, reached: {
            guard case let .shown(.results(results)) = $0.phase else { return false }
            return (results.rung ?? 0) > 0
        }),
        nearby("nearby-location-ask", wanted: "asking(notDetermined)", parts: {
            $0.location = FixedLocationService(authorization: .notDetermined)
        }, reached: {
            if case .asking(.notDetermined) = $0.phase { true } else { false }
        }),
        nearby("nearby-location-denied", wanted: "locationNeeded(denied)", parts: {
            $0.location = FixedLocationService(authorization: .denied)
        }, reached: {
            if case .shown(.locationNeeded(.denied)) = $0.phase { true } else { false }
        }),
        // The sheet over results ("Change"); the denied screen has the
        // field itself.
        nearby("nearby-type-place", wanted: "results, type-a-place sheet", parts: { _ in }, then: {
            $0.sheet = .typePlace
        }, reached: {
            guard case .shown(.results) = $0.phase else { return false }
            return $0.sheet == .typePlace
        }),
        nearby("nearby-place-not-found", wanted: "locationNeeded(placeNotFound), type-a-place sheet", parts: {
            $0.geocoder = FixedGeocoder([:])
        }, typed: "Nowhereville", reached: {
            guard case .shown(.locationNeeded(.placeNotFound)) = $0.phase else { return false }
            return $0.sheet == .typePlace && $0.typedText == "Nowhereville"
        }),
        nearby("nearby-place-lookup-failed", wanted: "locationNeeded(placeLookupFailed), type-a-place sheet", parts: {
            $0.geocoder = FixedGeocoder([:], failure: .unavailable)
        }, typed: "Nowhereville", reached: {
            guard case .shown(.locationNeeded(.placeLookupFailed)) = $0.phase else { return false }
            return $0.sheet == .typePlace && $0.typedText == "Nowhereville"
        }),
        nearby("nearby-offline", wanted: "offline", parts: {
            $0.reachability = FixedReachability(online: false)
        }, reached: {
            if case .shown(.offline) = $0.phase { true } else { false }
        }),
        nearby("nearby-empty", wanted: "empty", parts: {
            $0.yelp = .yelp(.empty)
            $0.apple = .apple(.empty)
        }, reached: {
            if case .shown(.empty) = $0.phase { true } else { false }
        }),
        // Closer kept across a relaunch, Yelp off in the build: the tag is
        // the one way off, since there is no Undo.
        nearby("nearby-empty-refined", wanted: "empty, Closer applied, no Undo", parts: {
            $0.asksYelp = false
            $0.apple = .apple(.empty)
        }, restored: NearbySaved(typedOrigin: nil, filters: PlaceFilters.default.refined(.closer)), reached: {
            guard case .shown(.empty) = $0.phase else { return false }
            return $0.tags.map(\.removes) == [.closer] && $0.undoStack.isEmpty
        }),
        nearby("nearby-provider-down", wanted: "providerDown", parts: {
            $0.yelp = .yelp(.failure(.unavailable))
            $0.apple = .apple(.failure(.unavailable))
        }, reached: {
            if case .shown(.providerDown) = $0.phase { true } else { false }
        }),
        // Cheaper asked for while Yelp answered, kept across a relaunch;
        // Yelp is down now, so Apple answers and cannot apply it.
        nearby("nearby-refined", wanted: "results from apple, Cheaper not applied, Undo", parts: {
            $0.yelp = .yelp(.failure(.unavailable))
        }, restored: NearbySaved(typedOrigin: nil, filters: PlaceFilters.default.refined(.cheaper)),
        refine: .closer, reached: {
            guard case let .shown(.results(results)) = $0.phase else { return false }
            return results.source == .apple && results.unappliedRefinements == [.cheaper] && !$0.undoStack.isEmpty
        }),
        // Yelp off in the build, as in the first release: Apple is the one
        // source, so its answer is no fallback.
        appleAnswer("nearby-apple", on: .plain, places: PlaceFixtures.apple),
        appleAnswer("nearby-apple-map", on: .mapKit, places: PlaceFixtures.apple),
        nearby("nearby-apple-refined", wanted: "results from apple, no fallback, Undo", parts: {
            $0.asksYelp = false
        }, refine: .closer, reached: { isApplesOwnAnswer($0) && !$0.undoStack.isEmpty }),
        nearby("nearby-long-names", wanted: "results from yelp, long names", parts: {
            $0.yelp = .yelp(.places(longNamePlaces, rung: 0))
        }, reached: {
            guard case let .shown(.results(results)) = $0.phase else { return false }
            return results.places.count == longNamePlaces.count
        }),
        loading(),
    ]

    /// `FeatureFixtures.store`'s part: `nearby-apple-map` at invented places.
    static let store: [FeatureFixture] = [
        appleAnswer("store-nearby-apple-map", on: .mapKit, places: PlaceFixtures.storeApple),
    ]

    /// Yelp off in the build and Apple's own answer, `places`, on `map`.
    /// Only `nearby-apple-map` (`AuditPolicy.liveMap`) and its store twin,
    /// which the tour never audits, name `.mapKit`; the design lint holds
    /// the fixtures to it.
    private static func appleAnswer(_ name: String, on map: MapSurface, places: [Place]) -> FeatureFixture {
        nearby(name, wanted: "results from apple, no fallback", parts: {
            $0.asksYelp = false
            $0.map = map
            $0.apple = .apple(.places(places, rung: 0))
        }, reached: { isApplesOwnAnswer($0) })
    }

    /// Apple answered, and nothing was asked before it.
    private static func isApplesOwnAnswer(_ model: NearbyModel) -> Bool {
        guard let results = model.shownResults else { return false }
        return results.source == .apple && !results.isFallback
    }

    /// How long `nearby-loading` waits for its search to ask Yelp, and how
    /// often it looks. Owner: app shell. A bound, not a wait: the fakes
    /// answer at once, so the first look or two finds the query; the bound
    /// only turns a search that never asks into a failure. Change it if CI
    /// shows a run whose search asked Yelp after the bound.
    private static let askBound = Duration.seconds(5) // design-lint: allow fixture bound, not motion: see above
    private static let askPoll = Duration.milliseconds(10) // design-lint: allow fixture bound, not motion: see above

    /// `nearby-loading`: Yelp never answers (G6). The fixture starts the
    /// search, waits until Yelp is asked (the real check: the phase starts
    /// as searching, so it only shows the search has not ended), checks
    /// the model still searches, then cancels it; the cover starts its own
    /// search, which holds the loading state for the screenshot until the
    /// cover goes.
    private static func loading() -> FeatureFixture {
        FeatureFixture("nearby-loading") {
            var parts = FixtureParts()
            parts.yelp = .yelp(.waitsUntilCancelled)
            let yelp = parts.yelp
            let shell = AppShell(fixture: try FeatureDependencies.fixture(parts))
            let route = try route(shell.deps)
            let model = NearbyModel(
                route: route, deps: shell.deps, router: shell.router, events: shell.events, restored: nil, save: { _ in })
            let search = Task { await model.start() }
            defer { search.cancel() }
            let deadline = ContinuousClock.now + askBound
            while yelp.queries.isEmpty, ContinuousClock.now < deadline {
                try await Task.sleep(for: askPoll)
            }
            guard !yelp.queries.isEmpty, case .searching(previous: nil) = model.phase else {
                throw FixtureMissedState(wanted: "searching, Yelp asked", got: model.stateName)
            }
            shell.openNearby(route, fixture: NearbyCover(model: model, starts: true))
            return AnyView(RootScene(shell: shell))
        }
    }

    /// A Nearby fixture: fixture dependencies changed by `parts`, a route
    /// to `dishId` with its history entry, the model started from
    /// `restored` (searched from `typed` if given, then refined by `refine`
    /// if given), then the cover over it. Labels only, no trailing closures.
    private static func nearby(
        _ name: String,
        wanted: String,
        parts change: @escaping (inout FixtureParts) -> Void,
        restored: NearbySaved? = nil,
        typed: String? = nil,
        refine: PlaceRefinement? = nil,
        then: @escaping (NearbyModel) -> Void = { _ in },
        reached: @escaping (NearbyModel) -> Bool
    ) -> FeatureFixture {
        FeatureFixture(name, shell: {
            var parts = FixtureParts()
            change(&parts)
            let shell = AppShell(fixture: try FeatureDependencies.fixture(parts))
            let route = try route(shell.deps)
            let model = NearbyModel(
                route: route, deps: shell.deps, router: shell.router, events: shell.events, restored: restored,
                save: { _ in })
            await model.start()
            if let typed { await model.searchTyped(typed) }
            if let refine { await model.refine(refine) }
            then(model)
            guard reached(model) else { throw FixtureMissedState(wanted: wanted, got: model.stateName) }
            shell.openNearby(route, fixture: NearbyCover(model: model, starts: false))
            return shell
        })
    }

    /// Five Yelp places with long names and addresses, for wrapping at
    /// every text size; five, so "Another place" shows. Synthetic ids.
    private nonisolated static let longNameEntries: [(id: String, name: String, meters: Double)] = [
        ("synthLong000000000001a", "The Grand Northeastern Vietnamese Noodle Kitchen and Late Night Bar", 420), // design-lint: allow fixture data: a distance, not a size
        ("synthLong000000000002b", "Auntie Nguyen's Original Slow Simmered Beef Pho and Fresh Spring Roll House", 760), // design-lint: allow fixture data: a distance, not a size
        ("synthLong000000000003c", "Pho Saigon Number One Famous Family Restaurant of the Tenderloin District", 1_150), // design-lint: allow fixture data: a distance, not a size
        ("synthLong000000000004d", "Little Hanoi Street Food Collective and Neighborhood Noodle Counter", 1_480), // design-lint: allow fixture data: a distance, not a size
        ("synthLong000000000005e", "Golden Lotus Traditional Northern Style Pho Shop and Banh Mi Bakery", 2_240), // design-lint: allow fixture data: a distance, not a size
    ]
    nonisolated static let longNamePlaces: [Place] = longNameEntries.enumerated().compactMap { (index, entry) -> Place? in
        guard let ref = try? PlaceRef(source: .yelp, id: entry.id) else { return nil }
        let step = Double(index) / 1_000 // design-lint: allow fixture data: spreads the pins, not a size
        return Place(
            ref: ref,
            name: entry.name,
            distanceMeters: entry.meters,
            coordinate: GeoPoint(latitude: PlaceFixtures.origin.latitude + step, longitude: PlaceFixtures.origin.longitude - step),
            address: "1234 Extraordinarily Long Example Boulevard, Suite 5678, San Francisco, CA 94102",
            rating: 4.5, // design-lint: allow fixture data: a Yelp rating, not a size
            reviewCount: 1_024 + index, // design-lint: allow fixture data: a review count, not a size
            priceLevel: index % 4 + 1, // design-lint: allow fixture data: price levels 1 to 4, not a size
            categories: ["Vietnamese"],
            link: URL(string: "https://www.yelp.com/biz/\(entry.id)"),
            isClosedNow: index == 2 // design-lint: allow fixture data: one closed place, not a size
        )
    }

    /// The route "I'm having this" makes for `dishId` in a new live start,
    /// with no restrictions set, so no diet search words.
    private static func route(_ deps: FeatureDependencies) throws -> NearbyRoute {
        guard let dish = deps.catalogue.dishes.first(where: { $0.id == dishId }) else {
            throw FixtureMissedState(wanted: "dish \(dishId) in the catalogue", got: "none")
        }
        let sessionId = "00000000-0000-4000-8000-0000000000a1"
        let mark = try deps.store.startSession(timeZone: .gmt, seed: 0).mark
        let entry = try deps.store.history.record(dishId: dish.id, sessionId: sessionId, mode: .guided)
        return NearbyRoute(dish: dish, qualifiers: [], entry: entry, sessionId: sessionId, mode: .guided, historyMark: mark)
    }
}
#endif
