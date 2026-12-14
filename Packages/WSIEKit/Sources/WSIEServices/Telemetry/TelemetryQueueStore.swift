import Foundation
import Synchronization
import WSIEData

/// Where `TelemetryClient` keeps its queue between launches. The store holds
/// opaque bytes; the client owns the format (`TelemetryQueueSnapshot`).
///
/// Owner: the app-shell phase (Phase 8). WSIEData sits below Services and
/// cannot see this protocol, so the composition root supplies an adapter
/// over WSIEData's storage and passes it to `TelemetryClient`. Until then the
/// app uses `InMemoryTelemetryQueueStore`, and a relaunch starts with an
/// empty queue. Removal condition: once the composition root passes its
/// adapter, the in-memory store stays for tests and previews only. No call
/// site changes; only the `store:` argument does.
public protocol TelemetryQueueStoring: Sendable {
    /// The bytes last saved, or nil.
    func loadTelemetryQueue() -> Data?
    /// Replaces what is kept; nil clears it.
    func saveTelemetryQueue(_ data: Data?)
}

/// Keeps the queue for the life of the process only.
public final class InMemoryTelemetryQueueStore: TelemetryQueueStoring {
    private let data: Mutex<Data?>

    public init(_ initial: Data? = nil) {
        data = Mutex(initial)
    }

    public func loadTelemetryQueue() -> Data? {
        data.withLock { $0 }
    }

    public func saveTelemetryQueue(_ data: Data?) {
        self.data.withLock { $0 = data }
    }
}

/// The queue as stored: events waiting and the batch sent but not yet
/// confirmed, with its `batchId`, so a relaunch resends it under the same
/// one. Holds only the fields `TelemetryEvent` holds; nothing from a
/// provider.
struct TelemetryQueueSnapshot: Codable, Equatable {
    /// Bumped when the stored shape changes; any other version is dropped.
    static let currentVersion = 2

    let version: Int
    let queued: [StoredEvent]
    let pending: StoredBatch?

    struct StoredBatch: Codable, Equatable {
        let batchID: String
        let events: [StoredEvent]
        /// Server failures so far (`TelemetryClient.maxBatchAttempts`).
        let attempts: Int
    }

    struct StoredEvent: Codable, Equatable {
        let type: String
        let timestamp: Date
        let dishID: String?
        let mode: String?
        let milliseconds: Int?
        let questions: Int?
        let rung: Int?
        let source: String?
        let first: Bool?

        init(_ event: TelemetryEvent) {
            type = event.type.rawValue
            timestamp = event.timestamp
            dishID = event.dishID?.value
            mode = event.mode?.rawValue
            milliseconds = event.milliseconds
            questions = event.questions
            rung = event.rung
            source = event.source?.rawValue
            first = event.first
        }

        /// Rebuilt through `TelemetryEvent`'s checks; nil if any fails.
        var event: TelemetryEvent? {
            guard let type = TelemetryEventType(rawValue: type) else { return nil }
            var parsedMode: TelemetryMode?
            if let mode {
                guard let known = TelemetryMode(rawValue: mode) else { return nil }
                parsedMode = known
            }
            var parsedDish: CatalogueDishID?
            if let dishID {
                guard let restored = CatalogueDishID.restored(dishID) else { return nil }
                parsedDish = restored
            }
            return TelemetryEvent(
                type,
                at: timestamp,
                dishID: parsedDish,
                mode: parsedMode,
                milliseconds: milliseconds,
                questions: questions,
                rung: rung,
                source: source.map { PlaceSource(rawValue: $0) },
                first: first
            )
        }
    }

    init(queued: [TelemetryEvent], pending: TelemetryBatch?) {
        version = Self.currentVersion
        self.queued = queued.map(StoredEvent.init)
        self.pending = pending.map {
            StoredBatch(batchID: $0.batchID, events: $0.events.map(StoredEvent.init), attempts: $0.attempts)
        }
    }

    func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    /// The queue and pending batch in `data`, or nil when there is none or
    /// it cannot be read. A pending batch with any event that fails the
    /// checks is dropped whole, since the server would refuse it.
    static func restore(_ data: Data?) -> (queued: [TelemetryEvent], pending: TelemetryBatch?)? {
        guard let data,
              let snapshot = try? JSONDecoder().decode(TelemetryQueueSnapshot.self, from: data),
              snapshot.version == currentVersion
        else { return nil }
        let queued = snapshot.queued.compactMap(\.event)
        var pending: TelemetryBatch?
        if let batch = snapshot.pending, !batch.batchID.isEmpty, !batch.events.isEmpty {
            let events = batch.events.compactMap(\.event)
            if events.count == batch.events.count {
                pending = TelemetryBatch(batchID: batch.batchID, events: events, attempts: batch.attempts)
            }
        }
        return (queued: queued, pending: pending)
    }
}
