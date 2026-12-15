import DishCatalogue
import DishEngine
import Observation

/// A destructive Settings action waiting for its confirmation.
enum SettingsConfirmation: Hashable {
    case resetTaste
    case deleteEverything
}

/// A Settings action that did not go through. Settings says so until a
/// new confirmation starts; a data switch failure also goes on the
/// switch's next change.
enum SettingsFailure: Hashable {
    /// The store could not be read, so Settings shows nothing it would
    /// have to guess.
    case load
    case resetTaste
    /// Turning sharing off threw after the shell stopped sending: sharing
    /// is off for this launch, but the next launch reads the stored "on".
    /// Settings offers "Try again", which saves "off" again.
    case dataSwitchOffNotSaved
    /// Turning sharing on threw; nothing changed.
    case dataSwitchOn
    /// `WipeOutcome.nothingRemoved`: the wipe threw inside its one
    /// transaction.
    case deleteNothingRemoved

    /// Shows under the data switch, not at the top. The switch's next
    /// change or a new confirmation clears it.
    var isDataSwitch: Bool { self == .dataSwitchOffNotSaved || self == .dataSwitchOn }
}

/// The Settings sheet's model (docs/app-spec.md, 2.2): the restrictions
/// summary, Reset taste, the data switch, Delete everything and
/// Acknowledgements.
@Observable
final class SettingsModel {
    var restrictions = RestrictionSettings()
    var telemetryEnabled = false
    /// False until `load()` reads the store; nothing that shows a stored
    /// value appears before then.
    var loaded = false
    /// Starting a new confirmation clears the last failure.
    var confirming: SettingsConfirmation? {
        didSet { if confirming != nil { failure = nil } }
    }
    var failure: SettingsFailure? {
        didSet { if failure != nil { failureCount += 1 } }
    }
    /// One more each time a failure is recorded, a repeat of the same one
    /// included, so the view speaks every failure (`WSIEAnnounce`).
    private(set) var failureCount = 0
    var sheet: SettingsSheet?
    /// The "What's shared" list is showing in place of Settings.
    var showingShared = false
    /// The value a change to the data switch is under way to; nil when none
    /// is. A tap meanwhile is ignored.
    private var switchingTo: Bool?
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

    /// "Delete everything" threw before it removed anything; Settings says
    /// so until the next confirmation starts.
    var deleteFailed: Bool { failure == .deleteNothingRemoved }

    /// The last read threw. Before `load()` runs this is false, so Settings
    /// never shows a read error it has not had.
    var loadFailed: Bool { failure == .load }

    /// Reads the restrictions and the data switch. A failed read leaves
    /// `loaded` false and says so; "Try again" calls this again.
    func load() {
        do {
            restrictions = try deps.store.restrictions.load()
            telemetryEnabled = try deps.store.settings.telemetryEnabled()
            loaded = true
            if failure == .load { failure = nil }
        } catch {
            loaded = false
            failure = .load
        }
    }

