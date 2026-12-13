import UIKit
import Testing
@testable import WSIEDesign

@MainActor
@Test func moduleLinks() {
    #expect(WSIEDesignModule.name == "WSIEDesign")
}

// The Yelp images are fetched at build time, not committed. A build that
// skipped the fetch fails here, not on a blank row in the app.
@MainActor
@Test(arguments: WSIEYelpArt.allAssetNames)
func yelpImageIsInTheBundle(name: String) {
    #expect(UIImage(named: name, in: .module, with: nil) != nil,
            "\(name) is missing: run python3 -I -B scripts/fetch_yelp_assets.py (DesignDoc.md, section 2, Yelp assets)")
}
