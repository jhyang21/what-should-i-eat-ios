import Foundation
import os
import WSIEData

/// "Off" for data sharing that the store could not keep (docs/app-spec.md,
/// 2.1, "The data-sharing switch"). A privacy choice fails closed: when
/// the write of "off" throws, the shell sets this marker, and while it is
/// set every telemetry client starts off and Settings shows sharing off.
/// The shell writes "off" again at launch and on each return to the
/// foreground, and clears the marker once the store holds "off", or once
/// the person turns sharing on and that write goes through.
///
/// It lives in `UserDefaults`, outside the store, since the store is what
/// failed. The privacy manifest declares the reason (CA92.1: read and
/// written by this app only), and `check-hygiene.py` allows defaults in
/// this file alone. "Delete everything" leaves it, as it leaves the stored
/// setting.
public final class SharingOffMarker {
    /// The defaults key; true while an "off" waits for the store.
    public static let key = "dataSharingOffPending"
    private static let log = Logger(subsystem: "com.immform.whatshouldieat", category: "telemetry")
    /// Nil for fixtures and tests: the marker is kept in memory only.
    private let defaults: UserDefaults?
    private var inMemory = false

    /// The app's marker, on `defaults` (the app passes `.standard`; its
    /// hosted tests pass a suite of their own).
    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// A marker that lives as long as the object.
    init() {
        defaults = nil
    }

    public var isSet: Bool {
        defaults?.bool(forKey: Self.key) ?? inMemory
    }

    /// Data sharing as every client starts and Settings shows it: on only
    /// if the store says on and no "off" is waiting. A store that cannot be
    /// read counts as off.
    public func telemetryEnabled(_ store: DataStore) -> Bool {
        !isSet && ((try? store.settings.telemetryEnabled()) ?? false)
    }

    func set() {
        guard !isSet else { return }
        write(true)
        Self.log.notice("data sharing off kept outside the store; the store write failed")
    }

    /// The store holds the person's choice again.
    func clear() {
        guard isSet else { return }
        write(false)
        Self.log.notice("data sharing marker cleared; the store holds the choice")
    }

    private func write(_ value: Bool) {
        guard let defaults else {
            inMemory = value
            return
        }
        if value { defaults.set(true, forKey: Self.key) } else { defaults.removeObject(forKey: Self.key) }
    }
}
