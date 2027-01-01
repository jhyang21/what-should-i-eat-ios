import TourAudit
import XCTest

/// Visits every `TourRegistry` state. For each it saves a PNG per screen
/// (scrolling until a drag leaves `tour.end` in place, then checking that it
/// is on screen and clear of the pinned action bar), the accessibility tree,
/// and the accessibility audit, one call per type in `AuditPolicy.types`
/// (TourAudit package target). `AuditLedger` judges each finding: it fails
/// the tour unless its type is ratcheted and `AuditBaseline.json` lists it,
/// or it is capped text that `AuditWaivers.json` waives for the state. A
/// baseline entry or a waiver the state no longer shows fails it too. Findings that do not fail go to `<state>.reported.txt`,
/// each audit call's time to `<state>.calls.tsv`, and every ratcheted finding
/// seen to `baseline.json`, this configuration's part of a proposed baseline
/// (DesignDoc.md, section 9). A shard (one job of a configuration split
/// across several, `TourShard`) visits its share of the states and tags the
/// files it writes for the whole configuration: `baseline.1-of-2.json` and
/// `clear-top.1-of-2.txt`.
///
/// Runs only when the runner sees `WSIE_TOUR_OUT` (xcodebuild passes
/// `TEST_RUNNER_WSIE_TOUR_OUT` through), so the plain CI test run skips it.
///
///     WSIE_TOUR_OUT        folder on the host for the output
///     WSIE_TOUR_CONFIG     subfolder name, e.g. large-dark
///     WSIE_TOUR_TEXT_SIZE  a UIContentSizeCategory raw value, e.g.
///                          UICTContentSizeCategoryAccessibilityXL (AX3)
///     WSIE_TOUR_ONLY       comma-separated state names to visit
///     WSIE_TOUR_SHARD      k-of-n: visit shard k of n (`TourShard`);
///                          empty for every state
///     WSIE_TOUR_XCODE      the Xcode version the run uses; the tour fails
///                          when an audit exemption was probed on another
///                          (`AuditPolicy.xcodeProblems`)
///
/// Appearance is set on the simulator before the run (`simctl ui appearance`).
final class ScreenshotTour: XCTestCase {
    /// Stops a page that never reaches its bottom from looping. A guard,
    /// not a budget: the longest page at AX3 is well under it.
    private static let maxScreensPerState = 40
    /// How long a state may take to appear after launch.
    private static let readyTimeout: TimeInterval = 20
    /// One scroll step: drag from this share of the screen height to the next.
    private static let dragFrom = CGVector(dx: 0.5, dy: 0.72)
    private static let dragTo = CGVector(dx: 0.5, dy: 0.28)
    /// One sideways step in a row (`TourRow`): the same, by the row's width.
    private static let rowDragFrom = CGVector(dx: 0.75, dy: 0.5)
    private static let rowDragTo = CGVector(dx: 0.25, dy: 0.5)
    /// Holding at the end of a drag stops momentum, so screens overlap
    /// instead of skipping content.
    private static let dragHold: TimeInterval = 0.4
    private static let dragPress: TimeInterval = 0.05
    /// Drags allowed for one step. The audit can scroll the page back to the
    /// same point on every screen, as far as the top (screenshots run
    /// 48702113627, gallery-dish), so getting back takes one drag per screen
    /// already shown, and one more steps down. A guard.
    private static let maxDragsPerStep = maxScreensPerState + 1
    /// After a drag the page may still move: gallery-chips screen 02 at AX3
    /// was shot with the end line at y 765, and the page came to rest at 759
    /// (screenshots run 49092293282). A screen shot mid-scroll differs from
    /// run to run. So a step, after the audit and after each drag, reads the
    /// end line every `restInterval` until two reads in a row agree to
    /// `AuditScreen.frameNoise` (`TourStep.rest`), and fails rather than
    /// step from or shoot a page still moving after `maxRestReads` reads.
    /// `restInterval` sets the slowest motion seen as moving (0.01 pt in
    /// 0.2 s); `maxRestReads` is a guard. Owner: design module. Go when
    /// XCUITest can wait for a scroll view to stop. The scroll log gives
    /// each step's wait.
    static let restInterval: TimeInterval = 0.2
    private static let maxRestReads = 25
    /// What a state's check has to say of its reads. `visit` empties it
    /// before the check and starts the state's scroll log with it.
    @MainActor static var checkLog: [String] = []

