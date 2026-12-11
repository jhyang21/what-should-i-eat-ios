import XCTest

/// Visits every `TourRegistry` state. For each it saves a PNG per screen
/// (scrolling until a drag leaves `tour.end` in place, then checking that it
/// is on screen), the accessibility tree, and the result of
/// `performAccessibilityAudit()` with no waivers.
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
    /// Points the end line may move between screens and still count as
    /// "the page did not move". Under one point: rounding, not a scroll.
    private static let stillTolerance: CGFloat = 1
    /// XCTest's code for "Audit failed to complete in time". On the 3-core
    /// CI simulator two of 36 audits hit XCTest's own time limit (screenshots
    /// run 48669187392); the tour runs such an audit once more.
    private static let auditErrorDomain = "com.apple.xcode.xctest.accessibilityAudit"
    private static let auditTimedOutCode = -56
    /// How long a state may take to appear after launch.
    private static let readyTimeout: TimeInterval = 20
    /// One scroll step: drag from this share of the screen height to the next.
    private static let dragFrom = CGVector(dx: 0.5, dy: 0.72)
    private static let dragTo = CGVector(dx: 0.5, dy: 0.28)
    /// Holding at the end of a drag stops momentum, so screens overlap
    /// instead of skipping content.
    private static let dragHold: TimeInterval = 0.4
    private static let dragPress: TimeInterval = 0.05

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
        if let size = env["WSIE_TOUR_TEXT_SIZE"], !size.isEmpty {
            extraArguments += ["-UIPreferredContentSizeCategoryName", size]
        }
        // run_tour.sh always passes the variable; empty means every state.
        let only = env["WSIE_TOUR_ONLY"].flatMap { $0.isEmpty ? nil : Set($0.split(separator: ",").map(String.init)) }

        let states = TourRegistry.states.filter { only?.contains($0.name) ?? true }
        XCTAssertFalse(states.isEmpty, "WSIE_TOUR_ONLY matched no state")
        XCTAssertEqual(Set(TourRegistry.states.map(\.name)).count, TourRegistry.states.count, "state names must be unique")

        for state in states {
            XCTContext.runActivity(named: state.name) { _ in
                visit(state, config: config, extraArguments: extraArguments, folder: folder)
            }
        }
    }

    @MainActor
    private func visit(_ state: TourState, config: String, extraArguments: [String], folder: URL) {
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

        let end = app.descendants(matching: .any)[TourID.end]
        var auditLog: [String] = []
        var previousEndY: CGFloat?
        var reachedBottom = false
        for screen in 1...Self.maxScreensPerState {
            // The page is at its bottom when a drag leaves the end line where
            // it was. Pixels cannot tell: the scroll bar is still fading at
            // the bottom, so two screens there differ (screenshots run
            // 48675867887, gallery-colors ran to the screen limit).
            let endY = end.exists ? end.frame.minY : nil
            // No end line: one screen is enough to show the page; the
            // failure is reported below.
            if endY == nil && screen > 1 { break }
            if let endY, let previousEndY, abs(endY - previousEndY) < Self.stillTolerance {
                reachedBottom = true
                break
            }
            previousEndY = endY
            let shot = XCUIScreen.main.screenshot()
            let png = shot.pngRepresentation
            let stem = "\(state.name)-\(String(format: "%02d", screen))"
            save(png, to: folder.appendingPathComponent("\(stem).png"))
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = "\(config)/\(stem)"
            attachment.lifetime = .keepAlways
            add(attachment)

            auditLog += audit(app, screen: stem)

            let start = app.coordinate(withNormalizedOffset: Self.dragFrom)
            let stop = app.coordinate(withNormalizedOffset: Self.dragTo)
            start.press(forDuration: Self.dragPress, thenDragTo: stop, withVelocity: .slow, thenHoldForDuration: Self.dragHold)
        }

        if !end.exists {
            XCTFail("\(state.name): the page has no \(TourID.end) line")
        } else if reachedBottom {
            // Frame, not isHittable: SwiftUI static text on screen can read
            // as not hittable (screenshots run 48669187392, gallery-glyphs).
            let window = app.windows.firstMatch
            if !(end.exists && window.frame.contains(end.frame)) {
                XCTFail("\(state.name): at the bottom of the page, but \(TourID.end) is not on screen")
            }
        } else {
            XCTFail("\(state.name): the page did not reach its bottom in \(Self.maxScreensPerState) screens")
        }

        save(app.debugDescription, to: folder.appendingPathComponent("\(state.name).tree.txt"))
        let summary = auditLog.isEmpty ? ["no issues"] : auditLog
        save(summary.joined(separator: "\n") + "\n", to: folder.appendingPathComponent("\(state.name).audit.txt"))
    }

    /// Runs the full audit on what is on screen. Every issue fails the test;
    /// there are no waivers. Returns the issues for the audit log.
    @MainActor
    private func audit(_ app: XCUIApplication, screen: String, isRetry: Bool = false) -> [String] {
        var found: [String] = []
        do {
            try app.performAccessibilityAudit(for: .all) { issue in
                let element = issue.element.map { "\($0.elementType) '\($0.label)' id=\($0.identifier) frame=\($0.frame)" } ?? "no element"
                found.append("\(screen): \(issue.compactDescription) | \(element) | \(issue.detailedDescription)")
                return false
            }
        } catch {
            let nsError = error as NSError
            if !isRetry, nsError.domain == Self.auditErrorDomain, nsError.code == Self.auditTimedOutCode {
                return audit(app, screen: screen, isRetry: true)
            }
            found.append("\(screen): audit did not run: \(error)")
            XCTFail("\(screen): audit did not run: \(error)")
        }
        return found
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
