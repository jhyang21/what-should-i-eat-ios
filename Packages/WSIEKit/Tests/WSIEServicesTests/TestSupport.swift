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

/// Records attestation calls and hands out fixed headers.
final class StubAttestor: AppAttesting {
    private let headers: [String: String]
    private let state = Mutex<(bodies: [Data], invalidations: Int)>(([], 0))

    init(headers: [String: String]) {
        self.headers = headers
    }

    var bodies: [Data] { state.withLock { $0.bodies } }
    var invalidations: Int { state.withLock { $0.invalidations } }

    func assertionHeaders(for body: Data, installID: InstallID) async -> [String: String] {
        state.withLock { $0.bodies.append(body) }
        return invalidations > 0 ? [:] : headers
    }

    func invalidate() async {
        state.withLock { $0.invalidations += 1 }
    }
}

/// A fake Apple Maps search: canned hits per query text.
struct StubLocalSearch: LocalSearching {
    let hits: @Sendable (String) throws -> [LocalSearchHit]

    func search(_ text: String, near center: GeoPoint, radiusMeters: Double) async throws -> [LocalSearchHit] {
        try hits(text)
    }
}

enum TestValues {
    /// The install ID the edge-function tests use.
    static let installID = InstallID("abcdef12-3456-4789-8abc-def012345678")!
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

    static func jsonObject(_ data: Data?) throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: data ?? Data())
        guard let dictionary = object as? [String: Any] else { throw URLError(.cannotParseResponse) }
        return dictionary
    }
}
