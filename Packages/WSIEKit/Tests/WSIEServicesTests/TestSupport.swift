import DeviceCheck
import Foundation
import Synchronization
@testable import WSIEServices

/// A `Transport` that answers from a script and records every request. No
/// test opens a socket.
final class StubTransport: Transport {
    typealias Responder = @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)

    private let responders: Mutex<[Responder]>
    private let fallback: Responder?
    private let log = Mutex<[URLRequest]>([])

    /// Answers with `responders` in order, then `fallback` for every later
    /// call. With neither left, the test failed to expect a call.
    init(_ responders: [Responder] = [], fallback: Responder? = nil) {
        self.responders = Mutex(responders)
        self.fallback = fallback
    }

    /// The same answer every time.
    convenience init(always responder: @escaping Responder) {
        self.init([], fallback: responder)
    }

    var requests: [URLRequest] { log.withLock { $0 } }
    var callCount: Int { requests.count }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        log.withLock { $0.append(request) }
        let next: Responder? = responders.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        guard let responder = next ?? fallback else { throw URLError(.unsupportedURL) }
        return try responder(request)
    }

    static func status(_ code: Int, json: String = "{}", headers: [String: String] = [:]) -> Responder {
        { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)!
            return (Data(json.utf8), response)
        }
    }

    static func failing(_ code: URLError.Code) -> Responder {
        { _ in throw URLError(code) }
    }
}

/// A `Transport` whose first request waits until `release` opens, then
/// answers from `inner`; `started` opens when that request arrives. Later
/// requests go straight through. For a request sent and not yet answered.
final class HeldTransport: Transport {
    let started = Latch()
    let release = Latch()
    private let inner: StubTransport
    private let calls = Mutex(0)

    init(_ inner: StubTransport) {
        self.inner = inner
    }

    /// Requests that reached `send`, the held one included.
    var callCount: Int { calls.withLock { $0 } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let first = calls.withLock { count -> Bool in
            count += 1
            return count == 1
        }
        if first {
            started.open()
            await release.wait()
        }
        return try await inner.send(request)
    }
}

/// Online, but the answer waits until `release` opens; `started` opens
/// when the check is asked. For a flush waiting on the network check.
final class HeldReachability: ReachabilityProviding {
    let started = Latch()
    let release = Latch()

    func isOnline() async -> Bool {
        started.open()
        await release.wait()
        return true
    }
}

/// Records attestation calls and hands out fixed headers.
final class StubAttestor: AppAttesting {
    private let headers: [String: String]
    private let keepsHeadersAfterInvalidate: Bool
    private let state = Mutex<(bodies: [Data], invalidated: [InstallID])>(([], []))

    /// - Parameter keepsHeadersAfterInvalidate: true stands for a device
    ///   that has a fresh key registered by the next search.
    init(headers: [String: String], keepsHeadersAfterInvalidate: Bool = false) {
        self.headers = headers
        self.keepsHeadersAfterInvalidate = keepsHeadersAfterInvalidate
    }

    var bodies: [Data] { state.withLock { $0.bodies } }
    /// The install id of each `invalidate` call, in order.
    var invalidated: [InstallID] { state.withLock { $0.invalidated } }

    func prepare(installID: InstallID) async {}

    func assertionHeaders(for body: Data, installID: InstallID) async -> [String: String] {
        state.withLock { $0.bodies.append(body) }
        return !invalidated.isEmpty && !keepsHeadersAfterInvalidate ? [:] : headers
    }

    func invalidate(installID: InstallID) async {
        state.withLock { $0.invalidated.append(installID) }
    }

    func forget() async {}
}

/// A fake Apple Maps search: canned hits per query text.
struct StubLocalSearch: LocalSearching {
    let hits: @Sendable (String) throws -> [LocalSearchHit]

    func search(_ text: String, near center: GeoPoint, radiusMeters: Double) async throws -> [LocalSearchHit] {
        try hits(text)
    }
}

/// A one-way gate for ordering tasks in a test: `wait()` returns once
/// `open()` has been called, at once if it already was.
final class Latch: Sendable {
    private let state = Mutex<(open: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))

    var isOpen: Bool { state.withLock { $0.open } }

    func open() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.open = true
            let waiting = state.waiters
            state.waiters = []
            return waiting
        }
        for waiter in waiters { waiter.resume() }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { state -> Bool in
                if state.open { return true }
                state.waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }
}

/// App Attest's key calls with no Secure Enclave: keys are "key-1",
/// "key-2", … and an assertion is the key ID's bytes.
final class StubAttestKeys: AttestKeyService {
    /// An assertion with `key` waits for `gate`, then fails as a key that
    /// can no longer sign; `started` opens when it is asked.
    struct FailingAssertion: Sendable {
        let key: String
        let started = Latch()
        let gate = Latch()
    }

    /// A `generateKey` that waits for `gate` once `started` opens, then
    /// gives its key, or throws if `fails`.
    struct HeldKey: Sendable {
        let fails: Bool
        let started = Latch()
        let gate = Latch()
    }

    struct KeyFailed: Error {}

    let isSupported = true
    private let attestResult: @Sendable () throws -> Data
    private let attestStarted: Latch?
    private let attestGate: Latch?
    private let heldKey: HeldKey?
    private let failingAssertion: FailingAssertion?
    private let calls = Mutex<(generated: Int, attested: Int)>((0, 0))

    /// - Parameters:
    ///   - attestStarted: opened when `attestKey` is entered.
    ///   - attestGate: when set, `attestKey` waits for it to open.
    init(
        attestStarted: Latch? = nil,
        attestGate: Latch? = nil,
        heldKey: HeldKey? = nil,
        failingAssertion: FailingAssertion? = nil,
        attestResult: @escaping @Sendable () throws -> Data = { Data("attestation".utf8) }
    ) {
        self.attestStarted = attestStarted
        self.attestGate = attestGate
        self.heldKey = heldKey
        self.failingAssertion = failingAssertion
        self.attestResult = attestResult
    }

