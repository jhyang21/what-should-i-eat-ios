import SwiftUI
import WSIEDesign

/// Meals' seam: the only Meals code the shell calls (docs/app-spec.md,
/// 3.2). Branch C replaces the bodies; the signature is the contract.
enum MealsArea {
    static func sheet(deps: FeatureDependencies, router: AppRouter, events: StoreEvents) -> some View {
        MealsSheet(model: MealsModel(deps: deps, router: router, events: events), loads: true)
    }
}

/// Phase 8 placeholder for the Meals sheet.
struct MealsSheet: View {
    @State var model: MealsModel
    /// False for a fixture that loaded the model already.
    let loads: Bool

    var body: some View {
        PlaceholderScreen(heading: model.stateName, readyID: readyID) {
            switch model.segment {
            case .saved: WSIESecondaryButton("History") { model.segment = .history }
            case .history: WSIESecondaryButton("Saved") { model.segment = .saved }
            }
            WSIETextButton("Close") { model.router.dismissSheet() }
                .accessibilityIdentifier(MealsID.close)
        }
        .task(id: model.events.mealsChanged) {
            guard loads else { return }
            // Branch C shows a load failure; the placeholder keeps the
            // empty lists.
            try? model.load()
            await model.lookUpPlaces()
        }
    }

    private var readyID: String {
        switch model.segment {
        case .saved: MealsID.saved
        case .history: MealsID.history
        }
    }
}
