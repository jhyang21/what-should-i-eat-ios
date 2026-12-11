import XCTest

/// What the screenshot tour does with the findings of one accessibility
/// audit type. The policy is data in `AuditPolicy.types`, not a waiver per
/// finding (DesignDoc.md, section 9).
enum AuditRule {
    /// Every finding fails the tour.
    case failing
    /// Findings go to `<state>.reported.txt` in the tour artifact and never
    /// fail the tour.
    case reportOnly(AuditExemption)
    /// A finding fails, as under `.failing`, when it names no element or an
    /// element whose lines are capped in this configuration
    /// (`AuditPolicy.lineLimited`, at default text sizes; `.wsieLineLimit`
    /// lifts the cap at accessibility sizes), unless an `AuditWaivers.json`
    /// entry names it (`waivers` by identifier, `noElement` by state).
    /// Findings on any other text are reported, as under `.reportOnly`.
    case reportOnlyUnlessCapped(AuditExemption)

    /// Whether a finding fails the tour (before any waiver). `identifier`
    /// is the element's accessibility identifier, nil when the finding
    /// names no element.
    func fails(identifier: String?, accessibilitySize: Bool) -> Bool {
        switch self {
        case .failing:
            return true
        case .reportOnly:
            return false
        case .reportOnlyUnlessCapped:
            guard let identifier else { return true }
            return !accessibilitySize && AuditPolicy.lineLimited.contains(identifier)
        }
    }
}

/// Why an audit type does not fail the tour, what gates the same risk
/// instead, and when it goes back to failing.
struct AuditExemption {
    let reason: String
    /// The checks that fail instead of the audit.
    let gate: String
    let owner: String
    let removeWhen: String
    /// The Xcode whose audit showed the behavior in `reason`. The design lint
    /// fails when `.github/macos.env` names another XCODE_VERSION, until
    /// someone reruns the probe on it and updates this.
    let probedOnXcode: String
}

enum AuditPolicy {
    /// One audit call per type, in this order. A single `.all` call ran past
    /// XCTest's time limit ("Audit failed to complete in time") on
    /// gallery-places-02 in three of four configurations, retry included
    /// (screenshots run 48714540114); type by type, every call on that page
    /// ended in under 6 s in all four (run 48719310864).
    static let types: [(name: String, type: XCUIAccessibilityAuditType, rule: AuditRule)] = [
        ("contrast", .contrast, .reportOnly(AuditExemption(
            reason: """
                This audit samples pixels at a scroll position it picks, flags pairs we compute at \
                7 to 15:1, and its findings change between runs (screenshots runs 48708700729 and \
                48714540114).
                """,
            gate: """
                gen_tokens.py --check on every declared color pair (text 4.5:1, edges and marks 3:1); \
                the design lint fails a view that draws an undeclared pair.
                """,
            owner: "design module",
            removeWhen: """
                two consecutive tour runs whose contrast findings match each other and name no pair \
                above its threshold
                """,
            probedOnXcode: "27.2"
        ))),
        ("elementDetection", .elementDetection, .failing),
        ("hitRegion", .hitRegion, .failing),
        ("sufficientElementDescription", .sufficientElementDescription, .failing),
        ("dynamicType", .dynamicType, .failing),
        ("textClipped", .textClipped, .reportOnlyUnlessCapped(AuditExemption(
            reason: """
                The audit predicts clipping at larger sizes; the tour measures it. It flags uncapped \
                text that wraps in full at AX3 and fits its frame at default sizes (shaped widths \
                equal the frames). Probe in screenshots run 48734451280: the same eyebrow string is \
                flagged in any position, in the system font, and as its own element, and clears with \
                tracking or uppercase off, while other strings in the same style are not flagged. \
                Every element flagged in run 48723806209 has nonzero tracking, but most tracked text \
                is not flagged.
                """,
            gate: """
                the AX3 configuration of this tour; the design lint refusing .lineLimit, \
                .truncationMode and fixed heights on text containers; the PNG inspection listed in \
                the pull request body.
                """,
            owner: "design module",
            removeWhen: """
                a probe on a newer Xcode shows no finding on uncapped text that the PNGs show whole
                """,
            probedOnXcode: "27.2"
        ))),
        ("trait", .trait, .failing),
    ]