    /// The active restrictions in one line: preset labels in the order
    /// they were chosen, then the custom entries as typed. A stored preset
    /// id the catalogue no longer has shows as its id; the engine still
    /// applies it (unknown presets fail closed).
    var restrictionSummary: String? {
        let labels = Dictionary(
            deps.catalogue.vocabulary.restrictions.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
        let names = restrictions.presets.map { labels[$0] ?? $0 } + restrictions.custom
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    func openRestrictions() {
        router.present(.restrictions(.settings))
    }

    func close() {
        router.dismissSheet()
    }

    /// What the data switch shows: the value it is under way to, then what
    /// is true. After a failed "on" it springs back to off.
    var switchShowsOn: Bool { switchingTo ?? telemetryEnabled }

    /// Turns sharing usage data on or off through the shell, which owns
    /// the live sender and the stored choice (docs/app-spec.md, 3.2). The
    /// switch then shows what is true now: off after a failed "off", since
    /// the shell stopped sending first; off again after a failed "on". It
    /// clears only its own last failure: a delete or reset failure stays
    /// until the next confirmation starts.
    func setTelemetry(_ on: Bool) async {
        guard switchingTo == nil else { return }
        switchingTo = on
        defer { switchingTo = nil }
        if failure?.isDataSwitch == true { failure = nil }
        do {
            try await env.setTelemetryEnabled(on)
            telemetryEnabled = on
        } catch {
            if !on { telemetryEnabled = false }
            failure = on ? .dataSwitchOn : .dataSwitchOffNotSaved
        }
    }

    /// What Confirm runs. A failure leaves the confirmation and says so.
    func confirmTapped() async {
        let action = confirming
        do {
            try await confirm()
        } catch {
            confirming = nil
            if action == .resetTaste { failure = .resetTaste }
        }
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
            if await env.deleteEverything() == .nothingRemoved { failure = .deleteNothingRemoved }
        case nil:
            break
        }
    }

    /// The state a fixture checks and a failed one names.
    var stateName: String {
        if showingShared { return "what's shared" }
        return switch confirming {
        case .resetTaste: "reset taste, confirm"
        case .deleteEverything: "delete everything, confirm"
        case nil:
            switch failure {
            case .load: "settings could not load"
            case .resetTaste: "reset taste failed"
            case .dataSwitchOffNotSaved: "data switch off, not saved"
            case .dataSwitchOn: "data switch on failed"
            case .deleteNothingRemoved: "delete failed, nothing was removed"
            case nil:
                "settings, \(restrictions.presets.count) presets, data sharing \(telemetryEnabled ? "on" : "off")"
            }
        }
    }
}

/// What the Restrictions sheet's field holds, as the engine checked it
/// (engine-spec, "Custom free-text entries", step 7).
enum TypedEntry: Equatable {
    /// Nothing to read: empty, or only spaces.
    case empty
    /// Every result is under the length floors. Refused at input.
    case rejected
    /// At least one result is active; `parts` shows each.
    case accepted([EntryPart])
}

/// The Restrictions sheet's model (docs/app-spec.md, 2.2): preset switches
/// from `catalogue.vocabulary.restrictions`, custom entries checked live
/// with `engine.checkEntry(_:)`, save and cancel.
@Observable
final class RestrictionsModel {
    /// The restrictions as edited; stored only by `save()`.
    var settings = RestrictionSettings()
    /// The custom entry as typed, checked live.
    var typed = ""
    /// False until `load()` reads the store. Save stays hidden until then,
    /// so a failed read can never save an empty list over the person's
    /// restrictions.
    var loaded = false
    var loadFailed = false {
        didSet { if loadFailed { failureCount += 1 } }
    }
    /// The last save threw; the store kept what it had (one transaction).
    private(set) var saveFailed = false {
        didSet { if saveFailed { failureCount += 1 } }
    }
    /// One more each time a read or a save fails, a repeat included, so
    /// the view speaks every failure (`WSIEAnnounce`).
    private(set) var failureCount = 0
    let entry: RestrictionsEntry
    let deps: FeatureDependencies
    let router: AppRouter
    let events: StoreEvents
    /// Answers the first-launch card (`settings.setIntroDone()`); a test
    /// passes one that throws.
    let answerIntro: () throws -> Void

    init(entry: RestrictionsEntry, deps: FeatureDependencies, router: AppRouter, events: StoreEvents,
         answerIntro: (() throws -> Void)? = nil) {
        self.entry = entry
        self.deps = deps
        self.router = router
        self.events = events
        let store = deps.store
        self.answerIntro = answerIntro ?? { try store.settings.setIntroDone() }
    }

    func load() {
        do {
            settings = try deps.store.restrictions.load()
            loaded = true
            loadFailed = false
        } catch {
            loaded = false
            loadFailed = true
        }
    }

    /// The presets the catalogue offers, in its order.
    var presets: [Restriction] { deps.catalogue.vocabulary.restrictions }

    func isOn(_ preset: Restriction) -> Bool {
        settings.presets.contains(preset.id)
    }

