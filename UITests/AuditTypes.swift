import TourAudit
import XCTest

/// The XCTest side of the audit policy, which lives in the TourAudit package
/// target (`Packages/WSIEKit/Sources/TourAudit`) keyed by type name so its
/// unit tests run without a simulator.
enum AuditTypes {
    /// Every `AuditPolicy.types` name and the type XCTest audits for it.
    static let byName: [String: XCUIAccessibilityAuditType] = [
        "contrast": .contrast,
        "elementDetection": .elementDetection,
        "hitRegion": .hitRegion,
        "sufficientElementDescription": .sufficientElementDescription,
        "dynamicType": .dynamicType,
        "textClipped": .textClipped,
        "trait": .trait,
    ]

    /// Reads `<name>.json` from the UI test bundle (XcodeGen copies non-source
    /// files under UITests/ in as resources).
    static func bundled(_ name: String) throws -> Data {
        guard let url = Bundle(for: ScreenshotTour.self).url(forResource: name, withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: "\(name).json"])
        }
        return try Data(contentsOf: url)
    }
}
