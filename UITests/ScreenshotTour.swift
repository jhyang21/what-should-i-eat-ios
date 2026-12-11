import XCTest

/// Visits every `TourRegistry` state. For each it saves a PNG per screen
/// (scrolling until a drag leaves `tour.end` in place, then checking that it
/// is on screen and clear of the pinned action bar), the accessibility tree,
/// and the accessibility audit, one call per type in `AuditPolicy.types`.
/// A finding that its rule fails and no `AuditWaivers.json` entry names
/// fails the tour (only textClipped findings can be waived); a waiver that
/// matched nothing in a full run fails it too. A `noElement` entry fails the
/// tour when its state, once visited, had no finding with no element, had
/// more than the entry's count, or shows no element with the entry's text.
/// Findings a rule reports, and waived ones, go to `<state>.reported.txt`
/// (DesignDoc.md, section 9).
///
/// Runs only when the runner sees `WSIE_TOUR_OUT` (xcodebuild passes
/// `TEST_RUNNER_WSIE_TOUR_OUT` through), so the plain CI test run skips it.
///
///     WSIE_TOUR_OUT        folder on the host for the output
///     WSIE_TOUR_CONFIG     subfolder name, e.g. large-dark
///     WSIE_TOUR_TEXT_SIZE  a UIContentSizeCategory raw value, e.g.
///                          UICTContentSizeCategoryAccessibilityXL (AX3)
///     WSIE_TOUR_ONLY       comma-separated state names to visit
///
/// Appearance is set on the simulator before the run (`simctl ui appearance`).
final class ScreenshotTour: XCTestCase {
    /// Stops a page that never reaches its bottom from looping. A guard,
    /// not a budget: the longest page at AX3 is well under it.
    private static let maxScreensPerState = 40
    /// Points the end line may move across a drag, or between two screens,
    /// and still count as "the page did not move". Under one point:
    /// rounding, not a scroll.
    private static let stillTolerance: CGFloat = 1
    /// Points the end line may overlap the pinned bar and still count as
    /// clear of it: rounding, not a covered line.
    private static let coverTolerance: CGFloat = 1
    /// How long a state may take to appear after launch.
    private static let readyTimeout: TimeInterval = 20
    /// One scroll step: drag from this share of the screen height to the next.
    private static let dragFrom = CGVector(dx: 0.5, dy: 0.72)
    private static let dragTo = CGVector(dx: 0.5, dy: 0.28)
    /// Holding at the end of a drag stops momentum, so screens overlap
    /// instead of skipping content.
    private static let dragHold: TimeInterval = 0.4
    private static let dragPress: TimeInterval = 0.05
    /// Drags allowed for one step. The audit can scroll the page back to the
    /// same point on every screen, as far as the top (screenshots run
    /// 48702113627, gallery-dish), so getting back takes one drag per screen
    /// already shown, and one more steps down. A guard.
    private static let maxDragsPerStep = maxScreensPerState + 1

    @MainActor
    func testTour() throws {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["WSIE_TOUR_OUT"], !out.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_WSIE_TOUR_OUT to run the screenshot tour.")
        }
        continueAfterFailure = true
        let config = env["WSIE_TOUR_CONFIG"].flatMap { $0.isEmpty ? nil : $0 } ?? "local"
        let folder = URL(fileURLWithPath: out, isDirectory: true).appendingPathComponent(config, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var extraArguments: [String] = []
        let textSize = env["WSIE_TOUR_TEXT_SIZE"] ?? ""
        if !textSize.isEmpty {
            extraArguments += ["-UIPreferredContentSizeCategoryName", textSize]
        }
        // The raw values of the AX sizes all contain "Accessibility"; the
        // design lint reads screenshots.yml the same way.
        let accessibilitySize = textSize.contains("Accessibility")
        // run_tour.sh always passes the variable; empty means every state.
        let only = env["WSIE_TOUR_ONLY"].flatMap { $0.isEmpty ? nil : Set($0.split(separator: ",").map(String.init)) }

        let states = TourRegistry.states.filter { only?.contains($0.name) ?? true }
        XCTAssertFalse(states.isEmpty, "WSIE_TOUR_ONLY matched no state")
        XCTAssertEqual(Set(TourRegistry.states.map(\.name)).count, TourRegistry.states.count, "state names must be unique")

        let ledger = AuditLedger(file: try AuditWaivers.load(), config: config)
        for state in states {
            XCTContext.runActivity(named: state.name) { _ in
                visit(state, config: config, extraArguments: extraArguments, accessibilitySize: accessibilitySize,
                      folder: folder, ledger: ledger)
            }
        }
        // A part run may skip the page a waiver is for, so only a full run
        // can call a waiver unused.
        if only == nil {
            for waiver in ledger.unused {
                XCTFail("AuditWaivers.json: the waiver for '\(waiver.identifier)' matched no textClipped finding in \(config); remove it or drop \(config) from it")
            }
        }
    }

