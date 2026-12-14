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
    }
}

extension TourChecks {
    /// Mirrors `WSIEPlaceID.rowNumber`: the number badge of a place row.
    private static let placeRowNumber = "place.row.number"
    /// Mirror `WSIEYelpID` in WSIEDesign: the ids Yelp's stars, the review
    /// count and the logo set on themselves.
    private static let yelpStars = "yelp.stars"
    private static let yelpReviewCount = "yelp.reviewCount"
    private static let yelpLogo = "yelp.logo"

    /// Yelp's display rules on a Yelp results screen (docs/app-spec.md, 5):
    /// every place row carries Yelp's stars, the review count and the Yelp
    /// logo, and each logo is a link to the business.
    static func nearbyYelpLine(_ app: XCUIApplication) {
        let rows = app.descendants(matching: .any).matching(identifier: placeRowNumber)
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: statusTimeout), "no place rows on the Yelp screen")
        let count = rows.count
        for id in [yelpStars, yelpReviewCount, yelpLogo] {
            let parts = app.descendants(matching: .any).matching(identifier: id)
            XCTAssertEqual(parts.count, count, "\(count) place rows but \(parts.count) \(id) on the Yelp screen")
        }
        let logos = app.descendants(matching: .any).matching(identifier: yelpLogo)
        for index in 0..<logos.count {
            XCTAssertEqual(logos.element(boundBy: index).elementType, .link, "Yelp logo \(index + 1) is not a link")
        }
    }
}
