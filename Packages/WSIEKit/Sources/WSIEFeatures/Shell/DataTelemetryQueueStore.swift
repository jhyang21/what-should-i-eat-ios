import Foundation
import os
import Synchronization
import WSIEData
import WSIEServices

/// Keeps `TelemetryClient`'s queue in the data store's `telemetry_queue`
/// row (docs/app-spec.md 2.1 step 10, G2), so the queue survives a
/// relaunch. It sits here because WSIEFeatures is the lowest target that
/// sees both WSIEData and WSIEServices.
///
/// A failed read starts the client with an empty queue; a failed write
/// keeps the bytes stored before, and the client keeps its queue in
/// memory. Both are logged, never thrown: telemetry must not stop the
/// app. `DataTelemetryQueueStoreTests` shows the client's largest queue
/// fits `SettingsRepository.telemetryQueueMaxBytes`, so `.tooLarge` is a
/// bug.
///
/// One row serves every client the app builds. After "Delete everything"
/// the composition root builds the new client over `successor()`, which
/// retires this store first: the old client's events belong to the old
/// install id and must never be sent under the new one. The lint
/// (`check_feature_rules`) allows one `DataTelemetryQueueStore(` call in
/// shipped code, the root's first store, so every later one is a
/// successor.
public nonisolated final class DataTelemetryQueueStore: TelemetryQueueStoring {
    private static let log = Logger(subsystem: "com.immform.whatshouldieat", category: "telemetry")
    private let settings: SettingsRepository
    private nonisolated enum State {
        case live
        /// Writes, but reads nothing: the row may hold the old install's
        /// events.
        case skipsStoredQueue
        /// Reads nothing and writes nothing.
        case retired
    }

    /// Held for the whole of each read and write, so `successor()` waits
    /// for one in flight and none starts after it.
    private let state: Mutex<State>

    public convenience init(_ store: DataStore) {
        self.init(settings: store.settings, state: .live)
    }

    private init(settings: SettingsRepository, state: State) {
        self.settings = settings
        self.state = Mutex(state)
    }

    public func loadTelemetryQueue() -> Data? {
        state.withLock { current in
            guard case .live = current else { return nil }
            do {
                return try settings.telemetryQueue()
            } catch {
                Self.log.error("telemetry queue read failed: \(String(describing: error), privacy: .public)")
                return nil
            }
        }
    }

    public func saveTelemetryQueue(_ data: Data?) {
        state.withLock { current in
            if case .retired = current { return }
            write(data)
        }
    }

    /// The store for the client built after "Delete everything". Retires
    /// this one (later reads give nil, later writes do nothing) and clears
    /// the row, which the old client may have written since the erase. If
    /// the clear fails, the successor does not read the row; its client's
    /// first save replaces what is there. Until then a relaunch could still
    /// read the old events, so the failure is logged as a fault.
    public func successor() -> DataTelemetryQueueStore {
        let cleared = state.withLock { current in
            current = .retired
            return write(nil, failure: .fault)
        }
        return .init(settings: settings, state: cleared ? .live : .skipsStoredQueue)
    }

    /// True when the write landed.
    @discardableResult
    private func write(_ data: Data?, failure: OSLogType = .error) -> Bool {
        do {
            try settings.setTelemetryQueue(data)
            return true
        } catch SettingsRepository.TelemetryQueueError.tooLarge(let bytes) {
            Self.log.fault("telemetry queue of \(bytes, privacy: .public) bytes is over the store's bound")
        } catch {
            Self.log.log(level: failure, "telemetry queue write failed: \(String(describing: error), privacy: .public)")
        }
        return false
    }
}