    /// Stored preset ids the catalogue no longer offers, in stored order.
    /// Each stays in force (the engine fails closed on it and shows no
    /// dish) until the person removes it here; nothing drops one silently,
    /// since that would loosen a diet filter.
    var retiredPresets: [String] {
        let offered = Set(presets.map(\.id))
        return settings.presets.filter { !offered.contains($0) }
    }

    /// Adds or removes one preset. Every other stored id stays where it
    /// is, a retired one included.
    func toggle(_ preset: Restriction) {
        if let index = settings.presets.firstIndex(of: preset.id) {
            settings.presets.remove(at: index)
        } else {
            settings.presets.append(preset.id)
        }
    }

    /// Takes a retired preset out; the person's act, never the app's.
    func remove(retired id: String) {
        settings.presets.removeAll { $0 == id }
    }

    /// The results of `text` the screen shows. The engine answers text
    /// with nothing to read with one rejected part with no text, which is
    /// no part to show.
    func parts(_ text: String) -> [EntryPart] {
        deps.engine.checkEntry(text).filter { !$0.text.isEmpty }
    }

    /// `typed`, checked.
    var typedEntry: TypedEntry {
        let checked = parts(typed)
        if checked.isEmpty { return .empty }
        if checked.allSatisfy({ $0.check == .rejected }) { return .rejected }
        return .accepted(checked)
    }

    /// Adds `typed` to the custom entries and clears the field. A rejected
    /// or empty entry is refused; a repeat, scalar for scalar, is kept once
    /// (as the store keeps it).
    func addTyped() {
        guard case .accepted = typedEntry else { return }
        if !settings.custom.contains(where: { Self.sameScalars($0, typed) }) {
            settings.custom.append(typed)
        }
        typed = ""
    }

    func remove(custom entry: String) {
        settings.custom.removeAll { Self.sameScalars($0, entry) }
    }

    /// Stores the restrictions, the entry still in the field included when
    /// the engine accepts it (a restriction the person typed is never
    /// dropped for want of a tap on Add), tells Decide, and closes. Only a
    /// failed restrictions write is a failed save. From the first-launch
    /// card it answers the card (D11, G5) after that write and before
    /// Decide hears, so Decide's rebuild reads the flag set. Telling
    /// Decide never waits on that answer: if it throws, the restrictions
    /// are still stored and in force, so nothing says otherwise and the
    /// card may show once more.
    func save() {
        guard loaded else { return }
        addTyped()
        do {
            try deps.store.restrictions.save(settings)
        } catch {
            saveFailed = true
            return
        }
        saveFailed = false
        if entry == .firstLaunch { try? answerIntro() }
        events.restrictionsChanged += 1
        leave()
    }

    /// Leaves without storing anything. From the first-launch card the
    /// card stays (D11).
    func cancel() {
        leave()
    }

    /// Back to Settings when Settings opened this sheet; otherwise back to
    /// Decide.
    private func leave() {
        if entry == .settings {
            router.present(.settings)
        } else {
            router.dismissSheet()
        }
    }

    /// Scalar for scalar, as the engine and the store compare entries
    /// (engine-spec, "Custom free-text entries"): "café" typed two ways
    /// stays two entries.
    static func sameScalars(_ a: String, _ b: String) -> Bool {
        a.unicodeScalars.elementsEqual(b.unicodeScalars)
    }

    /// The state a fixture checks and a failed one names.
    var stateName: String {
        if loadFailed { return "restrictions could not load" }
        if saveFailed { return "restrictions save failed" }
        var start = "restrictions (\(entry)), \(settings.presets.count) presets, \(settings.custom.count) custom"
        if !retiredPresets.isEmpty { start += ", \(retiredPresets.count) no longer offered" }
        switch typedEntry {
        case .empty: return start
        case .rejected: return "\(start), typed entry rejected"
        case let .accepted(parts):
            var recognised = 0, missed = 0, rejected = 0
            for part in parts {
                switch part.check {
                case .recognised: recognised += 1
                case .notRecognised: missed += 1
                case .rejected: rejected += 1
                }
            }
            return "\(start), typed: \(recognised) recognised, \(missed) not recognised, \(rejected) rejected"
        }
    }
}
