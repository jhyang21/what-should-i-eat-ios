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

    /// A feature fixture (docs/app-spec.md, 4.2). `name` is the fixture's
    /// name in WSIEFeatures and the state's; `ready` is an id of its area's
    /// `TourID` enum. Every fixture state also checks it has a way forward
    /// (`TourChecks.wayForward`, 5).
    static func fixture(
        _ name: String,
        ready: String,
        check: (@MainActor (XCUIApplication) -> Void)? = nil
    ) -> TourState {
        TourState(
            name: name,
            launchArguments: [TourID.fixtureArgument, name],
            readyIdentifier: ready,
            check: { app in
                TourChecks.wayForward(app, state: name)
                check?(app)
            }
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
/// `check_tour` in scripts/lint_design.py ties this list to the gallery
/// pages and to the feature fixtures: every fixture has a `.fixture` line
/// and every line names a fixture, unless the state waits on a gap and is
/// listed in TourPending.json. Groups by area; a new state goes at the end
/// of its group (docs/app-spec.md, 3.3).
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
        // Shell
        .fixture("shell-launch-failure", ready: TourID.Shell.launchFailure),
        .fixture("shell-restart-needed", ready: TourID.Shell.restartNeeded),
        // Decide (branch A)
        .fixture("decide-home", ready: TourID.Decide.home),
        .fixture("decide-questions-1", ready: TourID.Decide.question),
        .fixture("decide-questions-2", ready: TourID.Decide.question),
        .fixture("decide-questions-3", ready: TourID.Decide.question),
        .fixture("reveal-guided", ready: TourID.Decide.reveal),
        .fixture("reveal-instant", ready: TourID.Decide.reveal),
        .fixture("reveal-restricted", ready: TourID.Decide.reveal),
        .fixture("reveal-refined", ready: TourID.Decide.reveal),
        .fixture("reveal-no-improvement", ready: TourID.Decide.reveal),
        .fixture("reveal-long-names", ready: TourID.Decide.reveal),
        .fixture("decide-no-dishes", ready: TourID.Decide.noDishes),
        .fixture("decide-no-dishes-restrictions", ready: TourID.Decide.noDishes),
        .fixture("decide-first-launch", ready: TourID.Decide.firstLaunch),
        // Nearby (branch B)
        .fixture("nearby-yelp", ready: TourID.Nearby.results),
        .fixture("nearby-yelp-down", ready: TourID.Nearby.results),
        .fixture("nearby-fallback-rung", ready: TourID.Nearby.results),
        .fixture("nearby-location-ask", ready: TourID.Nearby.asking),
        .fixture("nearby-location-denied", ready: TourID.Nearby.locationNeeded),
        .fixture("nearby-type-place", ready: TourID.Nearby.typePlace),
        .fixture("nearby-place-not-found", ready: TourID.Nearby.locationNeeded),
        .fixture("nearby-place-lookup-failed", ready: TourID.Nearby.locationNeeded),
        .fixture("nearby-offline", ready: TourID.Nearby.offline),
        .fixture("nearby-empty", ready: TourID.Nearby.empty),
        .fixture("nearby-provider-down", ready: TourID.Nearby.providerDown),
        .fixture("nearby-refined", ready: TourID.Nearby.results),
        .fixture("nearby-long-names", ready: TourID.Nearby.results),
        .fixture("nearby-loading", ready: TourID.Nearby.searching),
        // Meals (branch C)
        .fixture("meals-saved", ready: TourID.Meals.saved),
        .fixture("meals-saved-empty", ready: TourID.Meals.saved),
        .fixture("meals-history", ready: TourID.Meals.history),
        .fixture("meals-history-empty", ready: TourID.Meals.history),
        .fixture("meals-offline", ready: TourID.Meals.saved),
        // Settings (branch D)
        .fixture("settings-home", ready: TourID.Settings.home),
        .fixture("settings-restrictions", ready: TourID.Settings.restrictions),
        .fixture("settings-restrictions-not-recognised", ready: TourID.Settings.restrictions),
        .fixture("settings-reset-confirm", ready: TourID.Settings.confirm),
        .fixture("settings-acknowledgements", ready: TourID.Settings.acknowledgements),
    ]
}

/// Checks a state can add beyond the audit.
@MainActor
enum TourChecks {
    /// How long a check waits for its line. The page's heading has already
    /// appeared, so this covers only a late layout pass; owner: design
    /// module, raised only if a run shows the line arriving later.
    static let statusTimeout: TimeInterval = 5

    /// Every feature state leaves a way forward: at least one enabled
    /// button on screen (docs/app-spec.md, 5). A screen behind a sheet is
    /// out of the tree (`behindPresentation`), so its buttons do not count.
    static func wayForward(_ app: XCUIApplication, state: String) {
        let enabled = app.buttons.allElementsBoundByIndex.contains { $0.isEnabled }
        XCTAssertTrue(enabled, "\(state): no enabled button, so the screen has no way forward")
    }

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
