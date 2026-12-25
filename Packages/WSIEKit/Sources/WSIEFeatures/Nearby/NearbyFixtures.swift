#if DEBUG
import DishEngine
import SwiftUI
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
        nearby("nearby-type-place", wanted: "denied, type-a-place sheet", parts: {
            $0.location = FixedLocationService(authorization: .denied)
        }, then: { $0.sheet = .typePlace }, reached: {
            guard case .shown(.locationNeeded(.denied)) = $0.phase else { return false }
            return $0.sheet == .typePlace
        }),
        nearby("nearby-place-not-found", wanted: "locationNeeded(placeNotFound)", parts: {
            $0.geocoder = FixedGeocoder([:])
        }, typed: "Nowhereville", reached: {
            if case .shown(.locationNeeded(.placeNotFound)) = $0.phase { true } else { false }
        }),
        nearby("nearby-place-lookup-failed", wanted: "locationNeeded(placeLookupFailed)", parts: {
            $0.geocoder = FixedGeocoder([:], failure: .unavailable)
        }, typed: "Nowhereville", reached: {
            if case .shown(.locationNeeded(.placeLookupFailed)) = $0.phase { true } else { false }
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
        nearby("nearby-provider-down", wanted: "providerDown", parts: {
            $0.yelp = .yelp(.failure(.unavailable))
            $0.apple = .apple(.failure(.unavailable))
        }, reached: {
            if case .shown(.providerDown) = $0.phase { true } else { false }
        }),
        // Branch B adds the Cheaper step and its Undo; the placeholder
        // shows the Apple results it starts from.
        nearby("nearby-refined", wanted: "results from apple", parts: {
            $0.yelp = .yelp(.failure(.unavailable))
        }, reached: {
            guard case let .shown(.results(results)) = $0.phase else { return false }
            return results.source == .apple
        }),
        // Branch B swaps in long-name places (G10 brings none); until then
        // the default places.
        nearby("nearby-long-names", wanted: "results", parts: { _ in }, reached: {
            if case .shown(.results) = $0.phase { true } else { false }
        }),
        loading(),
    ]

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
            let model = NearbyModel(route: route, deps: shell.deps, router: shell.router)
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
    /// to `dishId` with its history entry, the model started (and searched
    /// from `typed` if given), then the cover over it. Labels only, no
    /// trailing closures.
    private static func nearby(
        _ name: String,
        wanted: String,
        parts change: @escaping (inout FixtureParts) -> Void,
        typed: String? = nil,
        then: @escaping (NearbyModel) -> Void = { _ in },
        reached: @escaping (NearbyModel) -> Bool
    ) -> FeatureFixture {
        FeatureFixture(name) {
            var parts = FixtureParts()
            change(&parts)
            let shell = AppShell(fixture: try FeatureDependencies.fixture(parts))
            let route = try route(shell.deps)
            let model = NearbyModel(route: route, deps: shell.deps, router: shell.router)
            await model.start()
            if let typed { await model.searchTyped(typed) }
            then(model)
            guard reached(model) else { throw FixtureMissedState(wanted: wanted, got: model.stateName) }
            shell.openNearby(route, fixture: NearbyCover(model: model, starts: false))
            return AnyView(RootScene(shell: shell))
        }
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
