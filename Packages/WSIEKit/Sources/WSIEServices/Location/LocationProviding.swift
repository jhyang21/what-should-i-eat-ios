import Foundation

/// Where the app may read the device location.
public enum LocationAuthorization: Sendable, Hashable {
    /// Never asked. Asking is the UI's call, after it explains why.
    case notDetermined
    /// Parental controls or a profile forbid it; the person cannot change it.
    case restricted
    /// The person said no; only Settings can change it.
    case denied
    case authorized
}

/// Why a one-shot fix gave no point.
public enum LocationFailure: Error, Sendable, Hashable {
    case notDetermined
    case denied
    case restricted
    /// No fix in time, or the hardware could not get one.
    case unavailable
}

/// The device location: permission and one fix. The app never watches the
/// location and never keeps it.
public protocol LocationProviding: Sendable {
    func authorization() async -> LocationAuthorization

    /// Shows the system prompt when the answer is `.notDetermined`, and
    /// returns the answer after it. Otherwise returns the present answer.
    func requestAuthorization() async -> LocationAuthorization

    /// One fix at about hundred-metre accuracy. Never prompts.
    /// Throws `LocationFailure` or `CancellationError`.
    func currentLocation() async throws -> GeoPoint
}

/// Turns typed text (a city, a ZIP code, an address) into points.
public protocol PlaceGeocoding: Sendable {
    /// Best match first; `[]` when nothing matched.
    /// Throws `ProviderFailure.offline`, `.timeout`, `.unavailable`, or
    /// `CancellationError`.
    ///
    /// - Parameter text: trimmed and never empty; the coordinator sees to it.
    func resolve(_ text: String) async throws -> [ResolvedOrigin]
}

/// The point a search starts from, and where it came from. A search always
/// has one the person chose: the device location they allowed, or a place
/// they typed. There is no default location.
public struct ResolvedOrigin: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case device
        case typed
    }

    public let point: GeoPoint
    public let kind: Kind
    /// For "near …" in the UI: the geocoder's short name for a typed place,
    /// nil for the device location.
    public let label: String?

    public init(point: GeoPoint, kind: Kind, label: String?) {
        self.point = point
        self.kind = kind
        self.label = label
    }
}

/// Where to search from, as the UI asks for it.
public enum OriginRequest: Sendable, Hashable {
    /// The device location, if allowed. Never prompts.
    case currentLocation
    /// A city, ZIP code or address, geocoded on each search.
    case typed(String)
    /// A point already resolved (a pick from a list of geocoder matches).
    case resolved(ResolvedOrigin)
}
