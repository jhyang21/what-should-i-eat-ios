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

private func key(_ label: String, element: String = "staticText", identifier: String = "") -> AuditElementKey {
    AuditElementKey(element: element, identifier: identifier, label: label)
}

private func finding(_ type: String, _ label: String, element: String = "staticText",
                     identifier: String = "", measuredWhole: Bool = true) -> AuditFinding {
    AuditFinding(type: type, element: key(label, element: element, identifier: identifier),
                 measuredWhole: measuredWhole)
}

private func entry(state: String = "gallery-places", type: String = "contrast", _ label: String,
                   identifier: String = "", configs: [String] = ["large-light"], reason: String = "r") -> BaselineFinding {
    BaselineFinding(state: state, type: type, key: key(label, identifier: identifier), configs: configs, reason: reason)
}

/// Judges `finding` on a screen that shows its element whole.
private func judgeWhole(_ audit: AuditLedger, _ finding: AuditFinding, state: String = "gallery-places") -> AuditVerdict {
    audit.showScreen(whole: finding.element.map { [$0] } ?? [])
    return audit.judge(finding, state: state)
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
    if case .ratchetedUnlessCapped = AuditPolicy.types.first(where: { $0.name == "textClipped" })?.rule {} else {
        Issue.record("textClipped must fail on capped text")
    }
}

@Test func onlyContrastIsJudgedWhereMeasured() {
    #expect(AuditPolicy.types.filter(\.judgedWhereMeasured).map(\.name) == ["contrast"])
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
    let audit = ledger(baseline: [entry(type: "trait", "x")])
    #expect(failed(judgeWhole(audit, finding("trait", "x"))))
    // Whole or not.
    audit.showScreen(whole: [])
    #expect(failed(audit.judge(finding("trait", "x"), state: "gallery-places")))
}

@Test func unknownTypeFails() {
    #expect(failed(judgeWhole(ledger(), finding("colorBlind", "x"), state: "s")))
}

@Test func findingWithNoElementFailsUnderEveryRule() {
    let audit = ledger(baseline: [entry("")])
    for type in AuditPolicy.typeNames {
        #expect(failed(judgeWhole(audit, AuditFinding(type: type))), "\(type)")
    }
}

// MARK: - Waivers

@Test func cappedTextNeedsAWaiver() {
    let capped = finding("textClipped", "0.3 miles", identifier: "place.row.meta")
    #expect(failed(judgeWhole(ledger(), capped)))
    // A baseline entry does not stand in for a waiver on capped text.
    let audit = ledger(baseline: [entry(type: "textClipped", "0.3 miles", identifier: "place.row.meta")])
    #expect(failed(judgeWhole(audit, capped)))
    // Nor does a screen that cuts the element.
    audit.showScreen(whole: [])
    #expect(failed(audit.judge(capped, state: "gallery-places")))
}

@Test func waiverCountsItsMatches() {
    let audit = ledger()
    #expect(audit.unusedWaivers == [waiver])
    #expect(judgeWhole(audit, finding("textClipped", "Lotus Thai", identifier: "place.row.name")) == .reported("waived"))
    #expect(audit.unusedWaivers.isEmpty)
}

@Test func waiverAppliesOnlyToItsConfigsAndToClippedText() {
    let name = finding("textClipped", "Lotus Thai", identifier: "place.row.name")
    #expect(failed(judgeWhole(ledger(config: "large-dark"), name)))
    #expect(ledger(config: "large-dark").unusedWaivers.isEmpty)
    let audit = ledger()
    #expect(failed(judgeWhole(audit, finding("contrast", "Lotus Thai", identifier: "place.row.name"))))
    #expect(audit.unusedWaivers == [waiver])
}

@Test func capsLiftAtAccessibilitySizes() {
    // At AX sizes capped text wraps in full, so its findings are ratcheted
    // like any other text, and waivers do not apply.
    let name = finding("textClipped", "Lotus Thai", identifier: "place.row.name")
    let audit = ledger(config: "small-ax3", accessibilitySize: true,
                       baseline: [entry(type: "textClipped", "lotus thai", identifier: "place.row.name", configs: ["small-ax3"])])
    #expect(judgeWhole(audit, name) == .reported("in the baseline"))
    #expect(failed(judgeWhole(ledger(config: "small-ax3", accessibilitySize: true), name)))
}

