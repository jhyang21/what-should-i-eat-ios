import XCTest

/// One screen state the screenshot tour visits: how to launch into it, what
/// to wait for, and any check beyond the accessibility audit.
struct TourState {
    /// File-name stem for its PNGs, tree and audit log. Unique.
    let name: String
    let launchArguments: [String]
    /// The accessibility identifier that says the state is on screen.
    let readyIdentifier: String
    let check: (@MainActor (XCUIApplication) -> Void)?

    /// A component gallery page. `page` is a `WSIEGalleryPage` raw value;
    /// `scripts/lint_design.py` fails CI unless every page has one line here.
    static func gallery(_ page: String, check: (@MainActor (XCUIApplication) -> Void)? = nil) -> TourState {
        TourState(
            name: "gallery-\(page)",
            launchArguments: [TourID.fixtureArgument, TourID.galleryFixture, TourID.galleryPageArgument, page],
            readyIdentifier: "gallery.\(page)",
            check: check
        )
    }
}

/// Strings shared with the app. The UI test target cannot import
/// WSIEDesign; these mirror `WSIEGalleryRoute` and `WSIEGalleryID`, and
/// `scripts/lint_design.py` checks they match.
enum TourID {
    static let fixtureArgument = "-uitest-fixture"
    static let galleryFixture = "gallery"
    static let galleryPageArgument = "-uitest-gallery-page"
    static let galleryIndex = "gallery.index"
    static let end = "tour.end"
    static let fonts = "gallery.fonts"
}

/// Every state the tour visits, one line each. A new screen state is one
/// new line here (CLAUDE.md, Design: every new screen state gets a tour
/// entry and passes the accessibility audit).
@MainActor
enum TourRegistry {
    static let states: [TourState] = [
        TourState(
            name: "gallery-index",
            launchArguments: [TourID.fixtureArgument, TourID.galleryFixture],
            readyIdentifier: TourID.galleryIndex,
            check: nil
        ),
        .gallery("type", check: TourChecks.fontsLoaded),
        .gallery("colors"),
        .gallery("glyphs"),
        .gallery("buttons"),
        .gallery("chips"),
        .gallery("questions"),
        .gallery("dish"),
        .gallery("reveal"),
        .gallery("diet"),
        .gallery("places"),
        .gallery("states"),
        .gallery("map"),
    ]
}

/// Checks a state can add beyond the audit.
@MainActor
enum TourChecks {
    /// The type page prints "All 4 fonts loaded" only when UIKit can load
    /// every Bricolage face; otherwise it names the missing ones.
    static func fontsLoaded(_ app: XCUIApplication) {
        let status = app.staticTexts[TourID.fonts]
        XCTAssertTrue(status.waitForExistence(timeout: 5), "font status line missing")
        XCTAssertTrue(status.label.hasPrefix("All"), "fonts did not load: \(status.label)")
    }
}
