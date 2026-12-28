#if DEBUG
import SwiftUI
import WSIEDesign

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
    /// The least gap between a pin and the map's edges. The tour fails when
    /// an element starts above the gallery index's heading, which sits this
    /// far under the status bar (`ClearTop` in TourAudit).
    static let margin = WSIESpace.s4

    /// The centre of each pin in `size`, in the order of `pins`: north up,
    /// east right, each direction spread over all the room it has, with
    /// every pin of `pinSize` inside `margin`. Pins level with each other
    /// sit in the middle of that direction. Distances do not keep their
    /// shape: this is no map, and spread out, the fixtures' pins do not
    /// cover each other on the small map an accessibility text size leaves
    /// (`PlainMapPlacementTests`).
    static func points(for pins: [NearbyMapPin], in size: CGSize, pinSize: CGSize) -> [CGPoint] {
        guard let south = pins.map(\.latitude).min(), let north = pins.map(\.latitude).max(),
              let west = pins.map(\.longitude).min(), let east = pins.map(\.longitude).max() else { return [] }
        let group = CGRect(x: west, y: south, width: east - west, height: north - south)
        let map = CGRect(origin: .zero, size: size)
        let room = map.insetBy(dx: margin, dy: margin)
        let across = scale(room.width - pinSize.width, over: group.width)
        let up = scale(room.height - pinSize.height, over: group.height)
        return pins.map { pin in
            CGPoint(x: map.midX + (pin.longitude - group.midX) * across,
                    y: map.midY - (pin.latitude - group.midY) * up)
        }
    }

    /// Points for each degree; none before the first layout, or when the
    /// pins are level.
    private static func scale(_ room: CGFloat, over span: CGFloat) -> CGFloat {
        span > 0 ? max(0, room) / span : 0
    }
}
#endif
