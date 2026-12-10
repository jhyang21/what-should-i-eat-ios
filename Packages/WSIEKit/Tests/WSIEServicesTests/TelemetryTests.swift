import Foundation
import Testing
@testable import WSIEServices

/// `wsie_event` payloads: the closed field list, the validation rules, the
/// off switch, the offline queue and batch retries.
struct TelemetryTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000.123)

    private func client(
        transport: StubTransport,
        online: Bool = true,
        enabled: Bool = true,
        config: EdgeConfig? = TestValues.config,
        clock: FixedClock = FixedClock(TelemetryTests.now),
        store: any TelemetryQueueStoring = InMemoryTelemetryQueueStore()
    ) -> TelemetryClient {
        TelemetryClient(
            config: config,
            installID: TestValues.installID,
            appVersion: "1.0 (12)",
            transport: transport,
            reachability: FixedReachability(online: online),
            clock: clock,
            enabled: enabled,
            store: store
        )
    }

    private func event(_ type: TelemetryEventType = .sessionStarted, at date: Date = TelemetryTests.now) -> TelemetryEvent {
        TelemetryEvent(type, at: date)!
    }

    private static let ok = StubTransport.status(200, json: #"{"ok":true,"accepted":1}"#)

    // MARK: - Payload

    @Test func theBatchHoldsOnlyTheFourEnvelopeFields() async throws {
        let transport = StubTransport(always: Self.ok)
        let telemetry = client(transport: transport)
        await telemetry.record(event())
        #expect(await telemetry.flush() == .sent(accepted: 1))

        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == "https://example.supabase.co/functions/v1/wsie_event")
        #expect(request.value(forHTTPHeaderField: "apikey") == "test-anon-key")
        let body = try TestValues.jsonObject(request.httpBody)
        #expect(Set(body.keys) == ["installId", "appVersion", "batchId", "events"])
        #expect(body["installId"] as? String == TestValues.installID.value)
        #expect(body["appVersion"] as? String == "1.0 (12)")
        let batchID = try #require(body["batchId"] as? String)
        #expect(InstallID(batchID) != nil, "batchId is a lowercase UUID")
    }

    @Test func aFullEventSendsOnlyAllowListedKeysAndNoLocationOrText() async throws {
        let transport = StubTransport(always: Self.ok)
        let telemetry = client(transport: transport)
        let full = try #require(TelemetryEvent(
            .dishShown, at: Self.now, dishID: "pho-bo", mode: .guided,
            milliseconds: 1_234, questions: 4, rung: 1, source: .yelp, first: true
        ))
        await telemetry.record(full)
        await telemetry.flush()

        let body = try TestValues.jsonObject(transport.requests.first?.httpBody)
        let events = try #require(body["events"] as? [[String: Any]])
        let sent = try #require(events.first)
        // EVENT_FIELDS in wsie_event/index.ts.
        #expect(Set(sent.keys) == ["type", "ts", "dishId", "mode", "ms", "questions", "rung", "source", "first"])
        #expect(sent["type"] as? String == "dish_shown")
        #expect(sent["dishId"] as? String == "pho-bo")
        #expect(sent["mode"] as? String == "guided")
        #expect(sent["source"] as? String == "yelp")

        // Nothing that looks like a place, a point or words goes out.
        let raw = try #require(transport.requests.first?.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        for key in ["lat", "lng", "latitude", "longitude", "term", "terms", "name", "address", "query", "text"] {
            #expect(!raw.contains("\"\(key)\""), "\(key)")
        }
        #expect(!raw.contains("37.78"))
        #expect(!raw.contains("122.41"))
    }

    @Test func theTimestampIsUTCWithMilliseconds() throws {
        let text = TelemetryEvent.timestampString(Self.now)
        // TS_PATTERN in wsie_event/index.ts.
        #expect(text.wholeMatch(of: /\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d{1,3})?Z/) != nil, "\(text)")
        #expect(text.hasPrefix("2027-01-15T08:00:00"))
    }

    @Test func theEventTypesAreTheServersList() {
        #expect(TelemetryEventType.allCases.map(\.rawValue) == [
            "session_started", "question_answered", "dish_shown", "dish_accepted", "dish_rejected",
            "dish_refined", "guided_completed", "guided_abandoned", "places_shown", "place_opened",
            "directions_opened", "meal_saved", "meal_confirmed",
        ])
    }

    @Test func eventsTheServerWouldRefuseCannotBeMade() {
        #expect(TelemetryEvent(.dishShown, at: Self.now) == nil, "mode required")
        #expect(TelemetryEvent(.dishAccepted, at: Self.now) == nil, "mode required")
        #expect(TelemetryEvent(.dishShown, at: Self.now, mode: .instant) != nil)
        #expect(TelemetryEvent(.dishRejected, at: Self.now, dishID: "Pho Bo") == nil, "dish ID is a slug")
        #expect(TelemetryEvent(.dishRejected, at: Self.now, dishID: String(repeating: "a", count: 49)) == nil)
        #expect(TelemetryEvent(.dishAccepted, at: Self.now, mode: .guided, first: true) == nil, "first is dish_shown only")
        #expect(TelemetryEvent(.placesShown, at: Self.now, rung: 4) == nil)
        #expect(TelemetryEvent(.placesShown, at: Self.now, source: PlaceSource("other")) == nil)
        #expect(TelemetryEvent(.guidedCompleted, at: Self.now, questions: 51) == nil)
        #expect(TelemetryEvent(.guidedCompleted, at: Self.now, milliseconds: -1) == nil)
        #expect(TelemetryEvent(.guidedCompleted, at: Self.now, milliseconds: 86_400_001) == nil)
    }

    // MARK: - Off switch

    @Test func offRecordsNothingAndSendsNothing() async {
        let transport = StubTransport(always: Self.ok)
        let telemetry = client(transport: transport, enabled: false)
        await telemetry.record(event())
        #expect(await telemetry.queuedCount == 0)
        #expect(await telemetry.flush() == .disabled)
        #expect(transport.callCount == 0)
    }

    @Test func turningItOffDropsTheQueue() async {
        let transport = StubTransport(always: Self.ok)
        let telemetry = client(transport: transport)
        for _ in 0..<3 { await telemetry.record(event()) }
        await telemetry.setEnabled(false)
        #expect(await telemetry.queuedCount == 0)
        await telemetry.setEnabled(true)
        #expect(await telemetry.flush() == .nothingToSend)
        #expect(transport.callCount == 0)
    }

    // MARK: - Offline queue

    @Test func offlineEventsWaitAndTheOldestGoPastTheCap() async {
        let transport = StubTransport(always: Self.ok)
        let telemetry = client(transport: transport, online: false)
        for _ in 0..<(TelemetryClient.queueCapacity + 25) { await telemetry.record(event()) }
        #expect(await telemetry.flush() == .offline)
        #expect(await telemetry.queuedCount == TelemetryClient.queueCapacity)
        #expect(transport.callCount == 0)
    }

    @Test func eventsTooOldForTheServerAreDropped() async throws {
        let clock = FixedClock(Self.now)
        let transport = StubTransport(always: Self.ok)
        let telemetry = client(transport: transport, clock: clock)
        await telemetry.record(event(at: Self.now))
        await telemetry.record(event(.placesShown, at: Self.now.addingTimeInterval(20 * 86_400)))
        clock.advance(by: 29 * 86_400 + 1)

        await telemetry.flush()
        let body = try TestValues.jsonObject(transport.requests.first?.httpBody)
        let events = try #require(body["events"] as? [[String: Any]])
        #expect(events.map { $0["type"] as? String } == ["places_shown"])
    }

    @Test func batchesHoldFiftyEvents() async throws {
        let transport = StubTransport(always: Self.ok)
        let telemetry = client(transport: transport)
        for _ in 0..<120 { await telemetry.record(event()) }
        await telemetry.flush()

        #expect(transport.callCount == 3)
        let sizes = try transport.requests.map { request in
            try #require(TestValues.jsonObject(request.httpBody)["events"] as? [Any]).count
        }
        #expect(sizes == [50, 50, 20])
        #expect(await telemetry.queuedCount == 0)
    }

    // MARK: - Retries

    @Test func aFailedBatchIsResentUnderTheSameBatchID() async throws {
        let transport = StubTransport([
            StubTransport.status(503, json: #"{"error":"not_configured"}"#),
            StubTransport.failing(.timedOut),
        ], fallback: Self.ok)
        let telemetry = client(transport: transport)
        await telemetry.record(event())

        #expect(await telemetry.flush() == .deferred)
        #expect(await telemetry.flush() == .deferred)
        // Recorded between retries: waits for the next batch.
        await telemetry.record(event(.placeOpened))
        #expect(await telemetry.flush() == .sent(accepted: 2))

        let bodies = try transport.requests.map { try TestValues.jsonObject($0.httpBody) }
        let ids = bodies.map { $0["batchId"] as? String }
        #expect(ids[0] == ids[1])
        #expect(ids[1] == ids[2])
        #expect(ids[3] != ids[2])
        #expect((bodies[2]["events"] as? [Any])?.count == 1)
        #expect(transport.callCount == 4)
        #expect(await telemetry.queuedCount == 0)
    }

    @Test func aRefusedBatchIsDroppedNotRetried() async {
        let transport = StubTransport([StubTransport.status(400, json: #"{"error":"bad_request"}"#)], fallback: Self.ok)
        let telemetry = client(transport: transport)
        await telemetry.record(event())
        #expect(await telemetry.flush() == .nothingToSend)
        #expect(await telemetry.queuedCount == 0)
        #expect(transport.callCount == 1)
    }

    @Test func aRateLimitKeepsTheBatch() async {
        let transport = StubTransport(always: StubTransport.status(429, json: #"{"error":"rate_limited"}"#))
        let telemetry = client(transport: transport)
        await telemetry.record(event())
        #expect(await telemetry.flush() == .deferred)
        #expect(await telemetry.queuedCount == 1)
    }

    @Test func noConfigSendsNothingAndKeepsTheQueue() async {
        let transport = StubTransport(always: Self.ok)
        let telemetry = client(transport: transport, config: nil)
        await telemetry.record(event())
        #expect(await telemetry.flush() == .notConfigured)
        #expect(await telemetry.queuedCount == 1)
        #expect(transport.callCount == 0)
    }

    // MARK: - Stored queue

    @Test func aRelaunchStartsFromTheStoredQueue() async throws {
        let store = InMemoryTelemetryQueueStore()
        let before = client(transport: StubTransport(), online: false, store: store)
        await before.record(event())
        await before.record(event(.placeOpened))
        #expect(store.loadTelemetryQueue() != nil)

        let transport = StubTransport(always: Self.ok)
        let after = client(transport: transport, store: store)
        #expect(await after.queuedCount == 2)
        #expect(await after.flush() == .sent(accepted: 1))
        let body = try TestValues.jsonObject(transport.requests.first?.httpBody)
        let types = (body["events"] as? [[String: Any]])?.compactMap { $0["type"] as? String }
        #expect(types == ["session_started", "place_opened"])
        // Sent and confirmed: nothing left to keep.
        #expect(store.loadTelemetryQueue() == nil)
    }

    @Test func aPendingBatchKeepsItsBatchIDAcrossARelaunch() async throws {
        let store = InMemoryTelemetryQueueStore()
        let first = StubTransport(always: StubTransport.status(503, json: #"{"error":"upstream"}"#))
        let before = client(transport: first, store: store)
        await before.record(event())
        #expect(await before.flush() == .deferred)

        let second = StubTransport(always: Self.ok)
        let after = client(transport: second, store: store)
        #expect(await after.flush() == .sent(accepted: 1))
        let sentBefore = try TestValues.jsonObject(first.requests.first?.httpBody)["batchId"] as? String
        let sentAfter = try TestValues.jsonObject(second.requests.first?.httpBody)["batchId"] as? String
        #expect(sentBefore != nil)
        #expect(sentAfter == sentBefore)
    }

    @Test func turningItOffClearsTheStore() async {
        let store = InMemoryTelemetryQueueStore()
        let telemetry = client(transport: StubTransport(), online: false, store: store)
        await telemetry.record(event())
        await telemetry.setEnabled(false)
        #expect(store.loadTelemetryQueue() == nil)
    }

    @Test func launchingWhileOffClearsTheStore() async {
        let store = InMemoryTelemetryQueueStore()
        let before = client(transport: StubTransport(), online: false, store: store)
        await before.record(event())

        let after = client(transport: StubTransport(), enabled: false, store: store)
        #expect(await after.queuedCount == 0)
        #expect(store.loadTelemetryQueue() == nil)
    }

    @Test(arguments: [
        Data("not json".utf8),
        Data(#"{"version":999,"queued":[],"pending":null}"#.utf8),
    ])
    func storedBytesThatCannotBeReadStartEmpty(_ bytes: Data) async {
        let telemetry = client(transport: StubTransport(), store: InMemoryTelemetryQueueStore(bytes))
        #expect(await telemetry.queuedCount == 0)
    }

    @Test func aStoredEventThatFailsTheChecksIsDropped() throws {
        var snapshot = try TestValues.jsonObject(
            TelemetryQueueSnapshot(queued: [event(), event(.placeOpened)], pending: nil).encoded()
        )
        // A rung the server would refuse, written by hand.
        var events = try #require(snapshot["queued"] as? [[String: Any]])
        events[1]["rung"] = 9
        snapshot["queued"] = events
        let data = try JSONSerialization.data(withJSONObject: snapshot)
        let restored = try #require(TelemetryQueueSnapshot.restore(data))
        #expect(restored.queued.map(\.type) == [.sessionStarted])
    }

    @Test func theStoredFormRoundTripsEveryField() throws {
        let full = try #require(TelemetryEvent(
            .dishShown, at: Self.now, dishID: "pho-bo", mode: .guided, milliseconds: 1_200,
            questions: 4, rung: 1, source: .yelp, first: true
        ))
        let data = try #require(TelemetryQueueSnapshot(queued: [full], pending: TelemetryBatch(batchID: "b-1", events: [full])).encoded())
        let restored = try #require(TelemetryQueueSnapshot.restore(data))
        #expect(restored.queued == [full])
        #expect(restored.pending?.batchID == "b-1")
        #expect(restored.pending?.events == [full])
    }

    @Test func anOddAppVersionIsSentAsZero() {
        #expect(AppVersion.sanitized("1.2.3 (45)") == "1.2.3 (45)")
        #expect(AppVersion.sanitized("1.2.3-beta") == "0")
        #expect(AppVersion.sanitized("") == "0")
    }
}
