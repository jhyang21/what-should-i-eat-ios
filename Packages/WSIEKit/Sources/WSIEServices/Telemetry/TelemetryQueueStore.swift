import Foundation
import Synchronization
import WSIEData

/// Where `TelemetryClient` keeps its queue between launches. The store holds
/// opaque bytes; the client owns the format (`TelemetryQueueSnapshot`).
///
/// WSIEData sits below Services and cannot see this protocol, so the app
/// passes `DataTelemetryQueueStore` (WSIEFeatures/Shell), an adapter over
/// WSIEData's storage. `InMemoryTelemetryQueueStore` is for tests and
/// previews only.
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
    /// Version 3 added `install`, so a queue stored before the tag is
    /// dropped too.
    static let currentVersion = 3

    let version: Int
    /// The install whose id the events go out under. A client of another
    /// install drops the queue on load (app spec 2.1, "Install-bound
    /// state").
    let install: InstallTag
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

    init(install: InstallTag, queued: [TelemetryEvent], pending: TelemetryBatch?) {
        version = Self.currentVersion
        self.install = install
        self.queued = queued.map(StoredEvent.init)
        self.pending = pending.map {
            StoredBatch(batchID: $0.batchID, events: $0.events.map(StoredEvent.init), attempts: $0.attempts)
        }
    }

    func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    /// The queue and pending batch in `data`, or nil when there is none, it
    /// cannot be read, or another install stored it. A pending batch with
    /// any event that fails the checks is dropped whole, since the server
    /// would refuse it.
    static func restore(
        _ data: Data?, install: InstallTag
    ) -> (queued: [TelemetryEvent], pending: TelemetryBatch?)? {
        guard let data,
              let snapshot = try? JSONDecoder().decode(TelemetryQueueSnapshot.self, from: data),
              snapshot.version == currentVersion, snapshot.install == install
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
