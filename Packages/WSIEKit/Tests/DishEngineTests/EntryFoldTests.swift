import Testing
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
    ]

    @Test func foldMatchesFullCaseFolding() {
        for (typed, folded) in Self.cases {
            let got = String(String.UnicodeScalarView(EntryLookup.fold(typed.unicodeScalars)))
            #expect(got == folded, "\(typed.unicodeScalars.map { String($0.value, radix: 16) })")
        }
    }
}
