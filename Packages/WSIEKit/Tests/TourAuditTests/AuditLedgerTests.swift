import Foundation
import Testing
@testable import TourAudit

private let waiver = ClippedTextWaiver(state: "gallery-places", type: "textClipped", identifier: "place.row.name",
                                       configs: ["large-light"], reason: "r")

private func ledger(
    config: String = "large-light",
    accessibilitySize: Bool = false,
    waivers: [ClippedTextWaiver] = [],
    baseline: [BaselineFinding] = [],
    timeouts: [AuditTimeout] = []
) -> AuditLedger {
    AuditLedger(config: config, accessibilitySize: accessibilitySize, waivers: waivers, baseline: baseline,
                components: shippedComponents + [goRule], timeouts: timeouts)
}

private func key(_ label: String, element: String = "staticText", identifier: String = "") -> AuditElementKey {
    AuditElementKey(element: element, identifier: identifier, label: label)
}

private func finding(_ type: String, _ label: String, element: String = "staticText",
                     identifier: String = "", measuredWhole: Bool = true, auditText: String = "") -> AuditFinding {
    AuditFinding(type: type, element: key(label, element: element, identifier: identifier),
                 measuredWhole: measuredWhole, auditText: auditText)
}

private func entry(state: String = "gallery-places", type: String = "contrast", _ label: String,
                   identifier: String = "", configs: [String] = ["large-light"], reason: String = "r") -> BaselineFinding {
    BaselineFinding(state: state, type: type, key: key(label, identifier: identifier), configs: configs, reason: reason)
}

private func timeout(configs: Set<String> = ["large-light"], knownNonRuns: [KnownNonRun] = []) -> AuditTimeout {
    AuditTimeout(state: "gallery-places", type: "contrast", configs: configs, knownNonRuns: knownNonRuns,
                 reason: "r", owner: "o", removeWhen: "w", probedOnXcode: "27.2")
}

/// What `didNotRun` reports for a call an `AuditTimeout` allows.
private let allowed = "allowed by an AuditPolicy timeout; contact_sheet.py fails the run if no configuration ran it"

/// A 390 x 844 screen below a 63 pt status bar strip, with no pinned bar.
private let parts = AuditScreen(clear: rect(0, 63, 390, 781), bar: nil, barElements: [])

/// Shows screen `number`: one element per key in `whole`, inside the clear
/// part, and one per key in `cut`, under the status bar.
private func show(_ audit: AuditLedger, _ number: Int = 1, whole: [AuditElementKey] = [], cut: [AuditElementKey] = []) {
    var elements: [AuditElementKey: [AuditPlace]] = [:]
    for key in whole { elements[key, default: []].append(place(24, 100, 342, 40)) }
    for key in cut { elements[key, default: []].append(place(24, 10, 342, 40)) }
    audit.showScreen(number, elements: elements, parts: parts)
}

/// Judges `finding` on a screen that shows its element whole.
private func judgeWhole(_ audit: AuditLedger, _ finding: AuditFinding, state: String = "gallery-places") -> AuditVerdict {
    show(audit, whole: finding.element.map { [$0] } ?? [])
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
        for known in timeout.knownNonRuns {
            #expect(timeout.configs.contains(known.config), "\(known.config)")
            #expect(known.screen.hasPrefix("\(timeout.state)-"), "\(known.screen)")
        }
    }
}

@Test func aKnownNonRunIsReportedWithItsMeasurementOnItsScreenAndConfigOnly() {
    let known = KnownNonRun(config: "large-light", screen: "gallery-places-02", measuredInRun: "1",
                            measured: "lowest 6.12:1")
    let audit = ledger(timeouts: [timeout(knownNonRuns: [known])])
    show(audit, 2)
    #expect(audit.didNotRun(type: "contrast", state: "gallery-places", error: .timeLimit) == .reported(
        "a known non-run in AuditPolicy.swift; not judged by the audit; measured by hand in run 1: lowest 6.12:1"))
    // Another screen, or the same screen in another configuration, gets the
    // timeout's line, which the floor judges.
    show(audit, 3)
    #expect(audit.didNotRun(type: "contrast", state: "gallery-places", error: .timeLimit) == .reported(allowed))
    let dark = ledger(config: "large-dark", timeouts: [timeout(configs: ["large-dark"], knownNonRuns: [known])])
    show(dark, 2)
    #expect(dark.didNotRun(type: "contrast", state: "gallery-places", error: .timeLimit) == .reported(allowed))
}

@Test func xcodeMismatchNamesEveryStaleProbe() {
    #expect(AuditPolicy.xcodeProblems(running: "27.2").isEmpty)
    let problems = AuditPolicy.xcodeProblems(running: "26.4")
    let exemptions = AuditPolicy.types.filter { $0.rule.exemption != nil }.count
    #expect(exemptions > 0 && !AuditPolicy.timeouts.isEmpty)
    // One line for each exemption, one for MapKit's link, one for the map's
    // text and one for each timeout.
    #expect(problems.count == exemptions + 2 + AuditPolicy.timeouts.count)
    #expect(problems.contains { $0.contains(AuditPolicy.liveMap.state) })
    #expect(problems.contains { $0.contains("MKAttributionLabel") })
    #expect(problems.allSatisfy { $0.contains("26.4") })
}

// MARK: - Failing types

@Test func failingTypeFailsEveryFinding() {
    let audit = ledger(baseline: [entry(type: "trait", "x")])
    #expect(failed(judgeWhole(audit, finding("trait", "x"))))
    // Whole or not.
    show(audit)
    #expect(failed(audit.judge(finding("trait", "x"), state: "gallery-places")))
}

/// The words are the audit's own, from screenshots run 52202490380.
@Test func onlyMapKitsLegalLinkMayBeSmall() {
    let small = { (className: String) in "The size of this \(className) is too small for user to interact." }
    let mapKit = small("MKAttributionLabel")
    #expect(judgeWhole(ledger(), finding("hitRegion", "Legal", element: "link", auditText: mapKit), state: "nearby-apple")
            == .reported("MapKit's own link, accepted on every state (AuditPolicy.mapLegalLink)"))
    for other in [
        finding("hitRegion", "Legal notices", element: "link", auditText: mapKit),
        finding("hitRegion", "Legal", element: "link", auditText: small("SwiftUI.AccessibilityNode")),
        finding("hitRegion", "Legal", element: "link", auditText: small("MKAttributionLabelButton")),
        finding("hitRegion", "Legal", element: "button", auditText: mapKit),
        finding("trait", "Legal", element: "link", auditText: mapKit),
        AuditFinding(type: "hitRegion"),
    ] {
        #expect(failed(judgeWhole(ledger(), other, state: "nearby-apple")), "\(other)")
    }
}

