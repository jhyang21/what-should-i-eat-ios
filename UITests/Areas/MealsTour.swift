import TourAudit
import XCTest

extension TourID {
    /// Mirrors `MealsID` in WSIEFeatures/Meals/MealsIDs.swift;
    /// `scripts/lint_design.py` checks the pairs match. Owner: branch C.
    enum Meals {
        static let saved = "meals.saved"
        static let history = "meals.history"
        static let forget = "meals.forget"
        static let segment = "meals.segment"
    }
}

/// Meals' checks beyond the ready id, which names only the sheet's segment.
/// The words mirror `MealsCopy`. Owner: branch C.
extension TourChecks {
    private static func first(_ query: XCUIElementQuery, startingWith words: String) -> XCUIElement {
        query.matching(NSPredicate(format: "label BEGINSWITH %@", words)).firstMatch
    }

    /// A pending meal asks "Did you eat it?", its Yes and No each labelled
    /// with the visible word and then the dish.
    static func mealsAsksDidYouEatIt(_ app: XCUIApplication) {
        let question = first(app.staticTexts, startingWith: "Did you eat ")
        XCTAssertTrue(question.waitForExistence(timeout: statusTimeout), "meals-history: no question")  // tour-failure: state
        for word in ["Yes, ", "No, "] {
            let answer = first(app.buttons, startingWith: word)
            XCTAssertTrue(answer.waitForExistence(timeout: statusTimeout), "meals-history: no button \(word)")  // tour-failure: state
        }
    }

    /// The Forget confirmation names the dish, and its button's label names
    /// it too.
    static func mealsForgetAsked(_ app: XCUIApplication) {
        let forget = first(app.buttons, startingWith: "Forget this dish, ")
        XCTAssertTrue(forget.waitForExistence(timeout: statusTimeout), "meals-forget-confirm: no Forget button")  // tour-failure: state
        let dish = String(forget.label.dropFirst("Forget this dish, ".count))
        XCTAssertTrue(app.staticTexts[dish].exists, "meals-forget-confirm: the dish is not named")  // tour-failure: state
    }

    /// The first read failed: its words and "Try again".
    static func mealsLoadFailed(_ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["Can't load meals."].waitForExistence(timeout: statusTimeout),  // tour-failure: state
                      "meals-load-failed: no error line")
        XCTAssertTrue(app.buttons["Try again"].exists, "meals-load-failed: no Try again")  // tour-failure: state
    }

    /// A read after a good first one failed: the words and "Try again",
    /// above rows that stay.
    static func mealsReloadFailed(_ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["Can't load meals."].waitForExistence(timeout: statusTimeout),  // tour-failure: state
                      "meals-reload-failed: no error line")
        XCTAssertTrue(app.buttons["Try again"].exists, "meals-reload-failed: no Try again")  // tour-failure: state
        XCTAssertTrue(first(app.buttons, startingWith: "More for ").exists, "meals-reload-failed: the rows went")  // tour-failure: state
    }

    /// A list longer than one page builds the rest once its last built row
    /// comes on screen. It ends back at the top, at rest, with every row
    /// built, so the page keeps its height while the tour steps down it. A
    /// swipe down starts only from a page at rest below its top, since one
    /// at the top would close the sheet.
    static func mealsLongListGrows(_ app: XCUIApplication) {
        let page = 20
        let all = page + 1
        let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "More for "))
        let heading = app.staticTexts[TourID.Meals.saved]
        guard let top = restingY(heading) else {
            XCTFail("meals-saved-long: the page never came to rest")  // tour-failure: state
            return
        }
        XCTAssertEqual(rows.count, page, "meals-saved-long: not one page of rows at first")  // tour-failure: state
        for _ in 0..<all where rows.count < all {
            app.swipeUp()
        }
        XCTAssertEqual(rows.count, all, "meals-saved-long: the last row never came")  // tour-failure: state
        for _ in 0..<all {
            guard let y = restingY(heading), y < top - AuditScreen.frameNoise else { break }
            app.swipeDown()
        }
        XCTAssertEqual(restingY(heading) ?? .infinity, top, accuracy: AuditScreen.frameNoise,  // tour-failure: state
                       "meals-saved-long: the page did not rest at its top again")
    }

    /// Where `element` comes to rest; nil when it still moves after 25 reads,
    /// the tour's own guard and pause (`ScreenshotTour.maxRestReads`,
    /// `restInterval`).
    private static func restingY(_ element: XCUIElement) -> CGFloat? {
        TourStep.rest(maxReads: 25, read: { element.frame.minY }, pause: { Thread.sleep(forTimeInterval: 0.2) })
    }

    /// An Apple place carries its source's tag.
    static func mealsShowsAppleTag(_ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["Apple Maps"].firstMatch.waitForExistence(timeout: statusTimeout),  // tour-failure: state
                      "meals-apple: no Apple Maps tag")
    }

    /// A failed Remove left its line above the rows.
    static func mealsActFailed(_ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["Couldn't remove."].waitForExistence(timeout: statusTimeout),  // tour-failure: state
                      "meals-act-failed: no error line")
    }
}
