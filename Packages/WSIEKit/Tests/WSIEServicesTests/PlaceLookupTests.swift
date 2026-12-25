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
        #expect(try await FixturePlaceLookup().place(madeUp.ref) == nil)
        #expect(try await FixturePlaceLookup(.failure(.offline)).place(madeUp.ref) == nil)
    }

    /// An Apple place id that looks made up is not trusted as stable: it
    /// gets a synthetic id of its own, which no lookup asks a provider for.
    @Test func aLookalikePlaceIDIsTreatedAsMadeUp() {
        let lookalike = AppleSearchProvider.ref(placeID: "local:x", name: "X", at: TestValues.origin)
        #expect(lookalike.isSynthetic)
        #expect(lookalike.id != "local:x")
    }

    @Test func theFixtureLookupThrowsItsFailure() async throws {
        let ref = try #require(Self.stableFixtures.first).ref
        await #expect(throws: ProviderFailure.offline) {
            try await FixturePlaceLookup(.failure(.offline)).place(ref)
        }
    }

    /// As `LivePlaceLookup` with no provider for the source: Yelp refs throw
    /// and Apple's still answer. Its log is the first lookup's.
    @Test func aFixtureLookupWithoutYelpRefusesOnlyYelpRefs() async throws {
        let yelp = try #require(Self.stableFixtures.first { $0.source == .yelp }).ref
        let apple = try #require(Self.stableFixtures.first { $0.source == .apple }).ref
        let all = FixturePlaceLookup()
        let appleOnly = all.asking([.apple])
        await #expect(throws: ProviderFailure.notConfigured) { try await appleOnly.place(yelp) }
        #expect(try await appleOnly.place(apple) != nil)
        #expect(all.lookups == [yelp, apple])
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
