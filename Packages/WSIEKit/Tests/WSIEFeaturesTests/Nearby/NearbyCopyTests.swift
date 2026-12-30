#if DEBUG
import DishCatalogue
import Foundation
import Testing
import WSIEData
import WSIEDesign
@testable import WSIEServices
@testable import WSIEFeatures

extension MainActorTests {
    /// Nearby's words and the Yelp link rule.
    @MainActor
    @Suite(.timeLimit(.minutes(1)))
    struct NearbyCopyTests {
        static func results(
            _ source: PlaceSource, term: String? = "pho", rung: Int = 0, qualifiers: [String] = [],
            filters: PlaceFilters = .default
        ) -> PlaceResults {
            PlaceResults(
                source: source, places: [], matchedTerm: term, rung: rung, attribution: nil,
                supportedRefinements: source == .apple ? AppleSearchProvider.refinements : Set(PlaceRefinement.allCases),
                unappliedQualifiers: qualifiers,
                origin: ResolvedOrigin(point: PlaceFixtures.origin, kind: .device, label: nil), filters: filters)
        }

        static func title(_ results: PlaceResults) throws -> String? {
            NearbyCopy.resultsTitle(results, try Catalogue.bundled().vocabulary)
        }

        /// The title is the matched term, so a lower rung shows the dish was
        /// not found without a line saying so (D8). The term is searched in
        /// lower case and shown with its capitals.
        @Test func theTitleIsTheTermThePlacesMatched() throws {
            #expect(try Self.title(Self.results(.yelp)) == "Places for pho")
            #expect(try Self.title(Self.results(.yelp, term: "vietnamese", rung: 2)) == "Places for Vietnamese")
            #expect(try Self.title(Self.results(.yelp, term: "thai basil chicken")) == "Places for Thai basil chicken")
            #expect(try Self.title(Self.results(.yelp, term: nil)) == nil)
        }

