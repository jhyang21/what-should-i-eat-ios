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
        static let close = "meals.close"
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

    /// Each saved meal has a "More" menu, and each placed one draws one of
    /// each of `placeParts` and a Directions button that names its place. The
    /// menu comes after those parts at accessibility sizes, and before them at
    /// the others (DesignDoc.md, section 2, Icon menu). A menu's label names
    /// its dish, and a part of a place belongs to the nearest dish above it; a
    /// meal with no place has no part to compare. Either way no menu is level
    /// with one of those parts. "Closed now" is not compared: it has no id,
    /// and only a closed place shows it.
    static func mealsMenusFollowTheirEntry(_ app: XCUIApplication) {
        guard let elements = screenElements(after: TourID.placeName, app, missing: "meals-saved: no place",
                                            check: "the More menu check") else { return }
        let menus = elements.filter { $0.elementType == .button && $0.label.hasPrefix(menuPrefix) }
        let places = elements.filter {
            placeParts.contains($0.identifier) || ($0.elementType == .button && $0.label.hasPrefix(directionsPrefix))
        }
        XCTAssertEqual(menus.count, TourID.savedRows, "meals-saved: not one More menu a meal")  // tour-failure: state
        let entries = menus.compactMap { menu in
            elements.first { $0.elementType == .staticText && menuPrefix + $0.label == menu.label }
                .map { (dishY: $0.frame.minY, menu: menu) }
        }
        XCTAssertEqual(entries.count, menus.count, "meals-saved: a More menu names no dish on the screen")  // tour-failure: state
        var placed: [String: [any XCUIElementSnapshot]] = [:]
        for part in places {
            guard let entry = entries.filter({ $0.dishY < part.frame.minY }).max(by: { $0.dishY < $1.dishY }) else {
                XCTFail("meals-saved: \"\(part.label)\" is under no dish")  // tour-failure: state
                continue
            }
            placed[entry.menu.label, default: []].append(part)
            XCTAssertEqual(entry.menu.frame.minY > part.frame.minY, ScreenshotTour.usesAccessibilityText,  // tour-failure: state
                           "\"\(entry.menu.label)\" at \(entry.menu.frame), \"\(part.label)\" at \(part.frame)")
        }
        XCTAssertEqual(placed.count, TourID.placedRows, "meals-saved: the meals with a place")  // tour-failure: state
        for (menu, parts) in placed.sorted(by: { $0.key < $1.key }) {
            for id in placeParts {
                XCTAssertEqual(parts.filter { $0.identifier == id }.count, 1, "\"\(menu)\": not one \(id)")  // tour-failure: state
            }
            let name = parts.first { $0.identifier == TourID.placeName }?.label ?? ""
            let directions = parts.filter { !placeParts.contains($0.identifier) }.map { $0.label }
            XCTAssertEqual(directions, [directionsPrefix + name], "\"\(menu)\": not one Directions button for its place")  // tour-failure: state
        }
        for menu in menus {
            for part in places {
                XCTAssertFalse(part.frame.minY < menu.frame.maxY && part.frame.maxY > menu.frame.minY,  // tour-failure: state
                               "\"\(menu.label)\" at \(menu.frame) is level with \"\(part.label)\" at \(part.frame)")
            }
        }
    }

    private static let menuPrefix = "More for "
    private static let directionsPrefix = "Directions to "

    private static let placeParts = [
        TourID.placeName, TourID.placeMeta, TourID.yelpStars, TourID.yelpReviewCount, TourID.yelpLogo,
    ]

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
        XCTAssertTrue(first(app.buttons, startingWith: menuPrefix).exists, "meals-reload-failed: the rows went")  // tour-failure: state
    }

    /// A list longer than one page builds the rest once its last built row
    /// comes on screen. It ends back at the top, at rest, with every row
    /// built, so the page keeps its height while the tour steps down it. A
    /// swipe down starts only from a page at rest below its top, since one
    /// at the top would close the sheet.
    static func mealsLongListGrows(_ app: XCUIApplication) {
        let page = 20
        let all = page + 1
        let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", menuPrefix))
        let heading = app.staticTexts[TourID.Meals.saved]
        guard let top = ScreenshotTour.restingY(heading) else {
            XCTFail("meals-saved-long: the page never came to rest")  // tour-failure: state
            return
        }
        XCTAssertEqual(rows.count, page, "meals-saved-long: not one page of rows at first")  // tour-failure: state
        for _ in 0..<all where rows.count < all {
            app.swipeUp()
        }
        XCTAssertEqual(rows.count, all, "meals-saved-long: the last row never came")  // tour-failure: state
        for _ in 0..<all {
            guard let y = ScreenshotTour.restingY(heading), y < top - AuditScreen.frameNoise else { break }
            app.swipeDown()
        }
        XCTAssertEqual(ScreenshotTour.restingY(heading) ?? .infinity, top, accuracy: AuditScreen.frameNoise,  // tour-failure: state
                       "meals-saved-long: the page did not rest at its top again")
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
