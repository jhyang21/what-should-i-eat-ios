import XCTest

extension TourID {
    /// Mirrors `NearbyID` in WSIEFeatures/Nearby/NearbyIDs.swift;
    /// `scripts/lint_design.py` checks the pairs match. Owner: branch B.
    enum Nearby {
        static let asking = "nearby.asking"
        static let searching = "nearby.searching"
        static let results = "nearby.results"
        static let empty = "nearby.empty"
        static let offline = "nearby.offline"
        static let locationNeeded = "nearby.locationNeeded"
        static let providerDown = "nearby.providerDown"
        static let typePlace = "nearby.typePlace"
        static let typePlaceField = "nearby.typePlaceField"
        static let removeRefinement = "nearby.removeRefinement"
        static let changePlace = "nearby.changePlace"
        static let close = "nearby.close"
    }
}

extension TourChecks {
    /// Mirrors `WSIEPlaceID.rowNumber`: the number badge of a place row.
    private static let placeRowNumber = "place.row.number"
    /// Mirrors `WSIEPlaceID.mapPin`: a place's pin on the map.
    private static let mapPin = "map.pin"
    /// The label of the link Apple's map must show.
    private static let mapLegal = "Legal"

    /// A results screen with no sheet over it: its pins, then `checks`.
    static func nearbyResults(
        _ checks: @MainActor (XCUIApplication) -> Void...
    ) -> @MainActor (XCUIApplication) -> Void {
        { app in
            nearbyPins(app)
            for check in checks { check(app) }
        }
    }

    /// One pin for each place row, each whole in the window and above the
    /// card. Apple's map adds its pins after the rows show and moves them
    /// while it settles, so the check reads until two reads in a row find no
    /// fault and the same pins in the same places, and fails when
    /// `statusTimeout` passes first (a first read with no fault always gets
    /// a second, however slow the machine). It reads without a wait for the
    /// rows, since `waitForExistence` takes a second even when they show;
    /// a screen with no row is a fault. Between reads it pauses as the tour
    /// does for a page at rest (`ScreenshotTour.restInterval`); no run has
    /// yet shown that this outlasts a pause in the map's own motion. Owner:
    /// tour maintainer (a role). The scroll log gives each read's time and
    /// pin frames: a `nearby-apple-map` run whose log settles it confirms
    /// the pause or sets the map's own, and this note goes (DesignDoc.md,
    /// section 9). That none sits over the status bar is the tour's own
    /// check on every first screen (`ClearTop.sitsAbove`).
    private static func nearbyPins(_ app: XCUIApplication) {
        let began = Date()
        let deadline = began.addingTimeInterval(statusTimeout)
        var last: [CGRect]?
        while true {
            guard let elements = screenElements(app, check: "the pins check") else { return }
            let faults = pinFaults(elements, window: app.windows.firstMatch.frame)
            let pins = elements.filter { $0.identifier == mapPin }.map { $0.frame }
            ScreenshotTour.checkLog.append(
                "pins read at \(Date().timeIntervalSince(began)) s: \(pins), faults \(faults)")
            if faults.isEmpty && pins == last { return }
            if Date() >= deadline && (last != nil || !faults.isEmpty) {
                let problem = faults.isEmpty ? "still moving, last at \(pins)" : faults.joined(separator: "; ")
                XCTFail("pins: \(problem)")  // tour-failure: state
                return
            }
            last = faults.isEmpty ? pins : nil
            Thread.sleep(forTimeInterval: ScreenshotTour.restInterval)
        }
    }

    private static func pinFaults(_ elements: [any XCUIElementSnapshot], window: CGRect) -> [String] {
        guard let top = cardTop(elements) else { return ["no card on the screen"] }
        let rows = elements.filter { $0.identifier == placeRowNumber }
        guard !rows.isEmpty else { return ["no place rows on the results screen"] }
        let pins = elements.filter { $0.identifier == mapPin }
        let count = pins.count == rows.count ? [] : ["\(rows.count) place rows but \(pins.count) pins"]
        return count + pins.filter { !window.contains($0.frame) || $0.frame.maxY > top }.map {
            "'\($0.label)' at \($0.frame) is cut off or under the card, which starts at y \(top)"
        }
    }