    private static var textSize: String { ProcessInfo.processInfo.environment["WSIE_TOUR_TEXT_SIZE"] ?? "" }
    /// Whether this run is at an accessibility text size. The raw values of
    /// the AX sizes all contain "Accessibility"; the design lint reads
    /// UITests/TourMatrix.json the same way.
    static var usesAccessibilityText: Bool { textSize.contains("Accessibility") }

    @MainActor
    func testTour() throws {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["WSIE_TOUR_OUT"], !out.isEmpty else {
            throw XCTSkip("Set TEST_RUNNER_WSIE_TOUR_OUT to run the screenshot tour.")
        }
        continueAfterFailure = true
        let config = env["WSIE_TOUR_CONFIG"].flatMap { $0.isEmpty ? nil : $0 } ?? "local"
        let folder = URL(fileURLWithPath: out, isDirectory: true).appendingPathComponent(config, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)  // tour-failure: setup

        var extraArguments: [String] = []
        if !Self.textSize.isEmpty {
            extraArguments += ["-UIPreferredContentSizeCategoryName", Self.textSize]
        }
        let accessibilitySize = Self.usesAccessibilityText
        // run_tour.sh always passes the variable; empty means every state.
        let only = env["WSIE_TOUR_ONLY"].flatMap { $0.isEmpty ? nil : Set($0.split(separator: ",").map(String.init)) }

        let shard: TourShard?
        let mine: [TourState]
        do {
            shard = try TourShard.parse(env["WSIE_TOUR_SHARD"] ?? "")  // tour-failure: caught
            if let shard {
                let weights = try TourWeights.decode(AuditTypes.bundled("TourWeights"))  // tour-failure: caught
                mine = try shard.pick(TourRegistry.states) { try weights.weight(of: $0.name, in: config) }  // tour-failure: caught
            } else {
                mine = TourRegistry.states
            }
        } catch {
            XCTFail("\(error)")  // tour-failure: setup
            return
        }
        let named = { (state: TourState) in only?.contains(state.name) ?? true }
        XCTAssertTrue(TourRegistry.states.contains(where: named), "WSIE_TOUR_ONLY matched no state")  // tour-failure: setup
        // Shard first, then filter, so a state's shard does not depend on
        // WSIE_TOUR_ONLY. A shard may then have nothing to visit.
        let states = mine.filter(named)
        let tagged = { (stem: String, ext: String) in
            folder.appendingPathComponent(shard.map { "\(stem).\($0.tag).\(ext)" } ?? "\(stem).\(ext)")
        }
        XCTAssertEqual(Set(TourRegistry.states.map(\.name)).count, TourRegistry.states.count, "state names must be unique")  // tour-failure: setup

        // An exemption holds only on the Xcode its probe ran on.
        let xcode = env["WSIE_TOUR_XCODE"] ?? ""
        XCTAssertFalse(xcode.isEmpty, "WSIE_TOUR_XCODE is empty; run_tour.sh passes the Xcode version")  // tour-failure: setup
        for problem in AuditPolicy.xcodeProblems(running: xcode) {
            XCTFail(problem)  // tour-failure: setup
        }
        XCTAssertEqual(Set(AuditPolicy.typeNames), Set(AuditTypes.byName.keys), "AuditTypes.byName must map every AuditPolicy type")  // tour-failure: setup

        let ledger = AuditLedger(
            config: config,
            accessibilitySize: accessibilitySize,
            waivers: try AuditFiles.waivers(from: AuditTypes.bundled("AuditWaivers")),  // tour-failure: setup
            baseline: try AuditFiles.baseline(from: AuditTypes.bundled("AuditBaseline")),  // tour-failure: setup
            components: try AuditFiles.components(from: AuditTypes.bundled("AuditComponents"))  // tour-failure: setup
        )
        guard let clearTop = clearTop(extraArguments: extraArguments) else {
            XCTFail("\(TourID.galleryIndex) never appeared, so the tour cannot tell where the status bar ends")  // tour-failure: clear-top
            return
        }
        save("clear top y \(clearTop)\n", to: tagged("clear-top", "txt"))
        for state in states {
            XCTContext.runActivity(named: state.name) { _ in
                visit(state, config: config, extraArguments: extraArguments, folder: folder, ledger: ledger,
                      clearTop: clearTop)
            }
        }
        if let again = self.clearTop(extraArguments: extraArguments) {
            save("clear top y \(clearTop)\nsecond read y \(again)\n", to: tagged("clear-top", "txt"))
            if ClearTop.moved(clearTop, again) {
                XCTFail("the clear top read \(clearTop) at the start of the run and \(again) at the end, so the gallery index heading no longer marks where the status bar ends (DesignDoc.md, section 9)")  // tour-failure: clear-top
            }
        } else {
            XCTFail("\(TourID.galleryIndex) never appeared at the end of the run, so the clear top cannot be checked")  // tour-failure: clear-top
        }
        save(try AuditFiles.encode(ledger.observed), to: tagged("baseline", "json"))  // tour-failure: file
        save(ledger.componentHits.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)\n" }.joined(),
             to: tagged("components", "txt"))
    }

    /// The top of the screen's clear part: where the gallery index's heading
    /// sits before any scroll. Above it the status bar and the blur iOS draws
    /// under it cover the page, and the audit flagged text there on one run
    /// and not the next ('6 reviews' at y 17 on gallery-longPlaces-09 at AX3,
    /// screenshots run 48915843364). It depends on the device only: 78 pt on
    /// the large phone and 63 pt on the small one, at every text size (run
    /// 48903119552), so the tour measures it at the start of a run and again
    /// at the end. The measure assumes the heading is the first element below
    /// the status bar, so an element that starts above it without holding it
    /// fails the tour (`ClearTop`, DesignDoc.md section 9); `audit` asks the
    /// same of every state's first screen.
    @MainActor
    private func clearTop(extraArguments: [String]) -> CGFloat? {
        let app = XCUIApplication()
        app.launchArguments = [TourID.fixtureArgument, TourID.galleryFixture] + extraArguments
        app.launch()
        defer { app.terminate() }
        let heading = app.descendants(matching: .any)[TourID.galleryIndex]
        guard heading.waitForExistence(timeout: Self.readyTimeout) else { return nil }
        let frame = heading.frame
        let top = frame.minY
        let window = app.windows.firstMatch.frame
        do {
            for problem in Self.coverTop(Self.elements(in: try app.snapshot()), top: top, heading: frame,  // tour-failure: caught
                                         headingID: TourID.galleryIndex, window: window) {
                XCTFail("launch: \(problem)")  // tour-failure: clear-top
            }
        } catch {
            XCTFail("could not read the accessibility tree to check what sits above \(TourID.galleryIndex): \(error)")  // tour-failure: clear-top
        }
        return top
    }

    /// One line for each element that starts above `top` without holding
    /// `heading` (`ClearTop.sitsAbove`): something other than the status bar
    /// covers the top of the page, so the clear top is wrong there.
    @MainActor
    private static func coverTop(_ all: [any XCUIElementSnapshot], top: CGFloat, heading: CGRect, headingID: String,
                                 window: CGRect) -> [String] {
        all.filter {
            $0.identifier != headingID
                && ClearTop.sitsAbove($0.frame, top: top, heading: heading, window: window,
                                      isOther: $0.elementType == .other, label: $0.label, identifier: $0.identifier)
        }.map {
            "\($0.elementType) '\($0.label)' (id '\($0.identifier)', \($0.frame.size.width) wide) at y \($0.frame.minY) starts above the clear top (y \(top)) without holding \(headingID), so something other than the status bar covers the top of the page; a screen with a bar above its first heading needs its own probe (DesignDoc.md, section 9)"
        }
    }

    /// Every element in a snapshot tree, parents first.
    @MainActor
    static func elements(in node: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
        [node] + node.children.flatMap { elements(in: $0) }
    }

    /// Every element's place in a snapshot tree by key, with the scroll
    /// views above it, outermost first. `scrollViews` are those above `node`.
    @MainActor
    private static func places(in node: any XCUIElementSnapshot,
                               scrollViews: [CGRect] = []) -> [AuditElementKey: [AuditPlace]] {
        let inside = node.elementType == .scrollView ? scrollViews + [node.frame] : scrollViews
        var found = [key(node): [AuditPlace(frame: node.frame, scrollViews: scrollViews)]]
        for child in node.children {
            found.merge(places(in: child, scrollViews: inside)) { $0 + $1 }
        }
        return found
    }

    @MainActor
    private func visit(_ state: TourState, config: String, extraArguments: [String], folder: URL, ledger: AuditLedger,
                       clearTop: CGFloat) {
        let app = XCUIApplication()
        app.launchArguments = state.launchArguments + extraArguments
        app.launch()
        defer { app.terminate() }

        let ready = app.descendants(matching: .any)[state.readyIdentifier]
        guard ready.waitForExistence(timeout: Self.readyTimeout) else {
            XCTFail("\(state.name): \(state.readyIdentifier) never appeared")  // tour-failure: state
            save(app.debugDescription, to: folder.appendingPathComponent("\(state.name).tree.txt"))
            return
        }
        Self.checkLog = []
        state.check?(app)

        let end = app.descendants(matching: .any)[TourID.end]
        var failed: [String] = []
        // Kept apart from `failed`: contact_sheet.py counts every line of
        // <state>.audit.txt as an audit issue, but for `retried` lines.
        var reported: [String] = []
        // Lines of calls given a second call (`AuditLedger.retry`): in
        // <state>.audit.txt, but they fail no test.
        var retried: [String] = []
        var calls: [String] = []
        var scrollLog = Self.checkLog
        var reachedBottom = false
        var screen = 0
        var swept: Set<String> = []
        var rowsSeen: [TourRow] = []
        var moveLog: [String] = []
        func shoot(_ stem: String) {
            let shot = XCUIScreen.main.screenshot()
            save(shot.pngRepresentation, to: folder.appendingPathComponent("\(stem).png"))
            let attachment = XCTAttachment(screenshot: shot)
            attachment.name = "\(config)/\(stem)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        func show() -> ShownScreen {
            screen += 1
            let stem = "\(state.name)-\(String(format: "%02d", screen))"
            shoot(stem)
            let shownY = end.exists ? end.frame.minY : nil
            let audited = audit(app, state: state, screen: screen, stem: stem, ledger: ledger, clearTop: clearTop,
                                pass: .shown(canMove: shownY != nil),
                                failed: &failed, reported: &reported, retried: &retried, calls: &calls)
            if let shownY, !audited.toMove.isEmpty {
                let ended = moveForRetry(app, end: end, from: shownY)
                moveLog.append("\(stem): moved for a second audit call, end line from y \(shownY); it ended \(ended)")
                if case .moving = ended {
                    XCTFail("\(stem): the end line still moved \(Self.maxRestReads) reads after the move for a second audit call")  // tour-failure: state
                }
                shoot(AuditLedger.movedStem(stem))
                _ = audit(app, state: state, screen: screen, stem: stem, ledger: ledger, clearTop: clearTop,
                          pass: .moved(audited.toMove),
                          failed: &failed, reported: &reported, retried: &retried, calls: &calls)
            }
            rowsSeen += audited.rows
            return ShownScreen(stem: stem, endY: shownY, page: audited.page, rows: audited.rows.filter(\.isInView))
        }
        screens: while screen < Self.maxScreensPerState {
            let shown = show()
            let stem = shown.stem
            let maxStep = shown.page.size.height
            // No end line: one screen is enough to show the page; the
            // failure is reported below.
            guard let shownY = shown.endY else { break }
            // The audit can scroll the page and leave it moved (screenshots
            // run 48702113627: 21 of 46 AX3 screens, each page back to one
            // fixed point), so the step is measured from where this screen
            // was shown, not from where the audit left the page.
            let auditedY = end.frame.minY
            for row in shown.rows where row.isCut && swept.insert(row.label).inserted {
                if let problem = sweep(app, row: row, end: end, log: &scrollLog, show: show) {
                    XCTFail("\(stem): row '\(row.label)' \(problem)")  // tour-failure: state
                }
            }
            var waited: TimeInterval = 0
            let step = stepDown(app, end: end, from: shownY, maxStep: maxStep, waited: &waited)
            scrollLog.append("\(stem): end line y \(shownY) when shown, \(auditedY) after the audit; "
                             + "\(String(format: "%.2f", waited)) s for the next step to rest; it ended \(step)")
            let nextY: CGFloat
            switch step {
            case .rests(let y):
                nextY = y
            case .stuck:
                XCTFail("\(stem): \(Self.maxDragsPerStep) drags did not move the page a step down")  // tour-failure: state
                break screens
            case .moving(let drags):
                let when = drags == 0 ? "after the audit" : "after drag \(drags) of the step"
                XCTFail("\(stem): the end line still moved \(Self.maxRestReads) reads \(when), so the tour stopped rather than step from or shoot a moving page")  // tour-failure: state
                break screens
            case .pastOverlap(let y, let drags):
                let by = drags == 0 ? "the audit" : "drag \(drags) of the step"
                XCTFail("\(stem): \(by) left the end line at y \(y), \(shownY - y) pt past y \(shownY) where this screen showed it (y \(auditedY) after the audit), and the part that shows the page is \(maxStep) pt high, so the next screen would not overlap this one and a strip of the page would be neither shot nor judged")  // tour-failure: state
                break screens
            }
            if TourStep.isBottom(restY: nextY, shownY: shownY) {
                reachedBottom = true
                break
            }
        }

        if !end.exists {
            XCTFail("\(state.name): the page has no \(TourID.end) line")  // tour-failure: state
        } else if reachedBottom {
            let problem = endLineProblem(app, end: end)
            if state.endLineIsCovered {
                // The fixture proves the check can fail.
                XCTAssertEqual(problem, .coveredByPinnedBar, "\(state.name): the end-line check did not report the covered end line")  // tour-failure: state
            } else if let problem {
                XCTFail("\(state.name): at the bottom of the page, \(TourID.end) \(problem.rawValue)")  // tour-failure: state
            }
        } else {
            XCTFail("\(state.name): the page did not reach its bottom in \(Self.maxScreensPerState) screens")  // tour-failure: state
        }
        for label in TourRow.neverDragged(rowsSeen, dragged: swept) {
            XCTFail("\(state.name): row '\(label)' is cut at its right edge and no screen the tour drags rows on showed it whole, so its cut items were never judged")  // tour-failure: state
        }
        // Here, not in testTour: only a state whose screens were all
        // audited can settle what it owes and call its baseline entries
        // stale.
        for problem in ledger.finish(state: state.name) {
            failed.append(problem)
            XCTFail(problem)  // tour-failure: logged
        }

        save(app.debugDescription, to: folder.appendingPathComponent("\(state.name).tree.txt"))
        save((failed.isEmpty && retried.isEmpty ? ["no issues"] : failed + retried).joined(separator: "\n") + "\n",
             to: folder.appendingPathComponent("\(state.name).audit.txt"))
        save((reported.isEmpty ? ["none"] : reported).joined(separator: "\n") + "\n",
             to: folder.appendingPathComponent("\(state.name).reported.txt"))
        save((["screen\ttype\tseconds\tresult\tload"] + calls).joined(separator: "\n") + "\n",
             to: folder.appendingPathComponent("\(state.name).calls.tsv"))
        save((scrollLog + moveLog).joined(separator: "\n") + "\n", to: folder.appendingPathComponent("\(state.name).scroll.txt"))
    }

    /// Where the top edge of `element` comes to rest; nil when it still
    /// moves after `maxRestReads` reads.
    @MainActor
    static func restingY(_ element: XCUIElement) -> CGFloat? {
        rest { element.frame.minY }
    }

    /// One step down (`TourStep.down`), each wait timed into `waited`.
    /// Pixels cannot tell the bottom: the scroll bar is still fading there,
    /// so two screens differ (screenshots run 48675867887).
    @MainActor
    private func stepDown(_ app: XCUIApplication, end: XCUIElement, from shownY: CGFloat, maxStep: CGFloat,
                          waited: inout TimeInterval) -> TourStep.End {
        func rested() -> CGFloat? {
            let began = Date()
            defer { waited += Date().timeIntervalSince(began) }
            return Self.restingY(end)
        }
        return TourStep.down(from: shownY, maxStep: maxStep, maxDrags: Self.maxDragsPerStep,
                             rested: { rested() }, drag: { drag(app, from: Self.dragFrom, to: Self.dragTo) })
    }

    /// Moves the page for a second audit call (`TourStep.moveForRetry`).
    @MainActor
    private func moveForRetry(_ app: XCUIApplication, end: XCUIElement, from shownY: CGFloat) -> TourStep.End {
        let height = app.frame.height
        return TourStep.moveForRetry(from: shownY, maxDrag: (Self.dragFrom.dy - Self.dragTo.dy) * height,
                                     maxDrags: Self.maxDragsPerStep, rested: { Self.restingY(end) }, drag: { points in
            let start = points > 0 ? Self.dragTo : Self.dragFrom
            drag(app, from: start, to: CGVector(dx: start.dx, dy: start.dy + points / height))
        })
    }

    @MainActor
    private static func rest(_ read: () -> CGFloat) -> CGFloat? {
        TourStep.rest(maxReads: maxRestReads, read: read,
                      pause: { Thread.sleep(forTimeInterval: restInterval) })
    }

    @MainActor
    private func drag(_ element: XCUIElement, from: CGVector, to: CGVector) {
        let start = element.coordinate(withNormalizedOffset: from)
        let stop = element.coordinate(withNormalizedOffset: to)
        start.press(forDuration: Self.dragPress, thenDragTo: stop, withVelocity: .slow, thenHoldForDuration: Self.dragHold)
    }

    /// One screen as shot, read before its audit.
    private struct ShownScreen {
        let stem: String
        /// The end line's y, nil when the page has none.
        let endY: CGFloat?
        /// The part that shows the page: the clear part above the pinned
        /// bar, inside the scroll view that holds the end line.
        let page: CGRect
        /// The rows that show whole.
        let rows: [TourRow]
    }

    /// Steps a cut row sideways to its end, one shot and audit a step, so
    /// the audit judges each item where it shows whole (DesignDoc.md,
    /// section 9). Returns what went wrong, nil when every item showed
    /// whole on some screen.
    @MainActor
    private func sweep(_ app: XCUIApplication, row first: TourRow, end: XCUIElement, log: inout [String],
                       show: @MainActor () -> ShownScreen) -> String? {
        var row = first
        var unseen = Set(row.items.map { $0.label }).subtracting(row.whole)
        let sameLabel = app.scrollViews.matching(identifier: row.label)
        let count = sameLabel.count
        guard count == 1 else { return "cannot be found by its label: \(count) scroll views carry it" }
        let element = sameLabel.element
        for _ in 1...Self.maxScreensPerState {
            guard row.isCut, let last = row.last else { break }
            guard bringBack(app, element: element, end: end, visible: row.visible) else {
                return "did not come back to the part of the screen that shows it after the audit"
            }
            let lastItem = element.descendants(matching: .any)[last.label].firstMatch
            let step = TourStep.down(from: row.trailing, maxStep: row.frame.size.width, maxDrags: Self.maxDragsPerStep,
                                     rested: { Self.rest { lastItem.frame.maxX } },
                                     drag: { drag(element, from: Self.rowDragFrom, to: Self.rowDragTo) })
            guard case .rests(let trailing) = step else { return "did not step sideways: \(step)" }
            if TourStep.isBottom(restY: trailing, shownY: row.trailing) { break }
            let shown = show()
            log.append("\(shown.stem): row '\(row.label)' sideways, last item's edge from x \(row.trailing) to \(trailing)")
            guard let next = shown.rows.first(where: { $0.label == row.label }) else {
                return "left the part of the screen that shows it on \(shown.stem)"
            }
            row = next
            unseen.subtract(row.whole)
        }
        return unseen.isEmpty ? nil : "never showed \(unseen.sorted()) whole"
    }

    /// Drags the page down until `element` rests whole in `visible`: the audit
    /// can leave the page scrolled up.
    @MainActor
    private func bringBack(_ app: XCUIApplication, element: XCUIElement, end: XCUIElement, visible: CGRect) -> Bool {
        for _ in 0..<Self.maxDragsPerStep {
            guard Self.restingY(end) != nil else { return false }
            if AuditScreen.holds(visible, element.frame) { return true }
            drag(app, from: Self.dragFrom, to: Self.dragTo)
        }
        return false
    }

    /// The scroll views under `node` on the screen `parts` describes, as
    /// rows. `scrollViews` are those above `node`.
    @MainActor
    private static func rows(in node: any XCUIElementSnapshot, parts: AuditScreen,
                             scrollViews: [CGRect] = []) -> [TourRow] {
        let inside = node.elementType == .scrollView ? scrollViews + [node.frame] : scrollViews
        let inner = node.children.flatMap { rows(in: $0, parts: parts, scrollViews: inside) }
        guard node.elementType == .scrollView else { return inner }
        let items = rowItems(in: node).map { TourRow.Item(label: $0.label, frame: $0.frame) }
        return [TourRow(label: node.label, frame: node.frame, items: items, visible: parts.visible(in: scrollViews))] + inner
    }

    /// The labelled elements under `node` that no scroll view inside it holds.
    @MainActor
    private static func rowItems(in node: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
        node.children.filter { $0.elementType != .scrollView }.flatMap { child in
            (child.label.isEmpty ? [] : [child]) + rowItems(in: child)
        }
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
        // A null intersection (no overlap) has zero height. Frame noise,
        // not a point (DesignDoc.md, section 9).
        if bar.exists, end.frame.intersection(bar.frame).height > AuditScreen.frameNoise {
            return .coveredByPinnedBar
        }
        return nil
    }

    /// Which calls `audit` makes.
    private enum AuditPass {
        /// Every type, on a screen as shown; `canMove` is false on a page
        /// with no end line to move it by.
        case shown(canMove: Bool)
        /// These types' second calls, on the screen after `moveForRetry`.
        case moved([AuditTypePolicy])
    }

    /// Audits what is on screen, one call per type `pass` names.
    /// First it tells the ledger which elements the screen shows whole,
    /// read from the tree before any call: the audit scrolls the page, so a
    /// frame read in its handler is not what the screenshot shows (blind
    /// review of PR 3, H1). Whole is `AuditScreen.showsWhole`;
    /// `AuditScreen.measuredWhole` asks it of the frame read in the handler.
    /// Each finding's line gives the handler's frame, the one read before the
    /// audit and the outermost scroll view, so a run shows whether the
    /// handler's frame is where the audit measured (DesignDoc.md, section 9). On a state's first screen it also
    /// checks that nothing but the status bar sits above the clear top
    /// (`coverTop`), from the same tree read.
    /// A finding the ledger fails goes to `failed` and fails the test (the
    /// handler returns false); the others go to `reported`, and text on
    /// Apple's map (`AuditPolicy.liveMap`) to the job log too. A call the
    /// ledger gives a second call (`AuditLedger.retry`) adds its line to
    /// `retried` and prints it to the job log. That call comes at once, or,
    /// when a text rests wholly above the clear top (`AuditScreen.hidesText`),
    /// in a `moved` pass once this one ends: its type is in `toMove`. Each
    /// call's time and whether it ran, did not run or was retried go to
    /// `calls`, one tab-separated line each, a moved pass's under the name of
    /// the screen it moved. Returns the part that shows the page, which the
    /// next screen must overlap (`TourStep.down`), and the screen's rows.
    @MainActor
    private func audit(_ app: XCUIApplication, state tourState: TourState, screen: Int, stem: String,
                       ledger: AuditLedger, clearTop: CGFloat, pass: AuditPass,
                       failed: inout [String], reported: inout [String], retried: inout [String],
                       calls: inout [String]) -> (page: CGRect, rows: [TourRow], toMove: [AuditTypePolicy]) {
        let state = tourState.name
        let (types, moved, canMove) = switch pass {
        case .shown(let canMove): (AuditPolicy.types, false, canMove)
        case .moved(let types): (types, true, false)
        }
        let shot = moved ? AuditLedger.movedStem(stem) : stem
        var toMove: [AuditTypePolicy] = []
        let window = app.windows.firstMatch.frame
        let clear = CGRect(x: window.minX, y: clearTop, width: window.width, height: window.maxY - clearTop)
        var parts = AuditScreen(clear: clear, bar: nil, barElements: [])
        var before: [AuditElementKey: [AuditPlace]] = [:]
        var rows: [TourRow] = []
        do {
            let tree = try app.snapshot()  // tour-failure: caught
            let all = Self.elements(in: tree)
            let bar = all.first { $0.identifier == TourID.pinnedActionBar }
            let barElements = bar.map { Self.elements(in: $0).map { Self.key($0) } } ?? []
            parts = AuditScreen(clear: clear, bar: bar?.frame, barElements: Set(barElements))
            before = Self.places(in: tree)
            ledger.showScreen(screen, elements: before, parts: parts, moved: moved)
            rows = Self.rows(in: tree, parts: parts)
            if screen == 1, !moved {
                let id = tourState.readyIdentifier
                let problems = all.first { $0.identifier == id }.map {
                    Self.coverTop(all, top: clearTop, heading: $0.frame, headingID: id, window: window)
                } ?? ["\(id) is not in the tree, so the clear top cannot be checked here"]
                for problem in problems {
                    failed.append("\(stem): \(problem)")
                    XCTFail("\(stem): \(problem)")  // tour-failure: logged
                }
            }
        } catch {
            ledger.showScreen(screen, elements: [:], parts: parts, moved: moved)
            let line = "\(shot): could not read the accessibility tree, so every finding here is owed: \(error)"
            failed.append(line)
            XCTFail(line)  // tour-failure: logged
        }
        let moves = canMove && parts.hidesText(before)
        for policy in types {
            let name = policy.name
            guard let type = AuditTypes.byName[name] else { continue }
            var fails: [String] = []
            var reports: [String] = []
            // Two calls at most: `retry` gives one more call once.
            for _ in 1...2 {
                let started = Date()
                var result = "ran"
                do {
                    try app.performAccessibilityAudit(for: type) { issue in  // tour-failure: caught
                        let finding: AuditFinding
                        var element = "no element"
                        if let found = issue.element {
                            let key = Self.key(found.elementType, identifier: found.identifier, label: found.label)
                            let places = before[key] ?? []
                            finding = AuditFinding(type: name, element: key,
                                                   measuredWhole: parts.measuredWhole(found.frame, key: key, before: places),
                                                   auditText: issue.detailedDescription)
                            element = "\(found.elementType) '\(found.label)' id=\(found.identifier) frame=\(found.frame) \(AuditPlace.log(places))"
                            // contact_sheet.py counts the "outside" tags per type
                            // and configuration (DesignDoc.md, section 9).
                            if policy.judgedWhereMeasured {
                                element += " measured=\(finding.measuredWhole ? "whole" : "outside")"
                            }
                        } else {
                            finding = AuditFinding(type: name)
                        }
                        let line = "\(shot): [\(name)] \(issue.compactDescription) | \(element) | \(issue.detailedDescription)"
                        switch ledger.judge(finding, state: state) {
                        case .fails(let why):
                            fails.append("\(line) | \(why)")
                            return false
                        case .reported(let why):
                            reports.append("\(line) | \(why)")
                            if AuditPolicy.liveMap.accepts(finding, state: state) {
                                print("\(line) | \(why)")
                            }
                            return true
                        }
                    }
                    ledger.didRun(type: name, state: state)
                } catch {
                    let seconds = Date().timeIntervalSince(started)
                    let thrown = error as NSError
                    let callError = AuditCallError(domain: thrown.domain, code: thrown.code)
                    if let line = ledger.retry(type: name, state: state, error: callError,
                                               judged: fails.count + reports.count, seconds: seconds, moves: moves,
                                               endLine: TourID.end) {
                        retried.append(line)
                        print(line)
                        if moves { toMove.append(policy) }
                        result = "retried"
                    } else {
                        result = "did not run"
                        let line = "\(shot): [\(name)] audit did not run: \(error)"
                        switch ledger.didNotRun(type: name, state: state, error: callError) {
                        case .fails(let why):
                            fails.append("\(line) | \(why)")
                            XCTFail("\(line) | \(why)")  // tour-failure: logged
                        case .reported(let why):
                            reports.append("\(line) | \(why)")
                        }
                    }
                }
                calls.append("\(stem)\t\(name)\t\(String(format: "%.1f", Date().timeIntervalSince(started)))\t\(result)"
                             + "\t\(Self.hostLoad())")
                if result != "retried" || moves { break }
            }
            failed += fails
            reported += reports
        }
        let endLine = before.first { $0.key.identifier == TourID.end }?.value.first
        return (parts.visible(in: endLine?.scrollViews ?? []), rows, toMove)
    }

    /// The host's one-minute load average as a whole number, "?" when it
    /// cannot be read. The simulator shares the host's kernel, so this is
    /// the runner's load; contact_sheet.py lists it beside every call that
    /// did not run (DesignDoc.md, section 9).
    static func hostLoad() -> String {
        var load = [0.0]
        return getloadavg(&load, 1) == 1 ? String(format: "%.0f", load[0]) : "?"
    }

    /// How the audit baseline names an element. The type's name, since
    /// `ElementType` prints as "XCUIElementType(rawValue: 48)"; a type the
    /// tour has not met keeps its number.
    @MainActor
    private static func key(_ element: any XCUIElementSnapshot) -> AuditElementKey {
        key(element.elementType, identifier: element.identifier, label: element.label)
    }

    private static func key(_ type: XCUIElement.ElementType, identifier: String, label: String) -> AuditElementKey {
        let names: [XCUIElement.ElementType: String] = [
            .staticText: "staticText", .button: "button", .image: "image", .other: "other", .cell: "cell",
            .link: "link", .textField: "textField", .scrollView: "scrollView", .map: "map", .toggle: "toggle",
        ]
        return AuditElementKey(element: names[type] ?? "elementType\(type.rawValue)", identifier: identifier, label: label)
    }

    private func save(_ text: String, to url: URL) {
        save(Data(text.utf8), to: url)
    }

    private func save(_ data: Data, to url: URL) {
        do {
            try data.write(to: url)  // tour-failure: caught
        } catch {
            XCTFail("could not write \(url.lastPathComponent): \(error)")  // tour-failure: file
        }
    }
}
