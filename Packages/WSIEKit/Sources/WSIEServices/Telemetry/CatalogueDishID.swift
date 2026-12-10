import Foundation

/// A dish ID the catalogue knows: the only dish value a `TelemetryEvent`
/// takes. `KnownDishIDs` is the only way to make one, so a ZIP code, a
/// place slug or a search term cannot reach `wsie_event`, even when it
/// looks like an ID.
///
/// DishCatalogue has no dish ID type (`Dish.id` is a `String`). Owner:
/// services; the engine merge wires it. Removal condition: when DishCatalogue
/// gets its own ID type, `TelemetryEvent` takes that type and this one and
/// `KnownDishIDs` go; until then the composition root builds `KnownDishIDs`
/// from the loaded catalogue's dish IDs.
public struct CatalogueDishID: Sendable, Hashable {
    public let value: String

    /// Unchecked; only `KnownDishIDs` and `restored(_:)` call it.
    fileprivate init(unchecked value: String) {
        self.value = value
    }

    /// The server's `DISH_ID_PATTERN`.
    static func hasServerShape(_ value: String) -> Bool {
        value.wholeMatch(of: /[a-z0-9-]{1,48}/) != nil
    }

    /// An ID read back from the telemetry queue this client wrote. It held
    /// a known ID when stored; only its shape can be checked here, and the
    /// server checks the rest against its own list.
    static func restored(_ value: String) -> CatalogueDishID? {
        hasServerShape(value) ? CatalogueDishID(unchecked: value) : nil
    }
}

/// The catalogue's dish IDs, injected by the composition root.
public struct KnownDishIDs: Sendable {
    private let ids: Set<String>

    /// IDs the server would refuse by shape are left out.
    public init(_ ids: some Sequence<String>) {
        self.ids = Set(ids.filter(CatalogueDishID.hasServerShape))
    }

    /// The ID, or nil when the catalogue has no such dish.
    public func id(_ raw: String) -> CatalogueDishID? {
        ids.contains(raw) ? CatalogueDishID(unchecked: raw) : nil
    }
}
