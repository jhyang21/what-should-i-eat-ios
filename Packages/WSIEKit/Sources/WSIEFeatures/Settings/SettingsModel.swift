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
    /// Starting a new confirmation clears the last failure.
    var confirming: SettingsConfirmation? {
        didSet { if confirming != nil { deleteFailed = false } }
    }
    /// "Delete everything" threw before it removed anything
    /// (`WipeOutcome.nothingRemoved`); Settings says so until the next
    /// confirmation starts.
    var deleteFailed = false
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

    func confirm() async throws {
        switch confirming {
        case .resetTaste:
            try deps.store.resetTaste()
            events.tasteErased += 1
            confirming = nil
        case .deleteEverything:
            // Off the confirmation before the await, so a second tap on
            // Confirm cannot start a second wipe while this one waits for
            // sending to stop. The shell bumps the store events and, if the
            // rebuild fails, takes the root with the restart screen.
            confirming = nil
            deleteFailed = await env.deleteEverything() == .nothingRemoved
        case nil:
            break
        }
    }

    /// The heading the placeholder shows.
    var stateName: String {
        switch confirming {
        case .resetTaste: "reset taste, confirm"
        case .deleteEverything: "delete everything, confirm"
        case nil where deleteFailed:
            "delete failed, nothing was removed"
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
