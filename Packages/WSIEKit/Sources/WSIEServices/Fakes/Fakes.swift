import Foundation
import Synchronization

// Stand-ins for tests, previews and the UI tour. None of them touch the
// network, the GPS or the system.

/// A fixed permission answer and a fixed fix.
public final class FixedLocationService: LocationProviding {
    private struct State {
        var authorization: LocationAuthorization
        var answerOnRequest: LocationAuthorization
        var fix: Result<GeoPoint, LocationFailure>
        var requests = 0
    }

    private let state: Mutex<State>

    /// - Parameters:
    ///   - answerOnRequest: what the "system prompt" answers when asked
    ///     while `.notDetermined`.
    public init(
        authorization: LocationAuthorization,
        fix: Result<GeoPoint, LocationFailure> = .success(PlaceFixtures.origin),
        answerOnRequest: LocationAuthorization = .authorized
    ) {
        state = Mutex(State(authorization: authorization, answerOnRequest: answerOnRequest, fix: fix))
    }

    /// Times `requestAuthorization()` showed the prompt.
    public var promptCount: Int { state.withLock { $0.requests } }

    public func authorization() async -> LocationAuthorization {
        state.withLock { $0.authorization }
    }

    public func requestAuthorization() async -> LocationAuthorization {
        state.withLock { state in
            if state.authorization == .notDetermined {
                state.requests += 1
                state.authorization = state.answerOnRequest
            }
            return state.authorization
        }
    }

    public func currentLocation() async throws -> GeoPoint {
        let (authorization, fix) = state.withLock { ($0.authorization, $0.fix) }
        switch authorization {
        case .notDetermined: throw LocationFailure.notDetermined
        case .denied: throw LocationFailure.denied
        case .restricted: throw LocationFailure.restricted
        case .authorized: return try fix.get()
        }
    }
}

/// Answers typed places from a table; anything else matches nowhere.
public struct FixedGeocoder: PlaceGeocoding {
    private let table: [String: [ResolvedOrigin]]
    private let failure: ProviderFailure?

    /// - Parameter table: keyed by lowercased text.
    public init(_ table: [String: [ResolvedOrigin]] = FixedGeocoder.sample, failure: ProviderFailure? = nil) {
        self.table = Dictionary(uniqueKeysWithValues: table.map { ($0.key.lowercased(), $0.value) })
        self.failure = failure
    }

    public func resolve(_ text: String) async throws -> [ResolvedOrigin] {
        if let failure { throw failure }
        return table[text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] ?? []
    }

    /// A city and a ZIP code near the fixture places.
    public static let sample: [String: [ResolvedOrigin]] = [
        "san francisco": [ResolvedOrigin(point: PlaceFixtures.origin, kind: .typed, label: "San Francisco, CA")],
        "94102": [ResolvedOrigin(point: PlaceFixtures.origin, kind: .typed, label: "94102")],
    ]
}

/// Records the links it was asked to open.
public final class RecordingURLOpener: DirectionsOpening {
    private let opened = Mutex<[URL]>([])

    public init() {}

    public var urls: [URL] { opened.withLock { $0 } }

    @discardableResult
    public func open(_ url: URL) async -> Bool {
        opened.withLock { $0.append(url) }
        return true
    }
}
