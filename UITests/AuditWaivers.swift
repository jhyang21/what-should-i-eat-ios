import XCTest

/// One entry of `AuditWaivers.json`: an accessibility audit finding the
/// tour accepts, why, who owns it, and what removes it. The rule and the
/// fields are in DesignDoc.md, section 9; `scripts/lint_design.py` checks
/// every entry.
struct AuditWaiver: Decodable {
    /// An `AuditWaivers.auditNames` key, e.g. "contrast".
    let audit: String
    /// Tour state names, or ["*"] for every state.
    let states: [String]
    /// The element's label, or "none named" when the audit names no element.
    let element: String
    /// Tour configurations (large-light, ...); nil for all of them.
    let configs: [String]?
    let reason: String
    let owner: String
    let removeWhen: String

    func applies(to state: String, config: String) -> Bool {
        (states.contains(AuditWaivers.everyState) || states.contains(state))
            && (configs?.contains(config) ?? true)
    }
}

enum AuditWaivers {
    static let everyState = "*"
    static let noneNamed = "none named"

    /// The audit types the waiver file may name. Same names in the lint.
    static let auditNames: [(name: String, type: XCUIAccessibilityAuditType)] = [
        ("contrast", .contrast),
        ("elementDetection", .elementDetection),
        ("hitRegion", .hitRegion),
        ("sufficientElementDescription", .sufficientElementDescription),
        ("dynamicType", .dynamicType),
        ("textClipped", .textClipped),
        ("trait", .trait),
    ]

    static func name(of type: XCUIAccessibilityAuditType) -> String {
        auditNames.first { $0.type == type }?.name ?? "unknown(\(type.rawValue))"
    }

    private struct File: Decodable {
        let waivers: [AuditWaiver]
    }

    /// Reads the file from the UI test bundle (XcodeGen copies non-source
    /// files under UITests/ in as resources).
    static func load() throws -> [AuditWaiver] {
        guard let url = Bundle(for: ScreenshotTour.self).url(forResource: "AuditWaivers", withExtension: "json") else {
            XCTFail("AuditWaivers.json is missing from the UI test bundle")
            return []
        }
        return try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).waivers
    }
}

/// Matches audit findings to waivers over one tour run and counts the
/// matches, so a waiver that matched nothing can fail the run.
final class AuditLedger {
    private let waivers: [AuditWaiver]
    private let config: String
    private var hits: [Int]

    init(waivers: [AuditWaiver], config: String) {
        self.waivers = waivers
        self.config = config
        self.hits = Array(repeating: 0, count: waivers.count)
    }

    /// True when a waiver names this finding.
    func waive(audit type: XCUIAccessibilityAuditType, element label: String?, state: String) -> Bool {
        let audit = AuditWaivers.name(of: type)
        let element = label.flatMap { $0.isEmpty ? nil : $0 } ?? AuditWaivers.noneNamed
        guard let index = waivers.indices.first(where: {
            waivers[$0].audit == audit && waivers[$0].element == element && waivers[$0].applies(to: state, config: config)
        }) else { return false }
        hits[index] += 1
        return true
    }

    /// Waivers that apply to a visited state in this configuration but
    /// matched no finding.
    func unused(visited states: [String]) -> [AuditWaiver] {
        waivers.indices
            .filter { index in hits[index] == 0 && states.contains { waivers[index].applies(to: $0, config: config) } }
            .map { waivers[$0] }
    }
}
