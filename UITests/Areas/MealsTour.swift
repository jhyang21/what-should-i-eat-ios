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
    /// The Forget confirmation is up, its button labelled with its visible
    /// words and then the dish.
    static func mealsForgetAsked(_ app: XCUIApplication) {
        let forget = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Forget this dish, ")).firstMatch
        XCTAssertTrue(forget.waitForExistence(timeout: statusTimeout), "meals-forget-confirm: no Forget confirmation")
    }

    /// The first read failed: its words and "Try again".
    static func mealsLoadFailed(_ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["Can't load meals."].waitForExistence(timeout: statusTimeout),
                      "meals-load-failed: no error line")
        XCTAssertTrue(app.buttons["Try again"].exists, "meals-load-failed: no Try again")
    }

    /// A failed Remove left its line above the rows.
    static func mealsActFailed(_ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["Couldn't remove."].waitForExistence(timeout: statusTimeout),
                      "meals-act-failed: no error line")
    }
}
