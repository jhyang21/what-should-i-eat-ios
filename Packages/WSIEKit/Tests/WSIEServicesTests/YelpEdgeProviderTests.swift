import Foundation
import Testing
import WSIEData
@testable import WSIEServices

/// Request encoding and response decoding against the `wsie_nearby`
/// contract (supabase/functions/wsie_nearby, README "Contract" and
/// `index_test.ts`).
struct YelpEdgeProviderTests {
    private func query(
        _ search: DishSearch = TestValues.pho,
        filters: PlaceFilters = .default
    ) -> ProviderQuery {
        ProviderQuery(search: search, origin: TestValues.origin, filters: filters)
    }

    private func provider(_ transport: StubTransport, attestor: any AppAttesting = NoAppAttest()) -> YelpEdgeProvider {
        YelpEdgeProvider(config: TestValues.config, installID: TestValues.installID, transport: transport, attestor: attestor)
    }

    // MARK: - Request

    @Test func theRequestIsAPostWithTheAnonKeyOnApikeyOnly() async throws {
        let transport = StubTransport(always: StubTransport.status(200, json: TestValues.nearbyFixtureJSON))
        _ = try await provider(transport).search(query())

        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == "https://example.supabase.co/functions/v1/wsie_nearby")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "apikey") == "test-anon-key")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(TestValues.headersCarryingTheKey(request) == ["apikey"])
        #expect(request.value(forHTTPHeaderField: "x-wsie-key-id") == nil)
        #expect(request.value(forHTTPHeaderField: "x-wsie-assertion") == nil)
    }

    @Test func theBodyMatchesTheEdgeFunctionsOwnTestRequest() async throws {
        let transport = StubTransport(always: StubTransport.status(200, json: TestValues.nearbyFixtureJSON))
        _ = try await provider(transport).search(query())

        let body = try TestValues.jsonObject(transport.requests.first?.httpBody)
        // `searchBody()` in index_test.ts, plus the filters the app always
        // sends. Coordinates go out at four places.
        #expect(Set(body.keys) == ["installId", "lat", "lng", "terms", "radiusM", "sort", "limit"])
        #expect(body["installId"] as? String == "abcdef12-3456-4789-8abc-def012345678")
        #expect(body["lat"] as? Double == 37.7837)
        #expect(body["lng"] as? Double == -122.4172)
        #expect(body["terms"] as? [String] == ["pho", "vietnamese noodle soup", "vietnamese"])
        #expect(body["radiusM"] as? Int == 3_000)
        #expect(body["sort"] as? String == "best_match")
        #expect(body["limit"] as? Int == 10)
    }

    @Test func refinementsAndTheQualifiersUseTheContractsNames() async throws {
        let transport = StubTransport(always: StubTransport.status(200, json: TestValues.nearbyFixtureJSON))
        let search = DishSearch(term: "pho halal", alt: [], fallback: "vietnamese", qualifiers: ["halal"])
        let filters = PlaceFilters.default.refined(.closer).refined(.cheaper).refined(.openNow)
        _ = try await provider(transport).search(query(search, filters: filters))

        let body = try TestValues.jsonObject(transport.requests.first?.httpBody)
        // The server puts the qualifiers in front itself; terms go bare.
        #expect(body["terms"] as? [String] == ["pho", "vietnamese"])
        #expect(body["qualifiers"] as? [String] == ["halal"])
        #expect(body["sort"] as? String == "distance")
        #expect(body["radiusM"] as? Int == 1_500)
        #expect(body["priceMax"] as? Int == 2)
        #expect(body["openNow"] as? Bool == true)
    }

    @Test func aQualifierTheContractLacksIsNotSentAndIsReported() async throws {
        let transport = StubTransport(always: StubTransport.status(200, json: TestValues.nearbyFixtureJSON))
        let search = DishSearch(term: "pho", fallback: "vietnamese", qualifiers: ["pescatarian"])
        let result = try await provider(transport).search(query(search))
        let body = try TestValues.jsonObject(transport.requests.first?.httpBody)
        // The function refuses an empty list, so no list goes at all.
        #expect(body["qualifiers"] == nil)
        #expect(result.unappliedQualifiers == ["pescatarian"])
    }

    @Test func everyEdgeWordIsSentInPresetOrderAndOnlyTheRestAreReported() async throws {
        let transport = StubTransport(always: StubTransport.status(200, json: TestValues.nearbyFixtureJSON))
        let search = DishSearch(term: "shawarma", fallback: "middle eastern", qualifiers: ["halal", "pescatarian", "kosher"])
        let result = try await provider(transport).search(query(search))
        let body = try TestValues.jsonObject(transport.requests.first?.httpBody)
        #expect(body["qualifiers"] as? [String] == ["halal", "kosher"])
        #expect(result.unappliedQualifiers == ["pescatarian"])
    }

    @Test func anEmptyLadderSendsNothing() async throws {
        let transport = StubTransport()
        let result = try await provider(transport).search(query(DishSearch(term: "<>", fallback: "  ")))
        #expect(result.places.isEmpty)
        #expect(transport.callCount == 0)
    }

    // MARK: - Attestation

    @Test func attestHeadersSignTheExactBodySent() async throws {
        let transport = StubTransport(always: StubTransport.status(200, json: TestValues.nearbyFixtureJSON))
        let attestor = StubAttestor(headers: ["x-wsie-key-id": "key-1", "x-wsie-assertion": "c2lnbmF0dXJl"])
        _ = try await provider(transport, attestor: attestor).search(query())

        let request = try #require(transport.requests.first)
        #expect(request.value(forHTTPHeaderField: "x-wsie-key-id") == "key-1")
        #expect(request.value(forHTTPHeaderField: "x-wsie-assertion") == "c2lnbmF0dXJl")
        #expect(attestor.bodies == [request.httpBody])
    }

    @Test func aRefusedAssertionDropsTheKeyAndRetriesOnceWithout() async throws {
        let transport = StubTransport([
            StubTransport.status(401, json: #"{"error":"attest_failed"}"#),
            StubTransport.status(200, json: TestValues.nearbyFixtureJSON),
        ])
        let attestor = StubAttestor(headers: ["x-wsie-key-id": "key-1", "x-wsie-assertion": "c2lnbmF0dXJl"])
        let result = try await provider(transport, attestor: attestor).search(query())

        #expect(result.places.count == 3)
        // The refusal is of the key that signed this request, so it names
        // the provider's install id.
        #expect(attestor.invalidated == [TestValues.installID])
        #expect(transport.callCount == 2)
        #expect(transport.requests.last?.value(forHTTPHeaderField: "x-wsie-key-id") == nil)
        #expect(transport.requests.first?.httpBody == transport.requests.last?.httpBody)
        for request in transport.requests {
            #expect(TestValues.headersCarryingTheKey(request) == ["apikey"])
        }
    }

    @Test func anAttestorCannotReplaceTheKeyOrAddAHeader() async throws {
        let transport = StubTransport(always: StubTransport.status(200, json: TestValues.nearbyFixtureJSON))
        let rogue = Self.signed.merging(["apikey": "other", "Authorization": "Bearer other", "X-Extra": "1"]) { $1 }
        _ = try await provider(transport, attestor: StubAttestor(headers: rogue)).search(query())

        let request = try #require(transport.requests.first)
        #expect(request.value(forHTTPHeaderField: "apikey") == "test-anon-key")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "X-Extra") == nil)
        #expect(request.value(forHTTPHeaderField: "x-wsie-key-id") == "key-1")
    }

    @Test func aGatewayRefusalOfASignedSearchLeavesTheKeyAlone() async throws {
        // The gateway refused the anon key before the function ran, so the
        // attest key was never looked at.
        let transport = StubTransport(always: TestValues.gatewayRefusal)
        let attestor = StubAttestor(headers: Self.signed)
        await #expect(throws: ProviderFailure.notConfigured) {
            try await provider(transport, attestor: attestor).search(query())
        }
        #expect(attestor.invalidated.isEmpty)
        #expect(transport.callCount == 1)
    }

    @Test func aRefusalWithoutAttestationIsNotRetried() async throws {
        let transport = StubTransport(always: StubTransport.status(401, json: #"{"error":"attest_failed"}"#))
        await #expect(throws: ProviderFailure.attestRejected) {
            try await provider(transport).search(query())
        }
        #expect(transport.callCount == 1)
    }

    private static let signed = ["x-wsie-key-id": "key-1", "x-wsie-assertion": "c2lnbmF0dXJl"]
    private static let attestFailed = TestValues.attestFailed

    @Test func onceTheServerShowsEnforceARefusedKeyIsNotRetriedWithout() async throws {
        let transport = StubTransport(always: Self.attestFailed)
        let attestor = StubAttestor(headers: Self.signed, keepsHeadersAfterInvalidate: true)
        let yelp = provider(transport, attestor: attestor)

        // Signed and refused, then refused without headers: only enforce
        // does that.
        await #expect(throws: ProviderFailure.attestRejected) { try await yelp.search(query()) }
        #expect(transport.callCount == 2)

        await #expect(throws: ProviderFailure.attestRejected) { try await yelp.search(query()) }
        #expect(transport.callCount == 3, "no headerless retry once enforce is known")
    }

    @Test func aGatewayRefusalIsNotTakenForEnforce() async throws {
        let transport = StubTransport([Self.attestFailed, TestValues.gatewayRefusal], fallback: Self.attestFailed)
        let attestor = StubAttestor(headers: Self.signed, keepsHeadersAfterInvalidate: true)
        let yelp = provider(transport, attestor: attestor)

        await #expect(throws: ProviderFailure.notConfigured) { try await yelp.search(query()) }
        await #expect(throws: ProviderFailure.attestRejected) { try await yelp.search(query()) }
        #expect(transport.callCount == 4, "the second search still retries without headers")
    }

    // MARK: - Response

    @Test func theFixtureAnswerDecodesToYelpPlaces() async throws {
        let transport = StubTransport(always: StubTransport.status(200, json: TestValues.nearbyFixtureJSON))
        let result = try await provider(transport).search(query())

        #expect(result.matchedTerm == "pho")
        #expect(result.rung == 0)
        #expect(result.attribution == .yelpDefault)
        #expect(result.places.count == 3)

        let first = try #require(result.places.first)
        #expect(try first.ref == PlaceRef(source: .yelp, id: "synthPho0000000000001a"))
        #expect(first.name == "Pho Synthetic One")
        #expect(first.rating?.stars == 4.5)
        #expect(first.rating?.reviewCount == 812)
        #expect(first.rating?.source == .yelp)
        #expect(first.priceLevel == 2)
        #expect(first.priceText == "$\u{2060}$")
        #expect(first.distanceMeters == 413)
        #expect(first.coordinate == GeoPoint(latitude: 37.78412, longitude: -122.41893))
        #expect(first.address == "100 Example St, San Francisco, CA 94102")
        #expect(first.categories == ["Vietnamese", "Noodles"])
        #expect(first.link?.host() == "www.yelp.com")
        #expect(first.isClosedNow == false)

        #expect(result.places[1].isClosedNow == true)
        #expect(result.places[2].isClosedNow == nil)
        #expect(result.places[2].priceLevel == nil)
        #expect(result.places[2].name == "Synthetic Bánh Mì & Phở")
        #expect(result.places.map(\.ref) == PlaceFixtures.yelp.map(\.ref))
    }

    /// One Yelp row as `wsie_nearby` sends it, with every field a row must
    /// show (stars, review count, a yelp.com link). `changes` replaces a
    /// field with a raw JSON value, or removes it where the value is nil.
    static func yelpRow(id: String, name: String = "Kept", _ changes: [String: String?] = [:]) -> String {
        var fields: [(key: String, json: String)] = [
            ("id", "\"\(id)\""), ("name", "\"\(name)\""), ("rating", "4.5"), ("reviewCount", "12"),
            ("url", "\"https://www.yelp.com/biz/\(id)\""),
        ]
        for (key, value) in changes.sorted(by: { $0.key < $1.key }) {
            fields.removeAll { $0.key == key }
            if let value { fields.append((key, value)) }
        }
        return "{" + fields.map { "\"\($0.key)\":\($0.json)" }.joined(separator: ",") + "}"
    }

    /// Rows no view may draw, each a whole row with one field changed. A
    /// blank id breaks `PlaceRef`'s rule (nobody could save or open it);
    /// the rest break Yelp's display rule: stars, review count and a
    /// yelp.com link on every Yelp row (CLAUDE.md, "Yelp terms").
    static let unshowableRows: [String: [String: String?]] = [
        "blank id": ["id": #"" \u3000""#],
        "blank name": ["name": #"" \u3000""#],
        "a name of a no-break space and a tab": ["name": #"" \u00a0\t""#],
        "no rating": ["rating": nil],
        "null rating": ["rating": "null"],
        "no review count": ["reviewCount": nil],
        "null review count": ["reviewCount": "null"],
        "no link": ["url": nil],
        "null link": ["url": "null"],
        "a link off yelp.com": ["url": #""https://example.com/biz/synthDrop""#],
        "an http link": ["url": #""http://www.yelp.com/biz/synthDrop""#],
    ]

    /// The kept row is the same row without the change, so the change alone
    /// drops the other.
    @Test(arguments: unshowableRows.keys.sorted())
    func aRowThatCannotBeShownIsDropped(_ label: String) async throws {
        let changes = try #require(Self.unshowableRows[label])
        let rows = [
            Self.yelpRow(id: "synthDrop0000000000001", name: "Dropped", changes),
            Self.yelpRow(id: "synthKept0000000000001"),
        ]
        let json = #"{"source":"yelp","matchedTerm":"pho","rung":0,"places":["# + rows.joined(separator: ",") + "]}"
        let result = try await provider(StubTransport(always: StubTransport.status(200, json: json))).search(query())
        #expect(result.places.map(\.name) == ["Kept"])
        #expect(result.places.first?.rating?.reviewCount == 12)
        #expect(result.places.first?.link != nil)
    }

    @Test func anEmptyAnswerHasNoTerm() async throws {
        let transport = StubTransport(always: StubTransport.status(200, json: TestValues.emptyNearbyJSON))
        let result = try await provider(transport).search(query())
        #expect(result.places.isEmpty)
        #expect(result.matchedTerm == nil)
        #expect(result.rung == nil)
    }

    @Test func aLinkOffYelpIsDropped() throws {
        #expect(YelpLinks.yelpPage("https://www.yelp.com/biz/x") != nil)
        #expect(YelpLinks.yelpPage("https://m.yelp.com/biz/x") != nil)
        #expect(YelpLinks.yelpPage("http://www.yelp.com/biz/x") == nil)
        #expect(YelpLinks.yelpPage("https://yelp.com.example.net/biz/x") == nil)
        #expect(YelpLinks.yelpPage("https://notyelp.com/biz/x") == nil)
    }

    static let failures: [(StubTransport.Responder, ProviderFailure)] = [
        (StubTransport.status(400, json: #"{"error":"bad_request"}"#), .badRequest),
        (TestValues.attestFailed, .attestRejected),
        (TestValues.gatewayRefusal, .notConfigured),
        (StubTransport.status(404), .notConfigured),
        (StubTransport.status(429, json: #"{"error":"rate_limited"}"#), .rateLimited),
        (StubTransport.status(500), .server(status: 500)),
        (StubTransport.status(502, json: #"{"error":"upstream"}"#), .server(status: 502)),
        (StubTransport.status(503, json: #"{"error":"not_configured"}"#), .notConfigured),
        (StubTransport.status(503), .server(status: 503)),
        (StubTransport.status(200, json: "not json"), .malformed),
        (StubTransport.status(200, json: #"{"source":"apple","places":[]}"#), .malformed),
        (StubTransport.failing(.timedOut), .timeout),
        (StubTransport.failing(.notConnectedToInternet), .offline),
        (StubTransport.failing(.cannotFindHost), .unavailable),
    ]

    @Test(arguments: failures.indices)
    func eachFailureMapsToItsKind(_ index: Int) async {
        let (responder, expected) = Self.failures[index]
        let transport = StubTransport(always: responder)
        await #expect(throws: expected) {
            try await provider(transport).search(query())
        }
    }

    @Test func noConfigFailsWithoutAnyRequest() async {
        let transport = StubTransport()
        let yelp = YelpEdgeProvider(config: nil, installID: TestValues.installID, transport: transport)
        await #expect(throws: ProviderFailure.notConfigured) {
            try await yelp.search(query())
        }
        #expect(transport.callCount == 0)
    }

    @Test func aCancelledTransportThrowsCancellation() async {
        let transport = StubTransport(always: StubTransport.failing(.cancelled))
        await #expect(throws: CancellationError.self) {
            try await provider(transport).search(query())
        }
    }
}
