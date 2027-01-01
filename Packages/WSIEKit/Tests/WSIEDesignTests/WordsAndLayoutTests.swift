import CoreGraphics
import Foundation
import Testing
@testable import WSIEDesign

/// Where words break, what VoiceOver reads of them, and the pure sizes of the
/// layouts that keep a name beside its button and tiles level. The widths
/// themselves are checked in `scripts/tests/test_word_breaks.py`, which holds
/// the fonts.
@Suite struct WordBreakTests {
    static let entries = WSIEWordBreaks.table.split(whereSeparator: \.isWhitespace).map(String.init)

    @Test(arguments: entries)
    func aWordIsDrawnWithItsBreaksAndReadsPlain(_ entry: String) {
        let word = entry.replacingOccurrences(of: "-", with: "")
        let drawn = WSIEWordBreaks.drawn(word)
        #expect(drawn == entry.replacingOccurrences(of: "-", with: "\u{00AD}"))
        #expect(WSIEWordBreaks.drawn(word.uppercased()).filter { $0 != WSIEWordBreaks.softHyphen } == word.uppercased())
    }

    @Test func aTextOutsideTheTableIsUntouched() {
        #expect(WSIEWordBreaks.drawn("Beef pho") == "Beef pho")
        #expect(WSIEWordBreaks.drawn("Stir-fried rice") == "Stir-fried rice")
        #expect(WSIEWordBreaks.drawn("") == "")
    }

    /// The table finds a word inside brackets and beside punctuation, and
    /// never a part of a longer word.
    @Test func aWordIsFoundBetweenItsPunctuation() {
        #expect(WSIEWordBreaks.drawn("(Pumpkin)") == "(Pump\u{00AD}kin)")
        #expect(WSIEWordBreaks.drawn("pumpkins") == "pumpkins")
    }

    @Test func aLineBreaksAtSpacesAndAfterHyphens() {
        #expect(WSIEWordBreaks.words("Stir-fried rice") == ["Stir-", "fried", "rice"])
        #expect(WSIEWordBreaks.words("0.3\u{00A0}mi walk") == ["0.3\u{00A0}mi", "walk"])
        #expect(WSIEWordBreaks.pieces("Pumpkin pie") == ["Pump-", "kin", "pie"])
    }
}

@Suite struct MetaLineTests {
    @Test func theDotHoldsOnToTheFactAfterIt() {
        #expect(WSIEMetaLine.joined(["0.3 mi", "6 min walk", "$$"]) == "0.3 mi ·\u{00A0}6 min walk ·\u{00A0}$$")
        #expect(WSIEMetaLine.joined(["Thai"]) == "Thai")
        #expect(WSIEMetaLine.joined([]) == "")
    }

    @Test func theEyebrowHasPlainSpaces() {
        #expect(WSIEMetaLine.eyebrow(["Thai", "Rice plate"]) == "Thai · Rice plate")
    }

    @Test func stackedFactsHaveNoDot() {
        #expect(WSIEMetaLine.text(["0.3 mi", "$$"], stacked: true) == "0.3 mi\n$$")
        #expect(WSIEMetaLine.text(["0.3 mi", "$$"], stacked: false) == "0.3 mi ·\u{00A0}$$")
    }
}

@Suite struct WordsSolverTests {
    @Test func aWordStaysWholeInAColumnAsWideAsItself() {
        #expect(!WSIEWordsSolver.breaks(longestWord: 200, width: 200))
        #expect(!WSIEWordsSolver.breaks(longestWord: 272.1 - 60 - 12, width: 200.1))
    }

    @Test func aWordWiderThanItsColumnBreaks() {
        #expect(WSIEWordsSolver.breaks(longestWord: 200.34, width: 200))
    }
}

@Suite struct TitleRowTests {
    @Test func theButtonSharesTheLineWhileTheLongestWordFits() {
        #expect(WSIETitleRowSolver.titleWidth(longestWord: 200, button: 60, width: 272, spacing: 12) == 200)
        #expect(WSIETitleRowSolver.titleWidth(longestWord: 100, button: 60, width: 272, spacing: 12) == 200)
    }

    @Test func theButtonTakesItsOwnLineWhenItDoesNot() {
        #expect(WSIETitleRowSolver.titleWidth(longestWord: 201, button: 60, width: 272, spacing: 12) == nil)
    }
}

@Suite struct EqualColumnTests {
    @Test func columnsShareTheWidthLessTheirGaps() {
        #expect(WSIEEqualColumns.column(width: 324, count: 3, spacing: 12) == 100)
        #expect(WSIEEqualColumns.column(width: 324, count: 1, spacing: 12) == 324)
        #expect(WSIEEqualColumns.column(width: 324, count: 0, spacing: 12) == 0)
    }

    @Test func theIdealWidthGivesEveryColumnTheWidest() {
        #expect(WSIEEqualColumns.idealWidth([80, 100, 60], spacing: 12) == 324)
        #expect(WSIEEqualColumns.idealWidth([], spacing: 12) == 0)
    }
}

@Suite struct AtLeastSquareTests {
    @Test func aNarrowViewIsWidenedToItsHeight() {
        #expect(WSIEAtLeastSquare.size(ideal: CGSize(width: 30, height: 40)) == CGSize(width: 40, height: 40))
    }

    @Test func aWideViewKeepsItsWidth() {
        #expect(WSIEAtLeastSquare.size(ideal: CGSize(width: 52, height: 40)) == CGSize(width: 52, height: 40))
    }
}