@Test func onlyTheLiveMapStateMayReportTextWithNoElement() {
    let map = AuditPolicy.liveMap
    let text = AuditFinding(type: map.type)
    guard case .reported(let why) = judgeWhole(ledger(), text, state: map.state) else {
        Issue.record("text on the live map must be reported")
        return
    }
    #expect(why.contains("(AuditPolicy.liveMap)"))
    for state in [map.twin, "\(map.twin)-refined", "gallery-map"] {
        #expect(failed(judgeWhole(ledger(), text, state: state)), "\(state)")
    }
    #expect(failed(judgeWhole(ledger(), finding(map.type, "Sutter St"), state: map.state)))
    for type in AuditPolicy.typeNames where type != map.type {
        #expect(failed(judgeWhole(ledger(), AuditFinding(type: type), state: map.state)), "\(type)")
    }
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
    #expect(failed(judgeWhole(ledger(waivers: [waiver]), capped)))
    // A baseline entry does not stand in for a waiver on capped text.
    let audit = ledger(waivers: [waiver], baseline: [entry(type: "textClipped", "0.3 miles", identifier: "place.row.meta")])
    #expect(failed(judgeWhole(audit, capped)))
    // Nor does a screen that cuts the element.
    show(audit)
    #expect(failed(audit.judge(capped, state: "gallery-places")))
}

@Test func unusedWaiverFailsItsState() {
    let unused = ledger(waivers: [waiver]).finish(state: "gallery-places")
    #expect(unused.count == 1)
    #expect(unused.first?.contains("AuditWaivers.json") == true)
    let used = ledger(waivers: [waiver])
    #expect(judgeWhole(used, finding("textClipped", "Lotus Thai", identifier: "place.row.name")) == .reported("waived"))
    #expect(used.finish(state: "gallery-places").isEmpty)
    // Another state's waiver is not judged on this one.
    #expect(ledger(waivers: [waiver]).finish(state: "gallery-map").isEmpty)
}

@Test func waiverAppliesOnlyToItsStateConfigsAndType() {
    let name = finding("textClipped", "Lotus Thai", identifier: "place.row.name")
    #expect(failed(judgeWhole(ledger(config: "large-dark", waivers: [waiver]), name)))
    #expect(ledger(config: "large-dark", waivers: [waiver]).finish(state: "gallery-places").isEmpty)
    // The same id on another page is not waived (blind review of PR 3,
    // third round, L3).
    #expect(failed(judgeWhole(ledger(waivers: [waiver]), name, state: "gallery-map")))
    let audit = ledger(waivers: [waiver])
    #expect(failed(judgeWhole(audit, finding("contrast", "Lotus Thai", identifier: "place.row.name"))))
    #expect(audit.finish(state: "gallery-places").contains { $0.contains("AuditWaivers.json") })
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
    show(audit, cut: [key("Lotus Thai")])
    #expect(!failed(audit.judge(lotus, state: "gallery-places")))
    audit.didRun(type: "textClipped", state: "gallery-places")
    #expect(audit.observed.isEmpty)
    // The next screen shows it whole and the audit passes it there.
    show(audit, 2, whole: [key("Lotus Thai")])
    audit.didRun(type: "textClipped", state: "gallery-places")
    #expect(audit.finish(state: "gallery-places").isEmpty)
    #expect(audit.observed.isEmpty)
}

@Test func anEarlierWholeScreenPaysTooAndOwingDoesNotCarryAcrossScreens() {
    let audit = ledger()
    show(audit, whole: [key("Lotus Thai")])
    audit.didRun(type: "contrast", state: "gallery-places")
    show(audit, 2, cut: [key("Lotus Thai")])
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
        for number in 1...3 {
            show(audit, number, whole: [key("Other")], cut: [name.element!])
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

/// 'Lotus Thai' on small-default gallery-longPlaces-02: whole before the
/// audit, measured at y 2.7 under the clock (screenshots run 49000989956).
private let underTheClock = finding("contrast", "Lotus Thai", measuredWhole: false)

@Test func contrastMeasuredOutsideOnAScreenThatShowsItWholeFailsWithNoEntry() {
    let audit = ledger()
    guard case .fails(let why) = judgeWhole(audit, underTheClock) else {
        Issue.record("the screen paid its own finding")
        return
    }
    #expect(why.contains("measured outside the clear part"))
    #expect(why.contains("AuditBaseline.json has no gallery-places contrast entry"))
    #expect(audit.observed == [entry("lotus thai", reason: "")])
}

@Test func anEntryAcceptsContrastMeasuredOutsideOnItsOwnStateElementAndConfigOnly() {
    let listed = ledger(baseline: [entry("lotus thai")])
    #expect(judgeWhole(listed, underTheClock)
        == .reported("whole on this screen but measured outside the clear part; in the baseline"))
    listed.didRun(type: "contrast", state: "gallery-places")
    #expect(listed.finish(state: "gallery-places").isEmpty)
    #expect(failed(judgeWhole(listed, underTheClock, state: "gallery-map")))
    #expect(failed(judgeWhole(listed, finding("contrast", "Siam Street", measuredWhole: false))))
    #expect(failed(judgeWhole(ledger(config: "large-dark", baseline: [entry("lotus thai")]), underTheClock)))
}

@Test func anEntryForContrastMeasuredOutsideThatMatchesNoFindingFails() {
    let audit = ledger(baseline: [entry("lotus thai")])
    show(audit, whole: [key("Lotus Thai")])
    audit.didRun(type: "contrast", state: "gallery-places")
    let problems = audit.finish(state: "gallery-places")
    #expect(problems.count == 1)
    #expect(problems.first?.contains("matched no finding") == true)
}

@Test func contrastMeasuredOutsideOnAScreenThatCutsItDoesNotFailOnceAnotherShowsItWhole() {
    let audit = ledger()
    show(audit, cut: [key("Lotus Thai")])
    #expect(!failed(audit.judge(underTheClock, state: "gallery-places")))
    audit.didRun(type: "contrast", state: "gallery-places")
    show(audit, 2, whole: [key("Lotus Thai")])
    audit.didRun(type: "contrast", state: "gallery-places")
    #expect(audit.finish(state: "gallery-places").isEmpty)
    #expect(audit.observed.isEmpty)
}

@Test func aKeyTwoElementsCarryFailsMeasuredOutsideEvenWithAnEntry() {
    let audit = ledger(baseline: [entry("lotus thai")])
    audit.showScreen(1, elements: [key("Lotus Thai"): [place(24, 100, 342, 40), place(24, 300, 342, 40)]], parts: parts)
    #expect(failed(audit.judge(underTheClock, state: "gallery-places")))
}

@Test func aCallThatBreaksOffAfterAFindingMeasuredOutsideLeavesItsFailureAndAddsNone() {
    let audit = ledger(timeouts: [timeout()])
    #expect(failed(judgeWhole(audit, underTheClock)))
    _ = audit.didNotRun(type: "contrast", state: "gallery-places", error: .timeLimit)
    #expect(audit.finish(state: "gallery-places").isEmpty)
}

@Test func aComponentRuleAcceptsAFindingMeasuredOutsideAndKeepsItOutOfTheBaseline() {
    let audit = ledger()
    #expect(judgeWhole(audit, goButton(measuredWhole: false))
        == .reported("whole on this screen but measured outside the clear part; " + accepted))
    #expect(audit.componentHits[goRule.name] == 1)
    #expect(audit.observed.isEmpty)
}

