import Foundation
import Synchronization
import WSIEData

/// Yelp results through the `wsie_nearby` edge function. The app never
/// calls Yelp itself and never holds a Yelp key.
///
/// The function walks the term ladder server-side, so one search is one
/// request. Requests (searches and lookups by id) go out one at a time
/// across the whole process, however many providers exist: an App Attest
/// assertion's counter must rise on every call, and two in flight could
/// arrive out of order.
public struct YelpEdgeProvider: RestaurantProvider, ProviderPlaceLookup {
    public let source = PlaceSource.yelp

    static let functionName = "wsie_nearby"
    /// The server gives the whole ladder, or one lookup, 8 s; this leaves
    /// room for the trip.
    static let timeout: TimeInterval = 12

    private let config: EdgeConfig?
    private let installID: InstallID
    private let transport: any Transport
    private let attestor: any AppAttesting
    /// Reads a 429's `Retry-After` when it is a date.
    private let clock: any ServiceClock
    /// One for the process: the attest key and its counter are per device.
    private static let gate = SerialGate()
    /// Shared by copies of this provider and lasts as long as it does, so
    /// the composition root keeps one provider.
    private let enforcement = AttestEnforcementMemory()

    /// - Parameter config: nil when the build has no Supabase URL or anon
    ///   key; every search and lookup then fails with `.notConfigured`
    ///   without touching the network, and the coordinator falls back to
    ///   Apple.
    public init(
        config: EdgeConfig?,
        installID: InstallID,
        transport: any Transport,
        attestor: any AppAttesting = NoAppAttest(),
        clock: any ServiceClock = SystemClock()
    ) {
        self.config = config
        self.installID = installID
        self.transport = transport
        self.attestor = attestor
        self.clock = clock
    }

    public func search(_ query: ProviderQuery) async throws -> ProviderResult {
        guard let config else { throw ProviderFailure.notConfigured }
        let unapplied = Self.unapplied(query).qualifiers
        guard !query.search.ladder.isEmpty else {
            return ProviderResult(places: [], matchedTerm: nil, rung: nil, attribution: .yelpDefault,
                                  unappliedQualifiers: unapplied)
        }
        let request = NearbyRequestBody(query: query, installID: installID)
        let body = try Self.encode(request)
        let ladder = query.search.ladder

        return try await send(body, config: config) { data, response in
            try Self.result(data: data, response: response, ladder: ladder, unappliedQualifiers: unapplied)
        }
    }

    /// What this provider leaves unapplied for `query`; `FixtureProvider.yelp`
    /// reports the same. `wsie_nearby` applies every refinement, and every
    /// diet word it takes (`DishSearch.edgeQualifiers`, the words a request
    /// carries); the rest go unapplied, in the search's order.
    static func unapplied(_ query: ProviderQuery) -> Unapplied {
        let sent = query.search.edgeQualifiers
        return ([], query.search.qualifiers.filter { !sent.contains($0) })
    }

    /// One saved Yelp business again, by id (`op: "place"`, supabase/README.md
    /// "place lookup"). Nil when the function answers `place: null`: an
    /// answer about this one business (gone, closed for good, a Yelp 400 or
    /// 410, no id or name, not showable, or answered under another id), and,
    /// without a request, for an id the function would refuse
    /// (`PlaceLookupBody.acceptsID`). The place has no distance.
    ///
    /// Throws `LookupRateLimit` for a 429, with the wait it asked for, an
    /// `upstream` reason's own failure (`UpstreamReason.failure`), and
    /// otherwise what `search` throws. A function deployed before the lookup
    /// existed refuses `op: "place"` with 400: `.badRequest`.
    public func place(_ ref: PlaceRef) async throws -> Place? {
        // A ref of another source is a caller bug; nothing to send.
        guard ref.source == source else { throw ProviderFailure.badRequest }
        guard let config else { throw ProviderFailure.notConfigured }
        guard PlaceLookupBody.acceptsID(ref.id) else { return nil }
        let body = try Self.encode(PlaceLookupBody(ref: ref, installID: installID))

        return try await send(body, config: config) { [clock] data, response in
            try Self.lookupAnswer(data: data, response: response, asked: ref, now: clock.now())
        }
    }

