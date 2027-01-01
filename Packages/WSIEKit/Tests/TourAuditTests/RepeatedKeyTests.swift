import Foundation
import StrictJSON
import Testing
@testable import TourAudit

/// The tour's files, each with its reader and the smallest content it takes.
enum TourFile: CaseIterable {
    case waivers, components, baseline, weights, storeShots

    var pair: String {
        switch self {
        case .waivers: #""waivers": []"#
        case .components: #""components": []"#
        case .baseline: #""findings": []"#
        case .weights: #""configs": {}"#
        case .storeShots: #""shots": []"#
        }
    }

    func read(_ json: String) throws {
        let data = Data(json.utf8)
        switch self {
        case .waivers: _ = try AuditFiles.waivers(from: data)
        case .components: _ = try AuditFiles.components(from: data)
        case .baseline: _ = try AuditFiles.baseline(from: data)
        case .weights: _ = try TourWeights.decode(data)
        case .storeShots: _ = try StoreShots.decode(data)
        }
    }
}

@Test(arguments: TourFile.allCases)
func aRepeatedKeyInATourFileFailsTheRead(file: TourFile) {
    #expect(throws: Never.self) { try file.read("{\(file.pair)}") }
    #expect(throws: JSONValue.ParseError.self) { try file.read("{\(file.pair), \(file.pair)}") }
}
