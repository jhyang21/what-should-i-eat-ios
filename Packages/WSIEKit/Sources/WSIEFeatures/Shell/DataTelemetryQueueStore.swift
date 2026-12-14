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
/// retires this store first, so the old client, which may still be saving,
/// can no longer write the row. The stored queue carries its install's tag,
/// and a client of another install drops it on load (app-spec 2.1,
/// "Install-bound state"), so events of the old install id are never sent
/// under the new one, even when the row was not cleared. The lint
/// (`check_feature_rules`) allows one `DataTelemetryQueueStore(` call in
/// shipped code, the root's first store, so every later one is a
/// successor.
public nonisolated final class DataTelemetryQueueStore: TelemetryQueueStoring {
    private static let log = Logger(subsystem: "com.immform.whatshouldieat", category: "telemetry")
    private let settings: SettingsRepository
    /// True once `successor()` has run: reads give nil, writes do nothing.
    /// Held for the whole of each read and write, so `successor()` waits
    /// for one in flight and none starts after it.
    private let isRetired = Mutex(false)

    public init(_ store: DataStore) {
        settings = store.settings
    }

    private init(settings: SettingsRepository) {
        self.settings = settings
    }

    public func loadTelemetryQueue() -> Data? {
        isRetired.withLock { retired in
            guard !retired else { return nil }
            do {
                return try settings.telemetryQueue()
            } catch {
                Self.log.error("telemetry queue read failed: \(String(describing: error), privacy: .public)")
                return nil
            }
        }
    }

    public func saveTelemetryQueue(_ data: Data?) {
        isRetired.withLock { retired in
            guard !retired else { return }
            write(data)
        }
    }

    /// The store for the client built after "Delete everything". Retires
    /// this one and clears the row, which the old client may have written
    /// since the erase. A clear that fails leaves the old install's queue
    /// in the row; the new client drops it on load, as its tag differs, and
    /// clears it then. The failure is logged as a fault.
    public func successor() -> DataTelemetryQueueStore {
        isRetired.withLock { retired in
            retired = true
            write(nil, failure: .fault)
        }
        return .init(settings: settings)
    }

    private func write(_ data: Data?, failure: OSLogType = .error) {
        do {
            try settings.setTelemetryQueue(data)
        } catch SettingsRepository.TelemetryQueueError.tooLarge(let bytes) {
            Self.log.fault("telemetry queue of \(bytes, privacy: .public) bytes is over the store's bound")
        } catch {
            Self.log.log(level: failure, "telemetry queue write failed: \(String(describing: error), privacy: .public)")
        }
    }
}
