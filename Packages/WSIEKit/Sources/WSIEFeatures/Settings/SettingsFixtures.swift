#if DEBUG
import DishEngine
import SwiftUI
import WSIEData

/// Settings' named states (docs/app-spec.md, 4.2). Each writes its settings
/// to the fixture store, loads the model, brings it to its state, checks
/// it, and shows it in its sheet over Decide.
enum SettingsFixtures {
    /// Two presets the catalogue offers. Owner: branch D.
    static let presets = ["vegetarian", "gluten_free"]
    /// A stored custom entry the engine cuts into two recognised results
    /// (engine-spec, "Custom free-text entries", step 3.5).
    static let custom = ["allergic to peanuts and tree nuts"]
    static let customChecks: [EntryCheck] = [.recognised(term: "peanuts"), .recognised(term: "tree nuts")]
    /// A stored preset id the catalogue does not offer; its fixture fails
    /// if the catalogue ever adds it.
    static let retired = "paleo"

    struct WipeFailed: Error {}
    struct SwitchNotSaved: Error {}

    static let all: [FeatureFixture] = [
        settings("settings-home", wanted: "settings, the presets, data sharing on", change: { _ in }, reached: {
            $0.confirming == nil && $0.failure == nil && $0.restrictions.presets == presets && $0.telemetryEnabled
        }),
        restrictions("settings-restrictions", wanted: "restrictions, presets on, one custom entry recognised",
                     typed: "", reached: { model in
            model.settings == RestrictionSettings(presets: presets, custom: custom) && model.typedEntry == .empty
                && custom.flatMap { model.parts($0).map(\.check) } == customChecks
        }),
        restrictions("settings-restrictions-not-recognised", wanted: "typed entry, one part recognised, one not",
                     typed: "peanuts, durian", reached: {
            guard case let .accepted(parts) = $0.typedEntry else { return false }
            return parts.contains { if case .recognised = $0.check { true } else { false } }
                && parts.contains { if case .notRecognised = $0.check { true } else { false } }
        }),
        settings("settings-reset-confirm", wanted: "reset taste, confirm", change: {
            $0.confirming = .resetTaste
        }, reached: { $0.confirming == .resetTaste }),
        settings("settings-whats-shared", wanted: "what's shared", change: {
            $0.showingShared = true
        }, reached: { $0.showingShared && $0.confirming == nil }),
        settings("settings-acknowledgements", wanted: "acknowledgements sheet", change: {
            $0.sheet = .acknowledgements
        }, reached: { $0.sheet == .acknowledgements }),
        settings("settings-delete-confirm", wanted: "delete everything, confirm", change: {
            $0.confirming = .deleteEverything
        }, reached: { $0.confirming == .deleteEverything }),
        deleteFailed(),
        settings("settings-load-failed", wanted: "settings could not load", loads: false, change: {
            // No fixture store fails a read; the model's state after one.
            $0.failure = .load
        }, reached: { !$0.loaded && $0.failure == .load }),
        dataSwitchFailed("settings-data-switch-off-failed", wanted: "data switch off, not saved", turningOn: false),
        dataSwitchFailed("settings-data-switch-on-failed", wanted: "data switch on failed", turningOn: true),
        restrictions("settings-restrictions-first-launch", wanted: "restrictions from the first-launch card",
                     entry: .firstLaunch, stored: RestrictionSettings(), typed: "", reached: {
            $0.entry == .firstLaunch && $0.settings == RestrictionSettings()
        }),
        restrictions("settings-restrictions-rejected", wanted: "typed entry rejected", typed: "ox", reached: {
            $0.typedEntry == .rejected
        }),
        restrictions("settings-restrictions-load-failed", wanted: "restrictions could not load", loads: false,
                     typed: "", change: {
            // No fixture store fails a read; the model's state after one.
            $0.loadFailed = true
        }, reached: { !$0.loaded && $0.loadFailed }),
        restrictions("settings-restrictions-retired", wanted: "a stored preset the catalogue no longer offers",
                     stored: RestrictionSettings(presets: presets + [retired], custom: custom), typed: "", reached: {
            $0.retiredPresets == [retired] && $0.settings.presets == presets + [retired]
        }),
    ]

