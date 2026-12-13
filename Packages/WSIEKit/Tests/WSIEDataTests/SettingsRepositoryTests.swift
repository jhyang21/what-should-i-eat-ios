import Foundation
import GRDB
import Testing
@testable import WSIEData

@Suite("SettingsRepository")
struct SettingsRepositoryTests {
    @Test("the install id is minted once and then stays")
    func installIdStable() throws {
        let settings = try Fixture.store().settings
        #expect(try settings.installId() == "install-1")
        #expect(try settings.installId() == "install-1")
    }

    @Test("once minted, reading the install id writes nothing")
    func installIdReadWritesNothing() throws {
        let store = try Fixture.store()
        _ = try store.settings.installId()
        // An in-memory store has one connection, so its change count sees
        // every write.
        let before = try store.database.read { db in db.totalChangesCount }
        #expect(try store.settings.installId() == "install-1")
        #expect(try store.database.read { db in db.totalChangesCount } == before)
    }

    @Test("a first read that loses a race returns the id already stored")
    func installIdKeepsFirstWrite() throws {
        let database = try AppDatabase.inMemory()
        // Another reader stores its id between this read's miss and write.
        let settings = SettingsRepository(database: database) {
            try? database.write { db in
                try db.execute(sql: "UPDATE settings SET install_id = 'first' WHERE id = 1")
            }
            return "second"
        }
        #expect(try settings.installId() == "first")
        #expect(try settings.installId() == "first")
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
        try settings.setTelemetryQueue(SessionSnapshotRepositoryTests.opaque)
        #expect(try settings.telemetryQueue() == SessionSnapshotRepositoryTests.opaque)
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
        #expect(max == 256 * 1024)
        let full = Data(repeating: 0x61, count: max)
        try settings.setTelemetryQueue(full)
        #expect(try settings.telemetryQueue() == full)
        #expect(throws: SettingsRepository.TelemetryQueueError.tooLarge(bytes: max + 1)) {
            try settings.setTelemetryQueue(Data(repeating: 0x62, count: max + 1))
        }
        #expect(try settings.telemetryQueue() == full)
    }

    @Test("the intro flag starts false and stays true once set")
    func introFlag() throws {
        let settings = try Fixture.store().settings
        #expect(try !settings.introDone())
        try settings.setIntroDone()
        #expect(try settings.introDone())
        try settings.setIntroDone()
        #expect(try settings.introDone())
    }
}
