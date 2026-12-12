import Foundation
import Testing
@testable import TourAudit

private let waiver = ClippedTextWaiver(identifier: "place.row.name", configs: ["large-light"], reason: "r")

private func ledger(
    config: String = "large-light",
    accessibilitySize: Bool = false,
    waivers: [ClippedTextWaiver] = [waiver],
    baseline: [BaselineFinding] = [],
    timeouts: [AuditTimeout] = []
) -> AuditLedger {
    AuditLedger(config: config, accessibilitySize: accessibilitySize, waivers: waivers, baseline: baseline,
                timeouts: timeouts)
}

private func entry(state: String = "gallery-places", type: String = "contrast", key: String,
                   configs: [String] = ["large-light"]) -> BaselineFinding {
    BaselineFinding(state: state, type: type, key: key, configs: configs)
}

private func failed(_ verdict: AuditVerdict) -> Bool {
    if case .fails = verdict { return true }
    return false
}

// MARK: - Policy

@Test func policyNamesEveryAuditTypeOnce() {
    #expect(AuditPolicy.typeNames == [
        "contrast", "elementDetection", "hitRegion", "sufficientElementDescription", "dynamicType", "textClipped",
        "trait",
    ])
}

@Test func onlyContrastAndClippedTextAreRatcheted() {
    let ratcheted = AuditPolicy.types.filter { $0.rule != .failing }.map(\.name)
    #expect(ratcheted == ["contrast", "textClipped"])
    if case .ratchetedUnlessCapped = AuditPolicy.rule(for: "textClipped") {} else {
        Issue.record("textClipped must fail on capped text")
    }
}

@Test func everyTimeoutNamesAPolicyTypeAndAConfig() {
    for timeout in AuditPolicy.timeouts {
        #expect(AuditPolicy.typeNames.contains(timeout.type), "\(timeout.type)")
        #expect(!timeout.configs.isEmpty)
    }
}

@Test func xcodeMismatchNamesEveryStaleProbe() {
    #expect(AuditPolicy.xcodeProblems(running: "27.2").isEmpty)
    let problems = AuditPolicy.xcodeProblems(running: "26.4")
    let exemptions = AuditPolicy.types.filter { $0.rule.exemption != nil }.count
    #expect(exemptions > 0 && !AuditPolicy.timeouts.isEmpty)
    // One line for each exemption and each timeout.
    #expect(problems.count == exemptions + AuditPolicy.timeouts.count)
    #expect(problems.allSatisfy { $0.contains("26.4") })
}

// MARK: - Failing types

@Test func failingTypeFailsEveryFinding() {
    let audit = ledger(baseline: [entry(type: "trait", key: "x")])
    #expect(failed(audit.judge(AuditFinding(type: "trait", identifier: "", label: "x"), state: "gallery-places")))
}

@Test func unknownTypeFails() {
    #expect(failed(ledger().judge(AuditFinding(type: "colorBlind", identifier: "", label: "x"), state: "s")))
}

@Test func findingWithNoElementFailsUnderEveryRule() {
    let audit = ledger(baseline: [entry(key: "")])
    for type in AuditPolicy.typeNames {
        #expect(failed(audit.judge(AuditFinding(type: type), state: "gallery-places")), "\(type)")
    }
}

// MARK: - Waivers

@Test func cappedTextNeedsAWaiver() {
    let finding = AuditFinding(type: "textClipped", identifier: "place.row.meta", label: "0.3 miles")
    #expect(failed(ledger().judge(finding, state: "gallery-places")))
    // A baseline entry does not stand in for a waiver on capped text.
    let audit = ledger(baseline: [entry(type: "textClipped", key: "place.row.meta")])
    #expect(failed(audit.judge(finding, state: "gallery-places")))
}

@Test func waiverCountsItsMatches() {
    let audit = ledger()
    #expect(audit.unusedWaivers == [waiver])
    let finding = AuditFinding(type: "textClipped", identifier: "place.row.name", label: "Lotus Thai")
    #expect(audit.judge(finding, state: "gallery-places") == .reported("waived"))
    #expect(audit.unusedWaivers.isEmpty)
}

@Test func waiverAppliesOnlyToItsConfigsAndToClippedText() {
    let finding = AuditFinding(type: "textClipped", identifier: "place.row.name", label: "Lotus Thai")
    #expect(failed(ledger(config: "large-dark").judge(finding, state: "gallery-places")))
    #expect(ledger(config: "large-dark").unusedWaivers.isEmpty)
    let contrast = AuditFinding(type: "contrast", identifier: "place.row.name", label: "Lotus Thai")
    let audit = ledger()
    #expect(failed(audit.judge(contrast, state: "gallery-places")))
    #expect(audit.unusedWaivers == [waiver])
}

