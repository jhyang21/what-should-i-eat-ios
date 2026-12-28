import SwiftUI

/// What Nearby draws behind its card: the pins on a map. The composition
/// root names `.mapKit`; a fixture draws `.plain` unless its row in
/// docs/app-spec.md, 4.2 says otherwise, so the accessibility audit reads
/// our screen and not the street names on Apple's tiles.
public struct MapSurface {
    private let content: ([NearbyMapPin]) -> AnyView

    init(@ViewBuilder _ content: @escaping ([NearbyMapPin]) -> some View) {
        self.content = { AnyView(content($0)) }
    }

    func view(pins: [NearbyMapPin]) -> AnyView {
        content(pins)
    }

    /// Apple's map.
    public static let mapKit = MapSurface { NearbyMap(pins: $0) }
}