@Test func onlyATypeThatDependsOnThePlaceSaysWhereItWasMeasured() {
    let audit = ledger(baseline: [entry(type: "textClipped", "lotus thai")])
    #expect(judgeWhole(audit, finding("textClipped", "Lotus Thai", measuredWhole: false)) == .reported("in the baseline"))
}

@Test func onlyAWholeScreenWhereTheSameCallRanPays() {
    let lotus = key("Lotus Thai")
    // The whole screen's contrast call did not run.
    let notRun = ledger(timeouts: [timeout()])
    show(notRun, cut: [lotus])
    _ = notRun.judge(finding("contrast", "Lotus Thai"), state: "gallery-places")
    notRun.didRun(type: "contrast", state: "gallery-places")
    show(notRun, 2, whole: [lotus])
    _ = notRun.didNotRun(type: "contrast", state: "gallery-places", error: .timeLimit)
    #expect(notRun.finish(state: "gallery-places").count == 1)
    // The whole screen ran another type.
    let otherType = ledger()
    show(otherType, cut: [lotus])
    _ = otherType.judge(finding("contrast", "Lotus Thai"), state: "gallery-places")
    show(otherType, 2, whole: [lotus])
    otherType.didRun(type: "textClipped", state: "gallery-places")
    #expect(otherType.finish(state: "gallery-places").count == 1)
    // The whole screen belongs to another state.
    let otherState = ledger()
    show(otherState, cut: [lotus])
    _ = otherState.judge(finding("contrast", "Lotus Thai"), state: "gallery-places")
    show(otherState, 2, whole: [lotus])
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

private func place(_ x: Double, _ y: Double, _ width: Double, _ height: Double, in scrollViews: [CGRect] = []) -> AuditPlace {
    AuditPlace(frame: rect(x, y, width, height), scrollViews: scrollViews)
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

/// Being too long one way does not excuse a cut the other way, and a length
/// within float noise of the view's is not too long.
@Test func anElementTooLongOneWayStillHasToFitTheOther() {
    #expect(AuditFinding.showsWhole(rect(-10, 200, 460, 44), in: mapCard))
    #expect(!AuditFinding.showsWhole(rect(-10, 160, 460, 44), in: mapCard))
    #expect(!AuditFinding.showsWhole(rect(400, 100, 80, 900), in: mapCard))
    #expect(AuditFinding.showsWhole(rect(-10, 100, 460, 900), in: mapCard))
    #expect(!AuditFinding.showsWhole(rect(0, 160, 440, 774.005), in: mapCard))
}

/// The step limit and the rows' part of nearby-long-names, and a scroll view
/// that is off the clear part.
@Test func theVisiblePartIsWhatEveryScrollViewShows() {
    #expect(same(mapScreen.visible(in: []), rect(0, 78, 440, 878)))
    #expect(same(mapScreen.visible(in: [mapCard]), rect(0, 182, 440, 774)))
    #expect(same(mapScreen.visible(in: [rect(0, 0, 440, 956)]), rect(0, 78, 440, 878)))
    #expect(same(mapScreen.visible(in: [mapCard, rect(24, 100, 392, 200)]), rect(24, 182, 392, 118)))
    #expect(mapScreen.visible(in: [rect(0, 0, 440, 60)]).size.height == 0)
    let refineBehindTheMap = rect(0, 120, 440, 44)
    #expect(AuditScreen.holds(mapScreen.open, refineBehindTheMap))
    #expect(!AuditScreen.holds(mapScreen.visible(in: [mapCard]), refineBehindTheMap))
}

@Test func aFindingsLineGivesTheOutermostScrollView() {
    #expect(AuditPlace.log([]) == "before=none")
    #expect(AuditPlace.log([place(24, 78, 55.5, 44)]) == "before=[(24.0, 78.0, 55.5, 44.0)]")
    #expect(AuditPlace.log([place(24, 78, 55.5, 44, in: [mapCard, rect(0, 60, 440, 44)]), place(1, 2, 3, 4)])
        == "before=[(24.0, 78.0, 55.5, 44.0), (1.0, 2.0, 3.0, 4.0)] outermostScrollViews=[(0.0, 182.0, 440.0, 774.0), none]")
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
    #expect(screen.showsWhole(place(24, 740, 342, 50), key: button))
    #expect(screen.showsWhole(place(161, 600, 68, 18), key: key("Pad kra pao")))
    // A dish name the audit scrolled under the opaque bar is covered there,
    // so it does not count as measured whole.
    #expect(!screen.showsWhole(place(161, 760, 68, 18), key: key("Pad kra pao")))
    // The bar's own button outside the bar is not whole either.
    #expect(!screen.showsWhole(place(24, 900, 342, 50), key: button))
    // Without a bar, nothing is the bar's.
    let open = AuditScreen(clear: rect(0, 63, 390, 781), bar: nil, barElements: [button])
    #expect(open.showsWhole(place(24, 740, 342, 50), key: button))
    #expect(!open.showsWhole(place(24, 20, 342, 50), key: button))
}

/// nearby-long-names on the large phone (screenshots run 52219475722): the
/// clear part starts at y 78, the map card's scroll view at y 182.
private let mapScreen = AuditScreen(clear: rect(0, 78, 440, 878), bar: nil, barElements: [])
private let mapCard = rect(0, 182, 440, 774)

/// Every scroll view has to hold the element, a sideways row and the card
/// around it alike. One taller than its scroll view is never more whole. A
/// row half under the status bar does not make its chip too big to show
/// more of.
@Test func anElementAScrollViewHidesDoesNotShowWhole() {
    let close = key("Close", element: "button", identifier: "nearby.close")
    #expect(mapScreen.showsWhole(place(24, 78, 55.7, 44), key: close))
    #expect(!mapScreen.showsWhole(place(24, 78, 55.7, 44, in: [mapCard]), key: close))
    #expect(!mapScreen.showsWhole(place(24, 160, 55.7, 44, in: [mapCard]), key: close))
    #expect(mapScreen.showsWhole(place(24, 198, 55.7, 44, in: [mapCard]), key: close))
    let page = rect(0, 0, 440, 956)
    #expect(mapScreen.showsWhole(place(24, 100, 342, 900, in: [mapCard]), key: close))
    let row = rect(24, 250, 392, 44)
    #expect(mapScreen.showsWhole(place(24, 250, 80, 44, in: [mapCard, row]), key: close))
    #expect(!mapScreen.showsWhole(place(360, 250, 70, 44, in: [mapCard, row]), key: close))
    #expect(!mapScreen.showsWhole(place(24, 130, 80, 44, in: [mapCard, rect(0, 130, 440, 44)]), key: close))
    let cutRow = rect(0, 60, 440, 44)
    #expect(!mapScreen.showsWhole(place(24, 60, 80, 44, in: [page, cutRow]), key: close))
}

@Test func theBarsOwnElementsStillNeedTheirScrollViews() {
    let button = key("I'm having this", element: "button")
    let screen = AuditScreen(clear: rect(0, 63, 390, 781), bar: rect(0, 724, 390, 86), barElements: [button])
    #expect(screen.showsWhole(place(24, 740, 342, 50, in: [rect(0, 0, 390, 844)]), key: button))
    #expect(!screen.showsWhole(place(24, 740, 342, 50, in: [rect(0, 0, 390, 700)]), key: button))
}

/// The audit scrolled the card by 50 pt, and the row with it. An element the
/// tree did not hold before the audit answers to the clear part only.
@Test func theHandlersFrameIsHeldToTheOutermostScrollViewOnly() {
    let chip = key("Open now", element: "button")
    let before = [place(24, 250, 80, 44, in: [mapCard, rect(0, 250, 440, 44)])]
    #expect(mapScreen.measuredWhole(rect(24, 200, 80, 44), key: chip, before: before))
    #expect(!mapScreen.measuredWhole(rect(24, 100, 80, 44), key: chip, before: before))
    #expect(mapScreen.measuredWhole(rect(24, 100, 80, 44), key: chip, before: []))
    #expect(!mapScreen.measuredWhole(rect(24, 20, 80, 44), key: chip, before: []))
}

/// Text hidden on every screen is paid by none, so it fails at the end.
@Test func aFindingOnTextScrolledOutOfItsCardIsOwedAndPaidWhereItShows() {
    let close = key("Close", element: "button", identifier: "nearby.close")
    let hidden = AuditFinding(type: "contrast", element: close, measuredWhole: false, auditText: "")
    let paid = ledger()
    paid.showScreen(1, elements: [close: [place(24, 198, 55.7, 44, in: [mapCard])]], parts: mapScreen)
    paid.didRun(type: "contrast", state: "nearby-long-names")
    paid.showScreen(2, elements: [close: [place(24, 78, 55.7, 44, in: [mapCard])]], parts: mapScreen)
    #expect(!failed(paid.judge(hidden, state: "nearby-long-names")))
    paid.didRun(type: "contrast", state: "nearby-long-names")
    #expect(paid.finish(state: "nearby-long-names").isEmpty)
    let unpaid = ledger()
    unpaid.showScreen(1, elements: [close: [place(24, 78, 55.7, 44, in: [mapCard])]], parts: mapScreen)
    #expect(!failed(unpaid.judge(hidden, state: "nearby-long-names")))
    unpaid.didRun(type: "contrast", state: "nearby-long-names")
    #expect(unpaid.finish(state: "nearby-long-names").count == 1)
}

@Test func clearTopHeadingMustBeFirstBelowTheStatusBar() {
    // The small phone right after launch: the heading at 63 pt.
    let heading = rect(24, 63, 286, 120)
    let above = { (frame: CGRect) in
        ClearTop.sitsAbove(frame, top: heading.origin.y, heading: heading, window: rect(0, 0, 390, 844),
                           isOther: false, label: "", identifier: "")
    }
    #expect(!above(heading))
    // A row that does not hold the heading: float noise above the top is not
    // above it; one pixel (1/3 pt at 3x) is.
    #expect(!above(rect(24, 62.995, 286, 20)))
    #expect(above(rect(24, 63 - 1.0 / 3, 286, 20)))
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
        ClearTop.sitsAbove(frame, top: heading.origin.y, heading: heading, window: rect(0, 0, 440, 956),
                           isOther: isOther, label: label, identifier: identifier)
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
    #expect(!ClearTop.sitsAbove(rect(357, 47.3, 30, 749.3), top: 63, heading: rect(24, 63, 342, 120),
                                window: rect(0, 0, 390, 844), isOther: true, label: scrollBar, identifier: ""))
}

