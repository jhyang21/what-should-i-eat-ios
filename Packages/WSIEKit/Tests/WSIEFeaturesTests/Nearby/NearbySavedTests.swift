#if DEBUG
import Foundation
import Testing
import WSIEServices
@testable import WSIEFeatures

/// What Nearby hands the shell to keep (docs/app-spec.md, 2.5, "Nearby's
/// slot"). The encoded form is pinned: a change to it must bump
/// `NearbySaved.version`, so a slot from another build is dropped.
nonisolated struct NearbySavedTests {
    static let typed = NearbySaved(
        typedOrigin: "corner of 5th and Main",
        filters: PlaceFilters.default.refined(.closer).refined(.cheaper).refined(.openNow))

    static func json(_ value: NearbySaved) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    /// If this fails, the coded shape changed: bump `NearbySaved.version`,
    /// then update the pinned forms and the version together.
    @Test func theEncodedFormIsPinned() throws {
        #expect(NearbySaved.version == 1)
        #expect(try Self.json(NearbySaved(typedOrigin: nil))
            == #"{"limit":10,"openNow":false,"radiusMeters":3000,"sort":"best_match"}"#)
        #expect(try Self.json(Self.typed)
            == #"{"limit":10,"openNow":true,"priceMax":2,"radiusMeters":1500,"sort":"distance","typedOrigin":"corner of 5th and Main"}"#)
    }

    /// Only the filters and the person's own text: no place, coordinate or
    /// provider content (docs/app-spec.md, 5).
    @Test func itHoldsOnlyFiltersAndTheTypedPlace() throws {
        let object = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(Self.typed)) as? [String: Any])
        #expect(Set(object.keys) == ["typedOrigin", "radiusMeters", "sort", "priceMax", "openNow", "limit"])
    }

    @Test(arguments: PlaceSort.allCases)
    func itRoundTrips(_ sort: PlaceSort) throws {
        let filters = PlaceFilters(radiusMeters: 1_200, sort: sort, priceMax: 3, openNow: true, limit: 7)
        let value = NearbySaved(typedOrigin: "94102", filters: filters)
        let back = try JSONDecoder().decode(NearbySaved.self, from: JSONEncoder().encode(value))
        #expect(back == value)
        #expect(back.filters == filters)
        #expect(back.origin == .typed("94102"))
        #expect(NearbySaved(typedOrigin: nil, filters: filters).origin == .currentLocation)
    }

    /// Bytes from a build with another sort still give filters in range.
    @Test func anUnknownSortIsTheDefault() throws {
        let data = Data(#"{"limit":10,"openNow":false,"radiusMeters":3000,"sort":"rating"}"#.utf8)
        let value = try JSONDecoder().decode(NearbySaved.self, from: data)
        #expect(value.filters == PlaceFilters.default)
    }
}
#endif
