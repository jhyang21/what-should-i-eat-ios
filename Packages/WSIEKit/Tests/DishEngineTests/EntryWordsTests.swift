import Testing
@testable import DishCatalogue
@testable import DishEngine

/// Rules on the wrapper and separator words in `synonyms.json` that keep
/// two code choices without effect on today's data, so no mutant can test
/// them (see `equivalent` in `safety-mutants.json`). When a word breaks a
/// rule, the choice starts to matter: write a truth-table row for it, then
/// bring the mutant back.
@Suite struct EntryWordsTests {
    static let lookup = EntryLookup(Fixture.catalogue.vocabulary)

    /// The peel tries the longest word first (step 2). That order matters
    /// only when one prefix and a space starts another prefix ("allergy"
    /// and "allergy to"), or one suffix tail ends another.
    @Test func noPeelWordStartsOrEndsAnother() {
        for peels in [Self.lookup.wrappers, Self.lookup.listPeels] {
            for a in peels.prefixes {
                for b in peels.prefixes where a != b {
                    #expect(!b.starts(with: a + [" "]), "prefix \(Self.text(a)) starts \(Self.text(b))")
                }
            }
            for a in peels.suffixes {
                for b in peels.suffixes where a != b {
                    #expect(!b.reversed().starts(with: a.reversed()), "suffix \(Self.text(a)) ends \(Self.text(b))")
                }
            }
        }
    }

    /// The cut takes the longest separator that matches at a place (step
    /// 3.1). That matters only when one separator starts another, so two
    /// can match at the same place.
    @Test func noSeparatorStartsAnother() {
        let seps = Self.lookup.separators
        for a in seps {
            for b in seps where a != b {
                #expect(!b.starts(with: a), "separator \(Self.text(a)) starts \(Self.text(b))")
            }
        }
    }

    static func text(_ t: [Unicode.Scalar]) -> String { "'" + String(String.UnicodeScalarView(t)) + "'" }
}

/// Every adaptable class is in `contains` or `may`: an item in the entry
/// brings it. `DietProfile.okMask` relies on this to keep an adaptable class
/// out of crossContact.
@Suite struct AdaptableLawTests {
    @Test func adaptableIsAlwaysContainedOrMay() throws {
        for c in [Fixture.catalogue, try Catalogue.bundled()] {
            let idx = CatalogueIndex(c, config: .default)
            for (i, p) in idx.profiles.enumerated() {
                #expect(p.adapt & ~(p.contains | p.may) == 0, "\(idx.dishes[i].id)")
                for (n, a) in idx.askProfiles[i].enumerated() {
                    #expect(a.adapt & ~(a.contains | a.may) == 0, "\(idx.dishes[i].id) entry \(n)")
                }
            }
        }
    }
}