@Test func clearTopHoldsOnEveryStatesFirstScreen() {
    // gallery-map on the large phone: the page heading sits in the bottom
    // card, far below the clear top (78 pt), and the full-window map holds it.
    let heading = rect(24, 700, 200, 36)
    let above = { (frame: CGRect) in
        ClearTop.sitsAbove(frame, top: 78, heading: heading, window: rect(0, 0, 440, 956), isOther: false, label: "x",
                           identifier: "")
    }
    #expect(!above(rect(0, 0, 440, 956)))
    // A pin or a text under the clock counts, though it starts well above
    // the heading only once it starts above the clear top.
    #expect(above(rect(100, 40, 30, 30)))
    #expect(!above(rect(100, 78, 30, 30)))
    #expect(!above(rect(100, 300, 30, 30)))
}

@Test func clearTopAsksAFrameToHoldOnlyTheHeadingsPartInTheWindow() {
    // nearby-long-names on the large phone, screenshots run 52202490380: the
    // ready element is the results card, which runs past the window's bottom.
    let window = rect(0, 0, 440, 956)
    let above = { (frame: CGRect, heading: CGRect) in
        ClearTop.sitsAbove(frame, top: 78, heading: heading, window: window, isOther: false, label: "",
                           identifier: "AnnotationContainer")
    }
    let card = rect(0, 198, 440, 828)
    #expect(!above(window, card))
    // A real cover still fails: a bar over the page's top, a column down the
    // window's side, and a frame that stops one pixel (1/3 pt at 3x) short of
    // the window's bottom.
    #expect(above(rect(0, 0, 440, 107), card))
    #expect(above(rect(0, 0, 200, 956), card))
    #expect(above(rect(0, 0, 440, 956 - 1.0 / 3), card))
    // The window does not hold a heading wholly below it, or one that starts
    // above it.
    #expect(above(window, rect(0, 956, 440, 40)))
    #expect(above(window, rect(0, -20, 440, 120)))
}

