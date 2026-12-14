import Foundation
import Testing
import WSIEData
@testable import WSIEServices

@Test func moduleLinksToTheEngineAndTheDataLayer() {
    #expect(WSIEServicesModule.dependsOn == ["DishEngine", "WSIEData"])
}

struct EdgeConfigTests {
    @Test func placeholdersCountAsMissing() {
        #expect(EdgeConfig(infoDictionary: nil) == nil)
        #expect(EdgeConfig(infoDictionary: ["SupabaseURL": "https:/$()/xyz.supabase.co", "SupabaseAnonKey": "replace-me"]) == nil)
        #expect(EdgeConfig(infoDictionary: ["SupabaseURL": "https://example.supabase.co", "SupabaseAnonKey": "replace-me"]) == nil)
        #expect(EdgeConfig(infoDictionary: ["SupabaseURL": "https://example.supabase.co", "SupabaseAnonKey": "$(SUPABASE_ANON_KEY)"]) == nil)
        #expect(EdgeConfig(infoDictionary: ["SupabaseURL": "http://example.supabase.co", "SupabaseAnonKey": "k"]) == nil)
    }

    @Test func realValuesMakeAConfig() throws {
        let config = try #require(EdgeConfig(infoDictionary: ["SupabaseURL": "https://example.supabase.co", "SupabaseAnonKey": " key "]))
        #expect(config.anonKey == "key")
        #expect(config.functionURL("wsie_event").absoluteString == "https://example.supabase.co/functions/v1/wsie_event")
    }
}

struct InstallIDTests {
    @Test func onlyALowercaseUUIDIsAccepted() {
        #expect(InstallID("abcdef12-3456-4789-8abc-def012345678") != nil)
        #expect(InstallID("ABCDEF12-3456-4789-8ABC-DEF012345678") == nil)
        #expect(InstallID("wsie:abcdef12-3456-4789-8abc-def012345678") == nil)
        #expect(InstallID("") == nil)
    }

    /// The data layer mints the only install id (D13), so its default
    /// maker must make one the server takes.
    @Test func theDataLayersIdIsOneTheServerTakes() throws {
        let store = try DataStore.inMemory(clock: .system)
        #expect(InstallID(try store.settings.installId()) != nil)
    }

    /// The data layer keeps only ids that pass
    /// `SettingsRepository.isInstallIdShape`, so `InstallID` must take
    /// exactly those. With this, the shell's unwrap of
    /// `InstallID(store.settings.installId())` cannot fail (app spec 3,
    /// step 5).
    @Test func dataAndServicesAgreeOnTheShape() {
        let samples = [
            "abcdef12-3456-4789-8abc-def012345678", "00000000-0000-0000-0000-000000000000",
            "ffffffff-ffff-ffff-ffff-ffffffffffff", "ABCDEF12-3456-4789-8ABC-DEF012345678",
            "abcdef12-3456-4789-8abc-DEF012345678", "wsie:abcdef12-3456-4789-8abc-def012345678",
            "", "install-1", " abcdef12-3456-4789-8abc-def01234567", "abcdef12-3456-4789-8abc-def01234567g",
            "abcdef1234-56-4789-8abc-def012345678", "abcdef12-3456-4789-8abc-def0123456789",
            "abcdef12_3456_4789_8abc_def012345678",
        ] + (0..<50).map { _ in UUID().uuidString.lowercased() }
        for sample in samples {
            #expect(SettingsRepository.isInstallIdShape(sample) == (InstallID(sample) != nil), "\(sample)")
        }
    }
}

struct DirectionsTests {
    private func query(_ url: URL?) -> [String: String] {
        let items = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    @Test func aYelpPlaceGoesByItsCoordinate() throws {
        let url = try #require(DirectionsLink.url(for: PlaceFixtures.yelp[0], mode: .walking))
        #expect(url.host() == "maps.apple.com")
        #expect(url.path() == "/directions")
        #expect(query(url) == ["destination": "37.78412,-122.41893", "mode": "walking"])
    }

    @Test func anApplePlaceAlsoPassesItsPlaceID() {
        #expect(query(DirectionsLink.url(for: PlaceFixtures.apple[0]))["destination-place-id"] == "I0000000000000A01")
        // No stable ID, nothing to pass.
        #expect(query(DirectionsLink.url(for: PlaceFixtures.apple[2]))["destination-place-id"] == nil)
    }

    @Test func anAddressServesWhenThereIsNoPoint() throws {
        let place = try Place(ref: PlaceRef(source: .yelp, id: "x"), name: "X", address: "1 Test St, Springfield")
        #expect(query(DirectionsLink.url(for: place))["destination"] == "1 Test St, Springfield")
        let bare = try Place(ref: PlaceRef(source: .yelp, id: "y"), name: "Y")
        #expect(DirectionsLink.url(for: bare) == nil)
    }

    @Test func theFakeOpenerRecords() async throws {
        let opener = RecordingURLOpener()
        let url = try #require(DirectionsLink.url(for: PlaceFixtures.yelp[0]))
        #expect(await opener.open(url))
        #expect(opener.urls == [url])
    }
}

struct LocationFakeTests {
    @Test func askingWhileUndecidedPromptsOnce() async throws {
        let location = FixedLocationService(authorization: .notDetermined, answerOnRequest: .authorized)
        await #expect(throws: LocationFailure.notDetermined) { try await location.currentLocation() }
        #expect(await location.requestAuthorization() == .authorized)
        #expect(await location.requestAuthorization() == .authorized)
        #expect(location.promptCount == 1)
        #expect(try await location.currentLocation() == PlaceFixtures.origin)
    }
}
