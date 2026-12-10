import DishEngine
import Testing
@testable import WSIEData

@Suite("Reset paths")
struct ResetTests {
    /// A store with a row in every table.
    static func filledStore(ids: InstallIds = InstallIds()) throws -> DataStore {
        let store = try Fixture.store(ids: ids)
        try store.restrictions.save(RestrictionSettings(presets: ["vegan"], custom: ["kiwi"], adaptableOptIn: true))
        try store.events.record(.accepted, dishId: "pho-bo", sessionId: "s1", mode: .guided)
        try store.events.record(.rejected, dishId: "ramen", sessionId: "s1", mode: .guided)
        try store.savedMeals.save(dishId: "pho-bo", place: PlaceRef(provider: .yelp, id: "yelp-business-1"), note: "good")
        let meal = try store.history.record(dishId: "pho-bo", sessionId: "s1", mode: .guided)
        try store.history.confirm(meal.id, ate: true)
        try store.settings.setPreviousOpener("light-hearty")
        try store.settings.setTelemetryEnabled(false)
        _ = try store.settings.installId()
        return store
    }

    @Test("Reset taste clears the event log and nothing else")
    func resetTaste() throws {
        let store = try Self.filledStore()
        try store.resetTaste()
        #expect(try store.events.count() == 0)
        #expect(try store.restrictions.load() ==
            RestrictionSettings(presets: ["vegan"], custom: ["kiwi"], adaptableOptIn: true))
        #expect(try store.savedMeals.all().count == 1)
        #expect(try store.history.all().count == 1)
        #expect(try store.settings.previousOpener() == "light-hearty")
        #expect(try store.settings.installId() == "install-1")
    }

    @Test("Delete everything empties every user table")
    func deleteEverythingClearsTables() throws {
        let store = try Self.filledStore()
        try store.deleteEverything()
        let tables = try store.database.tableNames().filter { $0 != "settings" }
        // A new table must be added to `Schema.userTables`, or this fails.
        #expect(tables.sorted() == Schema.userTables.sorted())
        for table in tables {
            #expect(try store.database.rowCount(table) == 0, "\(table) not cleared")
        }
        #expect(try store.restrictions.load() == RestrictionSettings())
    }

    @Test("Delete everything resets settings, mints a new install id and keeps telemetry off")
    func deleteEverythingSettings() throws {
        let store = try Self.filledStore()
        #expect(try store.settings.installId() == "install-1")
        try store.deleteEverything()
        #expect(try store.database.rowCount("settings") == 1)
        #expect(try store.settings.previousOpener() == nil)
        #expect(try !store.settings.telemetryEnabled())
        #expect(try store.settings.installId() == "install-2")
    }
}
