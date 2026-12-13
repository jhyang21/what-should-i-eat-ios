import Testing
@testable import DishCatalogue
@testable import DishEngine

/// The fold of a custom entry (spec section 1, "Custom free-text entries",
/// step 1) on the letters where a lower-case mapping and full case folding
/// differ. Expected values come from Python's `str.casefold`, NFKD and the
/// same mark and space rules.
@Suite struct EntryFoldTests {
    static let cases: [(typed: String, folded: String)] = [
        ("Straße", "strasse"),
        ("\u{1E9E}", "ss"),           // capital sharp s
        ("\u{017F}", "s"),            // long s
        ("\u{212A}", "k"),            // Kelvin sign
        ("\u{03C2}", "\u{03C3}"),     // final sigma
        ("\u{AB70}", "\u{13A0}"),     // Cherokee small letter folds to the capital
        ("\u{0130}", "i"),            // capital I with dot: i and a dropped mark
        ("\u{FB00}", "ff"),           // ligature
        ("\u{FF21}\u{FF22}", "ab"),   // full-width letters
        ("\u{00E9}", "e"),            // precomposed
        ("e\u{0301}", "e"),           // decomposed
        ("\u{01F0}", "j"),            // lower-case with no one-scalar fold
        ("\u{0390}", "\u{03B9}"),
        ("  ¡Café!  ", "cafe"),
        ("a \t b", "a b"),
        ("\u{1D40F}\u{1D404}\u{1D400}\u{1D40D}\u{1D414}\u{1D413}\u{1D412}", "peanuts"), // mathematical bold
        ("\u{2119}eanuts", "peanuts"),  // double-struck capital P
        ("\u{1D2C}", "a"),           // modifier capital A
    ]

    @Test func foldMatchesFullCaseFolding() {
        for (typed, folded) in Self.cases {
            let got = String(String.UnicodeScalarView(EntryLookup.fold(typed.unicodeScalars)))
            #expect(got.unicodeScalars.elementsEqual(folded.unicodeScalars),
                    "\(typed.unicodeScalars.map { String($0.value, radix: 16) })")
        }
    }

    /// The fold is closed: folding folded text changes nothing, for every
    /// scalar the pinned tables map or list. Each table alone is closed
    /// (`mappingsAreIdempotent`); this checks them in the fold's order,
    /// where NFKD can make a capital ("\u{1D40F}" to "P").
    @Test func foldIsClosed() {
        let keys = UnicodeText.tables.listed
        var open: [String] = []
        for k in keys.sorted() {
            let once = EntryLookup.fold([Unicode.Scalar(k)!])
            if EntryLookup.fold(once) != once { open.append(String(k, radix: 16)) }
        }
        #expect(keys.count > 100_000)
        #expect(open.isEmpty, "\(open.count) scalars: \(open.prefix(20))")
    }
}
