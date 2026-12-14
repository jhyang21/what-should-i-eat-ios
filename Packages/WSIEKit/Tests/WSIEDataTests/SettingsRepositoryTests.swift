import Foundation
import GRDB
import Testing
@testable import WSIEData

@Suite("SettingsRepository")
struct SettingsRepositoryTests {
    @Test("the install id is minted once and then stays")
    func installIdStable() throws {
        let settings = try Fixture.store().settings
        #expect(try settings.installId() == InstallIds.id(1))
        #expect(try settings.installId() == InstallIds.id(1))
    }

    @Test("once minted, reading the install id writes nothing")
    func installIdReadWritesNothing() throws {
        let store = try Fixture.store()
        _ = try store.settings.installId()
        // An in-memory store has one connection, so its change count sees
        // every write.
        let before = try store.database.read { db in db.totalChangesCount }
        #expect(try store.settings.installId() == InstallIds.id(1))
        #expect(try store.database.read { db in db.totalChangesCount } == before)
    }

    @Test("a minted id that is not a lowercase UUID is refused, and nothing is stored")
    func installIdRefusesABadMint() throws {
        let store = try DataStore.inMemory(clock: TestClock().wall, makeInstallId: { "install-1" })
        #expect(throws: SettingsRepository.InstallIdError.notALowercaseUUID) { try store.settings.installId() }
        #expect(try store.database.read { db in try SettingsRepository.installId(db) } == nil)
    }

    @Test("a stored id of another shape is replaced once, then read without a write")
    func installIdReplacesABadStoredId() throws {
        let store = try Fixture.store()
        try store.database.write { db in
            try db.execute(sql: "UPDATE settings SET install_id = 'install-1' WHERE id = 1")
        }
        let before = try store.database.read { db in db.totalChangesCount }
        #expect(try store.settings.installId() == InstallIds.id(1))
        #expect(try store.database.read { db in db.totalChangesCount } == before + 1)
        #expect(try store.settings.installId() == InstallIds.id(1))
        #expect(try store.database.read { db in db.totalChangesCount } == before + 1)
        #expect(try store.database.read { db in try SettingsRepository.installId(db) } == InstallIds.id(1))
    }

    @Test("the shape is a lowercase UUID, byte for byte")
    func installIdShape() {
        #expect(SettingsRepository.isInstallIdShape("abcdef12-3456-4789-8abc-def012345678"))
        #expect(SettingsRepository.isInstallIdShape(Columns.newUid()))
        for bad in ["", "install-1", "ABCDEF12-3456-4789-8ABC-DEF012345678", "abcdef12-3456-4789-8abc-def01234567g",
                    "abcdef1234-56-4789-8abc-def012345678", "abcdef12-3456-4789-8abc-def0123456789",
                    " abcdef12-3456-4789-8abc-def01234567", "abcdef12-3456-4789-8abc-def01234567\u{0}"] {
            #expect(!SettingsRepository.isInstallIdShape(bad), "\(bad)")
        }
    }

    @Test("a first read that loses a race returns the id already stored")
    func installIdKeepsFirstWrite() throws {
        let database = try AppDatabase.inMemory()
        // Another reader stores its id between this read's miss and write.
        let settings = SettingsRepository(database: database) {
            try? database.write { db in
                try db.execute(sql: "UPDATE settings SET install_id = ? WHERE id = 1", arguments: [InstallIds.id(1)])
            }
            return InstallIds.id(2)
        }
        #expect(try settings.installId() == InstallIds.id(1))
        #expect(try settings.installId() == InstallIds.id(1))
    }

    @Test("telemetry defaults on and the switch persists")
    func telemetrySwitch() throws {
        let settings = try Fixture.store().settings
        #expect(try settings.telemetryEnabled())
        try settings.setTelemetryEnabled(false)
        #expect(try !settings.telemetryEnabled())
        try settings.setTelemetryEnabled(true)
        #expect(try settings.telemetryEnabled())
    }

    @Test("the previous opener round-trips and clears")
    func previousOpener() throws {
        let settings = try Fixture.store().settings
        try settings.setPreviousOpener("light-hearty")
        #expect(try settings.previousOpener() == "light-hearty")
        try settings.setPreviousOpener(nil)
        #expect(try settings.previousOpener() == nil)
    }

    @Test("the telemetry queue keeps any bytes unchanged and clears on nil or empty")
    func telemetryQueueRoundTrip() throws {
        let settings = try Fixture.store().settings
        #expect(try settings.telemetryQueue() == nil)
        try settings.setTelemetryQueue(Fixture.everyByte)
        #expect(try settings.telemetryQueue() == Fixture.everyByte)
        try settings.setTelemetryQueue(nil)
        #expect(try settings.telemetryQueue() == nil)
        try settings.setTelemetryQueue(Data("q".utf8))
        try settings.setTelemetryQueue(Data())
        #expect(try settings.telemetryQueue() == nil)
    }

    @Test("the telemetry queue holds exactly the bound; one byte more throws and keeps the bytes before")
    func telemetryQueueBound() throws {
        let settings = try Fixture.store().settings
        let max = SettingsRepository.telemetryQueueMaxBytes
        let full = Data(repeating: 0x61, count: max)
        try settings.setTelemetryQueue(full)
        #expect(try settings.telemetryQueue() == full)
        #expect(throws: SettingsRepository.TelemetryQueueError.tooLarge(bytes: max + 1)) {
            try settings.setTelemetryQueue(Data(repeating: 0x62, count: max + 1))
        }
        #expect(try settings.telemetryQueue() == full)
    }

    @Test("the intro flag starts false and turns true")
    func introFlag() throws {
        let settings = try Fixture.store().settings
        #expect(try !settings.introDone())
        try settings.setIntroDone()
        #expect(try settings.introDone())
    }
}
