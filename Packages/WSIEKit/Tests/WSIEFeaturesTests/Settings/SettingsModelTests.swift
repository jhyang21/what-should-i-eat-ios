#if DEBUG
import DishEngine
import Testing
import WSIEData
@testable import WSIEFeatures

/// The Settings sheet's model (docs/app-spec.md, 1.2 and 3.2): what it
/// reads, Reset taste, the data switch and Delete everything's outcomes.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SettingsModelTests {
    /// A model on fresh fixture dependencies whose Delete everything
    /// answers `outcome` and runs `during` first, and whose data switch
    /// change goes to `sharing`.
    private func makeModel(
        outcome: WipeOutcome = .deleted,
        during: @escaping @MainActor () -> Void = {},
        sharing: SharingStub = SharingStub()
    ) throws -> SettingsModel {
        let deps = try FeatureDependencies.fixture()
        let hooks = ShellHooks(deleteEverything: {
            during()
            return outcome
        }, setTelemetryEnabled: { on in try await sharing.set(on) })
        return SettingsModel(deps: deps, router: AppRouter(), events: StoreEvents(), env: hooks)
    }

    @Test func loadReadsTheRestrictionsAndTheDataSwitch() throws {
        let model = try makeModel()
        try model.deps.store.restrictions.save(RestrictionSettings(presets: ["vegetarian"], custom: ["peanuts"]))
        try model.deps.store.settings.setTelemetryEnabled(true)
        #expect(!model.loaded)
        model.load()
        #expect(model.loaded)
        #expect(model.failure == nil)
        #expect(model.restrictions == RestrictionSettings(presets: ["vegetarian"], custom: ["peanuts"]))
        #expect(model.telemetryEnabled)
    }

    /// The sheet shows the read error on `loadFailed`; before `load()`
    /// runs there has been no read, so there is no error to show.
    @Test func noReadErrorShowsBeforeTheRead() throws {
        let model = try makeModel()
        #expect(!model.loaded)
        #expect(!model.loadFailed)
        model.load()
        #expect(!model.loadFailed)
        model.failure = .load
        #expect(model.loadFailed)
    }

    @Test func theSummaryNamesPresetsByLabelThenCustomEntries() throws {
        let model = try makeModel()
        #expect(model.restrictionSummary == nil)
        model.restrictions = RestrictionSettings(presets: ["vegetarian", "gluten_free"], custom: ["peanuts"])
        #expect(model.restrictionSummary == "Vegetarian, Gluten-free, peanuts")
    }

    /// The engine still applies a stored preset the catalogue dropped
    /// (unknown presets fail closed), so the summary must not hide it.
    @Test func theSummaryShowsAPresetTheCatalogueLacksByItsId() throws {
        let model = try makeModel()
        model.restrictions = RestrictionSettings(presets: ["retired_preset"])
        #expect(model.restrictionSummary == "retired_preset")
    }

    /// The shell owns the live sender and the stored choice; the model
    /// only asks it.
    @Test func theDataSwitchGoesThroughTheShellOnly() async throws {
        let sharing = SharingStub()
        let model = try makeModel(sharing: sharing)
        try model.deps.store.settings.setTelemetryEnabled(true)
        model.load()
        await model.setTelemetry(false)
        #expect(sharing.asked == [false])
        #expect(!model.telemetryEnabled)
        #expect(model.failure == nil)
        #expect(try model.deps.store.settings.telemetryEnabled())
        await model.setTelemetry(true)
        #expect(sharing.asked == [false, true])
        #expect(model.telemetryEnabled)
    }

    /// The shell stopped sending before the write threw: the switch shows
    /// off, and Settings says the choice may not last.
    @Test func aFailedOffShowsOffAndSaysTheChoiceMayNotLast() async throws {
        let sharing = SharingStub(fails: true)
        let model = try makeModel(sharing: sharing)
        try model.deps.store.settings.setTelemetryEnabled(true)
        model.load()
        await model.setTelemetry(false)
        #expect(sharing.asked == [false])
        #expect(!model.telemetryEnabled)
        #expect(model.failure == .dataSwitchOffNotSaved)
    }

    /// "Try again" after a failed "off" saves "off" again; the switch stays
    /// off throughout, and a save that goes through clears the line.
    @Test func tryAgainSavesOffAgain() async throws {
        let sharing = SharingStub(fails: true)
        let model = try makeModel(sharing: sharing)
        try model.deps.store.settings.setTelemetryEnabled(true)
        model.load()
        await model.setTelemetry(false)
        await model.setTelemetry(false)
        #expect(sharing.asked == [false, false])
        #expect(!model.switchShowsOn)
        #expect(model.failure == .dataSwitchOffNotSaved)
        sharing.fails = false
        await model.setTelemetry(false)
        #expect(!model.telemetryEnabled)
        #expect(model.failure == nil)
    }

    /// A second tap while the shell is still changing the switch would
    /// race the first; it is ignored.
    @Test func aTapWhileTheSwitchChangesIsIgnored() async throws {
        let gate = AppShellTests.Gate()
        let sharing = SharingStub()
        sharing.gate = gate
        let model = try makeModel(sharing: sharing)
        model.load()
        let first = Task { await model.setTelemetry(true) }
        while sharing.asked.isEmpty { await Task.yield() }
        await model.setTelemetry(false)
        #expect(sharing.asked == [true])
        gate.open()
        await first.value
        #expect(model.telemetryEnabled)
    }

    /// The switch shows on while the shell works, then springs back to
    /// off when it throws; nothing changed.
    @Test func aFailedOnSpringsBackToOff() async throws {
        let gate = AppShellTests.Gate()
        let sharing = SharingStub(fails: true)
        sharing.gate = gate
        let model = try makeModel(sharing: sharing)
        model.load()
        #expect(!model.switchShowsOn)
        let tap = Task { await model.setTelemetry(true) }
        while sharing.asked.isEmpty { await Task.yield() }
        #expect(model.switchShowsOn)
        gate.open()
        await tap.value
        #expect(!model.switchShowsOn)
        #expect(!model.telemetryEnabled)
        #expect(model.failure == .dataSwitchOn)
    }

    /// The data switch's failure lines leave its state to the switch;
    /// VoiceOver hears it. Every other failure is spoken as shown.
    @Test func aDataSwitchFailureIsSpokenWithTheSwitchState() {
        for failure in [SettingsFailure.dataSwitchOn, .dataSwitchOffNotSaved] {
            let spoken = SettingsHomeContent.spoken(for: failure)
            #expect(spoken.hasPrefix("Couldn't save."))
            #expect(spoken.contains("Sharing is off."))
        }
        for failure in [SettingsFailure.load, .resetTaste, .deleteNothingRemoved] {
            #expect(SettingsHomeContent.spoken(for: failure) == SettingsHomeContent.words(for: failure))
        }
    }

    @Test func whatsSharedIsItsOwnState() throws {
        let model = try makeModel()
        model.load()
        model.showingShared = true
        #expect(model.stateName == "what's shared")
    }

    @Test func resetTasteErasesTheLogAndKeepsRestrictions() async throws {
        let model = try makeModel()
        let store = model.deps.store
        let dish = try #require(model.deps.catalogue.dishes.first).id
        try store.events.record(.rejected, dishId: dish, sessionId: "s1", mode: .guided)
        try store.restrictions.save(RestrictionSettings(presets: ["vegetarian"]))
        model.load()
        model.confirming = .resetTaste
        await model.confirmTapped()
        #expect(try store.events.count() == 0)
        #expect(try store.restrictions.load().presets == ["vegetarian"])
        #expect(model.events.tasteErased == 1)
        #expect(model.confirming == nil)
        #expect(model.failure == nil)
    }

    @Test func confirmWithNothingToConfirmDoesNothing() async throws {
        let model = try makeModel(during: { Issue.record("Delete everything ran unasked") })
        await model.confirmTapped()
        #expect(model.events.tasteErased == 0)
        #expect(model.failure == nil)
    }

    /// The confirmation goes before the wipe starts, so a second tap on
    /// Confirm cannot start another.
    @Test func deleteLeavesTheConfirmationBeforeTheWipe() async throws {
        let seen = Seen()
        let model = try makeModel(during: { seen.look() })
        seen.model = model
        model.confirming = .deleteEverything
        await model.confirmTapped()
        #expect(seen.ran)
        #expect(seen.confirming == nil)
    }

    @Test func aDeleteThatRemovedNothingSaysSoUntilTheNextConfirmation() async throws {
        let model = try makeModel(outcome: .nothingRemoved)
        model.load()
        model.confirming = .deleteEverything
        await model.confirmTapped()
        #expect(model.failure == .deleteNothingRemoved)
        model.confirming = .resetTaste
        #expect(model.failure == nil)
    }

    /// A repeat of the same failure counts again, so the view speaks it.
    @Test func everyFailureCountsSoARepeatIsSpoken() async throws {
        let model = try makeModel(outcome: .nothingRemoved)
        model.load()
        for _ in 0..<2 {
            model.confirming = .deleteEverything
            await model.confirmTapped()
        }
        #expect(model.failure == .deleteNothingRemoved)
        #expect(model.failureCount == 2)
    }

    /// The data switch clears only its own failure: a delete failure stays
    /// through a switch change, and a later good change clears a switch
    /// failure.
    @Test func theSwitchClearsOnlyItsOwnFailure() async throws {
        let sharing = SharingStub()
        let model = try makeModel(outcome: .nothingRemoved, sharing: sharing)
        model.load()
        model.confirming = .deleteEverything
        await model.confirmTapped()
        await model.setTelemetry(true)
        #expect(model.failure == .deleteNothingRemoved)
        sharing.fails = true
        await model.setTelemetry(false)
        #expect(model.failure == .dataSwitchOffNotSaved)
        sharing.fails = false
        await model.setTelemetry(false)
        #expect(model.failure == nil)
    }

    @Test(arguments: [WipeOutcome.deleted, .deletedRestartNeeded])
    func aDeleteThatWentThroughShowsNoFailure(outcome: WipeOutcome) async throws {
        let model = try makeModel(outcome: outcome)
        model.confirming = .deleteEverything
        await model.confirmTapped()
        #expect(model.failure == nil)
        #expect(model.confirming == nil)
    }

    @Test func editRestrictionsHandsTheSheetToRestrictions() throws {
        let model = try makeModel()
        model.router.present(.settings)
        model.openRestrictions()
        #expect(model.router.sheet == .restrictions(.settings))
        model.close()
        #expect(model.router.sheet == nil)
    }
}

/// The shell's data switch change: records each request, waits for
/// `gate` when one is set, and throws when `fails`.
@MainActor
private final class SharingStub {
    struct NotSaved: Error {}
    var fails: Bool
    var gate: AppShellTests.Gate?
    private(set) var asked: [Bool] = []

    init(fails: Bool = false) {
        self.fails = fails
    }

    func set(_ on: Bool) async throws {
        asked.append(on)
        await gate?.wait()
        if fails { throw NotSaved() }
    }
}

/// What the wipe saw of the model when it ran.
@MainActor
private final class Seen {
    weak var model: SettingsModel?
    private(set) var ran = false
    private(set) var confirming: SettingsConfirmation?

    func look() {
        ran = model != nil
        confirming = model?.confirming
    }
}
#endif