@Test func capsLiftAtAccessibilitySizes() {
    // At AX sizes capped text wraps in full, so its findings are ratcheted
    // like any other text, and waivers do not apply.
    let finding = AuditFinding(type: "textClipped", identifier: "place.row.name", label: "Lotus Thai")
    let audit = ledger(config: "small-ax3", accessibilitySize: true,
                       baseline: [entry(type: "textClipped", key: "place.row.name", configs: ["small-ax3"])])
    #expect(audit.judge(finding, state: "gallery-places") == .reported("in the baseline"))
    #expect(failed(ledger(config: "small-ax3", accessibilitySize: true).judge(finding, state: "gallery-places")))
}

// MARK: - Baseline

@Test func baselineFindingIsReportedAndNewOneFails() {
    let audit = ledger(baseline: [entry(key: "finding places")])
    let known = AuditFinding(type: "contrast", identifier: "", label: "Finding  Places")
    #expect(audit.judge(known, state: "gallery-places") == .reported("in the baseline"))
    let new = AuditFinding(type: "contrast", identifier: "", label: "Lotus Thai")
    #expect(failed(audit.judge(new, state: "gallery-places")))
}

@Test func findingCutByTheScreenEdgeIsReportedAndNotObserved() {
    let audit = ledger()
    let cut = AuditFinding(type: "contrast", identifier: "", label: "Colors and placemats", cutByScreenEdge: true)
    #expect(!failed(audit.judge(cut, state: "gallery-index")))
    #expect(audit.observed.isEmpty)
    // Capped text still needs its waiver, cut or not.
    let capped = AuditFinding(type: "textClipped", identifier: "place.row.meta", label: "x", cutByScreenEdge: true)
    #expect(failed(audit.judge(capped, state: "gallery-places")))
    // Failing types fail whether cut or not.
    let trait = AuditFinding(type: "trait", identifier: "", label: "x", cutByScreenEdge: true)
    #expect(failed(audit.judge(trait, state: "gallery-places")))
}

/// The memberwise initializers: `CGRect(x:y:width:height:)` is a CoreGraphics
/// addition this Foundation-only target does not see on Apple platforms (CI
/// run 48902027779).
private func rect(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> CGRect {
    CGRect(origin: CGPoint(x: x, y: y), size: CGSize(width: width, height: height))
}

@Test func cutMeansPartlyOutsideTheClearPartOfTheScreen() {
    // Below a 63 pt status bar strip on a 390 x 844 screen.
    let clear = rect(0, 63, 390, 781)
    #expect(!AuditFinding.isCut(rect(24, 63, 342, 100), visible: clear))
    #expect(!AuditFinding.isCut(rect(24, 744, 342, 100), visible: clear))
    // Under the status bar, though inside the window (run 48915843364).
    #expect(AuditFinding.isCut(rect(73, 17, 134, 35), visible: clear))
    #expect(AuditFinding.isCut(rect(24, -78, 342, 100), visible: clear))
    #expect(AuditFinding.isCut(rect(24, 777, 342, 128), visible: clear))
    #expect(AuditFinding.isCut(rect(-1, 100, 342, 100), visible: clear))
    #expect(AuditFinding.isCut(rect(49, 100, 342, 100), visible: clear))
    // Taller than the clear part: never whole on any screen, so judged.
    #expect(!AuditFinding.isCut(rect(24, 0, 342, 800), visible: clear))
}

@Test func clearTopHeadingMustBeFirstBelowTheStatusBar() {
    // The small phone right after launch: the heading's top at 63 pt.
    let above = { (frame: CGRect) in ClearTop.sitsAbove(frame, headingTop: 63, windowTop: 0) }
    #expect(!above(rect(24, 63, 286, 120)))
    #expect(!above(rect(24, 62.9, 286, 120)))
    #expect(!above(rect(24, 191, 342, 49)))
    #expect(above(rect(0, 0, 390, 107)))
    #expect(above(rect(24, 20, 342, 30)))
    #expect(!above(rect(24, -120, 342, 49)))
    #expect(!above(rect(24, 20, 342, 0)))
    #expect(!above(rect(24, 20, 0, 30)))
}

@Test func clearTopMovesOnlyByMoreThanFloatNoise() {
    #expect(!ClearTop.moved(77.99999999999989, 78))
    #expect(ClearTop.moved(78, 79))
    #expect(ClearTop.moved(79, 78))
}

@Test func baselineIsKeyedByStateTypeAndConfig() {
    let audit = ledger(baseline: [entry(key: "finding places")])
    let finding = AuditFinding(type: "contrast", identifier: "", label: "Finding places")
    #expect(failed(audit.judge(finding, state: "gallery-buttons")))
    #expect(failed(audit.judge(AuditFinding(type: "textClipped", identifier: "", label: "Finding places"),
                               state: "gallery-places")))
    #expect(failed(ledger(config: "large-dark", baseline: [entry(key: "finding places")])
        .judge(finding, state: "gallery-places")))
}

