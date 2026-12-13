import Foundation
import WSIEData

#if canImport(UIKit)
import UIKit
#endif

/// How the person will get there.
public enum TravelMode: String, Sendable, Hashable, CaseIterable {
    case driving
    case walking
    case transit
}

/// Apple Maps directions links (the unified `maps.apple.com` URL scheme,
/// iOS 18.4 and later).
public enum DirectionsLink {
    static let base = "https://maps.apple.com/directions"

    /// Directions to `place` from where the person is. Nil when the place
    /// has neither a point nor an address.
    ///
    /// The destination is the coordinate when known (exact), else the
    /// address. Apple places with a stable ID also pass it, so Maps opens its
    /// own card for the place.
    public static func url(for place: Place, mode: TravelMode = .driving) -> URL? {
        let destination: String
        if let point = place.coordinate {
            destination = "\(point.latitude),\(point.longitude)"
        } else if let address = place.address?.trimmingCharacters(in: .whitespacesAndNewlines), !address.isEmpty {
            destination = address
        } else {
            return nil
        }
        var components = URLComponents(string: base)
        var items = [URLQueryItem(name: "destination", value: destination)]
        if place.source == .apple, let ref = place.savableRef {
            items.append(URLQueryItem(name: "destination-place-id", value: ref.id))
        }
        items.append(URLQueryItem(name: "mode", value: mode.rawValue))
        components?.queryItems = items
        return components?.url
    }
}

/// Opens a directions link. Fakes record; the app uses `SystemURLOpener`.
public protocol DirectionsOpening: Sendable {
    /// True when the system opened it.
    @discardableResult
    func open(_ url: URL) async -> Bool
}

#if canImport(UIKit)
/// Hands the link to the system, which opens Apple Maps.
public struct SystemURLOpener: DirectionsOpening {
    public init() {}

    @discardableResult
    public func open(_ url: URL) async -> Bool {
        await Self.openOnMain(url)
    }

    @MainActor
    private static func openOnMain(_ url: URL) async -> Bool {
        await UIApplication.shared.open(url, options: [:])
    }
}
#endif
