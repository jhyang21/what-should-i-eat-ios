#if DEBUG
import Foundation
import Testing
import WSIEData
@testable import WSIEFeatures

extension MainActorTests {
    /// Nearby's slot (docs/app-spec.md, 2.5, "Nearby's slot"): the shell keeps
    /// what Nearby hands it while the cover is open, drops it on every path
    /// that ends the cover, and reopens the cover at launch only over the same
    /// reveal and only from this build's version.
    @MainActor
    struct NearbySlotTests {
        static let sessionId = "00000000-0000-4000-8000-0000000000c1"
        static let typed = NearbySaved(typedOrigin: "corner of 5th and Main")

        /// A route over a real history entry, as "I'm having this" makes one:
        /// in the session that `mark` names, or in a new live start's.
        func makeRoute(_ deps: FeatureDependencies, dish index: Int = 0, mark: HistoryMark? = nil) throws -> NearbyRoute {
            let dish = deps.catalogue.dishes[index]
            let mark = try mark ?? deps.store.startSession(timeZone: .gmt, seed: 0).mark
            let entry = try deps.store.history.record(dishId: dish.id, sessionId: Self.sessionId, mode: .guided)
            return NearbyRoute(dish: dish, qualifiers: [], entry: entry, sessionId: Self.sessionId, mode: .guided,
                               historyMark: mark)
        }

        func stored(_ deps: FeatureDependencies) throws -> NearbySlot? {
            try deps.store.sessionSnapshot.loadNearby().flatMap(NearbySlot.decoded)
        }

        /// A launch whose Decide model restores `reveal`, if any.
        func launch(_ deps: FeatureDependencies, reveal: NearbyRoute?) -> AppShell {
            AppShell(
                deps: deps, stopSending: {}, resumeSending: {}, setTelemetrySending: { _ in },
                rebuildAfterWipe: { $0 }, wipe: { try $0.deleteEverything() },
                restoredRoute: { _, id in reveal?.id == id ? reveal : nil })
        }

        func storeSlot(_ deps: FeatureDependencies, _ data: Data, mark: HistoryMark) throws {
            try deps.store.sessionSnapshot.saveNearby(data, epoch: deps.store.sessionSnapshot.epoch(), mark: mark)
        }

        @Test func anOpenCoverKeepsWhatNearbySavesAndAClosedOneLeavesNothing() throws {
            let deps = try FeatureDependencies.fixture()
            let shell = AppShell(fixture: deps)
            let route = try makeRoute(deps)
            shell.router.openNearby(route)
            #expect(shell.nearbySaved(for: route) == nil)
            shell.saveNearby(Self.typed, for: route)
            #expect(try stored(deps) == NearbySlot(route: route, saved: Self.typed))
            #expect(shell.nearbySaved(for: route) == Self.typed)

            shell.router.closeNearby()
            #expect(try deps.store.sessionSnapshot.loadNearby() == nil)
            shell.saveNearby(Self.typed, for: route)
            #expect(try deps.store.sessionSnapshot.loadNearby() == nil, "a closed cover saved")
            #expect(shell.nearbySaved(for: route) == nil)
        }

        /// Restrictions, Meals (Reset taste, Forget dish) and Settings (Delete
        /// everything) are sheets, and a sheet closes the cover first, so each
        /// of those changes finds the slot gone.
        @Test(arguments: [AppSheet.restrictions(.settings), .meals, .settings])
        func aSheetEndsTheCoverAndItsSlot(_ sheet: AppSheet) throws {
            let deps = try FeatureDependencies.fixture()
            let shell = AppShell(fixture: deps)
            let route = try makeRoute(deps)
            shell.router.openNearby(route)
            shell.saveNearby(Self.typed, for: route)
            shell.router.present(sheet)
            #expect(try deps.store.sessionSnapshot.loadNearby() == nil)
            shell.saveNearby(Self.typed, for: route)
            #expect(try deps.store.sessionSnapshot.loadNearby() == nil)
        }

        @Test func deleteEverythingDropsTheSlotAndTheOldCoverSavesNothing() async throws {
            let deps = try FeatureDependencies.fixture()
            let shell = AppShell(fixture: deps)
            let route = try makeRoute(deps)
            shell.router.openNearby(route)
            shell.saveNearby(Self.typed, for: route)
            #expect(await shell.hooks.deleteEverything() == .deleted)
            #expect(try deps.store.sessionSnapshot.loadNearby() == nil)
            shell.saveNearby(Self.typed, for: route)
            #expect(try deps.store.sessionSnapshot.loadNearby() == nil)
        }

