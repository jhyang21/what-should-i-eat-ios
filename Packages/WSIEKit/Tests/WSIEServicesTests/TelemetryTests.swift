import Foundation
import Testing
import WSIEData
@testable import WSIEServices

/// `wsie_event` payloads: the closed field list, the validation rules, the
/// off switch, the offline queue and batch retries.
struct TelemetryTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000.123)
    static let dishes = KnownDishIDs(["pho-bo"])

    private func client(
        transport: any Transport,
        online: Bool = true,
        reachability: (any ReachabilityProviding)? = nil,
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
            reachability: reachability ?? FixedReachability(online: online),
            clock: clock,
            enabled: enabled,
            store: store
        )
    }

    private func event(_ type: TelemetryEventType = .sessionStarted, at date: Date = TelemetryTests.now) -> TelemetryEvent {
        TelemetryEvent(type, at: date)!
    }

    private static let ok = StubTransport.status(200, json: #"{"ok":true,"accepted":1}"#)
    /// A 400 whose server time is an hour behind `now`, so a resend would
    /// carry other times.
    private static let refusedByAnHour = StubTransport.status(
        400, json: #"{"error":"bad_request"}"#, headers: ["Date": "Fri, 15 Jan 2027 07:00:00 GMT"])

    // MARK: - Payload

    @Test func theBatchHoldsOnlyTheFourEnvelopeFields() async throws {
        let transport = StubTransport(always: Self.ok)
        let telemetry = client(transport: transport)
        telemetry.record(event())
        #expect(await telemetry.flush() == .sent(accepted: 1))

        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == "https://example.supabase.co/functions/v1/wsie_event")
        #expect(request.value(forHTTPHeaderField: "apikey") == "test-anon-key")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(TestValues.headersCarryingTheKey(request) == ["apikey"])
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
            .dishShown, at: Self.now, dishID: Self.dishes.id("pho-bo"), mode: .guided,
            milliseconds: 1_234, questions: 4, rung: 1, source: .yelp, first: true
        ))
        telemetry.record(full)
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

    @Test(arguments: [0.0004, 0.0005, 0.9994, 0.9996, 0.123456789])
    func aSubMillisecondTimeStillWritesThreeDigits(_ fraction: Double) {
        // TS_PATTERN allows at most three; the style rounds to the
        // millisecond (docs/compile-risk.md).
        let text = TelemetryEvent.timestampString(Date(timeIntervalSince1970: 1_800_000_000 + fraction))
        #expect(text.wholeMatch(of: /2027-01-15T08:00:0[01]\.\d{3}Z/) != nil, "\(text)")
    }

    // MARK: - Dish IDs

    @Test func onlyACatalogueDishIDCanBeSent() {
        let known = KnownDishIDs(["pho-bo", "banh-mi", "Not A Slug"])
        #expect(known.id("pho-bo")?.value == "pho-bo")
        // A ZIP code and a place slug have the server's shape but are not dishes.
        #expect(known.id("94102") == nil)
        #expect(known.id("pho-synthetic-one-san-francisco") == nil)
        // An ID the server would refuse by shape is left out of the set.
        #expect(known.id("Not A Slug") == nil)
    }

    @Test func aStoredDishIDIsCheckedForShape() {
        #expect(CatalogueDishID.restored("pho-bo") != nil)
        #expect(CatalogueDishID.restored("Pho Bo") == nil)
        #expect(CatalogueDishID.restored(String(repeating: "a", count: 49)) == nil)
    }

    @Test func eventsTheServerWouldRefuseCannotBeMade() {
        #expect(TelemetryEvent(.dishShown, at: Self.now) == nil, "mode required")
        #expect(TelemetryEvent(.dishAccepted, at: Self.now) == nil, "mode required")
        #expect(TelemetryEvent(.dishShown, at: Self.now, mode: .instant) != nil)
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
        telemetry.record(event())
        #expect(await telemetry.queuedCount == 0)
        #expect(await telemetry.flush() == .disabled)
        #expect(transport.callCount == 0)
    }

    @Test func turningItOffDropsTheQueue() async {
        let transport = StubTransport(always: Self.ok)
        let telemetry = client(transport: transport)
        for _ in 0..<3 { telemetry.record(event()) }
        await telemetry.setEnabled(false)
        #expect(await telemetry.queuedCount == 0)
        await telemetry.setEnabled(true)
        #expect(await telemetry.flush() == .nothingToSend)
        #expect(transport.callCount == 0)
    }

    /// The first request waits; the server's 400 and its `Date` an hour
    /// behind the phone would make a client that kept going resend at
    /// once. Turned off meanwhile, it starts nothing more.
    @Test(.timeLimit(.minutes(1))) func turningItOffStopsAFlushUnderWay() async {
        let transport = HeldTransport(StubTransport(always: Self.refusedByAnHour))
        let telemetry = client(transport: transport)
        telemetry.record(event())
        let flush = Task { await telemetry.flush() }
        await transport.started.wait()
        await telemetry.setEnabled(false)
        transport.release.open()
        #expect(await flush.value == .disabled)
        #expect(transport.callCount == 1)
    }

    /// Turned off while the flush waits on the network check, it sends
    /// nothing, though it holds a batch.
    @Test(.timeLimit(.minutes(1))) func turningItOffWhileTheFlushChecksTheNetworkSendsNothing() async {
        let transport = StubTransport(always: Self.ok)
        let reachability = HeldReachability()
        let telemetry = client(transport: transport, reachability: reachability)
        telemetry.record(event())
        let flush = Task { await telemetry.flush() }
        await reachability.started.wait()
        await telemetry.setEnabled(false)
        reachability.release.open()
        #expect(await flush.value == .disabled)
        #expect(transport.callCount == 0)
    }

    /// The off and on run on the actor straight after the record, with no
    /// chance for a task in between: an event that reached the client by a
    /// hop of its own would land after the "on" and be sent.
    @Test func anEventRecordedBeforeAnOffAndOnIsNeverKept() async throws {
        let transport = StubTransport(always: Self.ok)
        let telemetry = client(transport: transport)
        await telemetry.recordThenOffAndOn(event(.sessionStarted))
        // Through the protocol, as a feature calls it: no `await`, so a
        // `record` that waits for the actor again does not compile.
        let recorder: any TelemetryRecording = telemetry
        recorder.record(event(.placeOpened))
        #expect(await telemetry.flush() == .sent(accepted: 1))
        #expect(try Self.sentTypes(transport) == [["place_opened"]])
    }

    /// Nothing asks the client for anything after the record; the event
    /// still reaches the store.
    @Test(.timeLimit(.minutes(1))) func aRecordedEventIsStoredWithoutAFlush() async {
        let store = SignallingQueueStore()
        let telemetry = client(transport: StubTransport(), online: false, store: store)
        telemetry.record(event())
        // The time limit cancels the test, and a latch does not hear that.
        await withTaskCancellationHandler {
            await store.saved.wait()
        } onCancel: {
            store.saved.open()
        }
    }

    /// Off then on while the network check is out: the batch the flush
    /// holds is from before the off, so only the event after "on" goes.
    @Test(.timeLimit(.minutes(1))) func offThenOnDuringTheNetworkCheckSendsOnlyNewEvents() async throws {
        let transport = StubTransport(always: Self.ok)
        let reachability = HeldReachability()
        let telemetry = client(transport: transport, reachability: reachability)
        telemetry.record(event(.sessionStarted))
        let flush = Task { await telemetry.flush() }
        await reachability.started.wait()
        await telemetry.setEnabled(false)
        await telemetry.setEnabled(true)
        telemetry.record(event(.placeOpened))
        reachability.release.open()
        #expect(await flush.value == .sent(accepted: 1))
        #expect(try Self.sentTypes(transport) == [["place_opened"]])
    }

    /// Off then on while the first request is out. Its 400 carries a server
    /// time an hour behind the phone, which would resend the batch.
    @Test(.timeLimit(.minutes(1))) func offThenOnBeforeA400ResendsNothingFromBefore() async throws {
        let answers = StubTransport([Self.refusedByAnHour], fallback: Self.ok)
        let transport = HeldTransport(answers)
        let telemetry = client(transport: transport)
        telemetry.record(event(.sessionStarted))
        let flush = Task { await telemetry.flush() }
        await transport.started.wait()
        await telemetry.setEnabled(false)
        await telemetry.setEnabled(true)
        telemetry.record(event(.placeOpened))
        transport.release.open()
        #expect(await flush.value == .sent(accepted: 1))
        // The first request had left before the off.
        #expect(try Self.sentTypes(answers) == [["session_started"], ["place_opened"]])
    }

    /// Off then on while the first request is out; its 500 would put the
    /// batch back, in memory and in the store, for the next flush.
    @Test(.timeLimit(.minutes(1))) func offThenOnBeforeA500QueuesNothingFromBefore() async throws {
        let answers = StubTransport([StubTransport.status(500)], fallback: Self.ok)
        let transport = HeldTransport(answers)
        let store = InMemoryTelemetryQueueStore()
        let telemetry = client(transport: transport, store: store)
        telemetry.record(event(.sessionStarted))
        let flush = Task { await telemetry.flush() }
        await transport.started.wait()
        await telemetry.setEnabled(false)
        await telemetry.setEnabled(true)
        transport.release.open()
        #expect(await flush.value == .deferred)
        #expect(await telemetry.queuedCount == 0)
        #expect(store.loadTelemetryQueue() == nil)
        telemetry.record(event(.placeOpened))
        #expect(await telemetry.flush() == .sent(accepted: 1))
        #expect(try Self.sentTypes(answers) == [["session_started"], ["place_opened"]])
    }

    /// The event types in each request sent, in order.
    private static func sentTypes(_ transport: StubTransport) throws -> [[String]] {
        try transport.requests.map { request in
            let events = try TestValues.jsonObject(request.httpBody)["events"] as? [[String: Any]]
            return (events ?? []).compactMap { $0["type"] as? String }
        }
    }

    // MARK: - Offline queue

    @Test func offlineEventsWaitAndTheOldestGoPastTheCap() async {
        let transport = StubTransport(always: Self.ok)
        let telemetry = client(transport: transport, online: false)
        for _ in 0..<(TelemetryClient.queueCapacity + 25) { telemetry.record(event()) }
        #expect(await telemetry.flush() == .offline)
        #expect(await telemetry.queuedCount == TelemetryClient.queueCapacity)
        #expect(transport.callCount == 0)
    }

    @Test func eventsTooOldForTheServerAreDropped() async throws {
        let clock = FixedClock(Self.now)
        let transport = StubTransport(always: Self.ok)
        let telemetry = client(transport: transport, clock: clock)
        telemetry.record(event(at: Self.now))
        telemetry.record(event(.placesShown, at: Self.now.addingTimeInterval(20 * 86_400)))
        clock.advance(by: 29 * 86_400 + 1)

        await telemetry.flush()
        let body = try TestValues.jsonObject(transport.requests.first?.httpBody)
        let events = try #require(body["events"] as? [[String: Any]])
        #expect(events.map { $0["type"] as? String } == ["places_shown"])
    }

    @Test func batchesHoldFiftyEvents() async throws {
        let transport = StubTransport(always: Self.ok)
        let telemetry = client(transport: transport)
        for _ in 0..<120 { telemetry.record(event()) }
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
        telemetry.record(event())

        #expect(await telemetry.flush() == .deferred)
        #expect(await telemetry.flush() == .deferred)
        // Recorded between retries: waits for the next batch.
        telemetry.record(event(.placeOpened))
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
        telemetry.record(event())
        #expect(await telemetry.flush() == .nothingToSend)
        #expect(await telemetry.queuedCount == 0)
        #expect(transport.callCount == 1)
    }

    @Test func aRateLimitKeepsTheBatch() async {
        let transport = StubTransport(always: StubTransport.status(429, json: #"{"error":"rate_limited"}"#))
        let telemetry = client(transport: transport)
        telemetry.record(event())
        #expect(await telemetry.flush() == .deferred)
        #expect(await telemetry.queuedCount == 1)
    }

    @Test func aBatchThatAlwaysFailsIsDroppedAtTheCap() async throws {
        let failures = Array(repeating: StubTransport.status(500), count: TelemetryClient.maxBatchAttempts)
        let transport = StubTransport(failures, fallback: Self.ok)
        let telemetry = client(transport: transport)
        telemetry.record(event())
        for _ in 0..<TelemetryClient.maxBatchAttempts {
            #expect(await telemetry.flush() == .deferred)
        }

        telemetry.record(event(.placeOpened))
        #expect(await telemetry.flush() == .sent(accepted: 1))
        #expect(transport.callCount == TelemetryClient.maxBatchAttempts + 1)
        let first = try TestValues.jsonObject(transport.requests.first?.httpBody)
        let last = try TestValues.jsonObject(transport.requests.last?.httpBody)
        #expect(last["batchId"] as? String != first["batchId"] as? String)
        #expect((last["events"] as? [[String: Any]])?.compactMap { $0["type"] as? String } == ["place_opened"])
    }

    @Test func networkFailuresDoNotCountTowardTheCap() async throws {
        let failures = Array(repeating: StubTransport.failing(.timedOut), count: TelemetryClient.maxBatchAttempts)
        let transport = StubTransport(failures, fallback: Self.ok)
        let telemetry = client(transport: transport)
        telemetry.record(event())
        for _ in 0..<TelemetryClient.maxBatchAttempts {
            #expect(await telemetry.flush() == .deferred)
        }
        #expect(await telemetry.flush() == .sent(accepted: 1))
        let ids = try transport.requests.map { try TestValues.jsonObject($0.httpBody)["batchId"] as? String }
        #expect(Set(ids).count == 1)
    }

    @Test(arguments: [TestValues.gatewayRefusalBody, #"{"error":"attest_failed"}"#])
    func a401KeepsTheBatchWithoutCountingIt(_ body: String) async throws {
        // `wsie_event` has no App Attest, so any 401 is the gateway refusing
        // the anon key, whatever its body.
        let failures = Array(repeating: StubTransport.status(401, json: body), count: TelemetryClient.maxBatchAttempts + 1)
        let transport = StubTransport(failures, fallback: Self.ok)
        let telemetry = client(transport: transport)
        telemetry.record(event())
        for _ in 0...TelemetryClient.maxBatchAttempts {
            #expect(await telemetry.flush() == .notConfigured)
        }
        #expect(await telemetry.queuedCount == 1)
        #expect(await telemetry.flush() == .sent(accepted: 1))
        let ids = try transport.requests.map { try TestValues.jsonObject($0.httpBody)["batchId"] as? String }
        #expect(Set(ids).count == 1)
    }

    @Test func aRateLimitWithoutRetryAfterWaitsAMinute() async {
        let clock = FixedClock(Self.now)
        let limited = StubTransport.status(429, json: #"{"error":"rate_limited"}"#)
        let transport = StubTransport([limited], fallback: Self.ok)
        let telemetry = client(transport: transport, clock: clock)
        telemetry.record(event())
        #expect(await telemetry.flush() == .deferred)

        clock.advance(by: RateLimitWait.defaultRetryAfter - 1)
        #expect(await telemetry.flush() == .deferred)
        #expect(transport.callCount == 1)
        clock.advance(by: 2)
        #expect(await telemetry.flush() == .sent(accepted: 1))
        #expect(RateLimitWait.defaultRetryAfter == 60)
    }

    @Test(arguments: ["-5", "Fri, 15 Jan 2027 07:00:00 GMT"])
    func aRetryAfterInThePastDoesNotWait(_ retryAfter: String) async {
        // A negative count, or a date an hour before `now`: no wait, no trap.
        let limited = StubTransport.status(429, json: #"{"error":"rate_limited"}"#, headers: ["Retry-After": retryAfter])
        let transport = StubTransport([limited], fallback: Self.ok)
        let telemetry = client(transport: transport)
        telemetry.record(event())
        #expect(await telemetry.flush() == .deferred)
        #expect(await telemetry.flush() == .sent(accepted: 1))
        #expect(transport.callCount == 2)
    }

    @Test func aClockMovedBackWithinTheDayEndsAShortWait() async {
        // A minute window's 429, then the clock goes back an hour: the wait
        // was a minute from the 429, so it is over, not an hour longer.
        let clock = FixedClock(Self.now)
        let limited = StubTransport.status(429, json: #"{"error":"rate_limited"}"#, headers: ["Retry-After": "60"])
        let transport = StubTransport([limited], fallback: Self.ok)
        let telemetry = client(transport: transport, clock: clock)
        telemetry.record(event())
        #expect(await telemetry.flush() == .deferred)

        clock.advance(by: -60 * 60)
        #expect(await telemetry.flush() == .sent(accepted: 1))
    }

    @Test func aRateLimitWaitsForRetryAfter() async {
        let clock = FixedClock(Self.now)
        let limited = StubTransport.status(429, json: #"{"error":"rate_limited"}"#, headers: ["Retry-After": "120"])
        let transport = StubTransport([limited], fallback: Self.ok)
        let telemetry = client(transport: transport, clock: clock)
        telemetry.record(event())

        #expect(await telemetry.flush() == .deferred)
        #expect(await telemetry.flush() == .deferred)
        clock.advance(by: 119)
        #expect(await telemetry.flush() == .deferred)
        #expect(transport.callCount == 1)

        clock.advance(by: 2)
        #expect(await telemetry.flush() == .sent(accepted: 1))
        #expect(transport.callCount == 2)
    }

    // `now` is 08:00:00.123 UTC, so the UTC day ends in 57,599.877 s; the
    // server, seeing 08:00:00, sends 57,600 for a full day window.

    @Test func aDayWindowsRetryAfterIsObeyedInFull() async {
        let clock = FixedClock(Self.now)
        let limited = StubTransport.status(429, json: #"{"error":"rate_limited"}"#, headers: [
            "Retry-After": "57600", "Date": "Fri, 15 Jan 2027 08:00:00 GMT",
        ])
        let transport = StubTransport([limited], fallback: Self.ok)
        let telemetry = client(transport: transport, clock: clock)
        telemetry.record(event())
        #expect(await telemetry.flush() == .deferred)

        // Not asked again hourly through the day.
        for _ in 0..<15 {
            clock.advance(by: 60 * 60)
            #expect(await telemetry.flush() == .deferred)
        }
        clock.advance(by: 57_600 - 15 * 60 * 60 - 1)
        #expect(await telemetry.flush() == .deferred)
        #expect(transport.callCount == 1)

        clock.advance(by: 2)
        #expect(await telemetry.flush() == .sent(accepted: 1))
        #expect(transport.callCount == 2)
    }

    @Test func aDayWaitFollowsTheServersClockWhenThePhoneRunsAhead() async {
        // The phone reads 08:00:00.123; the server says 07:00:00, so its day
        // ends in 61,200 s, an hour later than the phone's would.
        let clock = FixedClock(Self.now)
        let limited = StubTransport.status(429, json: #"{"error":"rate_limited"}"#, headers: [
            "Retry-After": "61200", "Date": "Fri, 15 Jan 2027 07:00:00 GMT",
        ])
        let transport = StubTransport([limited], fallback: Self.ok)
        let telemetry = client(transport: transport, clock: clock)
        telemetry.record(event())
        #expect(await telemetry.flush() == .deferred)

        clock.advance(by: 61_200 - 1)
        #expect(await telemetry.flush() == .deferred)
        #expect(transport.callCount == 1)
        clock.advance(by: 2)
        #expect(await telemetry.flush() == .sent(accepted: 1))
    }

    @Test func aRetryAfterPastTheEndOfTheDayIsCutThere() async {
        // Two days: no `wsie_event` window is that long. With no `Date`
        // header the phone's clock stands in for the server's.
        let clock = FixedClock(Self.now)
        let limited = StubTransport.status(429, json: #"{"error":"rate_limited"}"#, headers: ["Retry-After": "172800"])
        let transport = StubTransport([limited], fallback: Self.ok)
        let telemetry = client(transport: transport, clock: clock)
        telemetry.record(event())
        #expect(await telemetry.flush() == .deferred)

        let longest = RateLimitWait.secondsUntilUTCDayEnds(Self.now) + RateLimitWait.dayEndMargin
        #expect(abs(longest - (57_599.877 + 300)) < 0.001)
        clock.advance(by: longest - 1)
        #expect(await telemetry.flush() == .deferred)
        #expect(transport.callCount == 1)
        clock.advance(by: 2)
        #expect(await telemetry.flush() == .sent(accepted: 1))
    }

    @Test func aClockMovedBackToAnEarlierDayEndsTheWait() async {
        let clock = FixedClock(Self.now)
        let limited = StubTransport.status(429, json: #"{"error":"rate_limited"}"#, headers: ["Retry-After": "57600"])
        let transport = StubTransport([limited], fallback: Self.ok)
        let telemetry = client(transport: transport, clock: clock)
        telemetry.record(event())
        #expect(await telemetry.flush() == .deferred)

        clock.set(Self.now.addingTimeInterval(-2 * RateLimitWait.secondsPerDay))
        #expect(await telemetry.flush() == .sent(accepted: 1))
    }

    @Test(arguments: [
        (1_800_000_000.0, 57_600.0), // 2027-01-15T08:00:00Z
        (1_799_971_200.0, 86_400.0), // 2027-01-15T00:00:00Z: a whole day
        (1_800_057_599.5, 0.5), // half a second before midnight
    ] as [(TimeInterval, TimeInterval)])
    func theUTCDayEndsAtMidnight(_ seconds: TimeInterval, _ expected: TimeInterval) {
        #expect(RateLimitWait.secondsUntilUTCDayEnds(Date(timeIntervalSince1970: seconds)) == expected)
    }

    @Test func aFastPhoneClockIsClampedToTheServers() async throws {
        // The phone reads 08:00:00.123; the server says 07:00:00 and, like
        // wsie_event, refuses any time more than 5 minutes past its own.
        let serverDate = ["Date": "Fri, 15 Jan 2027 07:00:00 GMT"]
        let transport = StubTransport(always: { request in
            let body = try TestValues.jsonObject(request.httpBody)
            let stamps = (body["events"] as? [[String: Any]] ?? []).compactMap { $0["ts"] as? String }
            // Same fixed-width form, so text order is time order.
            let tooLate = stamps.contains { $0 > "2027-01-15T07:05:00.000Z" }
            let answer = tooLate
                ? StubTransport.status(400, json: #"{"error":"bad_request"}"#, headers: serverDate)
                : StubTransport.status(200, json: #"{"ok":true,"accepted":1}"#, headers: serverDate)
            return try answer(request)
        })
        let telemetry = client(transport: transport)
        telemetry.record(event())

        #expect(await telemetry.flush() == .sent(accepted: 1))
        #expect(transport.callCount == 2, "the first answer teaches the offset; one resend")
        let resent = try TestValues.jsonObject(transport.requests.last?.httpBody)
        let stamp = try #require((resent["events"] as? [[String: Any]])?.first?["ts"] as? String)
        // Server time plus the 4-minute allowance, to the millisecond.
        #expect(stamp >= "2027-01-15T07:03:59.999Z" && stamp <= "2027-01-15T07:04:00.000Z", "\(stamp)")
        let first = try TestValues.jsonObject(transport.requests.first?.httpBody)
        #expect(first["batchId"] as? String == resent["batchId"] as? String)

        // Learned: the next batch goes right the first time.
        telemetry.record(event(.placeOpened))
        #expect(await telemetry.flush() == .sent(accepted: 1))
        #expect(transport.callCount == 3)
    }

    @Test func noConfigSendsNothingAndKeepsTheQueue() async {
        let transport = StubTransport(always: Self.ok)
        let telemetry = client(transport: transport, config: nil)
        telemetry.record(event())
        #expect(await telemetry.flush() == .notConfigured)
        #expect(await telemetry.queuedCount == 1)
        #expect(transport.callCount == 0)
    }

    // MARK: - Stored queue

    @Test func aRelaunchStartsFromTheStoredQueue() async throws {
        let store = InMemoryTelemetryQueueStore()
        let before = client(transport: StubTransport(), online: false, store: store)
        before.record(event())
        before.record(event(.placeOpened))
        #expect(await before.queuedCount == 2)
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
        before.record(event())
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
        telemetry.record(event())
        await telemetry.setEnabled(false)
        #expect(store.loadTelemetryQueue() == nil)
    }

    @Test func launchingWhileOffClearsTheStore() async {
        let store = InMemoryTelemetryQueueStore()
        let before = client(transport: StubTransport(), online: false, store: store)
        before.record(event())
        #expect(await before.queuedCount == 1)

        let after = client(transport: StubTransport(), enabled: false, store: store)
        #expect(await after.queuedCount == 0)
        #expect(store.loadTelemetryQueue() == nil)
    }

    /// Unreadable bytes, a version this build does not write, and a queue
    /// stored before the install tag (version 2) all start empty and are
    /// cleared.
    @Test(arguments: [
        Data("not json".utf8),
        Data(#"{"version":999,"queued":[],"pending":null}"#.utf8),
        Data(#"{"version":2,"queued":[{"type":"session_started","timestamp":0}],"pending":null}"#.utf8),
    ])
    func storedBytesThatCannotBeReadStartEmpty(_ bytes: Data) async {
        let store = InMemoryTelemetryQueueStore(bytes)
        let telemetry = client(transport: StubTransport(), store: store)
        #expect(await telemetry.queuedCount == 0)
        #expect(store.loadTelemetryQueue() == nil)
    }

    /// "Delete everything" gives a new install id; if clearing the stored
    /// queue failed, the next client still reads the old install's events.
    /// It drops them, sends none under the new id, and clears the store
    /// (app spec 2.1, "Install-bound state").
    @Test func aQueueAnotherInstallStoredIsDropped() async throws {
        let store = InMemoryTelemetryQueueStore()
        let before = client(transport: StubTransport(), online: false, store: store)
        before.record(event())
        #expect(await before.queuedCount == 1)
        #expect(store.loadTelemetryQueue() != nil)

        let transport = StubTransport(always: Self.ok)
        let after = TelemetryClient(
            config: TestValues.config, installID: TestValues.otherInstallID,
            appVersion: "1.0 (12)", transport: transport, reachability: FixedReachability(online: true),
            clock: FixedClock(Self.now), enabled: true, store: store)
        #expect(await after.queuedCount == 0)
        #expect(store.loadTelemetryQueue() == nil)
        #expect(await after.flush() == .nothingToSend)
        #expect(transport.callCount == 0)
    }

    @Test func aStoredEventThatFailsTheChecksIsDropped() throws {
        let install = InstallTag(TestValues.installID)
        var snapshot = try TestValues.jsonObject(
            TelemetryQueueSnapshot(install: install, queued: [event(), event(.placeOpened)], pending: nil).encoded()
        )
        // A rung the server would refuse, written by hand.
        var events = try #require(snapshot["queued"] as? [[String: Any]])
        events[1]["rung"] = 9
        snapshot["queued"] = events
        let data = try JSONSerialization.data(withJSONObject: snapshot)
        let restored = try #require(TelemetryQueueSnapshot.restore(data, install: install))
        #expect(restored.queued.map(\.type) == [.sessionStarted])
    }

    @Test func theStoredFormRoundTripsEveryField() throws {
        let full = try #require(TelemetryEvent(
            .dishShown, at: Self.now, dishID: Self.dishes.id("pho-bo"), mode: .guided, milliseconds: 1_200,
            questions: 4, rung: 1, source: .yelp, first: true
        ))
        let pending = TelemetryBatch(batchID: "b-1", events: [full], attempts: 3)
        let install = InstallTag(TestValues.installID)
        let data = try #require(TelemetryQueueSnapshot(install: install, queued: [full], pending: pending).encoded())
        let restored = try #require(TelemetryQueueSnapshot.restore(data, install: install))
        #expect(restored.queued == [full])
        #expect(restored.pending == pending)
    }

    @Test func anOddAppVersionIsSentAsZero() {
        #expect(AppVersion.sanitized("1.2.3 (45)") == "1.2.3 (45)")
        #expect(AppVersion.sanitized("1.2.3-beta") == "0")
        #expect(AppVersion.sanitized("") == "0")
    }
}

extension TelemetryClient {
    /// On the actor, so nothing else runs on it from the record to the "on".
    fileprivate func recordThenOffAndOn(_ event: TelemetryEvent) {
        record(event)
        setEnabled(false)
        setEnabled(true)
    }
}

/// Opens `saved` at the first save of a queue.
private final class SignallingQueueStore: TelemetryQueueStoring {
    let saved = Latch()

    func loadTelemetryQueue() -> Data? { nil }

    func saveTelemetryQueue(_ data: Data?) {
        if data != nil { saved.open() }
    }
}
