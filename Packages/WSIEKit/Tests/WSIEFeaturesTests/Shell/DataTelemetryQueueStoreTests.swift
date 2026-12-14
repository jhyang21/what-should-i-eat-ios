#if DEBUG
import Foundation
import Testing
import WSIEData
@testable import WSIEFeatures
@testable import WSIEServices

/// The telemetry queue's store (docs/app-spec.md 2.1 step 10, G2): the
/// bytes go to the data store and back, and the client's largest queue
/// fits the store's bound. This is the check `telemetryQueueMaxBytes`
/// names: a larger client queue fails here, so the bound rises in the same
/// change.
@MainActor
struct DataTelemetryQueueStoreTests {
    @Test func bytesRoundTripAndNilClears() throws {
        let store = DataTelemetryQueueStore(try FeatureDependencies.fixture().store)
        let bytes = Data("queue".utf8)
        store.saveTelemetryQueue(bytes)
        #expect(store.loadTelemetryQueue() == bytes)
        store.saveTelemetryQueue(nil)
        #expect(store.loadTelemetryQueue() == nil)
    }

    /// After "Delete everything" the new client's store is the old one's
    /// successor: the row starts empty, and nothing the old client still
    /// holds reaches it.
    @Test func aSuccessorShutsOutTheOldStore() throws {
        let old = DataTelemetryQueueStore(try FeatureDependencies.fixture().store)
        old.saveTelemetryQueue(Data("old install".utf8))
        let new = old.successor()
        #expect(new.loadTelemetryQueue() == nil)
        let bytes = Data("new install".utf8)
        new.saveTelemetryQueue(bytes)
        old.saveTelemetryQueue(Data("late old write".utf8))
        old.saveTelemetryQueue(nil)
        #expect(new.loadTelemetryQueue() == bytes)
        #expect(old.loadTelemetryQueue() == nil)
    }

    /// More than the client ever holds: `queueCapacity` events queued plus
    /// a full pending batch (the client keeps both under `queueCapacity`
    /// together), each the largest event `TelemetryEvent` accepts.
    @Test func theLargestQueueFitsAndRestores() async throws {
        let deps = try FeatureDependencies.fixture()
        let event = try #require(try Self.largestEvent(dishIDs: deps.catalogue.dishes.map(\.id), known: deps.knownDishIDs))
        let pending = TelemetryBatch(
            batchID: UUID().uuidString.lowercased(),
            events: Array(repeating: event, count: TelemetryClient.batchSize),
            attempts: TelemetryClient.maxBatchAttempts - 1)
        let bytes = try #require(TelemetryQueueSnapshot(
            queued: Array(repeating: event, count: TelemetryClient.queueCapacity), pending: pending
        ).encoded())
        #expect(bytes.count <= SettingsRepository.telemetryQueueMaxBytes)

        let store = DataTelemetryQueueStore(deps.store)
        store.saveTelemetryQueue(bytes)
        let installID = try #require(InstallID(FixtureParts.installId))
        let restored = TelemetryClient(
            config: nil, installID: installID, appVersion: "0",
            transport: NoNetwork(), reachability: FixedReachability(online: false),
            enabled: true, store: store)
        #expect(await restored.queuedCount == TelemetryClient.queueCapacity)
    }

    /// Of every event type, the one whose stored form is longest: the
    /// catalogue's longest dish id and every other field at the widest
    /// value `TelemetryEvent.init` allows. The time has a fraction, as a
    /// real one does, so it encodes at full length. The init decides which
    /// fields a type takes, so a new type or rule needs no edit here.
    private static func largestEvent(dishIDs: [String], known: KnownDishIDs) throws -> TelemetryEvent? {
        guard let longestID = dishIDs.max(by: { $0.count < $1.count }), let dish = known.id(longestID) else {
            return nil
        }
        let mode = TelemetryMode.allCases.max { $0.rawValue.count < $1.rawValue.count }
        let source = TelemetryEvent.allowedSources.max { $0.rawValue.count < $1.rawValue.count }
        let timestamp = FixtureParts.now.addingTimeInterval(0.123_456_789)
        func widest(_ type: TelemetryEventType, first: Bool?) -> TelemetryEvent? {
            TelemetryEvent(
                type, at: timestamp, dishID: dish, mode: mode,
                milliseconds: TelemetryEvent.maxMilliseconds, questions: TelemetryEvent.maxQuestions,
                rung: TelemetryEvent.maxRung, source: source, first: first)
        }
        // `false` is the longer flag; a type that refuses it gets none.
        let candidates = TelemetryEventType.allCases.compactMap { widest($0, first: false) ?? widest($0, first: nil) }
        return try candidates.max { try storedSize($0) < storedSize($1) }
    }

    private static func storedSize(_ event: TelemetryEvent) throws -> Int {
        try JSONEncoder().encode(TelemetryQueueSnapshot.StoredEvent(event)).count
    }
}

/// The restore path sends nothing; a request fails the test.
private struct NoNetwork: Transport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        Issue.record("the store test sent a request")
        throw URLError(.notConnectedToInternet)
    }
}
#endif