@Test func missingBaselineEntryIsStale() {
    let audit = ledger(baseline: [entry(key: "finding places"), entry(key: "lotus thai")])
    _ = audit.judge(AuditFinding(type: "contrast", identifier: "", label: "Finding places"), state: "gallery-places")
    let stale = audit.stale(state: "gallery-places")
    #expect(stale.count == 1)
    #expect(stale.first?.contains("'lotus thai'") == true)
    // Another state's entries are not judged on this one.
    #expect(audit.stale(state: "gallery-buttons").isEmpty)
}

@Test func entriesForOtherConfigsAreNeverStale() {
    let audit = ledger(baseline: [entry(key: "lotus thai", configs: ["large-dark"])])
    #expect(audit.stale(state: "gallery-places").isEmpty)
}

@Test func callThatDidNotRunSkipsTheStaleCheck() {
    let timeout = AuditTimeout(state: "gallery-places", type: "contrast", configs: ["large-light"], reason: "r",
                               owner: "o", removeWhen: "w", probedOnXcode: "27.2")
    let audit = ledger(baseline: [entry(key: "lotus thai")], timeouts: [timeout])
    #expect(audit.didNotRun(type: "contrast", state: "gallery-places") == .reported("allowed by an AuditPolicy timeout"))
    #expect(audit.stale(state: "gallery-places").isEmpty)
}

@Test func callThatDidNotRunFailsWithoutATimeout() {
    let timeout = AuditTimeout(state: "gallery-places", type: "contrast", configs: ["large-dark"], reason: "r",
                               owner: "o", removeWhen: "w", probedOnXcode: "27.2")
    let audit = ledger(timeouts: [timeout])
    #expect(failed(audit.didNotRun(type: "contrast", state: "gallery-places")))
    #expect(failed(audit.didNotRun(type: "trait", state: "gallery-places")))
    #expect(failed(ledger(config: "large-dark", timeouts: [timeout]).didNotRun(type: "trait", state: "gallery-places")))
}

@Test func observedFindingsFormABaseline() {
    let audit = ledger()
    for label in ["Lotus Thai", "lotus thai", "Apple Maps"] {
        _ = audit.judge(AuditFinding(type: "contrast", identifier: "", label: label), state: "gallery-places")
    }
    _ = audit.judge(AuditFinding(type: "textClipped", identifier: "place.row.name", label: "x"), state: "gallery-places")
    _ = audit.judge(AuditFinding(type: "trait", identifier: "", label: "y"), state: "gallery-places")
    #expect(audit.observed == [entry(key: "apple maps"), entry(key: "lotus thai")])
}

// MARK: - Files

@Test func keyPrefersTheIdentifier() {
    #expect(AuditBaseline.key(identifier: "place.row.name", label: "Lotus Thai") == "place.row.name")
    #expect(AuditBaseline.key(identifier: "", label: " foodLayer at\n0.20 s ") == "foodlayer at 0.20 s")
}

@Test func baselineRoundTrips() throws {
    let findings = [entry(key: "lotus thai")]
    #expect(try AuditFiles.baseline(from: AuditFiles.encode(findings)) == findings)
}

/// The repository root, from this file's path.
private let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

@Test func shippedFilesDecode() throws {
    let uiTests = root.appendingPathComponent("UITests")
    let waivers = try AuditFiles.waivers(from: Data(contentsOf: uiTests.appendingPathComponent("AuditWaivers.json")))
    #expect(!waivers.isEmpty)
    _ = try AuditFiles.baseline(from: Data(contentsOf: uiTests.appendingPathComponent("AuditBaseline.json")))
}