    var generatedCount: Int { calls.withLock { $0.generated } }
    var attestedCount: Int { calls.withLock { $0.attested } }

    func generateKey() async throws -> String {
        let count = calls.withLock { calls -> Int in
            calls.generated += 1
            return calls.generated
        }
        if let heldKey {
            heldKey.started.open()
            await heldKey.gate.wait()
            if heldKey.fails { throw KeyFailed() }
        }
        return "key-\(count)"
    }

    func attestKey(_ keyID: String, clientDataHash: Data) async throws -> Data {
        calls.withLock { $0.attested += 1 }
        attestStarted?.open()
        await attestGate?.wait()
        return try attestResult()
    }

    func generateAssertion(_ keyID: String, clientDataHash: Data) async throws -> Data {
        if let failing = failingAssertion, failing.key == keyID {
            failing.started.open()
            await failing.gate.wait()
            throw DCError(.invalidKey)
        }
        return Data(keyID.utf8)
    }
}

/// `AttestState` in memory, in place of the Keychain. Like the Keychain it
/// outlives a client, so a relaunch or a wipe is a new client on it.
final class InMemoryAttestStateStore: AttestStateStoring {
    private let state = Mutex<AttestState?>(nil)

    func load() -> AttestState? { state.withLock { $0 } }
    func save(_ value: AttestState) { state.withLock { $0 = value } }
    func clear() { state.withLock { $0 = nil } }
}

enum TestValues {
    /// The install ID the edge-function tests use.
    static let installID = InstallID("abcdef12-3456-4789-8abc-def012345678")!
    /// The install after "Delete everything" or a reinstall.
    static let otherInstallID = InstallID("0b0b0b0b-3456-4789-8abc-def012345678")!
    static let config = EdgeConfig(baseURL: URL(string: "https://example.supabase.co")!, anonKey: "test-anon-key")!
    static let origin = GeoPoint(latitude: 37.78373, longitude: -122.41721)
    static let pho = DishSearch(term: "pho", alt: ["vietnamese noodle soup"], fallback: "vietnamese")

    /// What `wsie_nearby` answers for its Yelp test fixture (`index_test.ts`,
    /// "only allow-listed fields leave").
    static let nearbyFixtureJSON = #"""
    {
      "source": "yelp",
      "matchedTerm": "pho",
      "rung": 0,
      "places": [
        {
          "id": "synthPho0000000000001a",
          "name": "Pho Synthetic One",
          "rating": 4.5,
          "reviewCount": 812,
          "price": "$$",
          "distanceM": 413,
          "lat": 37.78412,
          "lng": -122.41893,
          "address": "100 Example St, San Francisco, CA 94102",
          "categories": ["Vietnamese", "Noodles"],
          "url": "https://www.yelp.com/biz/pho-synthetic-one-san-francisco?adjust_creative=SYNTHCLIENT&utm_campaign=yelp_api_v3&utm_medium=api_v3_business_search&utm_source=SYNTHCLIENT",
          "isClosedNow": false
        },
        {
          "id": "synthPho0000000000002b",
          "name": "Synthetic Noodle House",
          "rating": 4.0,
          "reviewCount": 233,
          "price": "$",
          "distanceM": 890,
          "lat": 37.78201,
          "lng": -122.41511,
          "address": "250 Sample Ave, San Francisco, CA 94103",
          "categories": ["Vietnamese"],
          "url": "https://www.yelp.com/biz/synthetic-noodle-house-san-francisco",
          "isClosedNow": true
        },
        {
          "id": "synthPho0000000000004d",
          "name": "Synthetic Bánh Mì & Phở",
          "rating": 4.0,
          "reviewCount": 61,
          "price": null,
          "distanceM": 1534,
          "lat": 37.7861,
          "lng": -122.4102,
          "address": "7 Placeholder Plz, San Francisco, CA 94108",
          "categories": ["Vietnamese", "Sandwiches"],
          "url": "https://www.yelp.com/biz/synthetic-banh-mi-and-pho-san-francisco",
          "isClosedNow": null
        }
      ],
      "attribution": { "text": "Results from Yelp", "url": "https://www.yelp.com" }
    }
    """#

    static let emptyNearbyJSON = #"""
    {"source":"yelp","matchedTerm":null,"rung":null,"places":[],"attribution":{"text":"Results from Yelp","url":"https://www.yelp.com"}}
    """#

    /// What the Supabase gateway answers when it refuses the anon key: a
    /// 401 whose body is not the functions' `{ "error": ... }` envelope.
    static let gatewayRefusalBody = #"{"code":401,"message":"Missing authorization header"}"#
    static let gatewayRefusal = StubTransport.status(401, json: gatewayRefusalBody)
    static let attestFailed = StubTransport.status(401, json: #"{"error":"attest_failed"}"#)

    /// The names, lowercased, of every header whose value holds the anon
    /// key. The contract allows `apikey` alone (supabase/README.md,
    /// "Contract"), so a bearer header, or the key in any other header,
    /// shows up here.
    static func headersCarryingTheKey(_ request: URLRequest) -> Set<String> {
        Set((request.allHTTPHeaderFields ?? [:]).filter { $0.value.contains(config.anonKey) }.keys.map { $0.lowercased() })
    }

    static func jsonObject(_ data: Data?) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: data ?? Data())
        guard let dictionary = object as? [String: Any] else { throw URLError(.cannotParseResponse) }
        return dictionary
    }
}
