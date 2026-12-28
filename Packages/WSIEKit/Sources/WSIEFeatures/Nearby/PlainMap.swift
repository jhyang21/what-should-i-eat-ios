#if DEBUG
import Foundation
import SwiftUI
import WSIEDesign
import WSIEServices

extension MapSurface {
    /// The pins on a flat colour: no text, no network.
    static let plain = MapSurface { PlainMap(pins: $0) }
}

/// Stands in for Apple's map in a fixture. The pins keep to the safe area,
/// which `WSIEMapCardShell` ends at the card's top, and the fill runs on
/// under the card and the status bar, as the map does.
///
/// CI's "Release build has no gallery or fixtures" step looks for this
/// type's name in the Release app.
struct PlainMap: View {
    let pins: [NearbyMapPin]
    @State private var size: CGSize = .zero
    @State private var pinSize: CGSize = .zero

    var body: some View {
        let points = PlainMapPlacement.points(for: pins, in: size, pinSize: pinSize)
        ZStack {
            WSIEColor.surfaceSunken
                .ignoresSafeArea()
            ForEach(Array(zip(pins, points)), id: \.0.id) { pin, point in
                NearbyPin(pin: pin)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { pinSize = $0 }
                    .position(point)
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
    }
}

/// Where `PlainMap` puts each pin.
nonisolated enum PlainMapPlacement {
    /// The centre of each pin in `size`, in the order of `pins`: north up,
    /// east right, one scale for both directions, the whole group centred
    /// and as large as fits with every pin of `pinSize` inside. Pins at one
    /// point sit at the centre.
    static func points(for pins: [NearbyMapPin], in size: CGSize, pinSize: CGSize) -> [CGPoint] {
        guard let south = pins.map(\.latitude).min(), let north = pins.map(\.latitude).max() else { return [] }
        let narrowing = cos(south * .pi / 180) // design-lint: allow degrees to radians, not a size
        let eastings = pins.map { $0.longitude * narrowing }
        guard let west = eastings.min(), let east = eastings.max() else { return [] }
        let group = CGRect(x: west, y: -north, width: east - west, height: north - south)
        let room = CGRect(origin: .zero, size: size)
        let directions: [(room: Double, span: Double)] = [
            (Double(size.width - pinSize.width), Double(group.width)),
            (Double(size.height - pinSize.height), Double(group.height)),
        ]
        let scale = directions.filter { $0.span > 0 }.map { max(0, $0.room) / $0.span }.min() ?? 0
        return zip(eastings, pins).map { easting, pin in
            CGPoint(x: Double(room.midX) + (easting - Double(group.midX)) * scale,
                    y: Double(room.midY) - (pin.latitude + Double(group.midY)) * scale)
        }
    }
}
#endif
