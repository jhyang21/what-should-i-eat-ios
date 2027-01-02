#if DEBUG
import Foundation
import StrictJSON
import Testing
import WSIEData
import WSIEServices
@testable import WSIEFeatures

extension MainActorTests {
    /// What the App Store shots may show (docs/store/screenshot-plan.md):
    /// no alcohol, nothing from Yelp, and no name that reads as test data.
    /// The shots are the rows of `UITests/StoreShots.json`.
    @MainActor
    struct StoreShotTests {
        private static func shells() async throws -> [(shot: String, shell: AppShell)] {
            let file = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("UITests/StoreShots.json")
            let shots = try #require(try JSONValue.parse(Data(contentsOf: file))["shots"]?.array)
            try #require(!shots.isEmpty)
            var shells: [(shot: String, shell: AppShell)] = []
            for shot in shots {
                let name = try #require(shot["fixture"]?.string)
                let build = try #require(FeatureFixtures.named(name)?.shell, "\(name) gives no shell to read")
                shells.append((name, try await build()))
            }
            return shells
        }

        /// Every dish a shot can show: the reveal with its alternatives, the
        /// dish Nearby looks for, the saved meals and the history.
        private static func dishes(_ shell: AppShell) throws -> Set<String> {
            var ids = Set(try shell.deps.store.savedMeals.all().map(\.dishId))
            ids.formUnion(try shell.deps.store.history.all().map(\.dishId))
            if let nearby = shell.router.nearby { ids.insert(nearby.dishId) }
            if case let .revealed(reveal) = shell.decide.state {
                let picks = [reveal.recommendation.primary] + reveal.recommendation.alternatives
                    + [reveal.closest].compactMap(\.self)
                ids.formUnion(picks.map(\.dish.id))
            }
            return ids
        }

        /// What a reveal says of its picks' diets: the vegetarian notice, for
        /// one, can name wine, beer and sake.
        private static func dietLines(_ shell: AppShell) -> [String] {
            guard case let .revealed(reveal) = shell.decide.state else { return [] }
            let picks = [reveal.recommendation.primary] + reveal.recommendation.alternatives
                + [reveal.closest].compactMap(\.self)
            return picks.flatMap(\.notices) + reveal.recommendation.disclosures
        }

        /// Words for alcohol in what a shot says. Mirin is left out: it is a
        /// seasoning.
        private static let alcoholWords: Set<String> = [
            "alcohol", "beer", "bourbon", "brandy", "champagne", "cognac", "drunken", "gin", "liqueur", "marsala",
            "prosecco", "rum", "sake", "sherry", "soju", "tequila", "vodka", "whiskey", "whisky", "wine",
        ]

        private static func namesAlcohol(_ text: String) -> Bool {
            !alcoholWords.isDisjoint(with: text.lowercased().split { !$0.isLetter }.map(String.init))
        }

        @Test(arguments: [
            ("Penne in a creamy pink tomato and vodka sauce", true), ("Beer-battered fried fish", true),
            ("Chicken drunken noodles (pad kee mao)", true), ("Rum, mint and lime", true),
            ("Crumbed cutlet with a drumstick", false), ("Salmon glazed with mirin", false),
        ])
        func alcoholIsReadByWholeWords(text: String, named: Bool) {
            #expect(Self.namesAlcohol(text) == named)
        }

        /// App Review guideline 2.3.8 and the 13+ rating.
        @Test func noShotShowsAlcohol() async throws {
            var seen = 0
            var linesRead = 0
            for (shot, shell) in try await Self.shells() {
                let marked = shell.deps.catalogue.dishes.filter { $0.alcoholic == true }
                #expect(!marked.isEmpty, "the catalogue marks no drink alcoholic, so this test proves nothing")
                let named = shell.deps.catalogue.dishes.filter { Self.namesAlcohol("\($0.name) \($0.blurb)") }
                let alcoholic = Set((marked + named).map(\.id))
                let shown = try Self.dishes(shell)
                seen += shown.count
                #expect(shown.isDisjoint(with: alcoholic), "\(shot) shows \(shown.intersection(alcoholic).sorted())")
                let lines = Self.dietLines(shell)
                linesRead += lines.count
                #expect(!lines.contains(where: Self.namesAlcohol), "\(shot) says \(lines.filter(Self.namesAlcohol))")
            }
            #expect(seen > 0)
            #expect(linesRead > 0)
        }

        /// So none from Yelp, which is off in the first release, and none of
        /// the tour's own, whose names read as test data.
        @Test func everyPlaceInAShotIsAStorePlace() async throws {
            let allowed = Set(PlaceFixtures.storeApple.map(\.ref))
            var seen = 0
            for (shot, shell) in try await Self.shells() {
                var shown = try shell.deps.store.savedMeals.all().compactMap(\.place)
                    + shell.deps.store.history.all().compactMap(\.place)
                if let nearby = shell.router.nearby {
                    let request = NearbyRequest(search: nearby.search, origin: .currentLocation)
                    let found = try await shell.deps.places.search(request)
                    guard case let .results(results) = found else {
                        Issue.record("\(shot) finds no places: \(found)")
                        continue
                    }
                    shown += results.places.map(\.ref)
                }
                seen += shown.count
                #expect(shown.allSatisfy(allowed.contains), "\(shot) shows a place not in PlaceFixtures.storeApple")
            }
            #expect(seen > 0)
        }

        @Test func noPlaceReadsAsTestData() {
            let giveaways = ["sample", "fixture", "test", "example", "synthetic", "placeholder"]
            #expect(!PlaceFixtures.storeApple.isEmpty)
            for place in PlaceFixtures.storeApple {
                let text = "\(place.name) \(place.address ?? "")".lowercased()
                #expect(!giveaways.contains { text.contains($0) }, "\(place.name), \(place.address ?? "no address")")
            }
        }

        /// The prefix is how the design lint tells the two lists apart.
        @Test func onlyStoreFixturesCarryThePrefix() {
            #expect(FeatureFixtures.store.allSatisfy { $0.name.hasPrefix("store-") })
            #expect(!FeatureFixtures.all.contains { $0.name.hasPrefix("store-") })
        }
    }
}
#endif
