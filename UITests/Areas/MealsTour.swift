import XCTest

extension TourID {
    /// Mirrors `MealsID` in WSIEFeatures/Meals/MealsIDs.swift;
    /// `scripts/lint_design.py` checks the pairs match. Owner: branch C.
    enum Meals {
        static let saved = "meals.saved"
        static let history = "meals.history"
        static let segment = "meals.segment"
    }
}

/// Meals' checks beyond the ready id, which names only the sheet's segment.
/// The words mirror `MealsCopy`. Owner: branch C.
extension TourChecks {
    /// A pending meal asks "Did you eat it?", its Yes and No each labelled
    /// with the visible word and then the dish.
    static func mealsAsksDidYouEatIt(_ app: XCUIApplication) {
        let question = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Did you eat ")).firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: statusTimeout), "meals-history: no question")  // tour-failure: state
        for word in ["Yes, ", "No, "] {
            let answer = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", word)).firstMatch
            XCTAssertTrue(answer.waitForExistence(timeout: statusTimeout), "meals-history: no button \(word)")  // tour-failure: state
        }
    }

    /// The Forget confirmation is up, its button labelled with its visible
    /// words and then the dish.
    static func mealsForgetAsked(_ app: XCUIApplication) {
        let forget = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Forget this dish, ")).firstMatch
        XCTAssertTrue(forget.waitForExistence(timeout: statusTimeout), "meals-forget-confirm: no Forget confirmation")  // tour-failure: state
    }

    /// The first read failed: its words and "Try again".
    static func mealsLoadFailed(_ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["Can't load meals."].waitForExistence(timeout: statusTimeout),  // tour-failure: state
                      "meals-load-failed: no error line")
        XCTAssertTrue(app.buttons["Try again"].exists, "meals-load-failed: no Try again")  // tour-failure: state
    }

    /// A failed Remove left its line above the rows.
    static func mealsActFailed(_ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["Couldn't remove."].waitForExistence(timeout: statusTimeout),  // tour-failure: state
                      "meals-act-failed: no error line")
    }
}
