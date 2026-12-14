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
    /// True only for a fixture whose end line sits under the pinned bar on
    /// purpose: the tour then requires the end-line check to report it.
    var endLineIsCovered = false

    /// A component gallery page. `page` is a `WSIEGalleryPage` raw value;
    /// `scripts/lint_design.py` fails CI unless every page has one line here.
    static func gallery(
        _ page: String,
        check: (@MainActor (XCUIApplication) -> Void)? = nil,
        endLineIsCovered: Bool = false
    ) -> TourState {
        TourState(
            name: "gallery-\(page)",
            launchArguments: [TourID.fixtureArgument, TourID.galleryFixture, TourID.galleryPageArgument, page],
            readyIdentifier: "gallery.\(page)",
            check: check,
            endLineIsCovered: endLineIsCovered
        )
    }
}

/// Strings shared with the app. The UI test target cannot import
/// WSIEDesign; these mirror `WSIEGalleryRoute`, `WSIEGalleryID` and
/// `WSIETourID`, and `scripts/lint_design.py` checks they match.
enum TourID {
    static let fixtureArgument = "-uitest-fixture"
    static let galleryFixture = "gallery"
    static let galleryPageArgument = "-uitest-gallery-page"
    static let galleryIndex = "gallery.index"
    static let end = "tour.end"
    static let fonts = "gallery.fonts"
    static let yelpLogoPrefix = "gallery.logo."
    static let pinnedActionBar = "pinned.action.bar"
}

/// Every state the tour visits, one line each. A new screen state is one
/// new line here (CLAUDE.md, Design: every new screen state gets a tour
/// entry and passes the accessibility audit).
///
/// Only gallery pages are tied to this list by a check (`check_tour` in
/// scripts/lint_design.py). Feature screens (WSIEFeatures) have no fixture
/// list yet, so nothing fails when one has no line here. Owner: phase 8 of
/// docs/PLAN.md (app shell, fixtures, tour registry), which adds the
/// fixture list and extends `check_tour` to it.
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
        .gallery("places", check: TourChecks.yelpLogosAreLinks),
        .gallery("longPlaces", check: TourChecks.yelpLogosAreLinks),
        .gallery("states"),
        .gallery("map"),
        .gallery("coveredEnd", endLineIsCovered: true),
    ]
}

/// Checks a state can add beyond the audit.
@MainActor
enum TourChecks {
    /// How long a check waits for its line. The page's heading has already
    /// appeared, so this covers only a late layout pass; owner: design
    /// module, raised only if a run shows the line arriving later.
    static let statusTimeout: TimeInterval = 5

    /// The type page prints "All 4 fonts loaded" only when UIKit can load
    /// every Bricolage face; otherwise it names the missing ones.
    static func fontsLoaded(_ app: XCUIApplication) {
        let status = app.staticTexts[TourID.fonts]
        XCTAssertTrue(status.waitForExistence(timeout: statusTimeout), "font status line missing")
        XCTAssertTrue(status.label.hasPrefix("All"), "fonts did not load: \(status.label)")
    }

    /// Every Yelp logo on a places page is a link (DesignDoc.md, section 2,
    /// Rating line); WSIEYelpBusinessLink keeps its URL on Yelp.
    static func yelpLogosAreLinks(_ app: XCUIApplication) {
        let first = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", TourID.yelpLogoPrefix)).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: statusTimeout), "no Yelp logo on the page")
        guard let screen = try? app.snapshot() else {
            return XCTFail("could not read the screen for the Yelp logo check")
        }
        let logos = ScreenshotTour.elements(in: screen).filter { $0.identifier.hasPrefix(TourID.yelpLogoPrefix) }
        XCTAssertFalse(logos.isEmpty, "no Yelp logo in the screen's snapshot")
        for logo in logos {
            XCTAssertEqual(logo.elementType, .link, "\(logo.identifier): a Yelp logo that is not a link")
        }
    }
}
