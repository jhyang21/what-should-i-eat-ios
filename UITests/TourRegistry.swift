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

/// Values shared with the app. The UI test target cannot import
/// WSIEDesign; these mirror `WSIEGalleryRoute`, `WSIEGalleryID`,
/// `WSIETourID`, `WSIEPlaceID`, `WSIELineLimitID`, `WSIEAlternative`'s ids,
/// `WSIESize.chipHeight`, `EngineConfig.alternatives` and `MealsFixtures`'
/// `savedRows` and `placedRows`, and `scripts/lint_design.py` checks they
/// match.
/// `test_word_breaks.py` checks `widestReviewCount`.
enum TourID {
    static let fixtureArgument = "-uitest-fixture"
    static let galleryFixture = "gallery"
    static let galleryPageArgument = "-uitest-gallery-page"
    static let galleryIndex = "gallery.index"
    static let end = "tour.end"
    static let fonts = "gallery.fonts"
    static let chipAction = "gallery.chip.action"
    static let chipOff = "gallery.chip.off"
    static let chipOn = "gallery.chip.on"
    static let chipHeight: CGFloat = 44
    static let alternatives = 3
    static let savedRows = 3
    static let placedRows = 2
    static let chipStateOn = "On"
    static let chipStateOff = "Off"
    static let segmentedTwo = "gallery.segmented.two"
    static let segmentedThree = "gallery.segmented.three"
    static let segmentedThreeShort = "gallery.segmented.threeShort"
    static let segmentedPressed = "gallery.segmented.pressed"
    static let segmentPositionJoin = " of "
    static let segmentIdentifierJoin = "."
    static let iconMenu = "gallery.iconMenu"
    static let iconMenuLabel = "More for Pho Saigon Noodle"
    static let fieldPrefix = "gallery.field."
    static let oneLineTextButton = "gallery.textButton.oneLine"
    static let topBarPrefix = "gallery.topBar."
    static let yelpLogo = "yelp.logo"
    static let yelpStars = "yelp.stars"
    static let yelpReviewCount = "yelp.reviewCount"
    static let yelpLink = "yelp.link"
    static let widestReviewCount = "99,999\u{00A0}reviews"
    static let pinnedActionBar = "pinned.action.bar"
    static let wordWhole = "gallery.word.whole"
    static let wordBroken = "gallery.word.broken"
    static let countLine = "gallery.countLine"
    static let wordBrokenText = "ACKNOWLEDGEMENTS"
    static let placeName = "place.row.name"
    static let placeMeta = "place.row.meta"
    static let placeRowNumber = "place.row.number"
    static let mapPin = "map.pin"
    static let alternativeTile = "alternative.tile"
    static let alternativeRow = "alternative.row"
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
        .gallery("type", check: TourChecks.all(TourChecks.fontsLoaded, TourChecks.longWordBreaks)),
        .gallery("colors"),
        .gallery("glyphs"),
        .gallery("buttons", check: TourChecks.topBarLabelsStayOnOneLine),
        .gallery("chips", check: TourChecks.toggleChips),
        .gallery("questions"),
        .gallery("answers"),
        .gallery("fields", check: TourChecks.fieldsReadTheirMessage),
        .gallery("dish", check: TourChecks.alternativesLineUp),
        .gallery("reveal"),
        .gallery("diet"),
        .gallery("places", check: TourChecks.all(
            TourChecks.yelpAttribution(withLink: true, unratedRows: 1), TourChecks.numbersAreRound)),
        .gallery("longPlaces", check: TourChecks.all(
            TourChecks.yelpAttribution(withLink: false), TourChecks.widestCountShowsWhole, TourChecks.numbersAreRound,
            TourChecks.longNamesShowWhole)),
        .gallery("states"),
        .gallery("map", check: TourChecks.numbersAreRound),
        .gallery("meals", check: TourChecks.mealsParts),
        .gallery("coveredEnd", endLineIsCovered: true),
        // Shell
        .fixture("shell-launch-failure", ready: TourID.Shell.launchFailure),
        .fixture("shell-restart-needed", ready: TourID.Shell.restartNeeded),
        // Decide (branch A)
        .fixture("decide-home", ready: TourID.Decide.home),
        .fixture("decide-questions-1", ready: TourID.Decide.question),
        .fixture("decide-questions-2", ready: TourID.Decide.question),
        .fixture("decide-questions-3", ready: TourID.Decide.question),
        .fixture("reveal-guided", ready: TourID.Decide.reveal, check: TourChecks.alternativesLineUp),
        .fixture("reveal-instant", ready: TourID.Decide.reveal, check: TourChecks.revealControls(refused: 0)),
        .fixture("reveal-restricted", ready: TourID.Decide.reveal),
        .fixture("reveal-refined", ready: TourID.Decide.reveal),
        .fixture("reveal-no-improvement", ready: TourID.Decide.reveal, check: TourChecks.revealControls(refused: 1)),
        .fixture("reveal-updated", ready: TourID.Decide.reveal),
        .fixture("reveal-ask-without", ready: TourID.Decide.reveal, check: TourChecks.asksWithout),
        .fixture("reveal-long-names", ready: TourID.Decide.reveal, check: TourChecks.alternativesLineUp),
        .fixture("decide-no-dishes", ready: TourID.Decide.noDishes),
        .fixture("decide-no-dishes-restrictions", ready: TourID.Decide.noDishes),
        .fixture("decide-first-launch", ready: TourID.Decide.firstLaunch),
        // Nearby (branch B)
        .fixture("nearby-yelp", ready: TourID.Nearby.results,
                 check: TourChecks.nearbyResults(TourChecks.nearbyYelpLine)),
        .fixture("nearby-yelp-down", ready: TourID.Nearby.results, check: TourChecks.nearbyResults()),
        .fixture("nearby-fallback-rung", ready: TourID.Nearby.results, check: TourChecks.nearbyResults()),
        .fixture("nearby-location-ask", ready: TourID.Nearby.asking),
        .fixture("nearby-location-denied", ready: TourID.Nearby.locationNeeded),
        .fixture("nearby-type-place", ready: TourID.Nearby.typePlace),
        .fixture("nearby-place-not-found", ready: TourID.Nearby.typePlace),
        .fixture("nearby-place-lookup-failed", ready: TourID.Nearby.typePlace),
        .fixture("nearby-offline", ready: TourID.Nearby.offline),
        .fixture("nearby-empty", ready: TourID.Nearby.empty),
        .fixture("nearby-empty-refined", ready: TourID.Nearby.empty,
                 check: TourChecks.nearbyRefinementTags(applied: ["Closer"])),
        .fixture("nearby-provider-down", ready: TourID.Nearby.providerDown),
        .fixture("nearby-refined", ready: TourID.Nearby.results,
                 check: TourChecks.nearbyResults(
                     TourChecks.nearbyRefinementTags(applied: ["Closer"], dropped: ["Cheaper"]))),
        .fixture("nearby-apple", ready: TourID.Nearby.results,
                 check: TourChecks.nearbyResults(TourChecks.nearbyNamesNoYelp)),
        .fixture("nearby-apple-map", ready: TourID.Nearby.results,
                 check: TourChecks.nearbyResults(TourChecks.nearbyNamesNoYelp, TourChecks.nearbyMapLegalLink)),
        .fixture("nearby-apple-refined", ready: TourID.Nearby.results,
                 check: TourChecks.nearbyResults(
                     TourChecks.nearbyNamesNoYelp, TourChecks.nearbyRefinementTags(applied: ["Closer"]))),
        .fixture("nearby-long-names", ready: TourID.Nearby.results,
                 check: TourChecks.nearbyResults(TourChecks.nearbyYelpLine)),
        .fixture("nearby-loading", ready: TourID.Nearby.searching),
        // Meals (branch C)
        .fixture("meals-saved", ready: TourID.Meals.saved, check: TourChecks.mealsMenusFollowTheirEntry),
        .fixture("meals-saved-long", ready: TourID.Meals.saved, check: TourChecks.mealsLongListGrows),
        .fixture("meals-apple", ready: TourID.Meals.saved, check: TourChecks.mealsShowsAppleTag),
        .fixture("meals-saved-empty", ready: TourID.Meals.saved),
        .fixture("meals-history", ready: TourID.Meals.history, check: TourChecks.mealsAsksDidYouEatIt),
        .fixture("meals-history-empty", ready: TourID.Meals.history),
        .fixture("meals-offline", ready: TourID.Meals.saved),
        .fixture("meals-forget-confirm", ready: TourID.Meals.forget, check: TourChecks.mealsForgetAsked),
        .fixture("meals-load-failed", ready: TourID.Meals.saved, check: TourChecks.mealsLoadFailed),
        .fixture("meals-reload-failed", ready: TourID.Meals.saved, check: TourChecks.mealsReloadFailed),
        .fixture("meals-act-failed", ready: TourID.Meals.saved, check: TourChecks.mealsActFailed),
        // Settings (branch D)
        .fixture("settings-home", ready: TourID.Settings.home),
        .fixture("settings-restrictions", ready: TourID.Settings.restrictions),
        .fixture("settings-restrictions-not-recognised", ready: TourID.Settings.restrictions),
        .fixture("settings-reset-confirm", ready: TourID.Settings.confirm),
        .fixture("settings-acknowledgements", ready: TourID.Settings.acknowledgements),
        .fixture("settings-delete-confirm", ready: TourID.Settings.confirm),
        .fixture("settings-delete-failed", ready: TourID.Settings.home),
        .fixture("settings-load-failed", ready: TourID.Settings.home),
        .fixture("settings-restrictions-first-launch", ready: TourID.Settings.restrictions),
        .fixture("settings-restrictions-rejected", ready: TourID.Settings.restrictions),
        .fixture("settings-restrictions-load-failed", ready: TourID.Settings.restrictions),
        .fixture("settings-data-switch-on-failed", ready: TourID.Settings.home),
        .fixture("settings-restrictions-retired", ready: TourID.Settings.restrictions),
        .fixture("settings-whats-shared", ready: TourID.Settings.shared),
        .fixture("settings-sharing-off", ready: TourID.Settings.home),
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
        XCTAssertTrue(enabled, "\(state): no enabled button, so the screen has no way forward")  // tour-failure: state
    }

    /// Runs `checks` in turn.
    static func all(
        _ checks: @MainActor (XCUIApplication) -> Void...
    ) -> @MainActor (XCUIApplication) -> Void {
        { app in
            for check in checks { check(app) }
        }
    }

    /// The type page's word, too wide for its card at every toured size, is
    /// drawn on more than one line, inside the screen, and VoiceOver still
    /// reads it plain (DesignDoc.md, section 6). The picture shows the
    /// hyphens. A line's height is that of the short word beside it.
    static func longWordBreaks(_ app: XCUIApplication) {
        guard let elements = screenElements(after: TourID.wordBroken, app, missing: "no long word on the type page",
                                            check: "the word break check"),
              let screen = elements.first else { return }
        let whole = elements.filter { $0.identifier == TourID.wordWhole }
        let broken = elements.filter { $0.identifier == TourID.wordBroken }
        XCTAssertEqual([whole.count, broken.count], [1, 1], "short and long words on the page")  // tour-failure: state
        guard let line = whole.first?.frame.height, let word = broken.first else { return }
        XCTAssertEqual(word.label, TourID.wordBrokenText, "the long word reads \(word.label)")  // tour-failure: state
        XCTAssertGreaterThan(word.frame.height, line * moreThanOneLine, "the long word is on one line")  // tour-failure: state
        XCTAssertTrue(word.frame.minX >= screen.frame.minX && word.frame.maxX <= screen.frame.maxX,  // tour-failure: state
                      "the long word passes the screen's edge: \(word.frame)")
    }

    /// A height this many times one line's is two lines or more, whatever
    /// the space between them.
    private static let moreThanOneLine: CGFloat = 1.5
    /// And three lines or more.
    private static let moreThanTwoLines: CGFloat = 2.5

    /// A place name has no line cap: the longest on the page stands more
    /// than two lines tall, a line being at most the shortest name's height
    /// (DesignDoc.md, section 2, Place row).
    static func longNamesShowWhole(_ app: XCUIApplication) {
        guard let elements = screenElements(after: TourID.placeName, app, missing: "no place name on the screen",
                                            check: "the place name check") else { return }
        let names = elements.filter { $0.identifier == TourID.placeName }
        guard let line = names.map({ $0.frame.height }).min(),
              let longest = names.max(by: { $0.label.count < $1.label.count }) else {
            XCTFail("no place name in the screen's snapshot")  // tour-failure: state
            return
        }
        XCTAssertGreaterThan(longest.frame.height, line * moreThanTwoLines,  // tour-failure: state
                             "\"\(longest.label)\" is \(longest.frame.height) pt tall where a short name is \(line)")
    }

    /// Each number, a row's badge or a map pin, is at least as wide as it
    /// is tall, so one digit is a circle (DesignDoc.md, section 2, Place
    /// row).
    static func numbersAreRound(_ app: XCUIApplication) {
        guard let elements = screenElements(after: TourID.placeRowNumber, app, missing: "no numbered place on the screen",
                                            check: "the number badge check") else { return }
        for number in elements where [TourID.placeRowNumber, TourID.mapPin].contains(number.identifier) {
            XCTAssertGreaterThanOrEqual(number.frame.width, number.frame.height - frameRounding,  // tour-failure: state
                                        "\(number.identifier) \(number.label) is taller than wide: \(number.frame)")
        }
    }

    /// The "Or maybe" alternatives are three (DesignDoc.md, section 2,
    /// Alternative tile): rows, one below another, at an accessibility text
    /// size, and tiles, side by side at one height, at the default size.
    /// Between the two a long syllable may rightly turn tiles into rows; the
    /// tour runs no such size. The gallery's pressed one has an id of
    /// its own and is not compared. `test_word_breaks.py` proves that every
    /// dish's syllables fit a tile at the default size, so a row there is a
    /// fault.
    static func alternativesLineUp(_ app: XCUIApplication) {
        let shown = NSPredicate(format: "identifier IN %@", [TourID.alternativeTile, TourID.alternativeRow])
        let first = app.descendants(matching: .any).matching(shown).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: statusTimeout), "no alternative on the screen")  // tour-failure: state
        guard let elements = screenElements(app, check: "the alternative tiles check") else { return }
        let tiles = elements.filter { $0.identifier == TourID.alternativeTile }
        let rows = elements.filter { $0.identifier == TourID.alternativeRow }
        let wrongForm = ScreenshotTour.usesAccessibilityText ? tiles : rows
        XCTAssertEqual(wrongForm.map { $0.label }, [], "alternatives in the other text sizes' form")  // tour-failure: state
        if ScreenshotTour.usesAccessibilityText {
            let down = rows.sorted { $0.frame.minY < $1.frame.minY }
            XCTAssertEqual(down.count, TourID.alternatives, "alternatives one below another")  // tour-failure: state
            for (upper, lower) in zip(down, down.dropFirst()) {
                XCTAssertGreaterThanOrEqual(lower.frame.minY, upper.frame.maxY - frameRounding,  // tour-failure: state
                                            "\"\(lower.label)\" is not below \"\(upper.label)\"")
            }
            return
        }
        let top = tiles.map({ $0.frame }).min { $0.minY < $1.minY } ?? .zero
        let across = tiles.filter { $0.frame.minY < top.maxY - frameRounding }.sorted { $0.frame.minX < $1.frame.minX }
        XCTAssertEqual(tiles.count, TourID.alternatives, "alternatives on the screen")  // tour-failure: state
        XCTAssertEqual(across.count, TourID.alternatives, "alternatives side by side")  // tour-failure: state
        for (left, right) in zip(across, across.dropFirst()) {
            let pair = "\"\(left.label)\" and \"\(right.label)\""
            XCTAssertGreaterThanOrEqual(right.frame.minX, left.frame.maxX - frameRounding, "\(pair) are not side by side")  // tour-failure: state
            XCTAssertEqual(left.frame.minY, right.frame.minY, accuracy: frameRounding, "\(pair) start at two heights")  // tour-failure: state
            XCTAssertEqual(left.frame.height, right.frame.height, accuracy: frameRounding, "\(pair) are two heights")  // tour-failure: state
        }
    }

    /// The type page prints "All 4 fonts loaded" only when UIKit can load
    /// every Bricolage face; otherwise it names the missing ones.
    static func fontsLoaded(_ app: XCUIApplication) {
        let status = app.staticTexts[TourID.fonts]
        XCTAssertTrue(status.waitForExistence(timeout: statusTimeout), "font status line missing")  // tour-failure: state
        XCTAssertTrue(status.label.hasPrefix("All"), "fonts did not load: \(status.label)")  // tour-failure: state
    }

    /// Every part of Yelp's attribution on a places page carries its
    /// `WSIEYelpID` and is the right kind of element (DesignDoc.md,
    /// section 2, Rating line): the logo a link (WSIEYelpBusinessLink keeps
    /// its URL on Yelp), the stars an image, the count text, and, where the
    /// page shows the link-only form, the "View on Yelp" link a link.
    /// WSIEYelpAttribution sets every id; one lost would leave its part
    /// missing here. It reads the screen once, after waiting for the last
    /// part the page shows: on the places page the link-only form sits
    /// below the three rows, under the fold. The gallery page is a plain
    /// stack in a scroll view, so a part off screen is still in the tree;
    /// if the page ever went lazy, the wait would fail, not pass.
    /// `unratedRows`: the place rows on the page with no rating line.
    static func yelpAttribution(withLink: Bool, unratedRows: Int = 0) -> @MainActor (XCUIApplication) -> Void {
        { app in
            guard let elements = screenElements(after: withLink ? TourID.yelpLink : TourID.yelpLogo, app,
                                                missing: withLink ? "no \"View on Yelp\" link on the page"
                                                    : "no Yelp logo on the page",
                                                check: "the Yelp attribution check") else { return }
            var parts: [(id: String, type: XCUIElement.ElementType)] = [
                (TourID.yelpLogo, .link), (TourID.yelpStars, .image), (TourID.yelpReviewCount, .staticText),
            ]
            if withLink {
                parts.append((TourID.yelpLink, .link))
            }
            for part in parts {
                let found = elements.filter { $0.identifier == part.id }
                XCTAssertFalse(found.isEmpty, "no \(part.id) in the screen's snapshot")  // tour-failure: state
                for element in found {
                    XCTAssertEqual(element.elementType, part.type,  // tour-failure: state
                                   "\(part.id) \"\(element.label)\": element type \(element.elementType.rawValue), "
                                   + "expected \(part.type.rawValue)")
                }
            }
            yelpLinesInOrder(elements, linkOnlyRows: withLink ? 1 : 0, unratedRows: unratedRows)
        }
    }

    /// In every rated row the review count is level with its stars and to
    /// their right, on one line and inside the row's content edge, and the
    /// logo is on a line below both (DesignDoc.md, section 2, Rating line).
    /// Both measures come from the page's one word in the count's style,
    /// which cannot wrap: its height is one line's, and its leading margin
    /// is the trailing one too. A row that lost its rating line, a count that
    /// wrapped, or a logo that is missing or moved up beside the stars, fails
    /// here. The link-only lines have a logo alone, and come last on their
    /// page.
    private static func yelpLinesInOrder(_ elements: [any XCUIElementSnapshot], linkOnlyRows: Int, unratedRows: Int) {
        func column(_ id: String) -> [any XCUIElementSnapshot] {
            elements.filter { $0.identifier == id }.sorted { $0.frame.minY < $1.frame.minY }
        }
        let stars = column(TourID.yelpStars), counts = column(TourID.yelpReviewCount), logos = column(TourID.yelpLogo)
        XCTAssertEqual(stars.count, column(TourID.placeName).count - unratedRows, "a place row lost its rating line")  // tour-failure: state
        XCTAssertEqual(stars.count, counts.count, "rows with stars and rows with a review count differ")  // tour-failure: state
        XCTAssertEqual(logos.count, stars.count + linkOnlyRows, "rows with a Yelp logo and rows on the page differ")  // tour-failure: state
        let words = column(TourID.countLine)
        XCTAssertEqual(words.count, 1, "words in the review count's style on the page")  // tour-failure: state
        guard let screen = elements.first?.frame, let word = words.first?.frame else { return }
        let contentEdge = screen.maxX - (word.minX - screen.minX)
        for ((star, count), logo) in zip(zip(stars, counts), logos) {
            XCTAssertEqual(count.frame.height, word.height, accuracy: frameRounding,  // tour-failure: state
                           "\"\(count.label)\" is not one line tall")
            XCTAssertLessThanOrEqual(count.frame.maxX, contentEdge + frameRounding,  // tour-failure: state
                                     "\"\(count.label)\" passes the row's content edge")
            XCTAssertEqual(count.frame.midY, star.frame.midY, accuracy: frameRounding,  // tour-failure: state
                           "\"\(count.label)\" is not level with its stars")
            XCTAssertGreaterThanOrEqual(count.frame.minX, star.frame.maxX - frameRounding,  // tour-failure: state
                                        "\"\(count.label)\" is not to the right of its stars")
            XCTAssertGreaterThanOrEqual(logo.frame.minY, max(star.frame.maxY, count.frame.maxY) - frameRounding,  // tour-failure: state
                                        "the Yelp logo is not on the line below \"\(count.label)\"")
        }
    }

    /// The long places page's last count is the widest the rating line is
    /// built for, and its words are the full figure, never "100K"
    /// (DesignDoc.md, section 2, Rating line). It reads the label, so a count
    /// cut in the drawing is for the clipped-text audit and the picture.
    static func widestCountShowsWhole(_ app: XCUIApplication) {
        guard let elements = screenElements(after: TourID.yelpReviewCount, app, missing: "no review count on the page",
                                            check: "the widest count check") else { return }
        let last = elements.filter { $0.identifier == TourID.yelpReviewCount }.max { $0.frame.minY < $1.frame.minY }
        XCTAssertEqual(last?.label, TourID.widestReviewCount, "the last review count on the page")  // tour-failure: state
    }

    /// The refine chips' titles (DesignDoc.md, section 2, Chip).
    static let refineTitles = ["Not this", "Lighter", "Cheaper", "Less spicy", "More like this"]

    /// Every control that stays out of VoiceOver until the reveal settles
    /// (`TakesActsOnceSettled`) is back once it has: "I'm having this",
    /// which it waits for, Start over, and each refine chip once, less the
    /// `refused` ones: a refine that found nothing better hides its chip
    /// (docs/app-spec.md, 2.4). The audit runs after it, on that screen.
    static func revealControls(refused: Int) -> @MainActor (XCUIApplication) -> Void {
        { app in
            guard let elements = screenElements(after: TourID.Decide.havingThis, app,
                                                missing: "\"I'm having this\" never showed", check: "the reveal controls check")
            else { return }
            let startsOver = elements.filter { $0.elementType == .button && $0.label == "Start over" }
            XCTAssertEqual(startsOver.count, 1, "Start over buttons on screen: \(startsOver.count)")  // tour-failure: state
            let chips = elements.filter { $0.elementType == .button && refineTitles.contains($0.label) }
                .map { $0.label }
            XCTAssertEqual(chips.count, refineTitles.count - refused, "refine chips on screen: \(chips)")  // tour-failure: state
        }
    }

    /// The reveal shows an "Ask without" line (docs/app-spec.md, 5).
    static func asksWithout(_ app: XCUIApplication) {
        guard let elements = screenElements(after: TourID.Decide.havingThis, app,
                                            missing: "\"I'm having this\" never showed", check: "the ask line check")
        else { return }
        let asks = elements.filter { $0.label.contains("Ask for it without.") }
        XCTAssertFalse(asks.isEmpty, "no \"Ask for it without.\" line on the reveal")  // tour-failure: state
    }

    /// What each field on the fields page reads as its name: the label,
    /// then any message (GalleryPages.swift, the fields page). Whole
    /// strings, so a label that holds ". " cannot pass by chance.
    static let fieldLabels = [
        ("empty", "Place"),
        ("filled", "Neighbourhood"),
        ("note", "Something to avoid. Type one food at a time."),
        ("problem", "Town. Can't find Atlantis."),
        ("long", "Where should we look for somewhere to eat tonight? "
            + "A street corner, a neighbourhood or a whole city all work here."),
    ]

    /// Each field on the fields page is a text field that reads its label,
    /// then its message, as one name (DesignDoc.md, section 2, Text field).
    static func fieldsReadTheirMessage(_ app: XCUIApplication) {
        guard let elements = screenElements(after: TourID.fieldPrefix + "empty", app, missing: "no text field on the page",
                                            check: "the text field check") else { return }
        for (state, spoken) in fieldLabels {
            let found = elements.filter { $0.identifier == TourID.fieldPrefix + state }
            XCTAssertEqual(found.count, 1, "\(state) field: \(found.count) elements")  // tour-failure: state
            guard let field = found.first else { continue }
            XCTAssertEqual(field.elementType, .textField, "\(state) field: element type \(field.elementType.rawValue)")  // tour-failure: state
            XCTAssertEqual(field.label, spoken, "\(state) field reads \"\(field.label)\"")  // tour-failure: state
        }
    }

    /// The buttons of the buttons page's two top bars.
    static let topBarButtons = [
        "session.startOver", "session.meals", "session.settings", "home.meals", "home.settings",
    ]

    private static let homeMeals = "home.meals"
    private static let homeSettings = "home.settings"

    /// The most two frames of equal height may differ once rounded to pixels.
    static let frameRounding: CGFloat = 1

    /// Every top bar button lies between the screen's edges, clear of the
    /// others, and is as tall as a text button with a row to itself, so its
    /// label is one line; the two-button bar, which fits at every toured
    /// size, is one row (DesignDoc.md, section 2, Top bar).
    /// At default size the 44 pt minimum hides a second line, so only the
    /// AX3 run can fail the one-line check.
    static func topBarLabelsStayOnOneLine(_ app: XCUIApplication) {
        guard let elements = screenElements(after: TourID.oneLineTextButton, app, missing: "no one-line text button on the page",
                                            check: "the top bar check"),
              let screen = elements.first,
              let oneLine = elements.first(where: { $0.identifier == TourID.oneLineTextButton }) else { return }
        var placed: [String: CGRect] = [:]
        for name in topBarButtons {
            let found = elements.filter { $0.identifier == TourID.topBarPrefix + name }
            XCTAssertEqual(found.count, 1, "top bar button \(name): \(found.count) elements")  // tour-failure: state
            guard let button = found.first else { continue }
            XCTAssertEqual(button.frame.height, oneLine.frame.height, accuracy: frameRounding,  // tour-failure: state
                           "top bar button \"\(button.label)\" takes more than one line")
            XCTAssertTrue(button.frame.minX >= screen.frame.minX && button.frame.maxX <= screen.frame.maxX,  // tour-failure: state
                          "top bar button \"\(button.label)\" passes the screen's edge")
            let clear = button.frame.insetBy(dx: frameRounding, dy: frameRounding)
            XCTAssertFalse(placed.values.contains { $0.intersects(clear) },  // tour-failure: state
                           "top bar button \"\(button.label)\" lies over another")
            placed[name] = button.frame
        }
        guard let meals = placed[homeMeals], let settings = placed[homeSettings] else {
            XCTFail("the two-button top bar was not placed, so nothing checked that it is one row")  // tour-failure: state
            return
        }
        XCTAssertEqual(meals.midY, settings.midY, accuracy: frameRounding, "the two-button top bar is not one row")  // tour-failure: state
        XCTAssertLessThan(meals.maxX, settings.minX, "Settings is not to the right of Meals in the two-button top bar")  // tour-failure: state
    }

    /// A toggle chip carries the toggle trait, which XCUI reports as a
    /// switch or a toggle, and says its state; a one-shot chip is a plain
    /// button with no state. These labels fit on one line at every toured
    /// size, so each chip is `chipHeight` tall (DesignDoc.md, section 2,
    /// Chip). At default size that minimum hides a wrapped label's space
    /// given to one line, so only the AX3 run can fail the height check.
    static func toggleChips(_ app: XCUIApplication) {
        guard let elements = screenElements(after: TourID.chipOn, app, missing: "no toggle chip on the page",
                                            check: "the toggle chip check") else { return }
        func chip(_ id: String) -> (any XCUIElementSnapshot)? {
            let found = elements.filter { $0.identifier == id }
            XCTAssertEqual(found.count, 1, "\(id): \(found.count) elements")  // tour-failure: state
            if let height = found.first?.frame.height {
                XCTAssertEqual(height, TourID.chipHeight, accuracy: frameRounding, "\(id): a one-line chip is not chipHeight tall")  // tour-failure: state
            }
            return found.first
        }
        for (id, state) in [(TourID.chipOn, TourID.chipStateOn), (TourID.chipOff, TourID.chipStateOff)] {
            guard let toggle = chip(id) else { continue }
            // iOS 27.2 reports the trait as `.switch` (raw value 40), not
            // `.toggle` (41): screenshots run 49464321026. Either names
            // the role; a plain button is neither.
            XCTAssertTrue([XCUIElement.ElementType.toggle, .switch].contains(toggle.elementType),  // tour-failure: state
                          "\(id): element type \(toggle.elementType.rawValue), not a toggle or a switch")
            XCTAssertEqual(toggle.value as? String, state, "\(id): reads \(String(describing: toggle.value))")  // tour-failure: state
        }
        if let action = chip(TourID.chipAction) {
            XCTAssertEqual(action.elementType, .button, "\(TourID.chipAction): element type \(action.elementType.rawValue)")  // tour-failure: state
            XCTAssertTrue((action.value as? String ?? "").isEmpty, "\(TourID.chipAction): a one-shot chip with a state")  // tour-failure: state
        }
    }

    /// The meals page. Each segmented control reads as the system
    /// segmented picker does (DesignDoc.md, Segmented control): every
    /// segment a button whose value is its place, "1 of 2", and only the one
    /// the page chose selected. The chosen places here are the starting
    /// selections in `WSIEGalleryMealsPage`; change both together.
    /// Segment ids are the control's, the join and the place
    /// (`WSIESegmentState.identifier`). The icon menu is a button that
    /// reads its accessibility label, since its symbol is hidden.
    static func mealsParts(_ app: XCUIApplication) {
        func segmentID(_ control: String, _ position: Int) -> String {
            control + TourID.segmentIdentifierJoin + String(position)
        }
        guard let elements = screenElements(after: segmentID(TourID.segmentedTwo, 1), app,
                                            missing: "no segmented control on the page",
                                            check: "the segmented control check") else { return }
        let controls = [
            (id: TourID.segmentedTwo, count: 2, chosen: 1),
            (id: TourID.segmentedThree, count: 3, chosen: 2),
            (id: TourID.segmentedThreeShort, count: 3, chosen: 3),
            (id: TourID.segmentedPressed, count: 2, chosen: 1),
        ]
        for (control, count, chosen) in controls {
            for position in 1...count {
                let id = segmentID(control, position)
                let found = elements.filter { $0.identifier == id }
                XCTAssertEqual(found.count, 1, "\(id): \(found.count) elements")  // tour-failure: state
                guard let segment = found.first else { continue }
                XCTAssertEqual(segment.elementType, .button, "\(id): element type \(segment.elementType.rawValue)")  // tour-failure: state
                XCTAssertEqual(segment.value as? String, "\(position)\(TourID.segmentPositionJoin)\(count)",  // tour-failure: state
                               "\(id): reads \(String(describing: segment.value))")
                XCTAssertEqual(segment.isSelected, position == chosen,  // tour-failure: state
                               "\(id): selected is \(segment.isSelected), and segment \(chosen) is the chosen one")
            }
        }
        let menus = elements.filter { $0.identifier == TourID.iconMenu }
        XCTAssertEqual(menus.count, 1, "\(TourID.iconMenu): \(menus.count) elements")  // tour-failure: state
        if let menu = menus.first {
            XCTAssertEqual(menu.elementType, .button, "\(TourID.iconMenu): element type \(menu.elementType.rawValue)")  // tour-failure: state
            XCTAssertEqual(menu.label, TourID.iconMenuLabel, "\(TourID.iconMenu): reads \(menu.label)")  // tour-failure: state
        }
    }

    /// Every element on screen, read in one snapshot once the element `id`
    /// has appeared (the first, where rows repeat it); nil, with a test
    /// failure, if it never appears or the screen cannot be read.
    static func screenElements(after id: String, _ app: XCUIApplication, missing: String,
                               check: String) -> [any XCUIElementSnapshot]? {
        guard app.descendants(matching: .any)[id].firstMatch.waitForExistence(timeout: statusTimeout) else {
            XCTFail(missing)  // tour-failure: state
            return nil
        }
        return screenElements(app, check: check)
    }

    /// Every element on screen now, read in one snapshot; nil, with a test
    /// failure, if it cannot be read.
    static func screenElements(_ app: XCUIApplication, check: String) -> [any XCUIElementSnapshot]? {
        guard let screen = try? app.snapshot() else {
            XCTFail("could not read the screen for \(check)")  // tour-failure: state
            return nil
        }
        return ScreenshotTour.elements(in: screen)
    }
}
