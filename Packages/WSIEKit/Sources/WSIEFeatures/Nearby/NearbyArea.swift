import SwiftUI
import WSIEDesign

/// Nearby's seam: the only Nearby code the shell calls (docs/app-spec.md,
/// 3.2). Branch B replaces the bodies; the signature is the contract.
enum NearbyArea {
    /// The full-screen cover for one route. It owns its model. `events`
    /// is for `mealsChanged`, which Nearby bumps when it saves a meal.
    /// `restored` is what Nearby last handed to `save` for this route (after
    /// a relaunch too); Nearby calls `save` each time its filters or origin
    /// change (2.5, "Nearby's slot"). The placeholder uses none of them.
    static func cover(
        route: NearbyRoute, deps: FeatureDependencies, router: AppRouter, events: StoreEvents,
        restored: NearbySaved?, save: @escaping @MainActor (NearbySaved) -> Void
    ) -> some View {
        NearbyCover(model: NearbyModel(route: route, deps: deps, router: router), starts: true)
    }
}

/// Phase 8 placeholder for the Nearby cover.
struct NearbyCover: View {
    @State var model: NearbyModel
    /// False for a fixture that brought the model to its phase already.
    let starts: Bool

    var body: some View {
        PlaceholderScreen(heading: model.stateName, readyID: readyID) {
            WSIESecondaryButton("Type a place") { model.sheet = .typePlace }
                .accessibilityIdentifier(NearbyID.changePlace)
            WSIETextButton("Close") { model.router.closeNearby() }
                .accessibilityIdentifier(NearbyID.close)
        }
        .behindPresentation(model.sheet != nil)
        .sheet(item: $model.sheet) { _ in
            NearbyTypePlace(model: model)
                .wsieSheetChrome()
        }
        .task {
            guard starts else { return }
            await model.start()
        }
    }

    private var readyID: String {
        switch model.phase {
        case .asking: NearbyID.asking
        case .searching: NearbyID.searching
        case let .shown(state):
            switch state {
            case .results: NearbyID.results
            case .empty: NearbyID.empty
            case .offline: NearbyID.offline
            case .locationNeeded: NearbyID.locationNeeded
            case .providerDown: NearbyID.providerDown
            }
        }
    }
}

/// Phase 8 placeholder for the type-a-place sheet.
struct NearbyTypePlace: View {
    let model: NearbyModel

    var body: some View {
        PlaceholderScreen(heading: "type a place", readyID: NearbyID.typePlace) {
            WSIETextButton("Close") { model.sheet = nil }
                .accessibilityIdentifier(NearbyID.close)
        }
    }
}
