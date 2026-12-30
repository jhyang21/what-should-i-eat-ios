import Foundation
import Testing
@testable import DishCatalogue

@Suite struct TermSpellingTests {
    static let vocabulary = try! Vocabulary.load(directory: Paths.catalogue)
    static let spelling = TermSpelling(vocabulary)

    @Test(arguments: [
        ("thai basil chicken", "Thai basil chicken"),
        ("middle eastern chicken", "Middle Eastern chicken"),
        ("texas bbq", "Texas BBQ"),
        ("general tso's chicken", "General Tso's chicken"),
        ("general tso chicken", "General Tso chicken"),
        ("elote (mexican street corn, warm)", "elote (Mexican street corn, warm)"),
        ("wings (buffalo), hot", "wings (Buffalo), hot"),
        ("pad thai", "pad thai"),
        ("chicken pad thai", "chicken pad thai"),
        ("Vietnamese", "Vietnamese"),
        ("new", "new"),
        ("thailand trout", "thailand trout"),
        ("", ""),
    ])
    func spells(_ term: String, _ shown: String) {
        #expect(Self.spelling.display(term) == shown)
    }

    /// Only capitals change, and a term already spelled stays as it is.
    @Test func everyShippedTermKeepsItsLetters() throws {
        for dish in try Catalogue.bundled().dishes {
            for term in [dish.search.term, dish.search.fallback] + dish.search.alt {
                let shown = Self.spelling.display(term)
                #expect(UnicodeText.lowercase(shown) == UnicodeText.lowercase(term))
                #expect(Self.spelling.display(shown) == shown)
            }
        }
    }

    /// A cuisine label is a search term too, and must come out as written.
    @Test func everyCuisineLabelSpellsItself() {
        for cuisine in Self.vocabulary.cuisines {
            #expect(Self.spelling.display(UnicodeText.lowercase(cuisine.label)) == cuisine.label)
        }
    }
}
