import Foundation
import StrictJSON
import Testing
@testable import DishCatalogue
@testable import DishEngine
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

    /// The merge wsie-sim runs refuses such a key before it merges, and
    /// takes an ASCII one.
    @Test func theConfigMergeRefusesAKeyOutsideASCII() throws {
        #expect(try EngineConfig.merged(withConfig: Data(#"{"epsilon": 0.25}"#.utf8)).epsilon == 0.25)
        for json in [#"{"epsilon\u200b": 0.1}"#, #"{"nu": 0.2, "slots": [{"\u212Ad": 1}]}"#] {
            do {
                _ = try EngineConfig.merged(withConfig: Data(json.utf8))
                Issue.record("merged \(json)")
            } catch let e as ConfigFileError {
                #expect(e.description.hasPrefix("config keys are ASCII: "), "\(e)")
            }
        }
    }
}
