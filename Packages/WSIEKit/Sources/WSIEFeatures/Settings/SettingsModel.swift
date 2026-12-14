import DishEngine
import Observation

/// A destructive Settings action waiting for its confirmation.
enum SettingsConfirmation: Hashable {
    case resetTaste
    case deleteEverything
}

/// The Settings sheet's model (docs/app-spec.md, 2.2). Phase 8 placeholder
/// (owner: branch D, which replaces the bodies).
@Observable
final class SettingsModel {
    var restrictions = RestrictionSettings()
    var telemetryEnabled = false
    var confirming: SettingsConfirmation?
    var sheet: SettingsSheet?
    let deps: FeatureDependencies
    let router: AppRouter
    let events: StoreEvents
    let env: ShellHooks

    init(deps: FeatureDependencies, router: AppRouter, events: StoreEvents, env: ShellHooks) {
        self.deps = deps
        self.router = router
        self.events = events
        self.env = env
    }

    func load() throws {
        restrictions = try deps.store.restrictions.load()
        telemetryEnabled = try deps.store.settings.telemetryEnabled()
    }

    func confirm() throws {
        switch confirming {
        case .resetTaste:
            try deps.store.resetTaste()
            events.tasteErased += 1
        case .deleteEverything:
            try deps.store.deleteEverything()
            events.tasteErased += 1
            events.restrictionsChanged += 1
            events.mealsChanged += 1
            env.rebuildAfterWipe()
        case nil:
            break
        }
        confirming = nil
    }

    /// The heading the placeholder shows.
    var stateName: String {
        switch confirming {
        case .resetTaste: "reset taste, confirm"
        case .deleteEverything: "delete everything, confirm"
        case nil:
            "settings, \(restrictions.presets.count) presets, data sharing \(telemetryEnabled ? "on" : "off")"
        }
    }
}

/// The Restrictions sheet's model (docs/app-spec.md, 2.2). Phase 8
/// placeholder (owner: branch D).
@Observable
final class RestrictionsModel {
    var settings = RestrictionSettings()
    /// The custom entry as typed, checked live.
    var typed = ""
    let entry: RestrictionsEntry
    let deps: FeatureDependencies
    let router: AppRouter
    let events: StoreEvents

    init(entry: RestrictionsEntry, deps: FeatureDependencies, router: AppRouter, events: StoreEvents) {
        self.entry = entry
        self.deps = deps
        self.router = router
        self.events = events
    }

    func load() throws {
        settings = try deps.store.restrictions.load()
    }

    /// `typed`, split and checked by the engine. The engine answers a field
    /// with nothing to read (empty, or only spaces) with one rejected part
    /// with no text, which is no part to show.
    var parts: [EntryPart] { deps.engine.checkEntry(typed).filter { !$0.text.isEmpty } }

    /// The heading the placeholder shows.
    var stateName: String {
        let checked = parts
        guard !checked.isEmpty else { return "restrictions, \(settings.presets.count) presets" }
        var recognised = 0, missed = 0, rejected = 0
        for part in checked {
            switch part.check {
            case .recognised: recognised += 1
            case .notRecognised: missed += 1
            case .rejected: rejected += 1
            }
        }
        return "restrictions, entry: \(recognised) recognised, \(missed) not recognised, \(rejected) rejected"
    }
}