// MARK: - Baseline

@Test func baselineFindingIsReportedAndNewOneFails() {
    let audit = ledger(baseline: [entry("finding places")])
    #expect(judgeWhole(audit, finding("contrast", "Finding  Places")) == .reported("in the baseline"))
    #expect(failed(judgeWhole(audit, finding("contrast", "Lotus Thai"))))
}

@Test func keyNamesTypeIdentifierAndLabel() {
    // The map pin "1" and the row badge "1" (blind review of PR 3, M1).
    let audit = ledger(baseline: [entry("1", identifier: "map.pin")])
    #expect(judgeWhole(audit, finding("contrast", "1", identifier: "map.pin")) == .reported("in the baseline"))
    #expect(failed(judgeWhole(audit, finding("contrast", "1", identifier: "place.row.number"))))
    #expect(failed(judgeWhole(audit, finding("contrast", "1"))))
    #expect(failed(judgeWhole(audit, finding("contrast", "1", element: "button", identifier: "map.pin"))))
    // An identifier does not stand for every label it carries.
    let names = ledger(baseline: [entry("lotus thai", identifier: "place.row.name")])
    #expect(failed(judgeWhole(names, finding("contrast", "Siam Street", identifier: "place.row.name"))))
}

@Test func baselineIsKeyedByStateTypeAndConfig() {
    let audit = ledger(baseline: [entry("finding places")])
    #expect(failed(judgeWhole(audit, finding("contrast", "Finding places"), state: "gallery-buttons")))
    #expect(failed(judgeWhole(audit, finding("textClipped", "Finding places"))))
    #expect(failed(judgeWhole(ledger(config: "large-dark", baseline: [entry("finding places")]),
                              finding("contrast", "Finding places"))))
}

// MARK: - Screens that do not show the element whole

@Test func findingOnACutElementIsOwedAndAWholeScreenPaysIt() {
    let audit = ledger()
    let lotus = finding("textClipped", "Lotus Thai")
    audit.showScreen(whole: [])
    #expect(!failed(audit.judge(lotus, state: "gallery-places")))
    audit.didRun(type: "textClipped", state: "gallery-places")
    #expect(audit.observed.isEmpty)
    // The next screen shows it whole and the audit passes it there.
    audit.showScreen(whole: [key("Lotus Thai")])
    audit.didRun(type: "textClipped", state: "gallery-places")
    #expect(audit.finish(state: "gallery-places").isEmpty)
    #expect(audit.observed.isEmpty)
}

@Test func anEarlierWholeScreenPaysTooAndOwingDoesNotCarryAcrossScreens() {
    let audit = ledger()
    audit.showScreen(whole: [key("Lotus Thai")])
    audit.didRun(type: "contrast", state: "gallery-places")
    audit.showScreen(whole: [])
    #expect(!failed(audit.judge(finding("contrast", "Lotus Thai"), state: "gallery-places")))
    audit.didRun(type: "contrast", state: "gallery-places")
    #expect(audit.finish(state: "gallery-places").isEmpty)
}

@Test func findingNeverShownWholeGoesThroughTheBaseline() {
    // gallery-longPlaces at AX3: the same name flagged under the status bar
    // on screens 05 to 23 (blind review of PR 3, H1).
    let name = finding("textClipped", "Siam Street", identifier: "place.row.name")
    let ax3 = entry(type: "textClipped", "siam street", identifier: "place.row.name", configs: ["small-ax3"])
    for baseline in [[], [ax3]] {
        let audit = ledger(config: "small-ax3", accessibilitySize: true, baseline: baseline)
        for _ in 1...3 {
            audit.showScreen(whole: [key("Other")])
            _ = audit.judge(name, state: "gallery-places")
            audit.didRun(type: "textClipped", state: "gallery-places")
        }
        let problems = audit.finish(state: "gallery-places")
        if baseline.isEmpty {
            #expect(problems.count == 1)
            #expect(problems.first?.contains("never whole") == true)
            #expect(problems.first?.contains("new") == true)
        } else {
            // Listed: accepted, and the entry is not stale.
            #expect(problems.isEmpty)
            #expect(audit.observed == [entry(type: "textClipped", "siam street", identifier: "place.row.name",
                                             configs: ["small-ax3"], reason: "")])
        }
    }
}

