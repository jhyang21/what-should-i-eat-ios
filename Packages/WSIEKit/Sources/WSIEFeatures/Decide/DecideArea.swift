import SwiftUI
import WSIEDesign

/// Decide's seam: the only Decide code the shell calls (docs/app-spec.md,
/// 3.2). Branch A replaces the bodies; the signatures are the contract.
enum DecideArea {
    /// The live Decide model, on the home screen.
    static func makeModel(deps: FeatureDependencies, router: AppRouter, events: StoreEvents) -> DecideModel {
        // G5: `firstLaunch` comes from the data layer's intro flag once PR 1
        // lands it; until then every launch opens on the plain home.
        DecideModel(deps: deps, router: router, events: events, state: .home(firstLaunch: false))
    }

    static func root(model: DecideModel) -> some View {
        DecideRootView(model: model)
    }
}

/// Phase 8 placeholder for every Decide screen.
struct DecideRootView: View {
    let model: DecideModel

    var body: some View {
        PlaceholderScreen(heading: model.stateName, readyID: readyID) {
            switch model.state {
            case .home:
                WSIEPrimaryButton("Help me choose") { model.helpMeChoose() }
                WSIESecondaryButton("Just tell me") { model.justTellMe() }
            case .asking:
                WSIESecondaryButton("Just tell me") { model.justTellMe() }
                WSIETextButton("Start over") { model.startOver() }
            case .revealed:
                WSIEPrimaryButton("I'm having this") { model.havingThis() }
                WSIETextButton("Start over") { model.startOver() }
            case .noDishes:
                WSIESecondaryButton("Restrictions") { model.router.present(.restrictions(.noDishes)) }
                WSIETextButton("Start over") { model.startOver() }
            }
            WSIETextButton("Meals") { model.router.present(.meals) }
            WSIETextButton("Settings") { model.router.present(.settings) }
        }
    }

    private var readyID: String {
        switch model.state {
        case let .home(firstLaunch): firstLaunch ? DecideID.firstLaunch : DecideID.home
        case .asking: DecideID.question
        case .revealed: DecideID.reveal
        case .noDishes: DecideID.noDishes
        }
    }
}
