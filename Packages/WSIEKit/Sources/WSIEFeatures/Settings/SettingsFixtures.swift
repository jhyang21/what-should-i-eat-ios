#if DEBUG
import DishEngine
import SwiftUI

/// Settings' named states (docs/app-spec.md, 4.2). Each writes its settings
/// to the fixture store, loads the model, checks it, and shows it in its
/// sheet over Decide.
enum SettingsFixtures {
    /// Two presets the catalogue offers. Owner: branch D.
    static let presets = ["vegetarian", "gluten_free"]

    static let all: [FeatureFixture] = [
        settings("settings-home", wanted: "settings, the presets, data sharing on", change: { _ in }, reached: {
            $0.confirming == nil && $0.restrictions.presets == presets && $0.telemetryEnabled
        }),
        restrictions("settings-restrictions", wanted: "restrictions, presets on", typed: "", reached: {
            $0.settings.presets == presets && $0.parts.isEmpty
        }),
        restrictions("settings-restrictions-not-recognised", wanted: "entry with a part not recognised",
                     typed: "durian, PB&J", reached: {
            $0.parts.contains { if case .notRecognised = $0.check { true } else { false } }
        }),
        settings("settings-reset-confirm", wanted: "reset taste, confirm", change: {
            $0.confirming = .resetTaste
        }, reached: { $0.confirming == .resetTaste }),
        settings("settings-acknowledgements", wanted: "acknowledgements sheet", change: {
            $0.sheet = .acknowledgements
        }, reached: { $0.sheet == .acknowledgements }),
    ]

    /// Fixture dependencies with `presets` saved and data sharing on.
    private static func presetStore() throws -> FeatureDependencies {
        let deps = try FeatureDependencies.fixture()
        try deps.store.restrictions.save(RestrictionSettings(presets: presets))
        try deps.store.settings.setTelemetryEnabled(true)
        return deps
    }

    /// A Settings fixture. Labels only, no trailing closures.
    private static func settings(
        _ name: String,
        wanted: String,
        change: @escaping (SettingsModel) -> Void,
        reached: @escaping (SettingsModel) -> Bool
    ) -> FeatureFixture {
        FeatureFixture(name) {
            let shell = AppShell(fixture: try presetStore())
            let model = SettingsModel(deps: shell.deps, router: shell.router, events: shell.events, env: shell.hooks)
            try model.load()
            change(model)
            guard reached(model) else { throw FixtureMissedState(wanted: wanted, got: model.stateName) }
            shell.present(.settings, fixture: SettingsSheetView(model: model, loads: false))
            return AnyView(RootScene(shell: shell))
        }
    }

    /// A Restrictions fixture. Labels only, no trailing closures.
    private static func restrictions(
        _ name: String,
        wanted: String,
        typed: String,
        reached: @escaping (RestrictionsModel) -> Bool
    ) -> FeatureFixture {
        FeatureFixture(name) {
            let shell = AppShell(fixture: try presetStore())
            let model = RestrictionsModel(entry: .settings, deps: shell.deps, router: shell.router, events: shell.events)
            try model.load()
            model.typed = typed
            guard reached(model) else { throw FixtureMissedState(wanted: wanted, got: model.stateName) }
            shell.present(.restrictions(.settings), fixture: RestrictionsSheet(model: model, loads: false))
            return AnyView(RootScene(shell: shell))
        }
    }
}
#endif