@Test func clearTopMovesOnlyByMoreThanFloatNoise() {
    #expect(!ClearTop.moved(77.99999999999989, 78))
    #expect(!ClearTop.moved(78, 78.005))
    // One pixel at 3x is a move, either way.
    #expect(ClearTop.moved(78, 78 + 1.0 / 3))
    #expect(ClearTop.moved(78 + 1.0 / 3, 78))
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

@Test func callThatDidNotRunSkipsTheStaleCheckForItsScreenOnly() {
    // The entry's element is on the screen where the call did not run.
    let audit = ledger(baseline: [entry("lotus thai")], timeouts: [timeout()])
    show(audit, whole: [key("Apple Maps")])
    audit.didRun(type: "contrast", state: "gallery-places")
    show(audit, 2, whole: [key("Lotus Thai")])
    #expect(audit.didNotRun(type: "contrast", state: "gallery-places", error: .timeLimit) == .reported(allowed))
    #expect(audit.finish(state: "gallery-places").isEmpty)
    // The entry's element is only on a screen where the call ran: stale
    // (blind review of PR 3, third round, M2).
    let elsewhere = ledger(baseline: [entry("lotus thai")], timeouts: [timeout()])
    show(elsewhere, whole: [key("Lotus Thai")])
    elsewhere.didRun(type: "contrast", state: "gallery-places")
    show(elsewhere, 2, whole: [key("Apple Maps")])
    _ = elsewhere.didNotRun(type: "contrast", state: "gallery-places", error: .timeLimit)
    let stale = elsewhere.finish(state: "gallery-places")
    #expect(stale.count == 1)
    #expect(stale.first?.contains("'lotus thai'") == true)
}

@Test func callThatDidNotRunFailsWithoutATimeoutForItsStateTypeAndConfig() {
    let audit = ledger(timeouts: [timeout(configs: ["large-dark"])])
    show(audit)
    #expect(failed(audit.didNotRun(type: "contrast", state: "gallery-places", error: .timeLimit)))
    #expect(failed(audit.didNotRun(type: "trait", state: "gallery-places", error: .timeLimit)))
    let dark = ledger(config: "large-dark", timeouts: [timeout(configs: ["large-dark"])])
    show(dark)
    #expect(failed(dark.didNotRun(type: "trait", state: "gallery-places", error: .timeLimit)))
    #expect(failed(dark.didNotRun(type: "contrast", state: "gallery-map", error: .timeLimit)))
    // A timeout covers every screen of its state: which screen runs out of
    // time changes with the page's layout (AuditPolicy.timeouts).
    let any = ledger(timeouts: [timeout()])
    for number in [1, 7, 17] {
        show(any, number)
        #expect(any.didNotRun(type: "contrast", state: "gallery-places", error: .timeLimit)
            == .reported(allowed))
    }
}

@Test func onlyTheTimeLimitErrorMatchesATimeout() {
    // Fourth blind review of PR 3, L7.
    let audit = ledger(timeouts: [timeout()])
    show(audit)
    let otherCode = AuditCallError(domain: AuditCallError.timeLimit.domain, code: -1)
    let otherDomain = AuditCallError(domain: "NSCocoaErrorDomain", code: AuditCallError.timeLimit.code)
    #expect(failed(audit.didNotRun(type: "contrast", state: "gallery-places", error: otherCode)))
    #expect(failed(audit.didNotRun(type: "contrast", state: "gallery-places", error: otherDomain)))
    #expect(!failed(audit.didNotRun(type: "contrast", state: "gallery-places", error: .timeLimit)))
}

@Test func anotherErrorOnATimeoutScreenFailsOnce() {
    // A timeout allows only the time-limit error, and finish does not
    // report the failure a second time.
    let audit = ledger(timeouts: [timeout()])
    show(audit)
    let other = AuditCallError(domain: "NSCocoaErrorDomain", code: 4)
    #expect(failed(audit.didNotRun(type: "contrast", state: "gallery-places", error: other)))
    #expect(audit.finish(state: "gallery-places").isEmpty)
}

// MARK: - A second call after the time limit

/// `retry` on the current screen of gallery-places after a first call of
/// 18.9 s.
private func retry(_ audit: AuditLedger, _ type: String = "trait", error: AuditCallError = .timeLimit,
                   judged: Int = 0, moves: Bool = false) -> String? {
    audit.retry(type: type, state: "gallery-places", error: error, judged: judged, seconds: 18.94, moves: moves,
                endLine: "tour.end")
}

@Test func aTimeLimitNoTimeoutNamesGetsOneMoreCallPerScreen() {
    // Screenshots run 49149211578: gallery-index-01 elementDetection, 18.9 s.
    let audit = ledger()
    show(audit)
    #expect(retry(audit) == "gallery-places-01: [trait] retried after the audit's time limit; first call 18.9 s")
    #expect(retry(audit) == nil)
    #expect(retry(audit, "contrast") != nil)
    show(audit, 12)
    #expect(retry(audit) == "gallery-places-12: [trait] retried after the audit's time limit; first call 18.9 s")
}

@Test func aSecondTimeLimitFailsAsBefore() {
    let audit = ledger()
    show(audit)
    #expect(retry(audit) != nil)
    #expect(failed(audit.didNotRun(type: "trait", state: "gallery-places", error: .timeLimit)))
}

@Test func onlyTheTimeLimitIsRetried() {
    let audit = ledger()
    show(audit)
    #expect(retry(audit, error: AuditCallError(domain: AuditCallError.timeLimit.domain, code: -1)) == nil)
    #expect(retry(audit, error: AuditCallError(domain: "NSCocoaErrorDomain", code: AuditCallError.timeLimit.code)) == nil)
    #expect(retry(audit) != nil)
}

@Test func aTimeoutsTypeIsRetriedOnItsStateOnceThePageMoves() {
    let audit = ledger(timeouts: [timeout()])
    show(audit, 7)
    #expect(retry(audit, "contrast", moves: true)
        == "gallery-places-07: [contrast] retried after the audit's time limit; first call 18.9 s; "
        + "second call on gallery-places-07-moved.png")
    // The moved screen gets no third call, and the timeout allows the second
    // as it would the first.
    audit.showScreen(7, elements: [:], parts: parts, moved: true)
    #expect(retry(audit, "contrast", moves: true) == nil)
    #expect(audit.didNotRun(type: "contrast", state: "gallery-places", error: .timeLimit) == .reported(allowed))
}

@Test func anElementOnlyTheTimedOutScreenShowedWholeFails() {
    let (kept, lost) = (key("kept"), key("lost"))
    let end = key("End of page", identifier: "tour.end")
    func finish(ran: Bool = true, later: [AuditElementKey] = []) -> [String] {
        let audit = ledger()
        show(audit, 7, whole: [kept, lost, end])
        #expect(retry(audit, moves: true) != nil)
        audit.showScreen(7, elements: [kept: [place(24, 162, 342, 40)], lost: [place(24, 830, 342, 40)]],
                         parts: parts, moved: true)
        if ran {
            audit.didRun(type: "trait", state: "gallery-places")
        } else {
            #expect(failed(audit.didNotRun(type: "trait", state: "gallery-places", error: .timeLimit)))
        }
        if !later.isEmpty {
            show(audit, 8, whole: later)
            audit.didRun(type: "trait", state: "gallery-places")
        }
        return audit.finish(state: "gallery-places")
    }
    #expect(finish() == ["gallery-places: staticText 'lost' was whole only on a screen whose trait call ran out of time, so its second call did not judge it"])
    #expect(finish(later: [lost]).isEmpty)
    // The second call's own failure covers its screen.
    #expect(finish(ran: false).isEmpty)
}

