import Foundation
import StrictJSON
import Testing
import WSIEData
@testable import WSIEServices

/// Holds the app to `supabase/contract.json`, the file the edge functions'
/// `contract_test.ts` holds the server to. A change on one side that the
/// other lacks fails a test, not a request.
///
/// The file is read by path from the source tree (`#filePath`), so it needs
/// no bundle resource and no network.
struct ContractTests {
    /// `Packages/WSIEKit`: this file is `Tests/WSIEServicesTests/ContractTests.swift`.
    static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    static let contractURL = packageRoot
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "supabase/contract.json")

    struct Contract: Decodable {
        struct Search: Decodable {
            let fields: [String]
            let qualifiers: [String]
            let sorts: [String]
            let maxTerms: Int
            let maxTermLength: Int
            let maxLimit: Int
            let maxRadiusM: Int
            let maxPrice: Int
            let minPlacesPerRung: Int
        }

        struct Lookup: Decodable {
            let op: String
            let fields: [String]
            let idPattern: String
            let upstreamReasons: [String]
        }

        struct Attest: Decodable {
            let fields: [String]
            let keyIdHeader: String
            let assertionHeader: String
        }

        struct Event: Decodable {
            let bodyFields: [String]
            let eventFields: [String]
            let eventTypes: [String]
            let modeRequired: [String]
            let modes: [String]
            let sources: [String]
            let maxEvents: Int
            let maxAgeMs: Int
            let maxFutureMs: Int
            let maxMs: Int
            let maxQuestions: Int
            let maxRung: Int
        }

        let errors: [String: Int]
        let search: Search
        let place: Lookup
        let attest: Attest
        let event: Event
    }

    private func contract() throws -> Contract {
        try JSONValue.decode(Contract.self, from: Data(contentsOf: Self.contractURL))
    }

    @Test func theErrorCodesAndStatusesAreTheContract() throws {
        let errors = try contract().errors
        let client = Dictionary(uniqueKeysWithValues: EdgeError.allCases.map { ($0.rawValue, $0.status) })
        #expect(client == errors)
    }

    @Test func theReasonsALookupsUpstreamMayCarryAreTheContract() throws {
        #expect(UpstreamReason.allCases.map(\.rawValue) == (try contract().place.upstreamReasons))
    }

    // MARK: - wsie_nearby

    @Test func aSearchSendsOnlyContractFieldsWithinItsLimits() async throws {
        let search = try contract().search
        let transport = StubTransport(always: StubTransport.status(200, json: TestValues.nearbyFixtureJSON))
        // Every optional field set, and every number past its limit.
        let dish = DishSearch(term: "pho", fallback: "vietnamese", qualifiers: ["halal", "kosher"])
        let filters = PlaceFilters(radiusMeters: 99_999, sort: .distance, priceMax: 9, openNow: true, limit: 99)
        let yelp = YelpEdgeProvider(config: TestValues.config, installID: TestValues.installID, transport: transport)
        _ = try await yelp.search(ProviderQuery(search: dish, origin: TestValues.origin, filters: filters))

        let body = try TestValues.jsonObject(transport.requests.first?.httpBody)
        #expect(Set(body.keys) == Set(search.fields))
        #expect(body["installId"] as? String == TestValues.installID.value)
        #expect(body["radiusM"] as? Int == search.maxRadiusM)
        #expect(body["priceMax"] as? Int == search.maxPrice)
        #expect(body["limit"] as? Int == search.maxLimit)
    }

    @Test func theSearchWordsAndLimitsAreTheContracts() throws {
        let search = try contract().search
        #expect(SearchTermRules.edgeQualifiers == Set(search.qualifiers))
        #expect(Set(PlaceSort.allCases.map(\.rawValue)).isSubset(of: search.sorts))
        #expect(DishSearch.maxRungs == search.maxTerms)
        #expect(SearchTermRules.maxLength == search.maxTermLength)
        #expect(PlaceFilters.maximumLimit == search.maxLimit)
        #expect(PlaceFilters.maximumRadiusMeters == search.maxRadiusM)
        #expect(PlaceFilters.maximumPriceLevel == search.maxPrice)
        #expect(SearchTermRules.enoughPlacesPerRung == search.minPlacesPerRung)
    }

    @Test func everySavableYelpIdFitsTheLookupIdPattern() throws {
        // The app saves only ids a search returned; a lookup must be able to
        // send each one back.
        let place = try contract().place
        let pattern = try Regex(place.idPattern)
        #expect(!PlaceFixtures.yelp.isEmpty)
        for fixture in PlaceFixtures.yelp {
            #expect(fixture.ref.id.wholeMatch(of: pattern) != nil, "\(fixture.ref.id)")
        }
    }

    @Test func aLookupSendsOnlyContractFieldsAndOp() async throws {
        let place = try contract().place
        let transport = StubTransport(always: StubTransport.status(200, json: #"{"source":"yelp","place":null}"#))
        let yelp = YelpEdgeProvider(config: TestValues.config, installID: TestValues.installID, transport: transport)
        let ref = PlaceFixtures.yelp[0].ref
        _ = try await yelp.place(ref)

        let body = try TestValues.jsonObject(transport.requests.first?.httpBody)
        #expect(Set(body.keys) == Set(place.fields))
        #expect(body["op"] as? String == place.op)
        #expect(body["id"] as? String == ref.id)
        #expect(body["installId"] as? String == TestValues.installID.value)
    }

    /// The client's id check is the contract's pattern: an id either side
    /// refuses is never sent.
    @Test func theLookupIdCheckIsTheContractsPattern() throws {
        let pattern = try Regex(contract().place.idPattern)
        let ids = [
            "synthPho0000000000001a", "a", "A-b_9", String(repeating: "x", count: 64), String(repeating: "x", count: 65),
            "", "a b", "a/b", "../x", "é", "a?b=c", "a.b", "a\n",
        ]
        for id in ids {
            #expect(PlaceLookupBody.acceptsID(id) == (id.wholeMatch(of: pattern) != nil), "\(id)")
        }
    }

    @Test func aRegistrationSendsOnlyContractFieldsAndHeaders() throws {
        let attest = try contract().attest
        let body = AttestRegistrationBody(installId: TestValues.installID.value, keyId: "key", attestation: "AAAA", timestamp: 1)
        let sent = try TestValues.jsonObject(EdgeJSON.encode(body))
        #expect(Set(sent.keys) == Set(attest.fields))
        #expect(sent["installId"] as? String == TestValues.installID.value)
        #expect(AttestHeaders.keyID == attest.keyIdHeader)
        #expect(AttestHeaders.assertion == attest.assertionHeader)
    }

    // MARK: - wsie_event

    @Test func aBatchSendsOnlyContractFields() throws {
        let event = try contract().event
        let dish = try #require(KnownDishIDs(["pho-bo"]).id("pho-bo"))
        let full = try #require(TelemetryEvent(
            .dishShown, at: TelemetryTests.now, dishID: dish, mode: .guided,
            milliseconds: 1, questions: 1, rung: 1, source: .yelp, first: true
        ))
        let batch = EventBatchBody(installId: TestValues.installID.value, appVersion: "1.0", batchId: "b", events: [full])
        let body = try TestValues.jsonObject(EdgeJSON.encode(batch))
        #expect(Set(body.keys) == Set(event.bodyFields))
        let sent = try #require((body["events"] as? [[String: Any]])?.first)
        #expect(Set(sent.keys) == Set(event.eventFields))
    }

    @Test func theEventTypesAndRangesAreTheContracts() throws {
        let event = try contract().event
        #expect(TelemetryEventType.allCases.map(\.rawValue) == event.eventTypes)
        #expect(TelemetryEventType.allCases.filter(\.requiresMode).map(\.rawValue) == event.modeRequired)
        #expect(TelemetryMode.allCases.map(\.rawValue) == event.modes)
        #expect(Set(TelemetryEvent.allowedSources.map(\.rawValue)) == Set(event.sources))
        #expect(TelemetryEvent.maxMilliseconds == event.maxMs)
        #expect(TelemetryEvent.maxQuestions == event.maxQuestions)
        #expect(TelemetryEvent.maxRung == event.maxRung)
        // The client's own limits sit inside the server's.
        #expect(TelemetryClient.batchSize <= event.maxEvents)
        #expect(TelemetryClient.maxEventAge * 1000 < Double(event.maxAgeMs))
        #expect(TelemetryClient.futureAllowance * 1000 < Double(event.maxFutureMs))
    }

    // MARK: - One request builder

    @Test func onlyEdgeConfigBuildsARequestOrSetsAHeader() throws {
        // `EdgeConfig.request` puts the key on `apikey` alone; a request
        // built, or a header set, anywhere else could carry it some other way.
        let sources = Self.packageRoot.appending(path: "Sources/WSIEServices")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
        #expect(files.count > 10, "the scan found the sources")
        for file in files where file.lastPathComponent != "EdgeConfig.swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for banned in ["URLRequest(", "URLRequest.init", "setValue(", "addValue(", "allHTTPHeaderFields"] {
                #expect(!text.contains(banned), "\(file.lastPathComponent): \(banned)")
            }
        }
    }
}
