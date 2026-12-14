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
    /// answers `outcome` and runs `during` first.
    private func makeModel(
        outcome: WipeOutcome = .deleted,
        during: @escaping @MainActor () -> Void = {}
    ) throws -> SettingsModel {
        let deps = try FeatureDependencies.fixture()
        let hooks = ShellHooks(deleteEverything: {
            during()
            return outcome
        })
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

    @Test func theDataSwitchWritesTheStore() throws {
        let model = try makeModel()
        model.load()
        model.setTelemetry(true)
        #expect(try model.deps.store.settings.telemetryEnabled())
        #expect(model.telemetryEnabled)
        model.setTelemetry(false)
        #expect(try !model.deps.store.settings.telemetryEnabled())
        #expect(!model.telemetryEnabled)
        #expect(model.failure == nil)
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
        #expect(model.deleteFailed)
        #expect(model.stateName == "delete failed, nothing was removed")
        #expect(SettingsHomeContent.words(for: .deleteNothingRemoved) == "Delete failed. Nothing was removed.")
        model.confirming = .resetTaste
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
