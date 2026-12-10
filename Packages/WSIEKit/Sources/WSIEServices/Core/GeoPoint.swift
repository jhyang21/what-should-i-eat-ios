import Foundation

/// A point on the earth in degrees. A plain value so tests, fixtures and the
/// coordinator never need CoreLocation.
public struct GeoPoint: Sendable, Hashable {
    public let latitude: Double
    public let longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    /// False for NaN, infinities and anything off the globe.
    public var isValid: Bool {
        latitude.isFinite && longitude.isFinite
            && (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }

    /// Great-circle distance in metres (haversine, mean earth radius). Good to
    /// well under one percent at restaurant distances.
    public func distance(to other: GeoPoint) -> Double {
        let radius = 6_371_008.8
        let lat1 = latitude * .pi / 180
        let lat2 = other.latitude * .pi / 180
        let dLat = (other.latitude - latitude) * .pi / 180
        let dLng = (other.longitude - longitude) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2) + cos(lat1) * cos(lat2) * sin(dLng / 2) * sin(dLng / 2)
        return 2 * radius * atan2(sqrt(a), sqrt(1 - a))
    }

    /// The same point with both values rounded to `places` decimals. Four
    /// places is about 11 m: plenty for a restaurant search, and no more
    /// precise than the search needs.
    public func rounded(toPlaces places: Int) -> GeoPoint {
        let scale = pow(10, Double(places))
        return GeoPoint(
            latitude: (latitude * scale).rounded() / scale,
            longitude: (longitude * scale).rounded() / scale
        )
    }
}
