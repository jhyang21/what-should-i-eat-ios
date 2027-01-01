import Foundation
import StrictJSON
import Testing
@testable import DishCatalogue
@testable import DishEngine

/// The fold of a custom entry (spec section 1, "Custom free-text entries",
/// step 1) against `Tests/Fixtures/entry-fold-cases.json`, the cases every
/// implementation of the fold shares (the Python tools test the same file).
/// Expected values come from Python's `str.casefold`, NFKD and the same mark
/// and space rules.
@Suite struct EntryFoldTests {
    /// Read through JSONValue, not JSONDecoder: the cases hold exact scalars
    /// ("e\u{301}", U+FEFF) that every platform must see unchanged.
    static let cases: [(typed: String, folded: String)] = {
        let url = Fixture.packageRoot.appendingPathComponent("Tests/Fixtures/entry-fold-cases.json")
        let file = try! JSONValue.parse(Data(contentsOf: url)).plain as! [String: Any]
        return (file["cases"] as! [[String: Any]]).map { ($0["typed"] as! String, $0["folded"] as! String) }
    }()

    @Test func foldMatchesFullCaseFolding() {
        #expect(Self.cases.count > 20)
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