@Test func aLaterAllowedTimeoutDoesNotExcuseAnElementAMoveLost() {
    // Blind review: the state-wide `skipped` hid it.
    let audit = ledger(timeouts: [timeout()])
    let lost = key("lost")
    show(audit, 4, whole: [lost])
    #expect(retry(audit, "contrast", moves: true) != nil)
    audit.showScreen(4, elements: [:], parts: parts, moved: true)
    audit.didRun(type: "contrast", state: "gallery-places")
    show(audit, 5, cut: [lost])
    #expect(audit.didNotRun(type: "contrast", state: "gallery-places", error: .timeLimit) == .reported(allowed))
    #expect(audit.finish(state: "gallery-places").count == 1)
}

@Test func anAllowedSecondTimeoutCoversWhatTheFirstScreenHeld() {
    // The moved tree may no longer hold an element of the first.
    let audit = ledger(baseline: [entry("gone")], timeouts: [timeout()])
    show(audit, 7, whole: [key("gone")])
    #expect(retry(audit, "contrast", moves: true) != nil)
    audit.showScreen(7, elements: [:], parts: parts, moved: true)
    #expect(audit.didNotRun(type: "contrast", state: "gallery-places", error: .timeLimit) == .reported(allowed))
    #expect(audit.finish(state: "gallery-places").isEmpty)
}

@Test func aTextWhollyAboveTheClearPartIsHidden() {
    func hides(_ y: Double, _ height: Double, element: String = "staticText") -> Bool {
        parts.hidesText([key("a", element: element): [place(24, y, 342, height)]])
    }
    // gallery-longPlaces-07 and decide-no-dishes-restrictions-03, small-default.
    #expect(hides(30.5, 15.7))
    #expect(hides(5.7, 33.7))
    #expect(hides(0, 63))
    #expect(!hides(-2.3, 33.7))
    #expect(!hides(47.3, 33.7))
    #expect(!hides(100, 20))
    #expect(!hides(10, 0))
    #expect(!hides(10, 20, element: "image"))
}

@Test func aTimeoutsTypeIsNotRetriedInPlaceOnItsState() {
    // Run 49195459523 retried gallery-longPlaces 04, 07 and 17 and each
    // second call ran out of time too; the floor, not a retry, covers them.
    let audit = ledger(timeouts: [timeout()])
    for number in [1, 2] {
        show(audit, number)
        #expect(retry(audit, "contrast") == nil)
    }
    // The timeout's other types and configurations are retried.
    #expect(retry(audit, "trait") != nil)
    let dark = ledger(config: "large-dark", timeouts: [timeout()])
    show(dark, 2)
    #expect(retry(dark, "contrast") != nil)
}

@Test func aCallThatJudgedAFindingIsNotRetried() {
    let audit = ledger()
    show(audit)
    #expect(retry(audit, judged: 1) == nil)
    #expect(retry(audit, judged: 0) != nil)
}

@Test func aTimeoutWhoseCallRanEverywhereIsNoFault() {
    // A call that ran is what the tour wants; the timeout stays until its
    // removal condition, and contact_sheet.py lists every call that did not run.
    let audit = ledger(timeouts: [timeout()])
    for number in [1, 2] {
        show(audit, number)
        audit.didRun(type: "contrast", state: "gallery-places")
    }
    #expect(audit.finish(state: "gallery-places").isEmpty)
}

// MARK: - Keys more than one element carries

