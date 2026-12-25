import SwiftUI

/// One dish map (design/glyphs/README.md): a vessel, its fill, up to three
/// toppings in slot order, and the cuisine whose placemat sits under it.
public nonisolated struct WSIEDishArt: Sendable, Hashable, Decodable {
    public let vessel: String
    /// nil means the vessel's first fill.
    public let fill: String?
    /// Main item first, garnish last; the reveal plates them in this order.
    public let toppings: [String]
    /// Catalogue cuisine id; nil means the neutral placemat.
    public let placemat: String?

    public init(vessel: String, fill: String? = nil, toppings: [String] = [], placemat: String? = nil) {
        self.vessel = vessel
        self.fill = fill
        self.toppings = toppings
        self.placemat = placemat
    }

    /// The empty plate on a neutral placemat: the plate button and every
    /// empty or error state.
    public static let emptyPlate = WSIEDishArt(vessel: "plate")
}

/// The image layers for one dish at one size. Pure, for tests.
///
/// A map that names an unknown vessel draws the empty plate, an unknown fill
/// draws the vessel's first fill, and an unknown topping is left out. These
/// are not fallbacks for missing art: the catalogue lint rejects such maps
/// before they ship, and a glyph must never take the screen down.
public nonisolated struct WSIEGlyphLayers: Sendable, Equatable {
    public nonisolated struct Topping: Sendable, Equatable {
        public let assetName: String
        /// Side of the topping's square box, in points.
        public let side: CGFloat
        /// Offset of the box centre from the glyph centre, in points.
        public let offset: CGSize
        /// Degrees, clockwise.
        public let rotation: Double
    }

    public let backAsset: String
    public let frontAsset: String?
    public let toppings: [Topping]
    /// Placemat circle diameter, in points.
    public let placematDiameter: CGFloat

    public init(art: WSIEDishArt, side: CGFloat) {
        let spec = WSIEGlyphCatalog.vessels[art.vessel]
            ?? WSIEGlyphCatalog.vessels[WSIEDishArt.emptyPlate.vessel]!
        let fill = art.fill.flatMap { spec.fills.contains($0) ? $0 : nil } ?? spec.fills[0]
        let unit = side / WSIEGlyphCatalog.gridSize
        let centre = WSIEGlyphCatalog.gridSize / 2 // design-lint: allow geometry: the art grid's centre is half its size

        backAsset = WSIEGlyphCatalog.vesselAssetName(vessel: spec.id, fill: fill, layer: "back")
        frontAsset = spec.hasFront ? WSIEGlyphCatalog.vesselAssetName(vessel: spec.id, fill: fill, layer: "front") : nil
        placematDiameter = 2 * WSIEGlyphCatalog.placematRadius * unit // design-lint: allow geometry: a diameter is twice the radius
        let known = art.toppings.filter { WSIEGlyphCatalog.toppingIDs.contains($0) }
        toppings = zip(known, spec.slots).map { topping, slot in
            Topping(
                assetName: WSIEGlyphCatalog.toppingAssetName(topping),
                side: WSIEGlyphCatalog.toppingBox * slot.scale * unit,
                offset: CGSize(width: (slot.x - centre) * unit, height: (slot.y - centre) * unit),
                rotation: slot.rotation
            )
        }
    }
}

/// A drawn dish: placemat, vessel back, toppings, vessel front. Decorative;
/// always print the dish or cuisine name beside it.
public struct WSIEDishGlyph: View {
    private let art: WSIEDishArt
    private let size: CGFloat
    private let timeline: WSIERevealTimeline
    private let isRevealed: Bool

    /// A still glyph.
    public init(_ art: WSIEDishArt, size: CGFloat) {
        self.init(art, size: size, timeline: WSIERevealTimeline(toppingCount: art.toppings.count), isRevealed: true)
    }

    /// A glyph that plates itself on the reveal timeline when `isRevealed` turns true.
    public init(_ art: WSIEDishArt, size: CGFloat, timeline: WSIERevealTimeline, isRevealed: Bool) {
        self.art = art
        self.size = size
        self.timeline = timeline
        self.isRevealed = isRevealed
    }

    public var body: some View {
        let layers = WSIEGlyphLayers(art: art, side: size)
        ZStack {
            ZStack {
                Circle()
                    .fill(art.placemat.map(WSIEPlacemat.color(forCuisine:)) ?? WSIEPlacemat.neutral)
                    .frame(width: layers.placematDiameter, height: layers.placematDiameter)
                layer(layers.backAsset)
            }
            .wsieRevealStep(.placemat, of: timeline, isRevealed: isRevealed)

            ForEach(layers.toppings.indices, id: \.self) { slot in
                let topping = layers.toppings[slot]
                layer(topping.assetName)
                    .frame(width: topping.side, height: topping.side) // design-lint: allow a glyph image; no text
                    .rotationEffect(.degrees(topping.rotation))
                    .offset(topping.offset)
                    .wsieRevealStep(.topping(slot), of: timeline, isRevealed: isRevealed)
            }

            if let front = layers.frontAsset {
                layer(front)
                    .wsieRevealStep(.vesselFront, of: timeline, isRevealed: isRevealed)
            }
        }
        .frame(width: size, height: size) // design-lint: allow glyph layers only; no text
        .accessibilityHidden(true)
    }

    private func layer(_ name: String) -> some View {
        Image(name, bundle: .module)
            .resizable()
            .scaledToFit()
    }
}
