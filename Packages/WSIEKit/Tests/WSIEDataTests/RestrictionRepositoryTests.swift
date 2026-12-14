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
    }

    @Test("save and load round-trip in the engine's type, order kept")
    func roundTrip() throws {
        let repo = try Fixture.store().restrictions
        let settings = RestrictionSettings(presets: ["vegan", "nut_free"], custom: ["coriander", "no mushrooms"])
        try repo.save(settings)
        #expect(try repo.load() == settings)
    }

    @Test("exact repeats are kept once and blank entries dropped; entries are kept as typed")
    func cleansInput() throws {
        let repo = try Fixture.store().restrictions
        try repo.save(RestrictionSettings(
            presets: ["halal", "halal", "kosher"],
            custom: ["  Peanut allergy ", "  Peanut allergy ", "peanut ALLERGY", "   ", "", "kiwi"]))
        let loaded = try repo.load()
        #expect(loaded.presets == ["halal", "kosher"])
        #expect(scalars(loaded.custom) == scalars(["  Peanut allergy ", "peanut ALLERGY", "kiwi"]))
    }

    @Test("a preset id that is not a catalogue id is refused, and nothing changes")
    func refusesMalformedPresetIds() throws {
        let repo = try Fixture.store().restrictions
        try repo.save(RestrictionSettings(presets: ["vegan"], custom: ["kiwi"]))
        for bad in ["vegan\u{0}x", "", "Vegan", "vegan ", "v\u{E9}gan", "vegan\u{FEFF}", "nut free"] {
            #expect(throws: InvalidPresetId(id: bad), "\(scalars(bad) ?? [])") {
                try repo.save(RestrictionSettings(presets: ["halal", bad]))
            }
        }
        #expect(try repo.load() == RestrictionSettings(presets: ["vegan"], custom: ["kiwi"]))
    }

    @Test("save replaces everything")
    func saveReplaces() throws {
        let repo = try Fixture.store().restrictions
        try repo.save(RestrictionSettings(presets: ["vegan"], custom: ["kiwi"]))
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