    // MARK: - Request

    /// The same request always signs the same bytes.
    static func encode(_ body: some Encodable) throws -> Data {
        do {
            return try EdgeJSON.encode(body)
        } catch {
            throw ProviderFailure.badRequest
        }
    }

    /// Posts `body` with attest headers inside the process-wide gate, and
    /// reads the answer with `read` before the next request may go. Every
    /// `wsie_nearby` request but registration goes through here.
    private func send<T: Sendable>(
        _ body: Data,
        config: EdgeConfig,
        read: @escaping @Sendable (Data, HTTPURLResponse) throws -> T
    ) async throws -> T {
        try await Self.gate.run {
            var headers = await attestor.assertionHeaders(for: body, installID: installID)
            var (data, response) = try await post(body, headers: headers, config: config)
            // Only the function's own `attest_failed` is about the attest
            // key. A gateway 401 (the anon key refused) leaves the attest key
            // alone; a fresh one would meet the same refusal.
            if !headers.isEmpty && Self.isAttestRefusal(data: data, response: response) {
                await attestor.invalidate(installID: installID)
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
            return try read(data, response)
        }
    }

    private func post(
        _ body: Data,
        headers: [String: String],
        config: EdgeConfig
    ) async throws -> (Data, HTTPURLResponse) {
        let request = config.request(function: Self.functionName, body: body, timeout: Self.timeout, attestHeaders: headers)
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
        try checkStatus(data: data, response: response)
        return try decode(data, ladder: ladder, unappliedQualifiers: unappliedQualifiers)
    }

    /// The answer to a lookup by id. A 429 throws `LookupRateLimit` with the
    /// wait it asks for (`RateLimitWait`); an `upstream` with a reason
    /// throws that reason's failure; other statuses map as for a search.
    static func lookupAnswer(data: Data, response: HTTPURLResponse, asked ref: PlaceRef, now: Date) throws -> Place? {
        if response.statusCode == EdgeError.rateLimited.status {
            throw LookupRateLimit(wait: RateLimitWait.wait(after: response, now: now))
        }
        if response.statusCode == EdgeError.upstream.status, let reason = UpstreamReason.reason(in: data) {
            throw reason.failure
        }
        try checkStatus(data: data, response: response)
        guard let body = try? JSONDecoder().decode(PlaceLookupResponseBody.self, from: data),
              body.source == "yelp"
        else { throw ProviderFailure.malformed }
        // `place: null`: an answer about this one business
        // (supabase/README.md, "place lookup").
        guard let dto = body.place else { return nil }
        // The asked business with a blank name, or not showable, is an
        // answer about it, like `null` (the function sends `null` for
        // each): kept like "gone", so it never pauses other lookups.
        if dto.id == ref.id, TextShape.isBlank(dto.name) || !dto.isShowable { return nil }
        // A place under another id is never filed under the asked ref; the
        // function sends `null` for that, so this is a broken answer.
        guard let place = dto.place, place.ref == ref else { throw ProviderFailure.malformed }
        return place
    }

    /// Returns for a 200; throws the failure any other status means, the
    /// same for every `wsie_nearby` request.
    static func checkStatus(data: Data, response: HTTPURLResponse) throws {
        switch response.statusCode {
        case 200:
            return
        case EdgeError.badRequest.status:
            throw ProviderFailure.badRequest
        case EdgeError.attestFailed.status where EdgeError.code(in: data) == .attestFailed:
            throw ProviderFailure.attestRejected
        case EdgeError.attestFailed.status, 404:
            // The gateway refused the anon key (a 401 without
            // `attest_failed`), or the function is not deployed: as good as
            // no key.
            throw ProviderFailure.notConfigured
        case EdgeError.rateLimited.status:
            throw ProviderFailure.rateLimited
        case EdgeError.notConfigured.status where EdgeError.code(in: data) == .notConfigured:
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
        response.statusCode == EdgeError.attestFailed.status && EdgeError.code(in: data) == .attestFailed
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

// MARK: - Wire types (supabase/functions/wsie_nearby, README "Contract")

/// The search request. Optional fields left nil are left out of the JSON;
/// the function refuses unknown fields, so nothing else may be added here.
struct NearbyRequestBody: Encodable, Equatable {
    let installId: String
    let lat: Double
    let lng: Double
    let terms: [String]
    /// Every diet word the function takes, in preset order. Nil when there
    /// is none: the function refuses an empty list.
    let qualifiers: [String]?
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
        let edge = query.search.edgeQualifiers
        qualifiers = edge.isEmpty ? nil : edge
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

        /// Nil for a row with a blank id or name (`TextShape.isBlank`, the
        /// rule `PlaceRef` holds ids to), or one that is not `isShowable`:
        /// the row is dropped, and nothing counts it (no event type for it
        /// exists). `wsie_nearby` drops the same rows (`toPlace`); the
        /// checks stay here too, so every ref on the client holds to
        /// `PlaceRef`'s rule and no view draws a partial Yelp row, whatever
        /// the server sends.
        var place: Place? {
            guard let ref = try? PlaceRef(source: .yelp, id: id), !TextShape.isBlank(name), isShowable
            else { return nil }
            return Place(
                ref: ref,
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

        /// Yelp's display rule: every Yelp row shows its stars, its review
        /// count and a link to its yelp.com page (CLAUDE.md, "Yelp terms";
        /// `wsie_nearby`'s `not_showable`).
        var isShowable: Bool {
            rating != nil && reviewCount != nil && url.flatMap(YelpLinks.yelpPage) != nil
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

/// The lookup request (contract.json `place`). Exactly these three fields:
/// the function refuses unknown ones.
struct PlaceLookupBody: Encodable, Equatable {
    static let op = "place"

    let installId: String
    let op: String
    let id: String

    init(ref: PlaceRef, installID: InstallID) {
        installId = installID.value
        op = Self.op
        id = ref.id
    }

    /// The function's id pattern, `^[A-Za-z0-9_-]{1,64}$` (contract.json
    /// `place.idPattern`, which `ContractTests` holds this to). An id outside
    /// it is refused with 400, so it is never sent.
    static func acceptsID(_ id: String) -> Bool {
        (1...64).contains(id.unicodeScalars.count) && id.unicodeScalars.allSatisfy(idCharacters.contains)
    }

    private static let idCharacters = Set(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-".unicodeScalars
    )
}

/// The lookup answer: one place in the search shape, or null.
struct PlaceLookupResponseBody: Decodable {
    let source: String
    let place: NearbyResponseBody.PlaceDTO?
}

/// A 429 on a lookup, with the wait the server asked for, already clamped
/// (`RateLimitWait`). `LivePlaceLookup` pauses lookups for that long and
/// then throws `ProviderFailure.rateLimited`.
struct LookupRateLimit: Error {
    let wait: TimeInterval
}

public enum YelpLinks {
    /// Only an https page on yelp.com opens; anything else is dropped.
    static func yelpPage(_ raw: String) -> URL? {
        guard let url = URL(string: raw), url.scheme == "https", let host = url.host()?.lowercased(),
              host == "yelp.com" || host.hasSuffix(".yelp.com")
        else { return nil }
        return url
    }

    /// The Yelp page of a saved business, built from its id alone:
    /// `https://www.yelp.com/biz/{id}`. A Meals row shows it when no fresh
    /// place is at hand (app-spec 6.3). Nil for a ref of another source or
    /// an id the lookup pattern refuses, so no other text lands in the path.
    ///
    /// `/biz/{id}` redirecting to the business page is Yelp website
    /// behaviour (checked 2026-12-13), not an API promise. Owner: services;
    /// changes if Yelp stops serving it.
    public static func businessPage(for ref: PlaceRef) -> URL? {
        guard ref.source == .yelp, PlaceLookupBody.acceptsID(ref.id) else { return nil }
        return yelpPage("https://www.yelp.com/biz/\(ref.id)")
    }
}
