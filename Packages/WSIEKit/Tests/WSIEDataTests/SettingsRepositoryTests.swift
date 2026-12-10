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
}
