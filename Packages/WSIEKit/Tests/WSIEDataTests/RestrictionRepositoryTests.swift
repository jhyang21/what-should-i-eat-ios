import DishEngine
import Testing
@testable import WSIEData

@Suite("RestrictionRepository")
struct RestrictionRepositoryTests {
    @Test("a new store has no restrictions")
    func emptyByDefault() throws {
        let settings = try Fixture.store().restrictions.load()
        #expect(settings.presets.isEmpty)
        #expect(settings.custom.isEmpty)
        #expect(!settings.adaptableOptIn)
    }

    @Test("save and load round-trip in the engine's type, order kept")
    func roundTrip() throws {
        let repo = try Fixture.store().restrictions
        let settings = RestrictionSettings(presets: ["vegan", "nut_free"], custom: ["coriander", "no mushrooms"],
                                           adaptableOptIn: true)
        try repo.save(settings)
        #expect(try repo.load() == settings)
    }

    @Test("repeats are kept once, blanks dropped, entries trimmed")
    func cleansInput() throws {
        let repo = try Fixture.store().restrictions
        try repo.save(RestrictionSettings(
            presets: ["halal", "halal", "", "kosher"],
            custom: ["  Peanut allergy ", "peanut ALLERGY", "   ", "kiwi"]))
        let loaded = try repo.load()
        #expect(loaded.presets == ["halal", "kosher"])
        #expect(loaded.custom == ["Peanut allergy", "kiwi"])
    }

    @Test("save replaces everything, including the opt-in")
    func saveReplaces() throws {
        let repo = try Fixture.store().restrictions
        try repo.save(RestrictionSettings(presets: ["vegan"], custom: ["kiwi"], adaptableOptIn: true))
        try repo.save(RestrictionSettings(presets: ["gluten_free"]))
        #expect(try repo.load() == RestrictionSettings(presets: ["gluten_free"]))
    }

    @Test("unknown preset ids are stored as chosen; the engine fails them closed")
    func keepsUnknownPresets() throws {
        let repo = try Fixture.store().restrictions
        try repo.save(RestrictionSettings(presets: ["future_preset"]))
        #expect(try repo.load().presets == ["future_preset"])
    }
}
