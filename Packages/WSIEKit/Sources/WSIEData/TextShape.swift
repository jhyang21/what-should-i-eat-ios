import DishCatalogue

/// Checks on stored text (user text, place ids, catalogue ids), by scalar
/// and by the engine's pinned tables, never the runtime's Unicode data.
/// Only `isBlank` is public: services holds provider ids and names to it.
public enum TextShape {
    /// Equal scalar for scalar. `String ==` would call canonically
    /// equivalent texts equal ("café" composed and decomposed).
    static func same(_ a: String, _ b: String) -> Bool {
        ScalarText(a) == ScalarText(b)
    }

    /// Empty, or every scalar White_Space (the engine's pinned table).
    public static func isBlank(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy(UnicodeText.isWhiteSpace)
    }

    /// Not empty, and only a-z, 0-9, "-" and "_": the alphabet of every
    /// catalogue id (the lint's slug and snake_case rules, both ASCII).
    /// `TextShapeTests` checks every id in the bundled catalogue against
    /// it.
    static func isCatalogueId(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_"
        }
    }
}