    /// Fixture dependencies with `stored` saved and data sharing as
    /// `sharing`. The first-launch card is unanswered only for the sheet
    /// it opens.
    private static func store(_ stored: RestrictionSettings, sharing: Bool = true,
                              introDone: Bool = true) throws -> FeatureDependencies {
        var parts = FixtureParts()
        parts.introDone = introDone
        let deps = try FeatureDependencies.fixture(parts)
        try deps.store.restrictions.save(stored)
        try deps.store.settings.setTelemetryEnabled(sharing)
        return deps
    }

    /// A Settings fixture over `shell`, or a fixture shell. Labels only, no
    /// trailing closures.
    private static func settings(
        _ name: String,
        wanted: String,
        loads: Bool = true,
        sharing: Bool = true,
        shell makeShell: @escaping @MainActor (FeatureDependencies) -> AppShell = { AppShell(fixture: $0) },
        hooks: @escaping @MainActor (AppShell) -> ShellHooks = { $0.hooks },
        change: @escaping @MainActor (SettingsModel) async -> Void,
        reached: @escaping (SettingsModel) -> Bool
    ) -> FeatureFixture {
        FeatureFixture(name) {
            let shell = makeShell(try store(RestrictionSettings(presets: presets), sharing: sharing))
            let model = SettingsModel(deps: shell.deps, router: shell.router, events: shell.events, env: hooks(shell))
            if loads { model.load() }
            await change(model)
            guard reached(model) else { throw FixtureMissedState(wanted: wanted, got: model.stateName) }
            shell.present(.settings, fixture: SettingsSheetView(model: model, loads: false))
            return AnyView(RootScene(shell: shell))
        }
    }

    /// "Delete everything" whose wipe throws: Settings says nothing was
    /// removed (docs/app-spec.md, 3.2, `.nothingRemoved`).
    private static func deleteFailed() -> FeatureFixture {
        settings("settings-delete-failed", wanted: "delete failed, nothing was removed", shell: { deps in
            AppShell(deps: deps, stopSending: {}, resumeSending: {}, rebuildAfterWipe: { old in old },
                     wipe: { _ in throw WipeFailed() })
        }, change: { model in
            model.confirming = .deleteEverything
            await model.confirmTapped()
        }, reached: { $0.confirming == nil && $0.failure == .deleteNothingRemoved })
    }

    /// The data switch tapped with a shell whose change throws: after
    /// "off" sending stopped but the choice may not last; after "on"
    /// nothing changed (docs/app-spec.md, 3.2).
    private static func dataSwitchFailed(_ name: String, wanted: String, turningOn: Bool) -> FeatureFixture {
        settings(name, wanted: wanted, sharing: !turningOn, hooks: { shell in
            ShellHooks(deleteEverything: shell.hooks.deleteEverything,
                       setTelemetryEnabled: { _ in throw SwitchNotSaved() })
        }, change: { model in
            await model.setTelemetry(turningOn)
        }, reached: {
            !$0.telemetryEnabled && $0.failure == (turningOn ? .dataSwitchOn : .dataSwitchOffNotSaved)
        })
    }

    /// A Restrictions fixture. Labels only, no trailing closures.
    private static func restrictions(
        _ name: String,
        wanted: String,
        entry: RestrictionsEntry = .settings,
        stored: RestrictionSettings = RestrictionSettings(presets: presets, custom: custom),
        loads: Bool = true,
        typed: String,
        change: @escaping (RestrictionsModel) -> Void = { _ in },
        reached: @escaping (RestrictionsModel) -> Bool
    ) -> FeatureFixture {
        FeatureFixture(name) {
            let shell = AppShell(fixture: try store(stored, introDone: entry != .firstLaunch))
            let model = RestrictionsModel(entry: entry, deps: shell.deps, router: shell.router, events: shell.events)
            if loads { model.load() }
            model.typed = typed
            change(model)
            guard reached(model) else { throw FixtureMissedState(wanted: wanted, got: model.stateName) }
            shell.present(.restrictions(entry), fixture: RestrictionsSheet(model: model, loads: false))
            return AnyView(RootScene(shell: shell))
        }
    }
}
#endif