@Test func contrastMeasuredOutsideTheClearPartIsOwed() {
    // small-default gallery-longPlaces-02: 'Lotus Thai' whole before the
    // audit, measured at y 2.7 under the clock (screenshots run 49000989956).
    let under = finding("contrast", "Lotus Thai", measuredWhole: false)
    let paid = ledger()
    #expect(!failed(judgeWhole(paid, under)))
    paid.didRun(type: "contrast", state: "gallery-places")
    #expect(paid.finish(state: "gallery-places").isEmpty)
    #expect(paid.observed.isEmpty)
    // Shown whole, but the call broke off after the finding, so the screen
    // does not pay it.
    let timeout = AuditTimeout(state: "gallery-places", type: "contrast", configs: ["large-light"], reason: "r",
                               owner: "o", removeWhen: "w", probedOnXcode: "27.2")
    let brokeOff = ledger(timeouts: [timeout])
    #expect(!failed(judgeWhole(brokeOff, under)))
    _ = brokeOff.didNotRun(type: "contrast", state: "gallery-places")
    #expect(brokeOff.finish(state: "gallery-places").count == 1)
    // Measured whole: judged on the spot.
    #expect(failed(judgeWhole(ledger(), finding("contrast", "Lotus Thai"))))
    // Clipped text does not depend on what is behind it: judged wherever measured.
    #expect(failed(judgeWhole(ledger(), finding("textClipped", "Lotus Thai", measuredWhole: false))))
}

@Test func onlyAWholeScreenWhereTheSameCallRanPays() {
    let timeout = AuditTimeout(state: "gallery-places", type: "contrast", configs: ["large-light"], reason: "r",
                               owner: "o", removeWhen: "w", probedOnXcode: "27.2")
    let lotus = key("Lotus Thai")
    // The whole screen's contrast call did not run.
    let notRun = ledger(timeouts: [timeout])
    notRun.showScreen(whole: [])
    _ = notRun.judge(finding("contrast", "Lotus Thai"), state: "gallery-places")
    notRun.didRun(type: "contrast", state: "gallery-places")
    notRun.showScreen(whole: [lotus])
    _ = notRun.didNotRun(type: "contrast", state: "gallery-places")
    #expect(notRun.finish(state: "gallery-places").count == 1)
    // The whole screen ran another type.
    let otherType = ledger()
    otherType.showScreen(whole: [])
    _ = otherType.judge(finding("contrast", "Lotus Thai"), state: "gallery-places")
    otherType.showScreen(whole: [lotus])
    otherType.didRun(type: "textClipped", state: "gallery-places")
    #expect(otherType.finish(state: "gallery-places").count == 1)
    // The whole screen belongs to another state.
    let otherState = ledger()
    otherState.showScreen(whole: [])
    _ = otherState.judge(finding("contrast", "Lotus Thai"), state: "gallery-places")
    otherState.showScreen(whole: [lotus])
    otherState.didRun(type: "contrast", state: "gallery-map")
    #expect(otherState.finish(state: "gallery-places").count == 1)
    #expect(otherState.finish(state: "gallery-map").isEmpty)
}

