import Foundation
import Testing
@testable import DishCatalogue
@testable import WSIESim

/// wsie-sim refuses a `--config` key outside ASCII at any depth, since its
/// merge keys values by canonically compared `String`s.
@Suite struct ConfigKeyTests {
    /// The first such key's scalars, compared scalar by scalar.
    func key(_ json: String) throws -> [Unicode.Scalar]? {
        try JSONValue.parse(Data(json.utf8)).firstNonASCIIKey.map { Array($0.unicodeScalars) }
    }

    @Test func aKeyOutsideASCIIIsFoundAtAnyDepth() throws {
        #expect(try key(#"{"epsilon": 0.1, "seasonMonths": {"winter": [1]}, "slots": [{"id": "x"}]}"#) == nil)
        #expect(try key(#"{"epsilon\u200b": 0.1}"#) == Array("epsilon\u{200B}".unicodeScalars))
        #expect(try key(#"{"seasonMonths": {"winte\u0301r": [1]}}"#) == Array("winte\u{0301}r".unicodeScalars))
        #expect(try key(#"{"slots": [{"id": "x"}, {"\u212Ad": 1}]}"#) == Array("\u{212A}d".unicodeScalars))
        // A value outside ASCII is not a key.
        #expect(try key(#"{"name": "caf\u00e9"}"#) == nil)
    }
}
