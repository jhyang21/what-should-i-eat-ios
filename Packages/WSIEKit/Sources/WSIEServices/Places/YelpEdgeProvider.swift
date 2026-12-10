import Foundation
import Synchronization

/// Yelp results through the `wsie_nearby` edge function. The app never
/// calls Yelp itself and never holds a Yelp key.
///
/// The function walks the term ladder server-side, so one search is one
/// request. Searches go out one at a time across the whole process, however
/// many providers exist: an App Attest assertion's counter must rise on
/// every call, and two in flight could arrive out of order.
public struct YelpEdgeProvider: RestaurantProvider {
    public let source = PlaceSource.yelp

    static let functionName = "wsie_nearby"
    /// The server gives the whole ladder 8 s; this leaves room for the trip.
    static let timeout: TimeInterval = 12
    /// How many diet words one request carries. `wsie_nearby` takes one
    /// (`qualifier`) today. Owner: the edge-function owner. When the function
    /// takes `qualifiers: [String]`, change this line to `.list`; nothing
    /// else on the client changes.
    static let qualifierEncoding = QualifierEncoding.single

    private let config: EdgeConfig?
    private let installID: InstallID
    private let transport: any Transport
    private let attestor: any AppAttesting
    /// One for the process: the attest key and its counter are per device.
    private static let gate = SerialGate()
    /// Shared by copies of this provider and lasts as long as it does, so
    /// the composition root keeps one provider.
    private let enforcement = AttestEnforcementMemory()

    /// - Parameter config: nil when the build has no Supabase URL or anon
    ///   key; every search then fails with `.notConfigured` without touching
    ///   the network, and the coordinator falls back to Apple.
    public init(
        config: EdgeConfig?,
        installID: InstallID,
        transport: any Transport,
        attestor: any AppAttesting = NoAppAttest()
    ) {
        self.config = config
        self.installID = installID
        self.transport = transport
        self.attestor = attestor
    }

    public func search(_ query: ProviderQuery) async throws -> ProviderResult {
        guard let config else { throw ProviderFailure.notConfigured }
        guard !query.search.ladder.isEmpty else {
            return ProviderResult(places: [], matchedTerm: nil, rung: nil, attribution: .yelpDefault)
        }
        let request = NearbyRequestBody(query: query, installID: installID)
        let body = try Self.encode(request)
        let unapplied = query.search.qualifiers.filter { !request.sentQualifiers.contains($0) }

        return try await Self.gate.run {
            var headers = await attestor.assertionHeaders(for: body, installID: installID)
            var (data, response) = try await post(body, headers: headers, config: config)
            if response.statusCode == 401 && !headers.isEmpty {
                await attestor.invalidate()
                // Under grace, a key the server no longer knows should not
                // cost the person Yelp results: ask once more without one.
                // Under enforce that request is refused too, so once the
                // server has shown it enforces, skip it.
                if !enforcement.serverEnforces {
                    headers = [:]
                    (data, response) = try await post(body, headers: headers, config: config)
                }
            }
            // Only enforce mode refuses a request sent without headers.
            if headers.isEmpty && Self.isAttestRefusal(data: data, response: response) {
                enforcement.noteEnforced()
            }
            return try Self.result(
                data: data,
                response: response,
                ladder: query.search.ladder,
                unappliedQualifiers: unapplied
            )
        }
    }

    // MARK: - Request

    /// The same search always signs the same bytes.
    static func encode(_ body: NearbyRequestBody) throws -> Data {
        do {
            return try EdgeJSON.encode(body)
        } catch {
            throw ProviderFailure.badRequest
        }
    }

    private func post(
        _ body: Data,
        headers: [String: String],
        config: EdgeConfig
    ) async throws -> (Data, HTTPURLResponse) {
        var request = config.request(function: Self.functionName, body: body, timeout: Self.timeout)
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        do {
            return try await transport.send(request)
        } catch {
            throw NetworkFailureKind(error).providerError
        }
    }

    // MARK: - Response

    static func result(
        data: Data,
        response: HTTPURLResponse,
        ladder: [String],
        unappliedQualifiers: [String]
    ) throws -> ProviderResult {
        switch response.statusCode {
        case 200:
            return try decode(data, ladder: ladder, unappliedQualifiers: unappliedQualifiers)
        case 400:
            throw ProviderFailure.badRequest
        case 401:
            throw ProviderFailure.attestRejected
        case 404:
            // The function is not deployed: as good as no key.
            throw ProviderFailure.notConfigured
        case 429:
            throw ProviderFailure.rateLimited
        case 503 where (try? JSONDecoder().decode(EdgeErrorBody.self, from: data))?.error == "not_configured":
            throw ProviderFailure.notConfigured
        case 500...599:
            throw ProviderFailure.server(status: response.statusCode)
        default:
            throw ProviderFailure.unavailable
        }
    }

    /// A 401 `attest_failed`, not the gateway refusing the anon key (also
    /// 401, with another body).
    static func isAttestRefusal(data: Data, response: HTTPURLResponse) -> Bool {
        response.statusCode == 401
            && (try? JSONDecoder().decode(EdgeErrorBody.self, from: data))?.error == "attest_failed"
    }