/// The memberwise initializers: `CGRect(x:y:width:height:)` is a CoreGraphics
/// addition this Foundation-only target does not see on Apple platforms (CI
/// run 48902027779).
private func rect(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> CGRect {
    CGRect(origin: CGPoint(x: x, y: y), size: CGSize(width: width, height: height))
}

/// CGRect's `==` comes from CoreGraphics, which this Foundation-only target
/// does not import on Apple platforms (CI run 49000989862).
private func same(_ a: CGRect, _ b: CGRect) -> Bool {
    a.origin.x == b.origin.x && a.origin.y == b.origin.y
        && a.size.width == b.size.width && a.size.height == b.size.height
}

@Test func wholeMeansInsideTheClearPartOfTheScreen() {
    // Below a 63 pt status bar strip on a 390 x 844 screen.
    let clear = rect(0, 63, 390, 781)
    let whole = { (frame: CGRect) in AuditFinding.showsWhole(frame, in: clear) }
    #expect(whole(rect(24, 63, 342, 100)))
    #expect(whole(rect(24, 744, 342, 100)))
    #expect(whole(rect(0, 63, 390, 781)))
    // Under the status bar, though inside the window (run 48915843364).
    #expect(!whole(rect(73, 17, 134, 35)))
    #expect(!whole(rect(24, 42.33, 213, 305)))
    #expect(!whole(rect(24, -78, 342, 100)))
    #expect(!whole(rect(24, 777, 342, 128)))
    #expect(!whole(rect(-1, 100, 342, 100)))
    #expect(!whole(rect(49, 100, 342, 100)))
    // Off screen, or empty.
    #expect(!whole(rect(24, 900, 342, 100)))
    #expect(!whole(rect(24, -200, 342, 100)))
    #expect(!whole(rect(400, 100, 30, 30)))
    #expect(!whole(rect(24, 100, 0, 30)))
    #expect(!whole(rect(24, 100, 30, 0)))
    // Taller than the clear part: never more whole, so judged where it shows.
    #expect(whole(rect(24, 0, 342, 800)))
    #expect(!whole(rect(24, 850, 342, 900)))
}

@Test func clearPartEndsAtThePinnedBar() {
    let clear = rect(0, 63, 390, 781)
    #expect(same(AuditFinding.clearPart(clear, above: nil), clear))
    // gallery-dish on the small phone: the bar's top at 724.
    let open = AuditFinding.clearPart(clear, above: rect(0, 724, 390, 86))
    #expect(same(open, rect(0, 63, 390, 661)))
    // A dish name under the bar is not whole above it.
    #expect(!AuditFinding.showsWhole(rect(161, 790.67, 68, 18), in: open))
    #expect(AuditFinding.showsWhole(rect(161, 600, 68, 18), in: open))
    // A bar above the clear top leaves nothing; one below the screen, all.
    #expect(AuditFinding.clearPart(clear, above: rect(0, 20, 390, 86)).size.height == 0)
    #expect(same(AuditFinding.clearPart(clear, above: rect(0, 900, 390, 86)), clear))
}

@Test func onlyTheBarsOwnElementsShowWholeInsideIt() {
    // gallery-dish on the small phone: the bar from 724 to 810.
    let button = key("I'm having this", element: "button")
    let screen = AuditScreen(clear: rect(0, 63, 390, 781), bar: rect(0, 724, 390, 86), barElements: [button])
    #expect(screen.showsWhole(rect(24, 740, 342, 50), key: button))
    #expect(screen.showsWhole(rect(161, 600, 68, 18), key: key("Pad kra pao")))
    // A dish name the audit scrolled under the opaque bar is covered there,
    // so a contrast finding on it is owed, not judged.
    #expect(!screen.showsWhole(rect(161, 760, 68, 18), key: key("Pad kra pao")))
    // The bar's own button outside the bar is not whole either.
    #expect(!screen.showsWhole(rect(24, 900, 342, 50), key: button))
    // Without a bar, nothing is the bar's.
    let open = AuditScreen(clear: rect(0, 63, 390, 781), bar: nil, barElements: [button])
    #expect(open.showsWhole(rect(24, 740, 342, 50), key: button))
    #expect(!open.showsWhole(rect(24, 20, 342, 50), key: button))
}

@Test func clearTopHeadingMustBeFirstBelowTheStatusBar() {
    // The small phone right after launch: the heading at 63 pt.
    let heading = rect(24, 63, 286, 120)
    let above = { (frame: CGRect) in
        ClearTop.sitsAbove(frame, heading: heading, windowTop: 0, isOther: false, label: "", identifier: "")
    }
    #expect(!above(heading))
    #expect(!above(rect(24, 62.9, 286, 120)))
    // Containers hold the heading, whatever their type.
    #expect(!above(rect(0, 0, 390, 844)))
    #expect(!above(rect(16, 40, 302, 200)))
    // A bar that starts above and only overlaps the heading does not hold it.
    #expect(above(rect(0, 0, 390, 107)))
    #expect(above(rect(0, 0, 200, 844)))
    #expect(!above(rect(24, 191, 342, 49)))
    #expect(above(rect(24, 20, 342, 30)))
    #expect(!above(rect(24, -120, 342, 49)))
    #expect(!above(rect(24, 20, 342, 0)))
    #expect(!above(rect(24, 20, 0, 30)))
}

@Test func clearTopIgnoresOnlyUnnamedOrThinOtherElements() {
    // The large phone's index in run 49052112064: the heading at 78 pt.
    let heading = rect(24, 78, 263.3, 36)
    let above = { (frame: CGRect, isOther: Bool, label: String, identifier: String) in
        ClearTop.sitsAbove(frame, heading: heading, windowTop: 0, isOther: isOther, label: label, identifier: identifier)
    }
    let scrollBar = "Vertical scroll bar, 2 pages"
    // The status-bar backdrop: an Other with no label and no identifier.
    let backdrop = rect(0, 0, 440, 62)
    #expect(!above(backdrop, true, "", ""))
    // The same frame with a label or an identifier counts: SwiftUI shows a
    // bar whose children are combined as one labelled Other.
    #expect(above(backdrop, true, "Filters", ""))
    #expect(above(backdrop, true, "", "filterBar"))
    // Only Other is exempt: a text or a button with that frame counts.
    #expect(above(backdrop, false, "", ""))
    // The scroll indicator is labelled but thinner than the tap target, so it
    // cannot be a bar over the heading.
    #expect(!above(rect(407, 62, 30, 832), true, scrollBar, ""))
    // The width rule is the tap target token: just under it is exempt, at
    // it the labelled Other counts.
    let tap = AuditTokens.minTapTarget
    #expect(!above(rect(24, 62, tap - 0.5, 10), true, scrollBar, ""))
    #expect(above(rect(24, 62, tap, 10), true, scrollBar, ""))
    // A thin element of another type still counts.
    #expect(above(rect(24, 62, 30, 10), false, scrollBar, ""))
    // Small phone at AX3, same run: the wrapped heading's row ends at x 366,
    // past the indicator's x 357, so the two share a column and only the
    // width rule keeps the indicator out.
    #expect(!ClearTop.sitsAbove(rect(357, 47.3, 30, 749.3), heading: rect(24, 63, 342, 120), windowTop: 0,
                                isOther: true, label: scrollBar, identifier: ""))
}

