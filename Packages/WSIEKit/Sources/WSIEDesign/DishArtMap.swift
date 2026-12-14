import Foundation

/// One catalogue format and the dish the gallery draws for it.
public nonisolated struct WSIEDishArtSample: Sendable, Hashable, Decodable {
    public let format: String
    /// Catalogue dish id.
    public let dish: String
    /// The dish's catalogue name, for the gallery label.
    public let name: String
}

/// The drawn dish for every catalogue dish, by dish id
/// (design/glyphs/README.md, Dish art). scripts/gen_dish_art.py writes
/// Resources/DishArt.json from the catalogue and holds the rules; this type
/// only reads it. The design lint fails when a catalogue dish has no entry,
/// so nil means an id the catalogue does not hold, such as a saved dish the
/// catalogue has since dropped: draw `WSIEDishArt.emptyPlate` for it.
///
/// Main actor, the module default, because SwiftPM's generated
/// `Bundle.module` takes the module's default isolation; views are its only
/// readers.
public enum WSIEDishArtMap {
    public static func art(forDish id: String) -> WSIEDishArt? { file?.dishes[id] }

    /// One dish per catalogue format, drawn by the rules where the format
    /// has a dish with no hand map, for the gallery.
    public static var formatSamples: [WSIEDishArtSample] { file?.formatSamples ?? [] }

    /// `nonisolated`, like the types it holds, so its Decodable conformance
    /// is not main-actor isolated.
    nonisolated struct File: Decodable {
        let dishes: [String: WSIEDishArt]
        let formatSamples: [WSIEDishArtSample]
    }

    /// nil only if the bundled file is missing or malformed; a glyph must
    /// never take the screen down. DishArtMapTests fail on nil.
    static let file: File? = Bundle.module.url(forResource: "DishArt", withExtension: "json")
        .flatMap { try? Data(contentsOf: $0) }
        .flatMap { try? JSONDecoder().decode(File.self, from: $0) }
}