    @MainActor
    private func visit(_ state: TourState, config: String, extraArguments: [String], accessibilitySize: Bool,
                       folder: URL, ledger: AuditLedger) {
        let app = XCUIApplication()
        app.launchArguments = state.launchArguments + extraArguments
        app.launch()
        defer { app.terminate() }

        let ready = app.descendants(matching: .any)[state.readyIdentifier]
        guard ready.waitForExistence(timeout: Self.readyTimeout) else {
            XCTFail("\(state.name): \(state.readyIdentifier) never appeared")
            save(app.debugDescription, to: folder.appendingPathComponent("\(state.name).tree.txt"))
            return
        }
        state.check?(app)
        if let entry = ledger.noElementEntry(state: state.name),
           !app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", entry.text)).firstMatch.exists {
            XCTFail("AuditWaivers.json: the noElement entry for \(state.name) names text no element here carries: \(entry.text)")
        }

        let end = app.descendants(matching: .any)[TourID.end]
        var failed: [String] = []
        // Kept apart from `failed`: contact_sheet.py counts every line of
        // <state>.audit.txt as an audit issue.
        var reported: [String] = []
        var scrollLog: [String] = []
        var reachedBottom = false
        for screen in 1...Self.maxScreensPerState {
            let shot = XCUIScreen.main.screenshot()
            let png = shot.pngRepresentation
            let stem = "\(state.name)-\(String(format: "%02d", screen))"
            save(png, to: folder.appendingPathComponent("\(stem).png"))
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = "\(config)/\(stem)"
            attachment.lifetime = .keepAlways
            add(attachment)

            let shownY = end.exists ? end.frame.minY : nil
            audit(app, state: state.name, screen: stem, accessibilitySize: accessibilitySize, ledger: ledger,
                  failed: &failed, reported: &reported)
            // No end line: one screen is enough to show the page; the
            // failure is reported below.
            guard let shownY else { break }
            // The audit can scroll the page and leave it moved (screenshots
            // run 48702113627: 21 of 46 AX3 screens, each page back to one
            // fixed point), so the step is measured from where this screen
            // was shown, not from where the audit left the page.
            scrollLog.append("\(stem): end line y \(shownY) when shown, \(end.frame.minY) after the audit")
            guard let nextY = stepDown(app, end: end, from: shownY) else {
                XCTFail("\(stem): \(Self.maxDragsPerStep) drags did not move the page a step down")
                break
            }
            if abs(nextY - shownY) < Self.stillTolerance {
                reachedBottom = true
                break
            }
        }

        if !end.exists {
            XCTFail("\(state.name): the page has no \(TourID.end) line")
        } else if reachedBottom {
            let problem = endLineProblem(app, end: end)
            if state.endLineIsCovered {
                // The fixture proves the check can fail.
                XCTAssertEqual(problem, .coveredByPinnedBar, "\(state.name): the end-line check did not report the covered end line")
            } else if let problem {
                XCTFail("\(state.name): at the bottom of the page, \(TourID.end) \(problem.rawValue)")
            }
        } else {
            XCTFail("\(state.name): the page did not reach its bottom in \(Self.maxScreensPerState) screens")
        }
        // Here, not in testTour: only a state whose audit ran can call its entry unused.
        if ledger.noElementUnused(state: state.name) {
            XCTFail("AuditWaivers.json: the noElement entry for \(state.name) in \(config) matched no finding; remove it")
        }

