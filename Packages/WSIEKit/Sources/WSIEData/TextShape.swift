import DishCatalogue
import StrictJSON

/// Checks on stored text (user text, place ids, catalogue ids), by scalar
/// and by the engine's pinned tables, never the runtime's Unicode data.
/// `isBlank` and `isLowerHexUUID` are public: services holds provider ids
/// and names to the first, and `InstallID` to the second.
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

    /// The text form of a UUID in lowercase: hex digits `0-9a-f` in groups
    /// of 8, 4, 4, 4 and 12, joined by `-`. The install id's one shape
    /// (`SettingsRepository.installId()`), checked here once for both the
    /// store and `InstallID` in WSIEServices. By byte, so no other script's
    /// digits or letter case pass.
    public static func isLowerHexUUID(_ text: String) -> Bool {
        let groups = text.utf8.split(separator: UInt8(ascii: "-"), omittingEmptySubsequences: false)
        return groups.map(\.count) == uuidGroupLengths && groups.allSatisfy { $0.allSatisfy(isLowercaseHexDigit) }
    }

    /// Digits per group in a UUID's text form (RFC 9562).
    private static let uuidGroupLengths = [8, 4, 4, 4, 12]

    private static func isLowercaseHexDigit(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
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
