import Foundation
import Testing
import WSIEData
@testable import WSIEServices

struct PlaceLookupTests {
    private static let stableFixtures = (PlaceFixtures.yelp + PlaceFixtures.apple).filter(\.hasStableID)

    @Test func noLookupNeverFindsAPlace() async throws {
        let ref = try #require(Self.stableFixtures.first).ref
        #expect(try await NoPlaceLookup().place(ref) == nil)
    }

    /// The protocol's rules: an answer is the place itself, with no
    /// distance, because a lookup by id has no origin.
    @Test func theFixtureLookupFindsEveryStablePlaceWithoutDistance() async throws {
        #expect(Self.stableFixtures.contains { $0.source == .yelp })
        #expect(Self.stableFixtures.contains { $0.source == .apple })
        let lookup = FixturePlaceLookup()
        for fixture in Self.stableFixtures {
            let found = try #require(try await lookup.place(fixture.ref))
            #expect(found.distanceMeters == nil)
            #expect(found == fixture.withoutDistance())
        }
    }

    /// A made-up id was never saved, and no live lookup can find it. It
    /// answers nil even when lookups fail: no provider is asked.
    @Test func theFixtureLookupDoesNotFindAMadeUpID() async throws {
        let madeUp = try #require(PlaceFixtures.apple.first { !$0.hasStableID })
        #expect(AppleSearchProvider.isSynthetic(madeUp.ref))
        #expect(try await FixturePlaceLookup().place(madeUp.ref) == nil)
        #expect(try await FixturePlaceLookup(.failure(.offline)).place(madeUp.ref) == nil)
    }

    /// A lookup sees only the ref, so `isSynthetic` must agree with
    /// `hasStableID` on every place a provider makes.
    @Test func isSyntheticMatchesHasStableID() {
        for place in PlaceFixtures.yelp + PlaceFixtures.apple {
            #expect(AppleSearchProvider.isSynthetic(place.ref) == !place.hasStableID)
        }
        let lookalike = AppleSearchProvider.ref(placeID: "local:x", name: "X", at: TestValues.origin)
        #expect(!lookalike.stable)
        #expect(AppleSearchProvider.isSynthetic(lookalike.ref))
    }

    @Test func theFixtureLookupThrowsItsFailure() async throws {
        let ref = try #require(Self.stableFixtures.first).ref
        await #expect(throws: ProviderFailure.offline) {
            try await FixturePlaceLookup(.failure(.offline)).place(ref)
        }
    }

    @Test func theFixtureLookupLogsEveryRefInOrder() async throws {
        let refs = Array(Self.stableFixtures.map(\.ref).reversed())
        let lookup = FixturePlaceLookup()
        for ref in refs { _ = try await lookup.place(ref) }
        #expect(lookup.lookups == refs)
    }

    @Test func theFixtureLookupHonoursCancellation() async throws {
        let ref = try #require(Self.stableFixtures.first).ref
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await FixturePlaceLookup().place(ref)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
