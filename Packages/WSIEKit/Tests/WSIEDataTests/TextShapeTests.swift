import DishCatalogue
import Testing
@testable import WSIEData

@Suite("Text shape")
struct TextShapeTests {
    @Test("only White_Space by the engine's table counts as blank")
    func blankIsWhiteSpaceOnly() {
        #expect(TextShape.isBlank(""))
        #expect(TextShape.isBlank(" \t\n\u{85}\u{A0}\u{3000}"))
        // Format characters are not White_Space: the engine removes them
        // itself, so the store keeps them.
        #expect(!TextShape.isBlank("\u{FEFF}"))
        #expect(!TextShape.isBlank("\u{200B}"))
    }

    @Test("every id in the bundled catalogue is a catalogue id; other text is not")
    func catalogueIdShape() throws {
        let catalogue = try Catalogue.bundled()
        let ids = catalogue.vocabulary.restrictions.map(\.id) + catalogue.dishes.map(\.id)
        #expect(catalogue.vocabulary.restrictions.count > 5 && ids.count > 100)
        for id in ids {
            #expect(TextShape.isCatalogueId(id), "\(id)")
        }
        for bad in ["", "Vegan", "vegan ", "nut free", "v\u{E9}gan", "vegan\u{0}x", "vegan\u{FEFF}", "a-\u{301}-b"] {
            #expect(!TextShape.isCatalogueId(bad), "\(Array(bad.unicodeScalars))")
        }
    }
}
