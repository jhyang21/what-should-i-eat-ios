import SwiftUI
import WSIEDesign

/// Decide's seam: the only Decide code the shell calls (docs/app-spec.md,
/// 3.2). Branch A replaces the bodies; the signatures are the contract.
enum DecideArea {
    /// The live Decide model, on the home screen. `readEpoch` gives the
    /// epoch its snapshot saves go under (app-spec 2.5, "Epoch").
    static func makeModel(
        deps: FeatureDependencies, router: AppRouter, events: StoreEvents, readEpoch: @escaping SnapshotEpochReader
    ) -> DecideModel {
        DecideModel(deps: deps, router: router, events: events, readEpoch: readEpoch, state: DecideModel.homeState(deps))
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
            case let .home(firstLaunch):
                if firstLaunch {
                    WSIESecondaryButton("Set restrictions") { model.router.present(.restrictions(.firstLaunch)) }
                    WSIETextButton("Nothing to avoid") { model.dismissIntro() }
                }
                WSIEPrimaryButton("Help me choose") { model.helpMeChoose() }
                WSIESecondaryButton("Just tell me") { model.justTellMe() }
                    .accessibilityIdentifier(DecideID.justTellMe)
            case .asking:
                WSIESecondaryButton("Just tell me") { model.justTellMe() }
                WSIETextButton("Start over") { model.startOver() }
            case .revealed:
                WSIEPrimaryButton("I'm having this") { model.havingThis() }
                    .accessibilityIdentifier(DecideID.havingThis)
                WSIETextButton("Start over") { model.startOver() }
            case .noDishes:
                WSIESecondaryButton("Restrictions") { model.router.present(.restrictions(.noDishes)) }
                WSIETextButton("Start over") { model.startOver() }
            }
            WSIETextButton("Meals") { model.router.present(.meals) }
                .accessibilityIdentifier(DecideID.meals)
            WSIETextButton("Settings") { model.router.present(.settings) }
                .accessibilityIdentifier(DecideID.settings)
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
