import DishCatalogue

/// Text the user typed (custom restriction entries, saved-meal notes) holds
/// U+0000. SQLite text binding stops at it, so the store could not give the
/// text back scalar for scalar; it refuses the text instead of cutting it.
public struct TextHoldsNull: Error, Hashable {
    public let text: String
}

/// A preset id that is not a catalogue id (`TextShape.isCatalogueId`).
public struct InvalidPresetId: Error, Hashable {
    public let id: String
}

/// The store's rules for text the user typed. The store keeps such text
/// scalar for scalar and leaves its meaning to the engine (engine-spec
/// "Custom free-text entries": the session keeps an entry as stored, and
/// `failedBy` names it). So nothing here trims, folds or normalizes, and
/// every comparison is the engine's: scalar by scalar (`ScalarText`), with
/// White_Space from the engine's pinned tables, never the runtime's Unicode
/// data. A leading U+FEFF, a zero-width space and decomposed accents all
/// come back as written. The hygiene check's source rule keeps the runtime
/// text calls out of WSIEData.
enum UserText {
    /// `value` unchanged, or nil when it is nil, empty or only White_Space
    /// (`TextShape.isBlank`). Throws `TextHoldsNull` when it holds U+0000.
    static func kept(_ value: String?) throws -> String? {
        guard let value, !TextShape.isBlank(value) else { return nil }
        if value.unicodeScalars.contains("\u{0}") { throw TextHoldsNull(text: value) }
        return value
    }

    /// Equal scalar for scalar. `String ==` would call canonically
    /// equivalent texts equal ("café" composed and decomposed).
    static func same(_ a: String, _ b: String) -> Bool {
        ScalarText(a) == ScalarText(b)
    }
}
