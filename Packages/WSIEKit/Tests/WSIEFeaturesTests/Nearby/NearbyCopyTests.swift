#if DEBUG
import Foundation
import Testing
import WSIEData
import WSIEDesign
@testable import WSIEServices
@testable import WSIEFeatures

/// Nearby's words and the Yelp link rule.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct NearbyCopyTests {
    @Test func listsJoinLikeASentence() {
        #expect(NearbyCopy.list([]) == nil)
        #expect(NearbyCopy.list(["a"]) == "a")
        #expect(NearbyCopy.list(["a", "b"]) == "a and b")
        #expect(NearbyCopy.list(["a", "b", "c"]) == "a, b and c")
    }

    @Test func theUnappliedLineNamesRefinementsThenDietWords() {
        #expect(NearbyCopy.unappliedLine(refinements: [], qualifiers: []) == nil)
        #expect(NearbyCopy.unappliedLine(refinements: [.openNow, .cheaper], qualifiers: ["vegan"])
            == "Cheaper, open now and vegan not applied to this search")
        #expect(NearbyCopy.unappliedLine(refinements: [], qualifiers: ["halal"]) == "Halal not applied to this search")
    }

    @Test func aFigureNeverPartsFromItsUnit() throws {
        let near = try #require(PlaceFixtures.yelp.first)
        let meta = NearbyCopy.meta(near, locale: Locale(identifier: "en_US"))
        #expect(meta.text.contains("\u{00A0}min\u{00A0}walk"))
        #expect(meta.text.contains("$$"))
        #expect(meta.text.range(of: #"\d [A-Za-z]"#, options: .regularExpression) == nil, "\(meta.text)")
        #expect(meta.spoken.contains("minute walk"))
        #expect(meta.spoken.contains("price 2 of 4"))
    }

    @Test func farPlacesDriveAndNearPlacesWalk() {
        #expect(NearbyCopy.travelMode(distanceMeters: 400) == .walking)
        #expect(NearbyCopy.travelMode(distanceMeters: nil) == .walking)
        #expect(NearbyCopy.travelMode(distanceMeters: 5_000) == .driving)
        #expect(NearbyCopy.minutes(distanceMeters: 1, mode: .walking) == 1)
        #expect(NearbyCopy.minutes(distanceMeters: 413, mode: .walking) == 6)
    }

    @Test func reviewCountsKeepTheirWord() {
        #expect(NearbyCopy.reviewCount(1) == "1\u{00A0}review")
        #expect(NearbyCopy.reviewCount(61) == "61\u{00A0}reviews")
    }

    @Test func noLineClaimsADishOrADiet() {
        let lines = [NearbyCopy.suggestionsNote, NearbyCopy.ask.message, NearbyCopy.offline.message]
            + [LocationNeed.denied, .restricted, .unavailable].map { NearbyCopy.location($0).message }
        for line in lines {
            #expect(line.range(of: #"\bsafe\b|\bserves\b|\bon the menu\b|-free\b"#, options: [.regularExpression, .caseInsensitive]) == nil, "\(line)")
        }
    }

    /// The services layer drops a Yelp link it would not open, and the
    /// Yelp logo refuses one it would not link to. They must agree on the
    /// host, or a link one passes the other drops.
    @Test func yelpLinksAndTheLogoAgreeOnHosts() {
        // Anchors, so a check that refuses every link fails here.
        #expect(YelpLinks.yelpPage("https://www.yelp.com/biz/synth") != nil)
        #expect(URL(string: "https://www.yelp.com/biz/synth").flatMap(WSIEYelpBusinessLink.init) != nil)
        #expect(YelpLinks.yelpPage("https://notyelp.com/biz/synth") == nil)
        let hosts = [
            "yelp.com", "www.yelp.com", "m.yelp.com", "WWW.YELP.COM", "biz.yelp.com:443",
            "yelp.com.example.com", "notyelp.com", "yelp.co", "example.com", "yelp.com@example.com",
            "example.com@yelp.com", "xn--yelp-9za.com", "yelp",
        ]
        for host in hosts {
            for scheme in ["https", "http"] {
                let raw = "\(scheme)://\(host)/biz/synth"
                let services = YelpLinks.yelpPage(raw)
                let logo = URL(string: raw).flatMap(WSIEYelpBusinessLink.init)
                #expect((services != nil) == (logo != nil), "\(raw): services \(services != nil), logo \(logo != nil)")
            }
        }
    }

    /// Everything the services layer keeps, the logo accepts, whatever the
    /// scheme's case: a kept link is never dropped at the view.
    @Test func everyKeptYelpLinkCanBeTheLogo() {
        #expect(YelpLinks.yelpPage("https://www.yelp.com/biz/a") != nil, "the plain link was not kept")
        for raw in ["https://www.yelp.com/biz/a", "HTTPS://www.yelp.com/biz/a", "Https://yelp.com/biz/a"] {
            guard let kept = YelpLinks.yelpPage(raw) else { continue }
            #expect(WSIEYelpBusinessLink(kept) != nil, "\(raw)")
        }
    }
}
#endif
