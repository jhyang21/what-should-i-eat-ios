#if DEBUG
import DishCatalogue
import DishEngine
import Testing
import WSIEData
@testable import WSIEFeatures

extension MainActorTests {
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

        /// The restrictions are stored before the card is answered, and Decide
        /// hears last, so its rebuild reads both. A failed answer does not
        /// stop Decide hearing (`aFailedIntroWriteIsNotAFailedSave`).
        @Test func theCardIsAnsweredAfterTheWriteAndBeforeDecideHears() throws {
            var parts = FixtureParts()
            parts.introDone = false
            let deps = try FeatureDependencies.fixture(parts)
            let events = StoreEvents()
            let probe = IntroProbe()
            let model = RestrictionsModel(entry: .firstLaunch, deps: deps, router: AppRouter(), events: events) {
                probe.stored = try deps.store.restrictions.load()
                probe.bumps = events.restrictionsChanged
                try deps.store.settings.setIntroDone()
            }
            model.load()
            model.toggle(try preset("vegetarian", in: model))
            model.save()
            #expect(probe.stored?.presets == ["vegetarian"])
            #expect(probe.bumps == 0)
            #expect(events.restrictionsChanged == 1)
            #expect(try deps.store.settings.introDone())
        }

        /// A failed answer to the card is not a failed save: the restrictions
        /// are stored and in force, so Decide hears and the sheet closes with
        /// no failure line. The card may show once more.
        @Test func aFailedIntroWriteIsNotAFailedSave() throws {
            var parts = FixtureParts()
            parts.introDone = false
            let deps = try FeatureDependencies.fixture(parts)
            let router = AppRouter()
            router.present(.restrictions(.firstLaunch))
            let model = RestrictionsModel(entry: .firstLaunch, deps: deps, router: router, events: StoreEvents()) {
                throw IntroProbe.Failed()
            }
            model.load()
            model.toggle(try preset("vegetarian", in: model))
            model.save()
            #expect(try deps.store.restrictions.load().presets == ["vegetarian"])
            #expect(!model.saveFailed)
            #expect(model.events.restrictionsChanged == 1)
            #expect(router.sheet == nil)
            #expect(try !deps.store.settings.introDone())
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

        /// A failed read shows no list and stores none on Save; "Try again"
        /// then shows what was stored.
        @Test func aFailedReadNeverSavesOverTheStoredRestrictions() throws {
            let stored = RestrictionSettings(presets: ["vegetarian"], custom: ["peanuts"])
            let model = try makeModel(.settings, stored: stored)
            try #require(model.deps.store.faults).arm(.read, code: .ioError)
            model.load()
            #expect(model.loadFailed)
            #expect(!model.loaded)
            #expect(model.failureCount == 1)
            model.save()
            #expect(try model.deps.store.restrictions.load() == stored)
            #expect(model.events.restrictionsChanged == 0)
            model.load()
            #expect(!model.loadFailed)
            #expect(model.settings == stored)
        }

        /// The engine still applies a stored preset the catalogue dropped, and
        /// only the person may take a restriction away: it shows, it survives
        /// toggles and saves, and it goes only when removed.
        @Test func aPresetTheCatalogueLacksShowsAndStaysUntilRemoved() throws {
            let model = try makeModel(.settings, stored: RestrictionSettings(presets: ["retired_preset", "vegetarian"]))
            model.load()
            #expect(model.retiredPresets == ["retired_preset"])
            model.toggle(try preset("vegetarian", in: model))
            model.toggle(try preset("gluten_free", in: model))
            #expect(model.settings.presets == ["retired_preset", "gluten_free"])
            model.save()
            #expect(try model.deps.store.restrictions.load().presets == ["retired_preset", "gluten_free"])
            model.remove(retired: "retired_preset")
            #expect(model.retiredPresets.isEmpty)
            model.save()
            #expect(try model.deps.store.restrictions.load().presets == ["gluten_free"])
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

        /// A failed save counts each time, so the view speaks a repeat too. The
        /// store keeps what it had, Decide hears nothing and the sheet stays.
        @Test func everyFailedSaveCountsSoARepeatIsSpoken() throws {
            let model = try makeModel(.settings)
            model.load()
            model.toggle(try preset("vegetarian", in: model))
            try #require(model.deps.store.faults).arm(.write, repeats: true)
            model.save()
            model.save()
            #expect(model.saveFailed)
            #expect(model.failureCount == 2)
            #expect(model.events.restrictionsChanged == 0)
            #expect(try model.deps.store.restrictions.load() == RestrictionSettings())
            #expect(model.router.sheet == .restrictions(.settings))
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
}

/// What the store and the store events held when the card was answered.
private final class IntroProbe {
    struct Failed: Error {}
    var stored: RestrictionSettings?
    var bumps: Int?
}
#endif
