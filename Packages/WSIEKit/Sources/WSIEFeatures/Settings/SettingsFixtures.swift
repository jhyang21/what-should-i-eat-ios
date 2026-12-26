#if DEBUG
import DishEngine
import Foundation
import SwiftUI
import WSIEData

/// Settings' named states (docs/app-spec.md, 4.2). Each writes its settings
/// to the fixture store, loads the model, brings it to its state, checks
/// it, and shows it in its sheet over Decide. A failure comes from the
/// store's fault hook, never from the model (docs/app-spec.md, 4.1).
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
    /// Stand-ins, so the links show whatever the store's files hold.
    static let links = SettingsLinks(privacyPolicy: URL(string: "https://example.com/privacy"),
                                     support: URL(string: "https://example.com/support"))

    static let all: [FeatureFixture] = [
        settings("settings-home", wanted: "settings, the presets, data sharing on", change: { _ in }, reached: {
            $0.confirming == nil && $0.failure == nil && $0.restrictions.presets == presets && $0.telemetryEnabled
        }),
        settings("settings-sharing-off", wanted: "settings, data sharing off", sharing: false, change: { _ in },
                 reached: { $0.loaded && $0.confirming == nil && $0.failure == nil && !$0.telemetryEnabled }),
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
        // The wipe throws: nothing was removed (docs/app-spec.md, 3.2).
        settings("settings-delete-failed", wanted: "delete failed, nothing was removed", change: {
            $0.confirming = .deleteEverything
            $0.deps.store.faults?.arm(.write)
            await $0.confirmTapped()
        }, reached: { $0.confirming == nil && $0.failure == .deleteNothingRemoved }),
        settings("settings-load-failed", wanted: "settings could not load", readFails: true, change: { _ in },
                 reached: { !$0.loaded && $0.failure == .load }),
        // The save of "on" throws: sharing stays off (docs/app-spec.md, 2.1,
        // "The data-sharing switch").
        settings("settings-data-switch-on-failed", wanted: "data switch on failed", sharing: false, change: {
            $0.deps.store.faults?.arm(.write)
            await $0.setTelemetry(true)
        }, reached: { !$0.telemetryEnabled && $0.failure == .dataSwitchOn }),
        restrictions("settings-restrictions-first-launch", wanted: "restrictions from the first-launch card",
                     entry: .firstLaunch, stored: RestrictionSettings(), typed: "", reached: {
            $0.entry == .firstLaunch && $0.settings == RestrictionSettings()
        }),
        restrictions("settings-restrictions-rejected", wanted: "typed entry rejected", typed: "ox", reached: {
            $0.typedEntry == .rejected
        }),
        restrictions("settings-restrictions-load-failed", wanted: "restrictions could not load", readFails: true,
                     typed: "", reached: { !$0.loaded && $0.loadFailed }),
        restrictions("settings-restrictions-retired", wanted: "a stored preset the catalogue no longer offers",
                     stored: RestrictionSettings(presets: presets + [retired], custom: custom), typed: "", reached: {
            $0.retiredPresets == [retired] && $0.settings.presets == presets + [retired]
        }),
    ]

    /// Fixture dependencies with `stored` saved and data sharing as
    /// `sharing`. The first-launch card is unanswered only for the sheet
    /// it opens. `asksYelp` is the value the app ships
    /// (docs/app-spec.md, 2.1; `scripts/tests/test_yelp_switch.py`).
    private static func store(_ stored: RestrictionSettings, sharing: Bool = true,
                              introDone: Bool = true) throws -> FeatureDependencies {
        var parts = FixtureParts()
        parts.introDone = introDone
        parts.asksYelp = false
        let deps = try FeatureDependencies.fixture(parts)
        try deps.store.restrictions.save(stored)
        try deps.store.settings.setTelemetryEnabled(sharing)
        return deps
    }

    /// A Settings fixture; with `readFails`, the store throws on the
    /// model's read, once, so "Try again" loads. Labels only, no trailing
    /// closures.
    private static func settings(
        _ name: String,
        wanted: String,
        readFails: Bool = false,
        sharing: Bool = true,
        change: @escaping @MainActor (SettingsModel) async -> Void,
        reached: @escaping (SettingsModel) -> Bool
    ) -> FeatureFixture {
        FeatureFixture(name) {
            let shell = AppShell(fixture: try store(RestrictionSettings(presets: presets), sharing: sharing))
            let model = SettingsModel(deps: shell.deps, router: shell.router, events: shell.events, env: shell.hooks,
                                      links: links)
            if readFails { shell.deps.store.faults?.arm(.read, code: .ioError) }
            model.load()
            await change(model)
            guard reached(model) else { throw FixtureMissedState(wanted: wanted, got: model.stateName) }
            shell.present(.settings, fixture: SettingsSheetView(model: model, loads: false))
            return AnyView(RootScene(shell: shell))
        }
    }

    /// A Restrictions fixture; `readFails` as above. Labels only, no
    /// trailing closures.
    private static func restrictions(
        _ name: String,
        wanted: String,
        entry: RestrictionsEntry = .settings,
        stored: RestrictionSettings = RestrictionSettings(presets: presets, custom: custom),
        readFails: Bool = false,
        typed: String,
        reached: @escaping (RestrictionsModel) -> Bool
    ) -> FeatureFixture {
        FeatureFixture(name) {
            let shell = AppShell(fixture: try store(stored, introDone: entry != .firstLaunch))
            let model = RestrictionsModel(entry: entry, deps: shell.deps, router: shell.router, events: shell.events)
            if readFails { shell.deps.store.faults?.arm(.read, code: .ioError) }
            model.load()
            model.typed = typed
            guard reached(model) else { throw FixtureMissedState(wanted: wanted, got: model.stateName) }
            shell.present(.restrictions(entry), fixture: RestrictionsSheet(model: model, loads: false))
            return AnyView(RootScene(shell: shell))
        }
    }
}
#endif
