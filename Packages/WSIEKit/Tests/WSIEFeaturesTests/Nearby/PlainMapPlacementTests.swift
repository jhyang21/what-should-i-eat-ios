#if DEBUG
import CoreGraphics
import Foundation
import Testing
import WSIEData
import WSIEServices
@testable import WSIEFeatures

/// Where the fixtures' plain map puts its pins (docs/app-spec.md, 4.1).
nonisolated struct PlainMapPlacementTests {
    static let size = CGSize(width: 440, height: 260)
    static let pinSize = CGSize(width: 40, height: 40)

    static func pins(_ points: [(latitude: Double, longitude: Double)]) throws -> [NearbyMapPin] {
        try points.enumerated().map { index, point in
            let place = Place(
                ref: try PlaceRef(source: .yelp, id: "synthPin00000000000\(index)"), name: "Place \(index)",
                coordinate: GeoPoint(latitude: point.latitude, longitude: point.longitude))
            return try #require(NearbyMapPin(place: place, number: index + 1))
        }
    }

    static func placed(_ points: [(latitude: Double, longitude: Double)]) throws -> [CGPoint] {
        PlainMapPlacement.points(for: try pins(points), in: size, pinSize: pinSize)
    }

    @Test func northIsUpAndEastIsRight() throws {
        let points = try Self.placed([(37.78, -122.42), (37.79, -122.41)])
        #expect(points[1].y < points[0].y)
        #expect(points[1].x > points[0].x)
    }

    @Test func onePinOrSeveralAtOnePointSitAtTheCentre() throws {
        let centre = CGPoint(x: Self.size.width / 2, y: Self.size.height / 2)
        #expect(try Self.placed([(37.78, -122.42)]) == [centre])
        #expect(try Self.placed([(37.78, -122.42), (37.78, -122.42)]) == [centre, centre])
        #expect(try Self.placed([]).isEmpty)
    }

    @Test(arguments: [
        [(37.78, -122.42), (37.80, -122.419), (37.785, -122.421)],
        [(37.78, -122.42), (37.7801, -122.40), (37.7799, -122.41)],
        [(37.78, -122.42), (37.78, -122.40)],
        [(37.78, -122.42), (37.80, -122.42)],
    ])
    func everyPinIsWhollyInsideAndTheGroupFillsOneDirection(_ places: [(Double, Double)]) throws {
        let points = try Self.placed(places.map { (latitude: $0.0, longitude: $0.1) })
        let room = CGRect(origin: .zero, size: Self.size)
            .insetBy(dx: Self.pinSize.width / 2, dy: Self.pinSize.height / 2)
        let slack = 0.001
        for point in points {
            #expect(room.insetBy(dx: -slack, dy: -slack).contains(point), "\(point)")
        }
        let width = try #require(points.map(\.x).max()) - (try #require(points.map(\.x).min()))
        let height = try #require(points.map(\.y).max()) - (try #require(points.map(\.y).min()))
        #expect(abs(width - room.width) < slack || abs(height - room.height) < slack, "\(width) x \(height)")
    }

    /// A degree of longitude at 60 degrees north is half as long as one of
    /// latitude, and one scale serves both directions.
    @Test func distancesKeepTheirShape() throws {
        let points = try Self.placed([(59.99, 10), (60.01, 10), (60, 10.04)])
        let north = points[0].y - points[1].y
        let east = points[2].x - points[0].x
        #expect(abs(north - east) < 0.1, "\(north) up, \(east) right")
    }

    /// Before the first layout pass there is no room: no pin leaves the centre.
    @Test func noRoomPutsEveryPinAtTheCentre() throws {
        let pins = try Self.pins([(37.78, -122.42), (37.80, -122.40)])
        #expect(PlainMapPlacement.points(for: pins, in: .zero, pinSize: Self.pinSize) == [.zero, .zero])
    }
}
#endif
