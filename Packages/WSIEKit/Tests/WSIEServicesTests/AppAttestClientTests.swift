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

        await attestor.invalidate(installID: Self.installID)
        #expect(await attestor.assertionHeaders(for: Data("body".utf8), installID: Self.installID).isEmpty)
        await attestor.prepare(installID: Self.installID)
        #expect(transport.callCount == 1, "no new registration during the back-off")
    }

    /// "Delete everything" gives a new install id, and the Keychain outlives
    /// it (and an uninstall). Here the wipe's clear failed, the worst case:
    /// a new client on the same store, under install B, must neither sign
    /// with install A's key nor register it under B, which would link A and
    /// B on the server (app spec 2.1, "Install-bound state").
    @Test func anotherInstallNeverUsesTheOldKey() async throws {
        let installB = TestValues.otherInstallID
        let transport = StubTransport(always: Self.edge(attestStatus: 204))
        let keys = StubAttestKeys()
        let keychain = InMemoryAttestStateStore()
        let installA = client(transport, keys: keys, store: keychain)
        await installA.prepare(installID: Self.installID)
        let keyA = try #require(await installA.assertionHeaders(for: Data("a".utf8), installID: Self.installID)[AttestHeaders.keyID])

        let afterWipe = client(transport, keys: keys, store: keychain)
        #expect(await afterWipe.assertionHeaders(for: Data("b".utf8), installID: installB).isEmpty,
                "no headers before B's own key is registered")
        await afterWipe.prepare(installID: installB)
        let headers = await afterWipe.assertionHeaders(for: Data("b".utf8), installID: installB)
        let keyB = try #require(headers[AttestHeaders.keyID])
        #expect(keyB != keyA)

        let registrations = try transport.requests.filter(Self.isRegistration).map { try TestValues.jsonObject($0.httpBody) }
        #expect(registrations.map { $0["installId"] as? String } == [Self.installID.value, installB.value])
        #expect(registrations.map { $0["keyId"] as? String } == [keyA, keyB])
    }

    /// A refusal that comes back for install A after B has registered, from
    /// a request A sent before the wipe, leaves B's key and gives B no
    /// back-off.
    @Test func aLateRefusalOfTheOldInstallKeepsTheNewKey() async throws {
        let installB = TestValues.otherInstallID
        let transport = StubTransport(always: Self.edge(attestStatus: 204))
        let keychain = InMemoryAttestStateStore()
        await client(transport, store: keychain).prepare(installID: Self.installID)
        let afterWipe = client(transport, store: keychain)
        await afterWipe.prepare(installID: installB)
        let before = await afterWipe.assertionHeaders(for: Data("b".utf8), installID: installB)
        #expect(!before.isEmpty)

        await afterWipe.invalidate(installID: Self.installID)
        let after = await afterWipe.assertionHeaders(for: Data("b".utf8), installID: installB)
        #expect(after[AttestHeaders.keyID] == before[AttestHeaders.keyID])
    }

    /// An assertion of install A that fails after the wipe, once B has
    /// registered, must not overwrite B's state with A's back-off: the
    /// write goes only over the state A read.
    @Test func aLateFailedAssertionOfTheOldInstallKeepsTheNewKey() async throws {
        let installB = TestValues.otherInstallID
        let failing = StubAttestKeys.FailingAssertion(key: "key-1")
        let keys = StubAttestKeys(failingAssertion: failing)
        let transport = StubTransport(always: Self.edge(attestStatus: 204))
        let attestor = client(transport, keys: keys)
        await attestor.prepare(installID: Self.installID)

        let oldSearch = Task { await attestor.assertionHeaders(for: Data("a".utf8), installID: Self.installID) }
        await failing.started.wait()
        await attestor.forget()
        await attestor.prepare(installID: installB)
        let before = await attestor.assertionHeaders(for: Data("b".utf8), installID: installB)
        #expect(before[AttestHeaders.keyID] == "key-2")

        failing.gate.open()
        #expect(await oldSearch.value.isEmpty)
        let after = await attestor.assertionHeaders(for: Data("b".utf8), installID: installB)
        #expect(after[AttestHeaders.keyID] == "key-2")
        await attestor.prepare(installID: installB)
        #expect(transport.requests.filter(Self.isRegistration).count == 2, "B registers once")
    }

    /// Where install A's `prepare` can write once it resumes: a failed
    /// key, a new key, a registration the server took, one it refused.
    enum LateWrite: CaseIterable, Sendable {
        case keyFailed, keyMade, registered, rejected
    }

    /// Install A's `prepare` is held at each of its writes while the wipe
    /// clears the state and B registers; when A resumes, its write is
    /// refused and B's state stands. In the app one client runs one
    /// `prepare` at a time and the root orders them (app-spec 2.1), so A
    /// runs here on a client of its own over the same store: the slot's
    /// check is what this proves, whoever writes.
    @Test(arguments: LateWrite.allCases)
    func aLateWriteOfTheOldInstallKeepsTheNewState(_ write: LateWrite) async throws {
        let keychain = InMemoryAttestStateStore()
        let heldKey: StubAttestKeys.HeldKey? = switch write {
        case .keyFailed: StubAttestKeys.HeldKey(fails: true)
        case .keyMade: StubAttestKeys.HeldKey(fails: false)
        case .registered, .rejected: nil
        }
        // A waits in `generateKey` or, once its key is saved, in `attestKey`.
        let started = heldKey?.started ?? Latch(), release = heldKey?.gate ?? Latch()
        let keysA = heldKey == nil
            ? StubAttestKeys(attestStarted: started, attestGate: release)
            : StubAttestKeys(heldKey: heldKey)
        let answer = write == .rejected ? 400 : 204
        let installA = client(StubTransport(always: Self.edge(attestStatus: answer)), keys: keysA, store: keychain)
        let launchA = Task { await installA.prepare(installID: Self.installID) }
        await started.wait()

        let transportB = StubTransport(always: Self.edge(attestStatus: 204))
        let installB = client(transportB, keys: StubAttestKeys(), store: keychain)
        await installB.forget()
        await installB.prepare(installID: TestValues.otherInstallID)
        let stateB = try #require(keychain.load())
        #expect(stateB.install == InstallTag(TestValues.otherInstallID))
        #expect(stateB.registered)

        release.open()
        await launchA.value
        #expect(keychain.load() == stateB, "A's late write replaced B's state")
        #expect(!(await installB.assertionHeaders(for: Data("b".utf8), installID: TestValues.otherInstallID)).isEmpty)
    }

    /// The slot writes only over the state the caller saw.
    @Test func theSlotWritesOnlyOverTheTagTheCallerSaw() {
        let slot = AttestStateSlot(InMemoryAttestStateStore())
        let a = InstallTag(Self.installID), b = InstallTag(TestValues.otherInstallID)
        #expect(slot.save(AttestState(install: a, keyID: "key-a"), over: nil))
        #expect(!slot.save(AttestState(install: b, keyID: "key-b"), over: nil))
        #expect(slot.save(AttestState(install: b, keyID: "key-b"), over: a))
        #expect(!slot.save(AttestState(install: a, keyID: "key-a"), over: a))
        #expect(slot.load()?.keyID == "key-b")
    }

    /// State written before the tag existed counts as another install's.
    @Test func stateWithNoInstallTagIsNotUsed() async throws {
        let keychain = InMemoryAttestStateStore()
        let untagged = try JSONDecoder().decode(AttestState.self, from: Data(#"{"keyID":"key-old","registered":true}"#.utf8))
        keychain.save(untagged)
        let transport = StubTransport(always: Self.edge(attestStatus: 204))
        let attestor = client(transport, store: keychain)
        #expect(await attestor.assertionHeaders(for: Data("body".utf8), installID: Self.installID).isEmpty)
        await attestor.prepare(installID: Self.installID)
        #expect(await attestor.assertionHeaders(for: Data("body".utf8), installID: Self.installID)[AttestHeaders.keyID] == "key-1")
    }

    /// Another install's back-off goes with its key, and a back-off holds
    /// for the install that earned it.
    @Test func theBackoffBelongsToItsInstall() async throws {
        let installB = TestValues.otherInstallID
        let transport = StubTransport([Self.edge(attestStatus: 400)], fallback: Self.edge(attestStatus: 204))
        let attestor = client(transport)
        await attestor.prepare(installID: Self.installID)
        await attestor.prepare(installID: Self.installID)
        #expect(transport.callCount == 1)
        await attestor.prepare(installID: installB)
        #expect(transport.callCount == 2)
    }

    /// The wipe's best-effort clear empties the store.
    @Test func forgetClearsTheStoredState() async throws {
        let keychain = InMemoryAttestStateStore()
        let attestor = client(StubTransport(always: Self.edge(attestStatus: 204)), store: keychain)
        await attestor.prepare(installID: Self.installID)
        #expect(keychain.load() != nil)
        await attestor.forget()
        #expect(keychain.load() == nil)
    }

    /// A build with the Yelp switch off (app spec 2.1): a key an earlier
    /// build registered goes at launch, and at a wipe, and nothing signs.
    @Test func noAppAttestClearsAnEarlierBuildsKey() async throws {
        let keychain = InMemoryAttestStateStore()
        let earlier = client(StubTransport(always: Self.edge(attestStatus: 204)), store: keychain)
        let retired = NoAppAttest(clearing: { keychain.clear() })
        await earlier.prepare(installID: Self.installID)
        #expect(keychain.load() != nil)
        #expect(await retired.assertionHeaders(for: Data("body".utf8), installID: Self.installID).isEmpty)
        await retired.prepare(installID: Self.installID)
        #expect(keychain.load() == nil)

        await earlier.prepare(installID: Self.installID)
        #expect(keychain.load() != nil)
        await retired.forget()
        #expect(keychain.load() == nil)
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
