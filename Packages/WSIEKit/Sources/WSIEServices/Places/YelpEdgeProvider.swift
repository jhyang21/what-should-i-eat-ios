import Foundation

/// Yelp results through the `wsie_nearby` edge function. The app never
/// calls Yelp itself and never holds a Yelp key.
///
/// The function walks the term ladder server-side, so one search is one
/// request. Searches go out one at a time: an App Attest assertion's counter
/// must rise on every call, and two in flight could arrive out of order.
public struct YelpEdgeProvider: RestaurantProvider {
    public let source = PlaceSource.yelp

    static let functionName = "wsie_nearby"
    /// The server gives the whole ladder 8 s; this leaves room for the trip.
    static let timeout: TimeInterval = 12

    private let config: EdgeConfig?
    private let installID: InstallID
    private let transport: any Transport
    private let attestor: any AppAttesting
    private let gate = SerialGate()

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
        let body = try Self.encode(NearbyRequestBody(query: query, installID: installID))
        let (transport, attestor, installID) = (self.transport, self.attestor, self.installID)

        return try await gate.run {
            let headers = await attestor.assertionHeaders(for: body, installID: installID)
            var (data, response) = try await Self.post(body, headers: headers, config: config, transport: transport)
            if response.statusCode == 401 && !headers.isEmpty {
                // Grace: a key the server no longer knows should not cost the
                // user Yelp results. Drop it and ask once more without one.
                await attestor.invalidate()
                (data, response) = try await Self.post(body, headers: [:], config: config, transport: transport)
            }
            return try Self.result(data: data, response: response, ladder: query.search.ladder)
        }
    }

    // MARK: - Request

    /// Sorted keys, so the same search always signs the same bytes.
    static func encode(_ body: NearbyRequestBody) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            return try encoder.encode(body)
        } catch {
            throw ProviderFailure.badRequest
        }
    }

    private static func post(
        _ body: Data,
        headers: [String: String],
        config: EdgeConfig,
        transport: any Transport
    ) async throws -> (Data, HTTPURLResponse) {
        var request = config.request(function: functionName, body: body, timeout: timeout)
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        do {
            return try await transport.send(request)
        } catch {
            switch NetworkFailureKind(error) {
            case .cancelled: throw CancellationError()
            case .offline: throw ProviderFailure.offline
            case .timeout: throw ProviderFailure.timeout
            case .other: throw ProviderFailure.unavailable
            }
        }
    }

    // MARK: - Response

    static func result(data: Data, response: HTTPURLResponse, ladder: [String]) throws -> ProviderResult {
        switch response.statusCode {
        case 200:
            return try decode(data, ladder: ladder)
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

    static func decode(_ data: Data, ladder: [String]) throws -> ProviderResult {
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
            attribution: body.attribution?.attribution ?? .yelpDefault
        )
    }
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
    let radiusM: Int?
    let priceMax: Int?
    let openNow: Bool?
    let sort: String?
    let limit: Int?

    init(query: ProviderQuery, installID: InstallID) {
        // About 11 m: no more precise than a restaurant search needs.
        let origin = query.origin.rounded(toPlaces: 4)
        let filters = query.filters
        installId = installID.value
        lat = origin.latitude
        lng = origin.longitude
        terms = query.search.ladder
        qualifier = query.search.edgeQualifier
        radiusM = filters.radiusMeters
        priceMax = filters.priceMax
        openNow = filters.openNow ? true : nil
        sort = filters.sort.rawValue
        limit = filters.limit
    }
}

struct NearbyResponseBody: Decodable {
    let source: String
    let matchedTerm: String?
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
