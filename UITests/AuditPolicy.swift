import XCTest

/// What the screenshot tour does with the findings of one accessibility
/// audit type. The policy is data in `AuditPolicy.types`, not a waiver per
/// finding (DesignDoc.md, section 9).
enum AuditRule {
    /// Every finding fails the tour. The one exception: a textClipped
    /// finding that an `AuditWaivers.json` entry names.
    case failing
    /// Findings go to `<state>.reported.txt` in the tour artifact and never
    /// fail the tour.
    case reportOnly(reason: String, owner: String, removeWhen: String)

    var failsTour: Bool {
        if case .failing = self { return true }
        return false
    }
}

enum AuditPolicy {
    /// One audit call per type, in this order. A single `.all` call ran past
    /// XCTest's time limit ("Audit failed to complete in time") on
    /// gallery-places-02 in three of four configurations, retry included
    /// (screenshots run 48714540114); type by type, every call on that page
    /// ended in under 6 s in all four (run 48719310864).
    static let types: [(name: String, type: XCUIAccessibilityAuditType, rule: AuditRule)] = [
        ("contrast", .contrast, .reportOnly(
            reason: """
                Contrast is gated by our own math: gen_tokens.py checks every declared color pair \
                (text 4.5:1, edges and marks 3:1) and the design lint fails a view that draws an \
                undeclared pair. This audit samples pixels at a scroll position it picks, flags pairs \
                we compute at 7 to 15:1, and its findings change between runs (screenshots runs \
                48708700729 and 48714540114).
                """,
            owner: "design module",
            removeWhen: """
                two consecutive tour runs whose contrast findings match each other and name no pair \
                above its threshold
                """
        )),
        ("elementDetection", .elementDetection, .failing),
        ("hitRegion", .hitRegion, .failing),
        ("sufficientElementDescription", .sufficientElementDescription, .failing),
        ("dynamicType", .dynamicType, .failing),
        ("textClipped", .textClipped, .failing),
        ("trait", .trait, .failing),
    ]
}

/// One entry of `AuditWaivers.json`: a textClipped finding the tour accepts
/// on an element that truncates by design at default text sizes (a place
/// name past two lines). No other audit type can be waived, and no
/// accessibility text size: there nothing truncates. `scripts/lint_design.py`
/// checks every entry.
struct ClippedTextWaiver: Decodable {
    /// The element's accessibility identifier.
    let identifier: String
    /// Tour configurations at default text sizes (large-light, ...).
    let configs: [String]
    let reason: String
}

enum AuditWaivers {
    private struct File: Decodable {
        let waivers: [ClippedTextWaiver]
    }

    /// Reads the file from the UI test bundle (XcodeGen copies non-source
    /// files under UITests/ in as resources).
    static func load() throws -> [ClippedTextWaiver] {
        guard let url = Bundle(for: ScreenshotTour.self).url(forResource: "AuditWaivers", withExtension: "json") else {
            XCTFail("AuditWaivers.json is missing from the UI test bundle")
            return []
        }
        return try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).waivers
    }
}

/// Matches textClipped findings to waivers over one tour run and counts the
/// matches, so a waiver that matched nothing can fail the run.
final class AuditLedger {
    private let waivers: [ClippedTextWaiver]
    private var hits: [Int]

    /// Keeps only the waivers for this configuration.
    init(waivers: [ClippedTextWaiver], config: String) {
        self.waivers = waivers.filter { $0.configs.contains(config) }
        self.hits = Array(repeating: 0, count: self.waivers.count)
    }

    /// True when a waiver names this finding.
    func waive(_ type: XCUIAccessibilityAuditType, identifier: String?) -> Bool {
        guard type == .textClipped, let identifier, !identifier.isEmpty,
              let index = waivers.firstIndex(where: { $0.identifier == identifier }) else { return false }
        hits[index] += 1
        return true
    }

    /// Waivers for this configuration that matched no finding.
    var unused: [ClippedTextWaiver] {
        waivers.indices.filter { hits[$0] == 0 }.map { waivers[$0] }
    }
}