        /// The store's epoch check holds even if the cover were still open
        /// across a wipe.
        @Test func aSaveUnderAStaleEpochWritesNothing() throws {
            let deps = try FeatureDependencies.fixture()
            let shell = AppShell(fixture: deps)
            let route = try makeRoute(deps)
            shell.router.openNearby(route)
            try deps.store.deleteEverything()
            shell.saveNearby(Self.typed, for: route)
            #expect(try deps.store.sessionSnapshot.loadNearby() == nil)
        }

        @Test func anotherRouteStartsWithAnEmptySlot() throws {
            let deps = try FeatureDependencies.fixture()
            let shell = AppShell(fixture: deps)
            let first = try makeRoute(deps)
            let second = try makeRoute(deps, dish: 1, mark: first.historyMark)
            shell.router.openNearby(first)
            shell.saveNearby(Self.typed, for: first)
            shell.router.openNearby(second)
            #expect(try deps.store.sessionSnapshot.loadNearby() == nil)
            #expect(shell.nearbySaved(for: second) == nil)
            shell.saveNearby(Self.typed, for: first)
            #expect(try deps.store.sessionSnapshot.loadNearby() == nil, "the first cover saved over the second")
        }

        @Test func aLaunchReopensTheCoverOverTheSameReveal() throws {
            let deps = try FeatureDependencies.fixture()
            let route = try makeRoute(deps)
            try storeSlot(deps, NearbySlot(route: route, saved: Self.typed).encoded(), mark: route.historyMark)
            let shell = launch(deps, reveal: route)
            #expect(shell.router.nearby == route)
            #expect(shell.nearbySaved(for: route) == Self.typed)
            // The reopened cover saves under the launch's epoch.
            let moved = NearbySaved(typedOrigin: nil)
            shell.saveNearby(moved, for: route)
            #expect(try stored(deps)?.saved == moved)
        }

        /// A new live start ends the session the cover came from: its slot
        /// goes, and the cover, still open, leaves nothing to restore. That the
        /// store writes no row is the data side's check
        /// (`EngineInputTests.liveStartEndsEarlierSessions`).
        @Test func aCoverFromAnEndedSessionLeavesNothingToRestore() throws {
            let deps = try FeatureDependencies.fixture()
            let shell = AppShell(fixture: deps)
            let route = try makeRoute(deps)
            shell.router.openNearby(route)
            shell.saveNearby(Self.typed, for: route)
            #expect(try stored(deps) != nil)
            _ = try deps.store.startSession(timeZone: .gmt, seed: 1)
            #expect(try deps.store.sessionSnapshot.loadNearby() == nil)
            shell.saveNearby(NearbySaved(typedOrigin: "later"), for: route)
            #expect(try deps.store.sessionSnapshot.loadNearby() == nil, "a cover from an ended session left a slot to restore")
        }

        enum Refused: CaseIterable, Sendable {
            case noReveal, anotherSession, anotherDish, anotherVersion, unreadable
        }

        @Test(arguments: Refused.allCases)
        func aLaunchDropsASlotItCannotTrust(_ refused: Refused) throws {
            let deps = try FeatureDependencies.fixture()
            let route = try makeRoute(deps)
            let other = try makeRoute(deps, dish: 1, mark: route.historyMark)
            var data = try NearbySlot(route: route, saved: Self.typed).encoded()
            var reveal: NearbyRoute? = route
            switch refused {
            case .noReveal: reveal = nil
            case .anotherSession:
                reveal = NearbyRoute(dishId: route.dishId, dishName: route.dishName, search: route.search,
                                     historyEntryId: route.historyEntryId, sessionId: "another", mode: route.mode,
                                     historyMark: route.historyMark)
            case .anotherDish:
                reveal = NearbyRoute(dishId: other.dishId, dishName: other.dishName, search: other.search,
                                     historyEntryId: route.historyEntryId, sessionId: route.sessionId, mode: route.mode,
                                     historyMark: route.historyMark)
            case .anotherVersion:
                var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
                object["version"] = NearbySaved.version + 1
                data = try JSONSerialization.data(withJSONObject: object)
            case .unreadable: data = Data("not json".utf8)
            }
            try storeSlot(deps, data, mark: route.historyMark)
            let shell = launch(deps, reveal: reveal)
            #expect(shell.router.nearby == nil)
            #expect(try deps.store.sessionSnapshot.loadNearby() == nil, "the slot outlived a launch that dropped it")
        }

        /// The shell adds the route's ids and nothing else to Nearby's value:
        /// no dish name, search terms or anything from a place. What
        /// `NearbySaved` itself may hold is B's check (app-spec, section 5).
        @Test func theSlotAddsOnlyIDsToNearbysValue() throws {
            let deps = try FeatureDependencies.fixture()
            let data = try NearbySlot(route: try makeRoute(deps), saved: Self.typed).encoded()
            let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(Set(object.keys) == ["version", "sessionId", "historyEntryId", "dishId", "saved"])
        }
    }
}
#endif
