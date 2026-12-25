#if DEBUG
import Foundation
import Testing
import WSIEData
@testable import WSIEFeatures
@testable import WSIEServices

extension MainActorTests {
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

        /// The successor's clear failed, so the row still holds the old
        /// install's queue: for the successor itself and for the live store the
        /// next launch opens. Each time, the client of the new install id drops
        /// that queue and clears the row; nothing of the old install is sent
        /// under the new id (app-spec 2.1, "Install-bound state").
        @Test func aRowTheWipeLeftIsNeverSentUnderTheNewID() async throws {
            let deps = try FeatureDependencies.fixture()
            let event = try #require(TelemetryEvent(.sessionStarted, at: FixtureParts.now))
            let oldID = try #require(InstallID(FixtureParts.installId))
            let newID = try #require(InstallID("0b0b0b0b-3456-4789-8abc-def012345678"))
            func client(_ id: InstallID, _ store: DataTelemetryQueueStore) -> TelemetryClient {
                TelemetryClient(
                    config: nil, installID: id, appVersion: "0",
                    transport: NoNetwork(), reachability: FixedReachability(online: false),
                    enabled: true, store: store)
            }
            let first = DataTelemetryQueueStore(deps.store)
            let old = client(oldID, first)
            old.record(event)
            #expect(await old.queuedCount == 1)
            let left = try #require(first.loadTelemetryQueue())
            let successor = first.successor()

            for store in [successor, DataTelemetryQueueStore(deps.store)] {
                // What a failed clear leaves behind.
                try deps.store.settings.setTelemetryQueue(left)
                #expect(await client(newID, store).queuedCount == 0)
                #expect(store.loadTelemetryQueue() == nil)
            }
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
            let installID = try #require(InstallID(FixtureParts.installId))
            let bytes = try #require(TelemetryQueueSnapshot(
                install: InstallTag(installID),
                queued: Array(repeating: event, count: TelemetryClient.queueCapacity), pending: pending
            ).encoded())
            #expect(bytes.count <= SettingsRepository.telemetryQueueMaxBytes)

            let store = DataTelemetryQueueStore(deps.store)
            store.saveTelemetryQueue(bytes)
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
}

/// The restore path sends nothing; a request fails the test.
private struct NoNetwork: Transport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        Issue.record("the store test sent a request")
        throw URLError(.notConnectedToInternet)
    }
}
#endif
