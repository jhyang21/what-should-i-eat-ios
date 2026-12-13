import CoreLocation
import Foundation

/// `LocationProviding` on `CLLocationManager`: when-in-use permission and
/// one `requestLocation()` fix at a time.
///
/// The app's Info.plist needs `NSLocationWhenInUseUsageDescription`.
@MainActor
public final class CoreLocationService: NSObject, LocationProviding {
    /// Seconds to wait for a fix before giving up. `requestLocation()` can
    /// take this long indoors; the UI offers the typed-place path after it.
    public static let fixTimeout: Duration = .seconds(15)

    private let manager = CLLocationManager()
    private var authorizationWaiters: [CheckedContinuation<LocationAuthorization, Never>] = []
    private var fixWaiters: [CheckedContinuation<GeoPoint, any Error>] = []
    private var timeoutTask: Task<Void, Never>?

    public override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    public func authorization() async -> LocationAuthorization {
        Self.map(manager.authorizationStatus)
    }

    /// Waits as long as the person takes on the system prompt, so there is
    /// no timeout. If the Info.plist key is missing the system shows no
    /// prompt and the wait never ends (see docs/compile-risk.md).
    public func requestAuthorization() async -> LocationAuthorization {
        let now = Self.map(manager.authorizationStatus)
        guard now == .notDetermined else { return now }
        return await withCheckedContinuation { continuation in
            authorizationWaiters.append(continuation)
            if authorizationWaiters.count == 1 {
                manager.requestWhenInUseAuthorization()
            }
        }
    }

    /// Cancelling the calling task does not end the wait: it lasts until the
    /// fix or `fixTimeout`, since other callers may share the request. The
    /// coordinator checks for cancellation before it asks any provider.
    public func currentLocation() async throws -> GeoPoint {
        switch Self.map(manager.authorizationStatus) {
        case .notDetermined: throw LocationFailure.notDetermined
        case .denied: throw LocationFailure.denied
        case .restricted: throw LocationFailure.restricted
        case .authorized: break
        }
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            fixWaiters.append(continuation)
            guard fixWaiters.count == 1 else { return }
            manager.requestLocation()
            timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: Self.fixTimeout)
                guard !Task.isCancelled else { return }
                self?.finishFix(.failure(LocationFailure.unavailable))
            }
        }
    }

    // MARK: - Delegate glue

    private func finishAuthorization(_ status: CLAuthorizationStatus) {
        let answer = Self.map(status)
        // The first callback after setting the delegate reports the present
        // state; only a decided answer ends the wait.
        guard answer != .notDetermined else { return }
        let waiters = authorizationWaiters
        authorizationWaiters.removeAll()
        for waiter in waiters { waiter.resume(returning: answer) }
    }

    private func finishFix(_ result: Result<GeoPoint, LocationFailure>) {
        timeoutTask?.cancel()
        timeoutTask = nil
        let waiters = fixWaiters
        fixWaiters.removeAll()
        for waiter in waiters { waiter.resume(with: result.mapError { $0 as any Error }) }
    }

    static func map(_ status: CLAuthorizationStatus) -> LocationAuthorization {
        switch status {
        case .notDetermined: .notDetermined
        case .restricted: .restricted
        case .denied: .denied
        case .authorizedAlways, .authorizedWhenInUse: .authorized
        @unknown default: .denied
        }
    }
}

extension CoreLocationService: CLLocationManagerDelegate {
    // The manager was made on the main thread, so it calls back there.

    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        MainActor.assumeIsolated { finishAuthorization(status) }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        let point = GeoPoint(latitude: last.coordinate.latitude, longitude: last.coordinate.longitude)
        MainActor.assumeIsolated { finishFix(point.isValid ? .success(point) : .failure(.unavailable)) }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        let failure: LocationFailure = (error as? CLError)?.code == .denied ? .denied : .unavailable
        MainActor.assumeIsolated { finishFix(.failure(failure)) }
    }
}