    /// Identifiers of the elements `.wsieLineLimit` caps at default text
    /// sizes: a copy of `WSIELineLimitID` in WSIEDesign, which the UI tests
    /// do not import. The design lint checks that the two match.
    static let lineLimited: Set<String> = ["place.row.meta", "place.row.name"]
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

/// One `noElement` entry of `AuditWaivers.json`: textClipped findings that
/// name no element, accepted on one state in one configuration only. A probe
/// traced them to `text`, which the PNGs show whole and never under the
/// pinned bar: the pinned layout makes the audit lose the element, and the
/// same text on a plain page is flagged with its element and reported. The
/// file also records the probe run, owner and Xcode; `scripts/lint_design.py`
/// checks every field. Every other no-element finding fails.
struct NoElementException: Decodable {
    /// A `TourState` name.
    let state: String
    let config: String
    /// The label the probe traced the findings to. The tour fails when no
    /// element on the state carries it.
    let text: String
    /// The most findings the state may have in the run; one more fails.
    let count: Int
}

enum AuditWaivers {
    struct File: Decodable {
        let waivers: [ClippedTextWaiver]
        let noElement: [NoElementException]
    }

    /// Reads the file from the UI test bundle (XcodeGen copies non-source
    /// files under UITests/ in as resources).
    static func load() throws -> File {
        guard let url = Bundle(for: ScreenshotTour.self).url(forResource: "AuditWaivers", withExtension: "json") else {
            XCTFail("AuditWaivers.json is missing from the UI test bundle")
            return File(waivers: [], noElement: [])
        }
        return try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
    }
}

/// Matches textClipped findings to waivers and `noElement` entries over one
/// tour run and counts the matches, so an entry that matched nothing can
/// fail the run.
final class AuditLedger {
    private let waivers: [ClippedTextWaiver]
    private var hits: [Int]
    private let noElement: [String: NoElementException]
    private var noElementHits: [String: Int] = [:]

    /// Keeps only the entries for this configuration.
    init(file: AuditWaivers.File, config: String) {
        self.waivers = file.waivers.filter { $0.configs.contains(config) }
        self.hits = Array(repeating: 0, count: self.waivers.count)
        // The lint refuses a second entry for one state and configuration.
        self.noElement = Dictionary(file.noElement.filter { $0.config == config }.map { ($0.state, $0) },
                                    uniquingKeysWith: { first, _ in first })
    }

    /// True when an entry names this textClipped finding: a waiver by the
    /// element's identifier, or, for a finding with no element (nil
    /// `identifier`), the state's `noElement` entry while it has room left.
    func waive(_ type: XCUIAccessibilityAuditType, identifier: String?, state: String) -> Bool {
        guard type == .textClipped else { return false }
        guard let identifier else {
            guard let entry = noElement[state], noElementHits[state, default: 0] < entry.count else { return false }
            noElementHits[state, default: 0] += 1
            return true
        }
        guard !identifier.isEmpty, let index = waivers.firstIndex(where: { $0.identifier == identifier }) else { return false }
        hits[index] += 1
        return true
    }

    /// The `noElement` entry for a state in this configuration.
    func noElementEntry(state: String) -> NoElementException? {
        noElement[state]
    }

    /// True when the state has a `noElement` entry here and no finding
    /// matched it.
    func noElementUnused(state: String) -> Bool {
        noElement[state] != nil && noElementHits[state, default: 0] == 0
    }

    /// Waivers for this configuration that matched no finding.
    var unused: [ClippedTextWaiver] {
        waivers.indices.filter { hits[$0] == 0 }.map { waivers[$0] }
    }
}