    static func decode(_ data: Data, ladder: [String], unappliedQualifiers: [String]) throws -> ProviderResult {
        guard let body = try? JSONDecoder().decode(NearbyResponseBody.self, from: data),
              body.source == "yelp"
        else { throw ProviderFailure.malformed }

        var places: [Place] = []
        var seen = Set<String>()
        for dto in body.places {
            guard let place = dto.place, seen.insert(place.ref.id).inserted else { continue }
            places.append(place)
        }

        let rung = places.isEmpty ? nil : body.rung.flatMap { ladder.indices.contains($0) ? $0 : nil }
        return ProviderResult(
            places: places,
            matchedTerm: rung.map { ladder[$0] },
            rung: rung,
            attribution: body.attribution?.attribution ?? .yelpDefault,
            unappliedQualifiers: unappliedQualifiers
        )
    }
}

/// Whether `wsie_nearby` has shown it runs with `WSIE_ATTEST_MODE=enforce`.
/// Only enforce refuses a search sent without headers (401
/// `attest_failed`), so one such refusal proves it; grace and off serve it. Never reset: if the server
/// goes back to grace, the only loss is the headerless retry.
final class AttestEnforcementMemory: Sendable {
    private let enforced = Mutex(false)

    var serverEnforces: Bool { enforced.withLock { $0 } }

    func noteEnforced() {
        enforced.withLock { $0 = true }
    }
}

/// How `NearbyRequestBody` carries the search's edge qualifiers.
enum QualifierEncoding: Sendable {
    /// The first one, in preset order, as `qualifier`; the rest go unsent.
    case single
    /// All of them, in preset order, as `qualifiers`.
    case list
}

// MARK: - Wire types (supabase/functions/wsie_nearby, README "Contract")

/// The search request. Optional fields left nil are left out of the JSON;
/// the function refuses unknown fields, so nothing else may be added here.
struct NearbyRequestBody: Encodable, Equatable {
    let installId: String
    let lat: Double
    let lng: Double
    let terms: [String]
    let qualifier: String?
    let qualifiers: [String]?
    let radiusM: Int?
    let priceMax: Int?
    let openNow: Bool?
    let sort: String?
    let limit: Int?

    /// The diet words this request carries, in preset order.
    var sentQualifiers: [String] { qualifiers ?? qualifier.map { [$0] } ?? [] }

    init(
        query: ProviderQuery,
        installID: InstallID,
        encoding: QualifierEncoding = YelpEdgeProvider.qualifierEncoding
    ) {
        // About 11 m: no more precise than a restaurant search needs.
        let origin = query.origin.rounded(toPlaces: 4)
        let filters = query.filters
        installId = installID.value
        lat = origin.latitude
        lng = origin.longitude
        terms = query.search.ladder
        let edge = query.search.edgeQualifiers
        switch encoding {
        case .single:
            qualifier = edge.first
            qualifiers = nil
        case .list:
            qualifier = nil
            qualifiers = edge.isEmpty ? nil : edge
        }
        radiusM = filters.radiusMeters
        priceMax = filters.priceMax
        openNow = filters.openNow ? true : nil
        sort = filters.sort.rawValue
        limit = filters.limit
    }
}

/// The fields read from the answer. `matchedTerm` is not one: the term comes
/// from `rung` and the ladder sent, so it can only be a term this app asked
/// for.
struct NearbyResponseBody: Decodable {
    let source: String
    let rung: Int?
    let places: [PlaceDTO]
    let attribution: AttributionDTO?

    struct PlaceDTO: Decodable {
        let id: String
        let name: String
        let rating: Double?
        let reviewCount: Int?
        let price: String?
        let distanceM: Double?
        let lat: Double?
        let lng: Double?
        let address: String?
        let categories: [String]?
        let url: String?
        let isClosedNow: Bool?

        var place: Place? {
            guard !id.isEmpty, !name.isEmpty else { return nil }
            return Place(
                ref: PlaceRef(source: .yelp, id: id),
                name: name,
                distanceMeters: distanceM,
                coordinate: lat.flatMap { lat in lng.map { GeoPoint(latitude: lat, longitude: $0) } },
                address: address,
                rating: rating,
                reviewCount: reviewCount,
                priceLevel: Place.priceLevel(fromDollars: price),
                categories: categories ?? [],
                link: url.flatMap(YelpLinks.yelpPage),
                isClosedNow: isClosedNow
            )
        }
    }

    struct AttributionDTO: Decodable {
        let text: String
        let url: String?

        var attribution: Attribution {
            Attribution(text: text, url: url.flatMap(YelpLinks.yelpPage) ?? Attribution.yelpDefault.url)
        }
    }
}

enum YelpLinks {
    /// Only an https page on yelp.com opens; anything else is dropped.
    static func yelpPage(_ raw: String) -> URL? {
        guard let url = URL(string: raw), url.scheme == "https", let host = url.host()?.lowercased(),
              host == "yelp.com" || host.hasSuffix(".yelp.com")
        else { return nil }
        return url
    }
}
