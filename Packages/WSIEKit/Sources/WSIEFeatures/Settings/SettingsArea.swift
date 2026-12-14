import SwiftUI
import WSIEDesign

/// Settings' seam: the only Settings code the shell calls
/// (docs/app-spec.md, 3.2). Branch D replaces the bodies; the signatures
/// are the contract.
enum SettingsArea {
    static func sheet(deps: FeatureDependencies, router: AppRouter, events: StoreEvents, env: ShellHooks) -> some View {
        SettingsSheetView(model: SettingsModel(deps: deps, router: router, events: events, env: env), loads: true)
    }

    static func restrictions(entry: RestrictionsEntry, deps: FeatureDependencies, router: AppRouter,
                             events: StoreEvents) -> some View {
        RestrictionsSheet(model: RestrictionsModel(entry: entry, deps: deps, router: router, events: events), loads: true)
    }
}

/// Phase 8 placeholder for the Settings sheet.
struct SettingsSheetView: View {
    @State var model: SettingsModel
    /// False for a fixture that loaded the model already.
    let loads: Bool

    var body: some View {
        PlaceholderScreen(heading: model.stateName, readyID: model.confirming == nil ? SettingsID.home : SettingsID.confirm) {
            if model.confirming == nil {
                WSIESecondaryButton("Restrictions") { model.router.present(.restrictions(.settings)) }
                WSIESecondaryButton("Reset taste") { model.confirming = .resetTaste }
                WSIESecondaryButton("Delete everything") { model.confirming = .deleteEverything }
                WSIETextButton("Acknowledgements") { model.sheet = .acknowledgements }
                WSIETextButton("Close") { model.router.dismissSheet() }
            } else {
                // Branch D shows a store failure; the placeholder stays on
                // the confirmation.
                WSIEPrimaryButton("Confirm") { Task { try? await model.confirm() } }
                WSIETextButton("Cancel") { model.confirming = nil }
            }
        }
        .behindPresentation(model.sheet != nil)
        .sheet(item: $model.sheet) { _ in
            AcknowledgementsView(model: model)
                .wsieSheetChrome()
        }
        .task {
            guard loads else { return }
            try? model.load()
        }
    }
}

/// Phase 8 placeholder for Acknowledgements.
struct AcknowledgementsView: View {
    let model: SettingsModel

    var body: some View {
        PlaceholderScreen(heading: "acknowledgements", readyID: SettingsID.acknowledgements) {
            WSIETextButton("Close") { model.sheet = nil }
        }
    }
}

/// Phase 8 placeholder for the Restrictions sheet.
struct RestrictionsSheet: View {
    @State var model: RestrictionsModel
    /// False for a fixture that loaded the model already.
    let loads: Bool

    var body: some View {
        PlaceholderScreen(heading: model.stateName, readyID: SettingsID.restrictions) {
            WSIETextButton("Close") { model.router.dismissSheet() }
        }
        .task {
            guard loads else { return }
            try? model.load()
        }
    }
}