        /// Every diet word the provider dropped gets a struck tag under its
        /// restriction's label, after the source tag that Apple's places carry
        /// and Yelp's do not.
        @Test func everyDroppedDietWordGetsAStruckTag() throws {
            let restrictions = try Catalogue.bundled().vocabulary.restrictions
            func tags(_ results: PlaceResults) -> [NearbyCopy.Tag] {
                NearbyCopy.tags(results, restrictions: restrictions)
            }
            #expect(tags(Self.results(.yelp)).isEmpty)
            #expect(tags(Self.results(.apple)) == [NearbyCopy.Tag(title: "Apple Maps", isStruck: false)])
            #expect(tags(Self.results(.yelp, qualifiers: ["kosher", "halal"])) == [
                NearbyCopy.Tag(title: "Kosher", isStruck: true), NearbyCopy.Tag(title: "Halal", isStruck: true),
            ])
            #expect(tags(Self.results(.apple, qualifiers: ["halal"])).map(\.title) == ["Apple Maps", "Halal"])
        }

        /// Every refinement in force gets a tag under its chip's title, before
        /// the diet words, that takes it off; struck when the provider dropped
        /// it. A diet word's tag takes off nothing.
        @Test func everyRefinementInForceGetsATag() throws {
            let restrictions = try Catalogue.bundled().vocabulary.restrictions
            let asked = PlaceFilters.default.refined(.closer).refined(.cheaper).refined(.openNow)
            func tags(_ source: PlaceSource) -> [NearbyCopy.Tag] {
                NearbyCopy.tags(Self.results(source, qualifiers: ["halal"], filters: asked), restrictions: restrictions)
            }
            #expect(tags(.apple) == [
                NearbyCopy.Tag(title: "Apple Maps", isStruck: false),
                NearbyCopy.Tag(title: "Closer", isStruck: false, removes: .closer),
                NearbyCopy.Tag(title: "Cheaper", isStruck: true, removes: .cheaper),
                NearbyCopy.Tag(title: "Open now", isStruck: true, removes: .openNow),
                NearbyCopy.Tag(title: "Halal", isStruck: true),
            ])
            #expect(tags(.yelp).map(\.title) == ["Closer", "Cheaper", "Open now", "Halal"])
            #expect(tags(.yelp).map(\.isStruck) == [false, false, false, true])
            #expect(NearbyCopy.removeLabel(.openNow) == "Remove Open now")
        }

        /// A struck tag shows the restrictions list's label, found by the
        /// search word. `DishSearch` trims and lowercases its words, so every
        /// restriction's word must already be in that form, or its tag would
        /// fall back to the raw word.
        @Test func everyDietWordFindsItsLabel() throws {
            let restrictions = try Catalogue.bundled().vocabulary.restrictions
            let words = restrictions.compactMap(\.searchQualifier)
            try #require(!words.isEmpty)
            for word in words {
                let search = DishSearch(term: "pho", fallback: "Vietnamese", qualifiers: [word])
                let label = try #require(restrictions.first { $0.searchQualifier == word }?.label)
                #expect(search.qualifiers == [word], "\(word)")
                #expect(NearbyCopy.tags(Self.results(.yelp, qualifiers: search.qualifiers), restrictions: restrictions)
                    .map(\.title) == [label], "\(word)")
            }
        }

        /// Every state's one line (DesignDoc.md, Copy): no app "I", "me" or
        /// "my", and no more than 4 fixed words. A name the user typed or a
        /// search term is not counted: "Places for {term}" may wrap on a long
        /// dish name. Controls may speak as the user ("Use my location").
        /// A stopgap. Owner: the design owner. Delete it when the copy lint
        /// lands, in the follow-up PR after #40.
        @Test func everyStateIsOneShortLineInNoVoiceOfItsOwn() throws {
            let typed = "Nowhereville"
            let needs: [LocationNeed] = [
                .notDetermined, .denied, .restricted, .unavailable, .placeNotFound(typed), .placeLookupFailed(typed),
            ]
            let titles = needs.map(NearbyCopy.locationTitle) + [NearbyCopy.offline, NearbyCopy.empty, NearbyCopy.cantSearch]
                + [try Self.title(Self.results(.yelp, term: typed)) ?? ""]
            for title in titles {
                let words = title.replacingOccurrences(of: typed, with: "").split(separator: " ")
                #expect(words.count <= 4, "\(title)")
                #expect(title.range(of: #"\b(I|I'll|I'm|me|my)\b"#, options: [.regularExpression, .caseInsensitive]) == nil, "\(title)")
            }
            let controls = [
                NearbyCopy.useMyLocation, NearbyCopy.tryAgain, NearbyCopy.openSettings, NearbyCopy.typePlaceTitle,
                NearbyCopy.search, NearbyCopy.change, NearbyCopy.undo, NearbyCopy.anotherPlace, NearbyCopy.typePlacePrompt,
                NearbyCopy.close, NearbyCopy.cancel, NearbyCopy.changePlace, NearbyCopy.refine, NearbyCopy.viewOnYelp,
            ] + PlaceRefinement.allCases.map(NearbyCopy.title)
            for control in controls {
                #expect(control.split(separator: " ").count <= 3, "\(control)")
            }
        }

        @Test func aFigureNeverPartsFromItsUnit() throws {
            let near = try #require(PlaceFixtures.yelp.first)
            let meta = NearbyCopy.meta(near, locale: Locale(identifier: "en_US"))
            #expect(meta.facts.contains { $0.contains("\u{00A0}min\u{00A0}walk") })
            #expect(meta.facts.contains("$\u{2060}$"))
            #expect(!meta.facts.contains { $0.contains(" ") }, "\(meta.facts)")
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

        @Test func noLineClaimsADishOrADiet() throws {
            let lines = [NearbyCopy.offline, NearbyCopy.empty, NearbyCopy.cantSearch]
                + [LocationNeed.notDetermined, .denied, .restricted, .unavailable].map(NearbyCopy.locationTitle)
                + [try Self.title(Self.results(.yelp)) ?? ""]
            for line in lines {
                #expect(line.range(of: #"\bsafe\b|\bserves\b|\bon the menu\b|-free\b|\bwith\b"#, options: [.regularExpression, .caseInsensitive]) == nil, "\(line)")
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
}
#endif