@Test func keyTwoElementsCarryFailsEvenInTheBaselineOrWaived() {
    // gallery-questions in run 49080437047: two 'Thai' answers on one screen,
    // so one baseline entry would accept a new fault on the other (blind
    // review of PR 3, third round, H1).
    let thai = key("Thai")
    let audit = ledger(baseline: [entry("thai")])
    audit.showScreen(1, elements: [thai: [place(24, 100, 160, 40), place(200, 100, 160, 40)]], parts: parts)
    let verdict = audit.judge(finding("contrast", "Thai"), state: "gallery-places")
    #expect(failed(verdict))
    if case .fails(let why) = verdict { #expect(why.contains("2 elements")) }
    // Judged, so its baseline entry is not also called stale.
    #expect(audit.finish(state: "gallery-places").filter { $0.contains("AuditBaseline") }.isEmpty)
    // A waiver cannot cover a shared key either.
    let name = key("Lotus Thai", identifier: "place.row.name")
    let waived = ledger(waivers: [waiver])
    waived.showScreen(1, elements: [name: [place(24, 100, 342, 40), place(24, 300, 342, 40)]], parts: parts)
    #expect(failed(waived.judge(finding("textClipped", "Lotus Thai", identifier: "place.row.name"), state: "gallery-places")))
    // Another key on the same screen, carried once, goes through the
    // baseline as usual.
    let mexican = ledger(baseline: [entry("mexican")])
    mexican.showScreen(1, elements: [thai: [place(24, 100, 160, 40), place(200, 100, 160, 40)],
                                     key("Mexican"): [place(24, 200, 160, 40)]], parts: parts)
    #expect(mexican.judge(finding("contrast", "Mexican"), state: "gallery-places") == .reported("in the baseline"))
}

@Test func nestedOrEqualFramesAreOneElement() {
    // A combined row keeps its child text with the same label (gallery-glyphs
    // and gallery-map, run 49080437047).
    #expect(AuditScreen.separate([rect(24, 100, 342, 60), rect(80, 110, 200, 20)]) == 1)
    #expect(AuditScreen.separate([rect(80, 110, 200, 20), rect(24, 100, 342, 60)]) == 1)
    #expect(AuditScreen.separate([rect(24, 100, 342, 60), rect(24, 100, 342, 60)]) == 1)
    #expect(AuditScreen.separate([rect(24, 100, 342, 60)]) == 1)
    #expect(AuditScreen.separate([]) == 0)
    // Side by side, overlapping, or one under the other: separate.
    #expect(AuditScreen.separate([rect(24, 100, 160, 40), rect(200, 100, 160, 40)]) == 2)
    #expect(AuditScreen.separate([rect(24, 100, 160, 40), rect(100, 120, 160, 40)]) == 2)
    #expect(AuditScreen.separate([rect(24, 100, 160, 40), rect(24, 100, 160, 40), rect(24, 300, 160, 40)]) == 2)
    // Two copies inside one container that shares their key: still two.
    #expect(AuditScreen.separate([rect(0, 0, 390, 844), rect(24, 100, 160, 40), rect(24, 300, 160, 40)]) == 2)
}

@Test func framesAtTwoPrecisionsStillNest() {
    // The combined tile and its text on gallery-glyphs, as one snapshot read
    // them (screenshots run 49092293282): the tile in single precision, the
    // text in double, 0.000005 pt wider.
    let tile = rect(24.0, 564.6666870117188, 152.3333282470703, 83.66668701171875)
    let text = rect(24.0, 632.6666666666665, 152.33333333333331, 15.666666666666629)
    #expect(AuditScreen.separate([tile, text]) == 1)
    // The same allowance holds for showing whole: a frame 0.002 pt past the
    // visible part's right edge, and narrower than it, shows whole.
    #expect(AuditFinding.showsWhole(rect(24.005, 600, 152.33, 15), in: tile))
    // Edges one pixel apart (1/3 pt at 3x) are a layout, not noise: separate.
    #expect(AuditScreen.separate([rect(24, 100, 160, 40), rect(24 + 1.0 / 3, 100, 160, 40)]) == 2)
}

@Test func frameNoiseHoldsForNestingShowingWholeAndTheClearTop() {
    // Showing whole: a frame 0.005 pt past the visible part's right edge
    // shows whole; 0.02 pt past does not.
    let visible = rect(0, 100, 390, 600)
    #expect(AuditFinding.showsWhole(rect(300, 200, 90.005, 20), in: visible))
    #expect(!AuditFinding.showsWhole(rect(300, 200, 90.02, 20), in: visible))
    // Clear top: a container whose bottom stops 0.005 pt short of the
    // heading's still holds it; 0.02 pt short, it sits above the heading.
    let heading = rect(24, 63, 286, 120)
    let above = { (frame: CGRect) in
        ClearTop.sitsAbove(frame, top: heading.origin.y, heading: heading, window: rect(0, 0, 390, 844),
                           isOther: false, label: "", identifier: "")
    }
    #expect(!above(rect(0, 0, 390, 182.995)))
    #expect(above(rect(0, 0, 390, 182.98)))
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

// MARK: - Accepted components

private let shippedComponents = try! AuditFiles.components(
    from: Data(contentsOf: root.appendingPathComponent("UITests/AuditComponents.json")))
private let plate = shippedComponents.first { $0.name == "plate button title" }!

/// A rule of this file's own, since no shipped one matches by
/// `exactOrDotted` or leaves dark mode out.
private let goRule = try! AuditFiles.components(from: Data("""
    {"components": [{"name": "go button edge", "type": "contrast", "element": "button", "identifier": "wsie.go",
                     "identifierMatch": "exactOrDotted", "configs": ["large-light", "small-default", "small-ax3"]}]}
    """.utf8))[0]
private let accepted = "accepted on every state: go button edge (AuditComponents.json)"

private func goButton(_ type: String = "contrast", identifier: String = "wsie.go",
                      measuredWhole: Bool = true) -> AuditFinding {
    finding(type, "Go", element: "button", identifier: identifier, measuredWhole: measuredWhole)
}

@Test func aComponentRuleWithAnUnknownMatchOrAMissingFieldDoesNotDecode() throws {
    func decode(_ match: String, configs: String = #", "configs": ["large-light"]"#) throws -> [AcceptedComponentFinding] {
        try AuditFiles.components(from: Data("""
            {"components": [{"name": "n", "type": "contrast", "element": "button", "identifier": "a.b",
                             "identifierMatch": "\(match)"\(configs)}]}
            """.utf8))
    }
    #expect(try decode("exact").first?.identifierMatch == .exact)
    #expect(throws: DecodingError.self) { try decode("prefix") }
    #expect(throws: DecodingError.self) { try decode("exact", configs: "") }
}

@Test func twoPlateTitlesWithTheSameWordsOnOneScreenStillFail() {
    let title = key("Just tell me", identifier: "wsie.plate")
    let audit = ledger()
    audit.showScreen(1, elements: [title: [place(24, 100, 342, 58), place(24, 300, 342, 58)]], parts: parts)
    #expect(failed(audit.judge(plateFinding(), state: "gallery-buttons")))
    #expect(audit.componentHits[plate.name] == 0)
}

@Test func anOwedPlateTitleIsAcceptedAtTheEnd() {
    let title = plateFinding()
    let audit = ledger()
    show(audit, whole: [key("Other")], cut: [title.element!])
    #expect(!failed(audit.judge(title, state: "gallery-buttons")))
    audit.didRun(type: "contrast", state: "gallery-buttons")
    #expect(audit.finish(state: "gallery-buttons").isEmpty)
    #expect(audit.componentHits[plate.name] == 1)
}

@Test func aDottedRuleIsAcceptedOnEveryStateInItsConfigurations() {
    for config in ["large-light", "small-default", "small-ax3"] {
        let audit = ledger(config: config, accessibilitySize: config == "small-ax3")
        #expect(audit.componentHits[goRule.name] == 0)
        for (state, identifier) in [("gallery-buttons", "wsie.go"), ("decide-revealed", "wsie.go.retry")] {
            #expect(judgeWhole(audit, goButton(identifier: identifier), state: state) == .reported(accepted))
        }
        #expect(audit.componentHits[goRule.name] == 2)
        // Never in a proposed baseline, and no entry to go stale.
        #expect(audit.observed.isEmpty)
        #expect(audit.finish(state: "gallery-buttons").isEmpty)
    }
}

@Test func anotherContrastFindingOnTheSameScreenStillFails() {
    let audit = ledger()
    #expect(judgeWhole(audit, goButton(), state: "gallery-buttons") == .reported(accepted))
    #expect(failed(judgeWhole(audit, finding("contrast", "Typical recipe"), state: "gallery-buttons")))
    #expect(audit.componentHits[goRule.name] == 1)
}

@Test func onlyTheComponentsKeyTypeAndConfigsAreAccepted() {
    // Another identifier, one that only starts with the prefix's letters,
    // another element type, another audit type, or dark mode.
    let cases: [(String, AuditFinding)] = [
        ("large-light", goButton(identifier: "")),
        ("large-light", goButton(identifier: "wsie.gone")),
        ("large-light", goButton(identifier: "gallery.pressed")),
        ("large-light", finding("contrast", "Go", identifier: "wsie.go")),
        ("large-light", goButton("textClipped")),
        ("large-dark", goButton()),
    ]
    for (config, finding) in cases {
        let audit = ledger(config: config)
        #expect(failed(judgeWhole(audit, finding, state: "gallery-buttons")), "\(config) \(finding.element!)")
        #expect(audit.componentHits.values.allSatisfy { $0 == 0 })
    }
    #expect(ledger(config: "large-dark").componentHits[goRule.name] == nil)
}

@Test func anOwedDottedRuleFindingIsAcceptedAtTheEnd() {
    // Never whole on a screen of the state, so `finish` judges it.
    let button = goButton()
    let audit = ledger()
    show(audit, whole: [key("Other")], cut: [button.element!])
    #expect(!failed(audit.judge(button, state: "gallery-buttons")))
    audit.didRun(type: "contrast", state: "gallery-buttons")
    #expect(audit.componentHits[goRule.name] == 0)
    #expect(audit.finish(state: "gallery-buttons").isEmpty)
    #expect(audit.componentHits[goRule.name] == 1)
    #expect(audit.observed.isEmpty)
}

@Test func contrastOnAPrimaryButtonFailsAsNewInEveryConfiguration() {
    let identifier = AuditPolicy.primaryID("reveal.havingThis")
    #expect(identifier == "wsie.primary.reveal.havingThis")
    for config in ["large-light", "large-dark", "small-default", "small-ax3"] {
        let audit = ledger(config: config, accessibilitySize: config == "small-ax3")
        #expect(failed(judgeWhole(audit, goButton(identifier: identifier), state: "decide-revealed")), "\(config)")
    }
}

@Test func aRulesKeyTwoButtonsCarryStillFails() {
    // Two such buttons with one title on one screen: the shared-key
    // check comes before the component rule.
    let button = key("Go", element: "button", identifier: "wsie.go")
    let audit = ledger()
    audit.showScreen(1, elements: [button: [place(24, 100, 342, 58), place(24, 300, 342, 58)]], parts: parts)
    #expect(failed(audit.judge(goButton(), state: "gallery-buttons")))
    #expect(audit.componentHits[goRule.name] == 0)
}

private func plateFinding(_ type: String = "contrast", _ label: String = "Just tell me",
                          element: String = "staticText", identifier: String = "wsie.plate") -> AuditFinding {
    finding(type, label, element: element, identifier: identifier)
}

@Test(arguments: ["large-light", "large-dark", "small-default", "small-ax3"])
func plateTitleIsAcceptedOnEveryStateWhateverItsWords(config: String) {
    let audit = ledger(config: config, accessibilitySize: config == "small-ax3")
    #expect(audit.componentHits[plate.name] == 0)
    for (state, title) in [("gallery-buttons", "Just tell me"), ("decide-home", "Pick for me")] {
        let verdict = judgeWhole(audit, plateFinding("contrast", title), state: state)
        #expect(verdict == .reported("accepted on every state: plate button title (AuditComponents.json)"))
        #expect(audit.finish(state: state).isEmpty)
    }
    #expect(audit.componentHits[plate.name] == 2)
    #expect(audit.observed.isEmpty)
}

@Test(arguments: [
    plateFinding(identifier: ""),
    plateFinding(identifier: "wsie.plates"),
    plateFinding(identifier: "wsie.plate.subtitle"),
    plateFinding(identifier: "decide.justTellMe"),
    plateFinding(element: "button"),
    plateFinding("textClipped"),
])
func aFindingOffThePlateTitlesKeyStillFails(finding: AuditFinding) {
    for config in ["large-light", "large-dark"] {
        let audit = ledger(config: config)
        #expect(failed(judgeWhole(audit, finding, state: "gallery-buttons")), "\(config)")
        #expect(audit.componentHits[plate.name] == 0)
    }
}

private let notice = shippedComponents.first { $0.name == "diet notice line" }!

private func noticeFinding(_ label: String = "Ask for it without.",
                           identifier: String = notice.identifier) -> AuditFinding {
    finding("textClipped", label, identifier: identifier)
}

@Test func aDietNoticeClipIsReportedAtDefaultSizes() {
    for config in ["large-light", "large-dark", "small-default"] {
        let audit = ledger(config: config)
        for (state, line) in [("gallery-diet", "Sample disclosure"), ("reveal-ask-without", "Ask for it without.")] {
            #expect(judgeWhole(audit, noticeFinding(line), state: state)
                == .reported("accepted on every state: diet notice line (AuditComponents.json)"))
        }
        #expect(audit.componentHits[notice.name] == 2)
    }
}

private func why(_ verdict: AuditVerdict) -> String {
    if case .fails(let why) = verdict { return why }
    return ""
}

@Test func atTheLargestSizeNoBaselineEntryExcusesADietNotice() {
    // The words' own element, or the row around them, which has no identifier.
    let words = noticeFinding(), row = noticeFinding(identifier: "")
    for flagged in [words, row] {
        let audit = ledger(config: "small-ax3", accessibilitySize: true, baseline: [BaselineFinding(
            state: "gallery-diet", type: "textClipped", key: flagged.element!, configs: ["small-ax3"], reason: "r")])
        show(audit, 1, whole: [words.element!, row.element!])
        #expect(why(audit.judge(flagged, state: "gallery-diet")).contains("small-ax3 must pass it"))
        #expect(audit.observed.isEmpty)
        #expect(audit.finish(state: "gallery-diet").isEmpty)
        #expect(audit.componentHits[notice.name] == nil)
    }
    // Owed on a screen that cuts it, and judged once the state ends on another.
    let owed = ledger(config: "small-ax3", accessibilitySize: true)
    show(owed, 1, cut: [words.element!, row.element!])
    #expect(!failed(owed.judge(row, state: "gallery-diet")))
    show(owed, 2, whole: [key("Other")])
    #expect(owed.finish(state: "gallery-diet").filter { $0.contains("small-ax3 must pass it") }.count == 1)
    // The next state starts with nothing read: the same words are plain text there.
    #expect(why(judgeWhole(owed, row, state: "gallery-dish")).hasPrefix("new: "))
}

@Test func aNewFindingSaysWhereAMissedRulesIdentifierIs() {
    let row = noticeFinding(identifier: "")
    let words = noticeFinding().element!, other = noticeFinding("Other").element!
    func missed(_ carriers: String) -> String {
        "AuditComponents.json 'diet notice line' did not match: it takes a staticText with identifier "
            + "'wsie.dietNotice', which the tour has read on \(carriers) of this state"
    }
    let audit = ledger()
    #expect(why(judgeWhole(audit, row, state: "gallery-diet")).hasSuffix(missed("no element")))
    show(audit, 2, whole: [row.element!, other])
    #expect(why(audit.judge(row, state: "gallery-diet")).hasSuffix(missed("\(other)")))
    show(audit, 3, whole: [row.element!, other, words])
    #expect(why(audit.judge(row, state: "gallery-diet")).hasSuffix(missed("\(words)")))
    // Once the rule has matched, only a carrier of the same words is a miss.
    _ = audit.judge(noticeFinding(), state: "gallery-diet")
    #expect(why(audit.judge(row, state: "gallery-diet")).hasSuffix(missed("\(words)")))
    #expect(!why(judgeWhole(audit, finding("textClipped", "Elsewhere"), state: "gallery-diet")).contains("did not match"))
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
let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

@Test func shippedFilesDecode() throws {
    let uiTests = root.appendingPathComponent("UITests")
    let waivers = try AuditFiles.waivers(from: Data(contentsOf: uiTests.appendingPathComponent("AuditWaivers.json")))
    #expect(!waivers.isEmpty)
    _ = try AuditFiles.baseline(from: Data(contentsOf: uiTests.appendingPathComponent("AuditBaseline.json")))
}