    /// The card's top edge: the innermost scroll view that holds the
    /// results. `nearby.results` itself starts below the card's padding.
    private static func cardTop(_ elements: [any XCUIElementSnapshot]) -> CGFloat? {
        elements.filter { view in
            view.elementType == .scrollView
                && ScreenshotTour.elements(in: view).contains { $0.identifier == TourID.Nearby.results }
        }.map { $0.frame.minY }.max()
    }

    /// Apple's map shows its "Legal" link whole, above the card.
    static func nearbyMapLegalLink(_ app: XCUIApplication) {
        let link = app.links.matching(NSPredicate(format: "label == %@", mapLegal)).firstMatch
        guard link.waitForExistence(timeout: statusTimeout) else {
            XCTFail("no \(mapLegal) link on Apple's map")  // tour-failure: state
            return
        }
        guard let elements = screenElements(after: placeRowNumber, app, missing: "no place rows on Apple's map",
                                            check: "the \(mapLegal) check")
        else { return }
        guard let top = cardTop(elements) else {
            XCTFail("no card to hold the \(mapLegal) link against")  // tour-failure: state
            return
        }
        let shows = app.windows.firstMatch.frame.contains(link.frame) && link.frame.maxY <= top
        XCTAssertTrue(shows, "\(mapLegal) link at \(link.frame): cut off or under the card, which starts at y \(top)")  // tour-failure: state
    }

    /// With Yelp off in the build, no element on the screen names or
    /// credits Yelp, by its label, value or id (DesignDoc.md, section 2,
    /// "With Yelp off in the build").
    static func nearbyNamesNoYelp(_ app: XCUIApplication) {
        guard let elements = screenElements(after: placeRowNumber, app, missing: "no place rows on the Apple screen",
                                            check: "the no-Yelp check")
        else { return }
        let texts = elements.flatMap { [$0.label, $0.value as? String ?? "", $0.identifier] }
        let yelp = texts.filter { $0.localizedCaseInsensitiveContains("yelp") }
        XCTAssertTrue(yelp.isEmpty, "the Apple screen names Yelp: \(yelp)")  // tour-failure: state
    }

    /// Every refinement in force is a button that says what a tap does,
    /// and, when the provider dropped it, that the search left the word out
    /// (DesignDoc.md, section 2, Tag).
    static func nearbyRefinementTags(
        applied: [String] = [], dropped: [String] = []
    ) -> @MainActor (XCUIApplication) -> Void {
        { app in
            let id = TourID.Nearby.removeRefinement
            guard let elements = screenElements(after: id, app, missing: "no tag to take a refinement off",
                                                check: "the refinement tags check")
            else { return }
            let tags = elements.filter { $0.identifier == id }
            let inForce = tags.filter { ($0.value as? String ?? "").isEmpty }.map { $0.label }
            let notApplied = tags.filter { !($0.value as? String ?? "").isEmpty }.map { $0.label }
            XCTAssertEqual(inForce, applied.map { "Remove \($0)" }, "applied tags")  // tour-failure: state
            XCTAssertEqual(notApplied, dropped.map { "Remove \($0)" }, "dropped tags")  // tour-failure: state
            for tag in tags {
                XCTAssertEqual(tag.elementType, .button, "\(tag.label): element type \(tag.elementType.rawValue)")  // tour-failure: state
                XCTAssertTrue(tag.isEnabled, "\(tag.label): not enabled")  // tour-failure: state
            }
        }
    }

    /// Yelp's display rules on a Yelp results screen (docs/app-spec.md, 5):
    /// every place row carries Yelp's stars, the review count and the Yelp
    /// logo, and each logo is a link to the business.
    static func nearbyYelpLine(_ app: XCUIApplication) {
        let rows = app.descendants(matching: .any).matching(identifier: placeRowNumber)
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: statusTimeout), "no place rows on the Yelp screen")  // tour-failure: state
        let count = rows.count
        for id in [TourID.yelpStars, TourID.yelpReviewCount, TourID.yelpLogo] {
            let parts = app.descendants(matching: .any).matching(identifier: id)
            XCTAssertEqual(parts.count, count, "\(count) place rows but \(parts.count) \(id) on the Yelp screen")  // tour-failure: state
        }
        let logos = app.descendants(matching: .any).matching(identifier: TourID.yelpLogo)
        for index in 0..<logos.count {
            XCTAssertEqual(logos.element(boundBy: index).elementType, .link, "Yelp logo \(index + 1) is not a link")  // tour-failure: state
        }
    }
}
