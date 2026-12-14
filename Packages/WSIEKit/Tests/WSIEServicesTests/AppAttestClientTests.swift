import DeviceCheck
import Foundation
import Testing
@testable import WSIEServices

/// `AppAttestClient` over stub keys, an in-memory store and a stub
/// transport: registration runs at launch, never on a search, and a
/// rejection backs off.
@Suite(.timeLimit(.minutes(1)))
struct AppAttestClientTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let installID = TestValues.installID

    /// Registration (`op: "attest"`) answers `attestStatus`; a search gets
    /// the Yelp fixture.
    static func edge(attestStatus: Int) -> StubTransport.Responder {
        edge(registration: StubTransport.status(attestStatus))
    }

    static func edge(registration: @escaping StubTransport.Responder) -> StubTransport.Responder {
        { request in
            let answer = isRegistration(request)
                ? registration
                : StubTransport.status(200, json: TestValues.nearbyFixtureJSON)
            return try answer(request)
        }
    }

    static func isRegistration(_ request: URLRequest) -> Bool {
        (try? TestValues.jsonObject(request.httpBody))?["op"] as? String == "attest"
    }

    private func client(
        _ transport: StubTransport,
        keys: StubAttestKeys = StubAttestKeys(),
        clock: FixedClock = FixedClock(AppAttestClientTests.now),
        store: InMemoryAttestStateStore = InMemoryAttestStateStore()
    ) -> AppAttestClient {
        AppAttestClient(
            config: TestValues.config,
            transport: transport,
            clock: clock,
            keys: keys,
            store: store
        )
    }

    private func search(_ attestor: AppAttestClient, _ transport: StubTransport) async throws {
        let yelp = YelpEdgeProvider(config: TestValues.config, installID: Self.installID, transport: transport, attestor: attestor)
        _ = try await yelp.search(ProviderQuery(search: TestValues.pho, origin: TestValues.origin, filters: .default))
    }

    @Test func theRegistrationSendsTheAnonKeyOnApikeyOnly() async throws {
        let transport = StubTransport(always: Self.edge(attestStatus: 204))
        await client(transport).prepare(installID: Self.installID)

        let request = try #require(transport.requests.first)
        #expect(Self.isRegistration(request))
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(TestValues.headersCarryingTheKey(request) == ["apikey"])
    }

    @Test func anAttestFailedRegistrationDropsTheKeyAndBacksOff() async throws {
        let transport = StubTransport([Self.edge(registration: TestValues.attestFailed)], fallback: Self.edge(attestStatus: 204))
        let keys = StubAttestKeys()
        let attestor = client(transport, keys: keys)

        await attestor.prepare(installID: Self.installID)
        await attestor.prepare(installID: Self.installID)
        #expect(transport.callCount == 1, "no registration during the back-off")
        #expect(keys.generatedCount == 1)
    }

    @Test func aGatewayRefusalOfTheRegistrationKeepsTheKeyWithoutABackoff() async throws {
        // The gateway refused the anon key; the attest key was never looked at.
        let transport = StubTransport([Self.edge(registration: TestValues.gatewayRefusal)], fallback: Self.edge(attestStatus: 204))
        let keys = StubAttestKeys()
        let attestor = client(transport, keys: keys)

        await attestor.prepare(installID: Self.installID)
        await attestor.prepare(installID: Self.installID)
        #expect(transport.callCount == 2, "tried again at the next launch")
        #expect(keys.generatedCount == 1, "the same key")
        let headers = await attestor.assertionHeaders(for: Data("body".utf8), installID: Self.installID)
        #expect(headers[AttestHeaders.keyID] == "key-1")
    }

    @Test func aRejectedRegistrationIsNotRetriedBySearchesOrRelaunches() async throws {
        let transport = StubTransport(always: Self.edge(attestStatus: 400))
        let keys = StubAttestKeys()
        // The Keychain outlives the process; a relaunch is a new client on it.
        let keychain = InMemoryAttestStateStore()
        let attestor = client(transport, keys: keys, store: keychain)

        await attestor.prepare(installID: Self.installID)
        try await search(attestor, transport)
        try await search(attestor, transport)
        let relaunched = client(transport, keys: keys, store: keychain)
        await relaunched.prepare(installID: Self.installID)
        try await search(relaunched, transport)

        let registrations = transport.requests.filter(Self.isRegistration)
        let searches = transport.requests.filter { !Self.isRegistration($0) }
        #expect(registrations.count == 1)
        #expect(keys.generatedCount == 1)
        #expect(searches.count == 3)
        #expect(searches.allSatisfy { $0.value(forHTTPHeaderField: AttestHeaders.keyID) == nil })
    }

    @Test func aSearchDoesNotWaitForARegistrationInFlight() async throws {
        let apple = Latch()
        let asked = Latch()
        let transport = StubTransport(always: Self.edge(attestStatus: 204))
        let keys = StubAttestKeys(attestStarted: asked, attestGate: apple)
        let attestor = client(transport, keys: keys)

        let launch = Task { await attestor.prepare(installID: Self.installID) }
        await asked.wait()

        // Apple has not answered; the search goes now, without headers.
        #expect(await attestor.assertionHeaders(for: Data("body".utf8), installID: Self.installID).isEmpty)

        apple.open()
        await launch.value
        let headers = await attestor.assertionHeaders(for: Data("body".utf8), installID: Self.installID)
        #expect(headers[AttestHeaders.keyID] == "key-1")
        #expect(headers[AttestHeaders.assertion] != nil)
        #expect(transport.requests.filter(Self.isRegistration).count == 1)
    }

    /// "Delete everything" cancels the old install id's registration
    /// (app-spec 2.1). Cancelled while Apple attests the key, it sends
    /// nothing once Apple answers.
    @Test func aCancelledRegistrationSendsNothing() async throws {
        let apple = Latch()
        let asked = Latch()
        let transport = StubTransport(always: Self.edge(attestStatus: 204))
        let keys = StubAttestKeys(attestStarted: asked, attestGate: apple)
        let attestor = client(transport, keys: keys)

        let launch = Task { await attestor.prepare(installID: Self.installID) }
        await asked.wait()
        launch.cancel()
        apple.open()
        await launch.value
        #expect(keys.attestedCount == 1)
        #expect(transport.callCount == 0)
    }

    @Test func theBackoffEndsAfterItsLength() async throws {
        let transport = StubTransport([Self.edge(attestStatus: 400)], fallback: Self.edge(attestStatus: 204))
        let clock = FixedClock(Self.now)
        let attestor = client(transport, clock: clock)

        await attestor.prepare(installID: Self.installID)
        clock.advance(by: AppAttestClient.rejectionBackoff - 1)
        await attestor.prepare(installID: Self.installID)
        #expect(transport.callCount == 1)

        clock.advance(by: 2)
        await attestor.prepare(installID: Self.installID)
        #expect(transport.callCount == 2)
        let headers = await attestor.assertionHeaders(for: Data("body".utf8), installID: Self.installID)
        #expect(headers[AttestHeaders.keyID] == "key-2")
    }

    @Test func aKeyTheServerRefusesStopsHeadersForTheBackoff() async throws {
        let transport = StubTransport(always: Self.edge(attestStatus: 204))
        let attestor = client(transport)
        await attestor.prepare(installID: Self.installID)
        let before = await attestor.assertionHeaders(for: Data("body".utf8), installID: Self.installID)
        #expect(!before.isEmpty)

        await attestor.invalidate()
        #expect(await attestor.assertionHeaders(for: Data("body".utf8), installID: Self.installID).isEmpty)
        await attestor.prepare(installID: Self.installID)
        #expect(transport.callCount == 1, "no new registration during the back-off")
    }

    @Test func aClockMovedBackEndsTheBackoff() async throws {
        let transport = StubTransport([Self.edge(attestStatus: 400)], fallback: Self.edge(attestStatus: 204))
        let clock = FixedClock(Self.now)
        let attestor = client(transport, clock: clock)

        await attestor.prepare(installID: Self.installID)
        clock.advance(by: -2 * AppAttestClient.rejectionBackoff)
        await attestor.prepare(installID: Self.installID)
        #expect(transport.callCount == 2)
    }

    @Test func appleBeingDownKeepsTheKeyForTheNextLaunch() async throws {
        let transport = StubTransport(always: Self.edge(attestStatus: 204))
        let keys = StubAttestKeys(attestResult: { throw DCError(.serverUnavailable) })
        let attestor = client(transport, keys: keys)

        await attestor.prepare(installID: Self.installID)
        await attestor.prepare(installID: Self.installID)
        #expect(keys.generatedCount == 1)
        #expect(keys.attestedCount == 2, "no back-off: Apple asks for a later retry")
        #expect(transport.callCount == 0)
    }
}
