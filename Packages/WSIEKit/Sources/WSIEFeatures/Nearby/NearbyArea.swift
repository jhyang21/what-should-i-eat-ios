import SwiftUI
import WSIEDesign
import WSIEServices

/// Nearby's seam: the only Nearby code the shell calls (docs/app-spec.md,
/// 3.2). The signature is the contract.
enum NearbyArea {
    /// The full-screen cover for one route. It owns its model. `events`
    /// carries `mealsChanged` after a save or unsave. `restored` is what
    /// Nearby last handed to `save` for this route, after a relaunch too;
    /// Nearby calls `save` each time its filters or origin change (2.5,
    /// "Nearby's slot").
    static func cover(
        route: NearbyRoute, deps: FeatureDependencies, router: AppRouter, events: StoreEvents,
        restored: NearbySaved?, save: @escaping @MainActor (NearbySaved) -> Void
    ) -> some View {
        NearbyCover(
            model: NearbyModel(route: route, deps: deps, router: router, events: events, restored: restored, save: save),
            starts: true)
    }
}

/// The Nearby cover: one screen per phase, the type-a-place sheet over it.
/// The search stops when the cover goes, however it goes.
struct NearbyCover: View {
    @State var model: NearbyModel
    /// False for a fixture that brought the model to its phase already.
    let starts: Bool
    @Environment(WSIEHaptics.self) private var haptics: WSIEHaptics?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        screen
            .behindPresentation(model.sheet != nil)
            .sheet(item: $model.sheet) { _ in
                NearbyTypePlace(model: model)
                    .presentationDetents([.medium, .large])
                    .wsieSheetChrome()
            }
            .task {
                guard starts else { return }
                await model.start()
            }
            .onDisappear { model.cancelSearch() }
            .onChange(of: model.errorKey, initial: true) { _, key in
                if key != nil { haptics?.play(.errorShown) }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await model.becameActive() } }
            }
    }

    @ViewBuilder private var screen: some View {
        switch model.phase {
        case let .asking(need):
            NearbyStateScreen(model: model, kind: .asking(need))
        case let .searching(previous: .results(results)?):
            NearbyResultsScreen(model: model, results: results)
        case .searching:
            NearbyLoadingScreen(model: model)
        case let .shown(.results(results)):
            NearbyResultsScreen(model: model, results: results)
        case let .shown(state):
            NearbyStateScreen(model: model, kind: .shown(state))
        }
    }
}
