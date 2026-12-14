#if DEBUG
import DishCatalogue
import DishEngine
import Testing
import WSIEData
@testable import WSIEFeatures

/// The Restrictions sheet's model (docs/app-spec.md, 1.2; engine-spec,
/// "Custom free-text entries"): save, cancel, the first-launch card (D11)
/// and what the field accepts.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RestrictionsModelTests {
    /// A model on fresh fixture dependencies, opened from `entry` with the
    /// first-launch card unanswered, so a test sees who answers it.
    private func makeModel(_ entry: RestrictionsEntry, stored: RestrictionSettings = RestrictionSettings())
        throws -> RestrictionsModel {
        var parts = FixtureParts()
        parts.introDone = false
        let deps = try FeatureDependencies.fixture(parts)
        try deps.store.restrictions.save(stored)
        let router = AppRouter()
        router.present(.restrictions(entry))
        return RestrictionsModel(entry: entry, deps: deps, router: router, events: StoreEvents())
    }

    private func preset(_ id: String, in model: RestrictionsModel) throws -> Restriction {
        try #require(model.presets.first { $0.id == id })
    }

    @Test func savingFromTheFirstLaunchCardSetsTheIntroFlag() throws {
        let model = try makeModel(.firstLaunch)
        model.load()
        model.toggle(try preset("vegetarian", in: model))
        model.save()
        #expect(try model.deps.store.settings.introDone())
        #expect(try model.deps.store.restrictions.load().presets == ["vegetarian"])
        #expect(model.events.restrictionsChanged == 1)
        #expect(model.router.sheet == nil)
    }

    @Test func cancellingFromTheFirstLaunchCardLeavesTheIntroFlag() throws {
        let model = try makeModel(.firstLaunch)
        model.load()
        model.toggle(try preset("vegetarian", in: model))
        model.cancel()
        #expect(try !model.deps.store.settings.introDone())
        #expect(try model.deps.store.restrictions.load() == RestrictionSettings())
        #expect(model.events.restrictionsChanged == 0)
        #expect(model.router.sheet == nil)
    }

    /// Only the first-launch card's save answers the card.
    @Test(arguments: [RestrictionsEntry.settings, .noDishes])
    func savingFromElsewhereLeavesTheIntroFlag(entry: RestrictionsEntry) throws {
        let model = try makeModel(entry)
        model.load()
        model.save()
        #expect(try !model.deps.store.settings.introDone())
        #expect(model.events.restrictionsChanged == 1)
    }

    @Test func fromSettingsSaveAndCancelGoBackToSettings() throws {
        let saving = try makeModel(.settings)
        saving.load()
        saving.save()
        #expect(saving.router.sheet == .settings)
        let cancelling = try makeModel(.settings)
        cancelling.load()
        cancelling.cancel()
        #expect(cancelling.router.sheet == .settings)
    }

    @Test func fromNoDishesSaveGoesBackToDecide() throws {
        let model = try makeModel(.noDishes)
        model.load()
        model.save()
        #expect(model.router.sheet == nil)
    }

    /// A failed read must never let Save write an empty list over the
    /// person's restrictions.
    @Test func saveBeforeTheStoreIsReadStoresNothing() throws {
        let stored = RestrictionSettings(presets: ["vegetarian"], custom: ["peanuts"])
        let model = try makeModel(.settings, stored: stored)
        model.save()
        #expect(try model.deps.store.restrictions.load() == stored)
        #expect(model.events.restrictionsChanged == 0)
    }

    @Test func loadReadsTheStoredRestrictions() throws {
        let stored = RestrictionSettings(presets: ["gluten_free"], custom: ["peanuts"])
        let model = try makeModel(.settings, stored: stored)
        model.load()
        #expect(model.loaded)
        #expect(!model.loadFailed)
        #expect(model.settings == stored)
        #expect(model.isOn(try preset("gluten_free", in: model)))
        #expect(!model.isOn(try preset("vegetarian", in: model)))
    }

    /// The engine still applies a stored preset the catalogue dropped, and
    /// only the person may take a restriction away.
    @Test func togglingKeepsAPresetTheCatalogueLacks() throws {
        let model = try makeModel(.settings)
        model.load()
        model.settings.presets = ["retired_preset", "vegetarian"]
        model.toggle(try preset("vegetarian", in: model))
        #expect(model.settings.presets == ["retired_preset"])
        model.toggle(try preset("gluten_free", in: model))
        #expect(model.settings.presets == ["retired_preset", "gluten_free"])
    }

    @Test func theFieldReadsEmptyRejectedAndAccepted() throws {
        let model = try makeModel(.settings)
        model.typed = "   "
        #expect(model.typedEntry == .empty)
        model.typed = "ox"
        #expect(model.typedEntry == .rejected)
        model.typed = "peanuts, durian"
        guard case let .accepted(parts) = model.typedEntry else {
            Issue.record("wanted accepted, got \(model.typedEntry)")
            return
        }
        #expect(parts.map(\.text) == ["peanuts", "durian"])
        #expect(parts.first?.check == .recognised(term: "peanuts"))
        guard case .notRecognised = parts.last?.check else {
            Issue.record("wanted durian not recognised, got \(String(describing: parts.last?.check))")
            return
        }
    }

    @Test func aRejectedEntryIsRefusedAtInput() throws {
        let model = try makeModel(.settings)
        model.load()
        model.typed = "ox"
        model.addTyped()
        #expect(model.settings.custom.isEmpty)
        #expect(model.typed == "ox")
        model.save()
        #expect(try model.deps.store.restrictions.load().custom.isEmpty)
    }

    /// An entry the person typed is never dropped for want of a tap on Add.
    @Test func saveKeepsAnAcceptedEntryStillInTheField() throws {
        let model = try makeModel(.settings)
        model.load()
        model.typed = "peanuts"
        model.save()
        #expect(try model.deps.store.restrictions.load().custom == ["peanuts"])
    }

    /// Entries compare scalar for scalar, as the engine and the store do.
    @Test func addKeepsAScalarRepeatOnceAndAnotherSpellingTwice() throws {
        let model = try makeModel(.settings)
        model.load()
        let composed = "caf\u{E9}"
        let decomposed = "cafe\u{301}"
        for text in [composed, composed, decomposed] {
            model.typed = text
            model.addTyped()
            #expect(model.typed.isEmpty)
        }
        #expect(model.settings.custom.count == 2)
        #expect(model.settings.custom.first.map { RestrictionsModel.sameScalars($0, composed) } == true)
        #expect(model.settings.custom.last.map { RestrictionsModel.sameScalars($0, decomposed) } == true)
    }

    @Test func removeTakesOnlyThatEntryOut() throws {
        let model = try makeModel(.settings, stored: RestrictionSettings(custom: ["peanuts", "durian"]))
        model.load()
        model.remove(custom: "peanuts")
        #expect(model.settings.custom == ["durian"])
        model.save()
        #expect(try model.deps.store.restrictions.load().custom == ["durian"])
    }
}
#endif
