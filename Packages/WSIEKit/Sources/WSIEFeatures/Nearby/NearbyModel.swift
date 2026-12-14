import Observation
import WSIEServices

/// What Nearby shows (docs/app-spec.md, 2.2).
enum NearbyPhase {
    /// The explain screen, before any system prompt.
    case asking(LocationNeed)
    /// Skeleton rows, or the old rows dimmed.
    case searching(previous: NearbyState?)
    case shown(NearbyState)
}

/// One per `NearbyRoute`. Phase 8 placeholder (owner: branch B, which
/// replaces the bodies): it asks the real coordinator, with none of the
/// undo stack, focus or refinements yet.
@Observable
final class NearbyModel {
    var phase: NearbyPhase = .searching(previous: nil)
    var sheet: NearbySheet?
    var origin: OriginRequest = .currentLocation
    let route: NearbyRoute
    let deps: FeatureDependencies
    let router: AppRouter

    init(route: NearbyRoute, deps: FeatureDependencies, router: AppRouter) {
        self.route = route
        self.deps = deps
        self.router = router
    }

    /// The first step: the explain screen if the app has never asked,
    /// else a search from the current location.
    func start() async {
        if await deps.location.authorization() == .notDetermined {
            phase = .asking(.notDetermined)
            return
        }
        await search()
    }

    /// Searches from `origin`. A cancelled search leaves the phase as it is.
    func search() async {
        let previous: NearbyState? = if case let .shown(state) = phase { state } else { nil }
        phase = .searching(previous: previous)
        let request = NearbyRequest(search: route.search, origin: origin)
        guard let state = try? await deps.places.search(request) else { return }
        phase = .shown(state)
    }

    /// From the type-a-place sheet.
    func searchTyped(_ text: String) async {
        origin = .typed(text)
        sheet = nil
        await search()
    }

    /// The heading the placeholder shows: the phase, in the words of 4.2.
    var stateName: String {
        switch phase {
        case let .asking(need): "asking(\(need))"
        case let .searching(previous): previous == nil ? "searching" : "searching, previous rows"
        case let .shown(state): Self.name(of: state)
        }
    }

    private static func name(of state: NearbyState) -> String {
        switch state {
        case let .results(results):
            "results from \(results.source.rawValue)" + (results.isFallback ? ", fallback" : "")
                + ((results.rung ?? 0) > 0 ? ", rung \(results.rung ?? 0)" : "")
        case .empty: "empty"
        case .offline: "offline"
        case let .locationNeeded(need): "locationNeeded(\(need))"
        case .providerDown: "providerDown"
        }
    }
}