        save(app.debugDescription, to: folder.appendingPathComponent("\(state.name).tree.txt"))
        save((failed.isEmpty ? ["no issues"] : failed).joined(separator: "\n") + "\n",
             to: folder.appendingPathComponent("\(state.name).audit.txt"))
        save((reported.isEmpty ? ["none"] : reported).joined(separator: "\n") + "\n",
             to: folder.appendingPathComponent("\(state.name).reported.txt"))
        save(scrollLog.joined(separator: "\n") + "\n", to: folder.appendingPathComponent("\(state.name).scroll.txt"))
    }

    /// Drags until the end line sits above `shownY` (the next screen) or a
    /// drag leaves it in place (the bottom). Stopping at the first drag past
    /// `shownY` keeps a step to one drag at most, so screens still overlap.
    /// Pixels cannot tell the bottom: the scroll bar is still fading there,
    /// so two screens differ (screenshots run 48675867887). Returns where the
    /// end line stopped, or nil if neither happened in `maxDragsPerStep` drags.
    @MainActor
    private func stepDown(_ app: XCUIApplication, end: XCUIElement, from shownY: CGFloat) -> CGFloat? {
        var y = end.frame.minY
        for _ in 1...Self.maxDragsPerStep {
            let start = app.coordinate(withNormalizedOffset: Self.dragFrom)
            let stop = app.coordinate(withNormalizedOffset: Self.dragTo)
            start.press(forDuration: Self.dragPress, thenDragTo: stop, withVelocity: .slow, thenHoldForDuration: Self.dragHold)
            let after = end.frame.minY
            if abs(after - y) < Self.stillTolerance || after < shownY - Self.stillTolerance {
                return after
            }
            y = after
        }
        return nil
    }

    enum EndLineProblem: String {
        case offScreen = "is not on screen"
        case coveredByPinnedBar = "is under the pinned action bar"
    }

    /// Frame, not isHittable: SwiftUI static text on screen can read as not
    /// hittable (screenshots run 48669187392, gallery-glyphs).
    @MainActor
    private func endLineProblem(_ app: XCUIApplication, end: XCUIElement) -> EndLineProblem? {
        guard app.windows.firstMatch.frame.contains(end.frame) else { return .offScreen }
        let bar = app.descendants(matching: .any)[TourID.pinnedActionBar]
        // A null intersection (no overlap) has zero height.
        if bar.exists, end.frame.intersection(bar.frame).height >= Self.coverTolerance {
            return .coveredByPinnedBar
        }
        return nil
    }

    /// Audits what is on screen, one call per type in `AuditPolicy.types`.
    /// A finding its rule fails and no waiver names goes to `failed` and
    /// fails the test (the handler returns false); reported and waived
    /// findings go to `reported`.
    @MainActor
    private func audit(_ app: XCUIApplication, state: String, screen: String, accessibilitySize: Bool, ledger: AuditLedger,
                       failed: inout [String], reported: inout [String]) {
        for (name, type, rule) in AuditPolicy.types {
            var fails: [String] = []
            var reports: [String] = []
            do {
                try app.performAccessibilityAudit(for: type) { issue in
                    let element = issue.element.map { "\($0.elementType) '\($0.label)' id=\($0.identifier) frame=\($0.frame)" } ?? "no element"
                    let line = "\(screen): [\(name)] \(issue.compactDescription) | \(element) | \(issue.detailedDescription)"
                    if !rule.fails(identifier: issue.element?.identifier, accessibilitySize: accessibilitySize) {
                        reports.append(line)
                        return true
                    }
                    if ledger.waive(issue.auditType, identifier: issue.element?.identifier, state: state) {
                        reports.append("\(screen): waived: [\(name)] \(issue.compactDescription) | \(element)")
                        return true
                    }
                    fails.append(line)
                    return false
                }
            } catch {
                let line = "\(screen): [\(name)] audit did not run: \(error)"
                // A rule that can fail a finding fails a call that did not run.
                if rule.fails(identifier: nil, accessibilitySize: accessibilitySize) {
                    fails.append(line)
                    XCTFail(line)
                } else {
                    reports.append(line)
                }
            }
            failed += fails
            reported += reports
        }
    }

    private func save(_ text: String, to url: URL) {
        save(Data(text.utf8), to: url)
    }

    private func save(_ data: Data, to url: URL) {
        do {
            try data.write(to: url)
        } catch {
            XCTFail("could not write \(url.lastPathComponent): \(error)")
        }
    }
}
