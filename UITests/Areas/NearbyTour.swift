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

    /// The Apple screen after Closer: no word of Yelp, and Closer's tag.
    static func nearbyAppleRefined(_ app: XCUIApplication) {
        nearbyNamesNoYelp(app)
        nearbyRefinementTags(applied: ["Closer"])(app)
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