@Test func clearTopMovesOnlyByMoreThanFloatNoise() {
    #expect(!ClearTop.moved(77.99999999999989, 78))
    #expect(ClearTop.moved(78, 79))
    #expect(ClearTop.moved(79, 78))
}

@Test func missingBaselineEntryIsStale() {
    let audit = ledger(baseline: [entry("finding places"), entry("lotus thai")])
    _ = judgeWhole(audit, finding("contrast", "Finding places"))
    let stale = audit.finish(state: "gallery-places")
    #expect(stale.count == 1)
    #expect(stale.first?.contains("'lotus thai'") == true)
    // Another state's entries are not judged on this one.
    #expect(audit.finish(state: "gallery-buttons").isEmpty)
}

@Test func entriesForOtherConfigsAreNeverStale() {
    let audit = ledger(baseline: [entry("lotus thai", configs: ["large-dark"])])
    #expect(audit.finish(state: "gallery-places").isEmpty)
}

@Test func callThatDidNotRunSkipsTheStaleCheck() {
    let timeout = AuditTimeout(state: "gallery-places", type: "contrast", configs: ["large-light"], reason: "r",
                               owner: "o", removeWhen: "w", probedOnXcode: "27.2")
    let audit = ledger(baseline: [entry("lotus thai")], timeouts: [timeout])
    #expect(audit.didNotRun(type: "contrast", state: "gallery-places") == .reported("allowed by an AuditPolicy timeout"))
    #expect(audit.finish(state: "gallery-places").isEmpty)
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
        _ = judgeWhole(audit, finding("contrast", label))
    }
    _ = judgeWhole(audit, finding("textClipped", "x", identifier: "place.row.name"))
    _ = judgeWhole(audit, finding("trait", "y"))
    #expect(audit.observed == [entry("apple maps", reason: ""), entry("lotus thai", reason: "")])
}

// MARK: - Files

@Test func keyLowersAndJoinsTheLabel() {
    #expect(key(" foodLayer at\n0.20 s ").label == "foodlayer at 0.20 s")
    #expect(key("1", identifier: "map.pin").description == "staticText id=map.pin '1'")
    #expect(key("Done", element: "button").description == "button 'done'")
}

@Test func baselineRoundTrips() throws {
    let findings = [entry("lotus thai", identifier: "place.row.name")]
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
    let baseline = try AuditFiles.baseline(from: Data(contentsOf: uiTests.appendingPathComponent("AuditBaseline.json")))
}
