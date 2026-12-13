import Foundation

/// One finding of one audit call, as the tour reads it from XCTest.
public struct AuditFinding: Sendable {
    /// An `AuditPolicy.types` name.
    public let type: String
    /// The element the finding names; nil when it names none.
    public let element: AuditElementKey?
    /// Whether the frame the audit reports for the element, read in its
    /// handler after the audit's own scroll, shows whole by
    /// `AuditScreen.showsWhole`: where it measured the element
    /// (`AuditTypePolicy.judgedWhereMeasured`).
    public let measuredWhole: Bool

    public init(type: String, element: AuditElementKey, measuredWhole: Bool) {
        self.type = type
        self.element = element
        self.measuredWhole = measuredWhole
    }

    /// A finding that names no element.
    public init(type: String) {
        self.type = type
        self.element = nil
        self.measuredWhole = false
    }

    /// True when `frame` shows whole in `visible`, the part of the screen
    /// nothing covers: inside it, or larger than it and on it, since such an
    /// element is never more whole. The ledger judges a finding only on a
    /// screen that shows its element whole (DesignDoc.md, section 9).
    /// Reads only `origin` and `size`: on Apple platforms `width`, `minX` and
    /// the rest come from CoreGraphics, which this Foundation-only target does
    /// not import (CI run 48901655245).
    public static func showsWhole(_ frame: CGRect, in visible: CGRect) -> Bool {
        let (f, w) = (frame, visible)
        let overlaps = f.size.width > 0 && f.size.height > 0
            && f.origin.x < w.origin.x + w.size.width && f.origin.x + f.size.width > w.origin.x
            && f.origin.y < w.origin.y + w.size.height && f.origin.y + f.size.height > w.origin.y
        let inside = f.origin.x >= w.origin.x && f.origin.x + f.size.width <= w.origin.x + w.size.width
            && f.origin.y >= w.origin.y && f.origin.y + f.size.height <= w.origin.y + w.size.height
        let tooBig = f.size.width > w.size.width || f.size.height > w.size.height
        return overlaps && (inside || tooBig)
    }

    /// The part of `clear` above a pinned action bar's top. Content scrolls
    /// under the bar's opaque background, so the audit judged text it could
    /// not see: dish names under the bar on gallery-dish (blind review of
    /// PR 3, L3). The bar's own content shows whole inside the bar.
    public static func clearPart(_ clear: CGRect, above bar: CGRect?) -> CGRect {
        guard let bar else { return clear }
        let height = max(0, min(clear.size.height, bar.origin.y - clear.origin.y))
        return CGRect(origin: clear.origin, size: CGSize(width: clear.size.width, height: height))
    }
}

/// What one screen leaves uncovered, read from the element tree before the
/// screen's audit calls. The pinned action bar is opaque: a page element
/// under it is covered, and only the bar's own elements show whole inside
/// it. The tour asks the same question of the frames read before the audit
/// (which elements the screen shows whole) and of the frames read in the
/// audit's handler (`AuditFinding.measuredWhole`), so one rule answers both.
public struct AuditScreen: Sendable {
    /// The clear part above the bar (`AuditFinding.clearPart`).
    public let open: CGRect
    /// The pinned action bar's frame, nil on a screen without one.
    public let bar: CGRect?
    /// The keys of the bar's own elements.
    public let barElements: Set<AuditElementKey>

    public init(clear: CGRect, bar: CGRect?, barElements: Set<AuditElementKey>) {
        self.open = AuditFinding.clearPart(clear, above: bar)
        self.bar = bar
        self.barElements = barElements
    }

    /// True when the element at `frame` shows whole: in the clear part, or
    /// for one of the bar's own elements, inside the bar.
    public func showsWhole(_ frame: CGRect, key: AuditElementKey) -> Bool {
        if AuditFinding.showsWhole(frame, in: open) { return true }
        guard let bar, barElements.contains(key) else { return false }
        return AuditFinding.showsWhole(frame, in: bar)
    }
}

/// The tour takes the top of the clear part from the gallery index heading
/// right after launch. That holds only while the heading is the first thing
/// below the status bar and stays put, so the tour fails when either rule
/// breaks (DesignDoc.md, section 9). Reads only `origin` and `size`, like
/// `AuditFinding.showsWhole`.
public enum ClearTop {
    /// Two reads in one run agree to float noise (77.99999999999989 pt both
    /// times in screenshots run 48923844138); a layout change moves the
    /// heading by whole points. Owner: design module. Goes when the tour
    /// reads the status bar's height from the system instead of the heading.
    public static let tolerance: CGFloat = 0.5

    /// True when two reads of the clear top in one run disagree.
    public static func moved(_ first: CGFloat, _ second: CGFloat) -> Bool {
        abs(first - second) > tolerance
    }

    /// True when an element with this frame shows on screen, starts above
    /// the heading's top and does not hold the heading, so the heading is not
    /// the first thing below the status bar (a navigation bar or a banner,
    /// say). An element whose frame holds the heading's is a container
    /// whatever its type: iOS 26 puts a full-window 'Toolbar' in every
    /// page's tree (screenshots run 49000989956), so the tour judges by
    /// geometry, not by a list of container types. Frames that end above
    /// `windowTop` are scrolled off screen.
    ///
    /// An element of type Other (`isOther`) never counts when it has no
    /// label and no identifier, which makes it layout or decoration, or when
    /// it is narrower than the minimum tap target, since a strip that thin
    /// cannot be a bar over the heading. Any other Other counts: SwiftUI
    /// shows a bar whose children are combined as one labelled Other. Run
    /// 49052112064 flagged three Other elements on the index: the status-bar
    /// backdrop (y 0 to 62 on the large phone, 440 wide, no label), the
    /// scroll indicator (30 wide, labelled 'Vertical scroll bar, 2 pages')
    /// and its thumb (3 wide, no label).
    public static func sitsAbove(_ f: CGRect, heading h: CGRect, windowTop: CGFloat,
                                 isOther: Bool, label: String, identifier: String) -> Bool {
        if isOther && ((label.isEmpty && identifier.isEmpty) || f.size.width < AuditTokens.minTapTarget) {
            return false
        }
        let holds = f.origin.x <= h.origin.x && f.origin.y <= h.origin.y
            && f.origin.x + f.size.width >= h.origin.x + h.size.width
            && f.origin.y + f.size.height >= h.origin.y + h.size.height
        return f.size.width > 0 && f.size.height > 0 && !holds
            && f.origin.y + f.size.height > windowTop
            && f.origin.y < h.origin.y - tolerance
    }
}

/// What the tour does with a finding or with a call that did not run.
public enum AuditVerdict: Sendable, Equatable {
    /// Fails the tour; the text says why.
    case fails(String)
    /// Goes to `<state>.reported.txt`; the text says why it does not fail.
    case reported(String)
}

/// Judges the findings of one tour run in one configuration against the
/// policy, the clipped-text waivers and the baseline, and remembers what it
/// saw, so a waiver or a baseline entry that matched nothing can fail.
///
/// Per screen the tour calls `showScreen(whole:)`, then each audit call
/// ends in `didRun` or `didNotRun`; per state it calls `finish(state:)`
/// once every screen is audited.
public final class AuditLedger {
    private let config: String
    private let accessibilitySize: Bool
    private let types: [AuditTypePolicy]
    private let timeouts: [AuditTimeout]
    private let waivers: [ClippedTextWaiver]
    private var waiverHits: [Int]
    /// Baseline elements per state and type, this configuration only.
    private let baseline: [Pair: Set<AuditElementKey>]
    /// Elements of ratcheted findings judged, per state and type.
    private var seen: [Pair: Set<AuditElementKey>] = [:]
    /// Elements the current screen shows whole.
    private var whole: Set<AuditElementKey> = []
    /// Elements shown whole on a screen where the type's call ran.
    private var shownWhole: [Pair: Set<AuditElementKey>] = [:]
    /// Elements of findings on screens that did not show them whole: owed
    /// until a screen of the state shows them whole (`finish(state:)`).
    private var owed: [Pair: Set<AuditElementKey>] = [:]
    /// State and type pairs with a call that did not run on some screen.
    private var incomplete: Set<Pair> = []

    private struct Pair: Hashable {
        let state: String
        let type: String
    }

    /// Keeps only the waivers and baseline entries for `config`.
    /// `accessibilitySize` is true when the configuration runs at an
    /// accessibility text size, where `.wsieLineLimit` lifts every cap.
    public init(
        config: String,
        accessibilitySize: Bool,
        waivers: [ClippedTextWaiver],
        baseline: [BaselineFinding],
        types: [AuditTypePolicy] = AuditPolicy.types,
        timeouts: [AuditTimeout] = AuditPolicy.timeouts
    ) {
        self.config = config
        self.accessibilitySize = accessibilitySize
        self.types = types
        self.timeouts = timeouts.filter { $0.configs.contains(config) }
        self.waivers = waivers.filter { $0.configs.contains(config) }
        self.waiverHits = Array(repeating: 0, count: self.waivers.count)
        var keys: [Pair: Set<AuditElementKey>] = [:]
        for entry in baseline where entry.configs.contains(config) {
            keys[Pair(state: entry.state, type: entry.type), default: []].insert(entry.key)
        }
        self.baseline = keys
    }

    /// The elements the next screen shows whole (`AuditFinding.showsWhole`),
    /// read before its audit calls run.
    public func showScreen(whole: Set<AuditElementKey>) {
        self.whole = whole
    }

    /// The verdict on one finding on `state`.
    public func judge(_ finding: AuditFinding, state: String) -> AuditVerdict {
        guard let policy = types.first(where: { $0.name == finding.type }) else {
            return .fails("\(finding.type) is not an AuditPolicy type")
        }
        guard case .failing = policy.rule else {
            guard let element = finding.element else {
                return .fails("names no element, so nothing can match it")
            }
            if case .ratchetedUnlessCapped = policy.rule, !accessibilitySize,
               AuditPolicy.lineLimited.contains(element.identifier) {
                guard let index = waivers.firstIndex(where: { $0.identifier == element.identifier }) else {
                    return .fails("capped text that no AuditWaivers.json entry names")
                }
                waiverHits[index] += 1
                return .reported("waived")
            }
            let pair = Pair(state: state, type: finding.type)
            guard whole.contains(element) else {
                owed[pair, default: []].insert(element)
                return .reported("not whole on this screen; owed until a screen of \(state) shows it whole")
            }
            guard finding.measuredWhole || !policy.judgedWhereMeasured else {
                owed[pair, default: []].insert(element)
                return .reported("measured outside the clear part; owed until a screen of \(state) shows it whole")
            }
            return judgeAgainstBaseline(element, pair: pair)
        }
        return .fails("\(finding.type) fails on every finding")
    }

    /// A call of `type` ran on the current screen of `state`: a finding owed
    /// on `state` whose element this screen shows whole is paid, judged here
    /// or passed here.
    public func didRun(type: String, state: String) {
        shownWhole[Pair(state: state, type: type), default: []].formUnion(whole)
    }

    /// The verdict on a call of `type` that did not run on a screen of
    /// `state`. An `AuditPolicy.timeouts` entry reports it; any other fails.
    public func didNotRun(type: String, state: String) -> AuditVerdict {
        incomplete.insert(Pair(state: state, type: type))
        if timeouts.contains(where: { $0.state == state && $0.type == type }) {
            return .reported("allowed by an AuditPolicy timeout")
        }
        return .fails("did not run, and no AuditPolicy timeout names \(state) \(type) in \(config)")
    }

    /// What fails `state` once its screens are all audited. First every
    /// finding still owed, whose element no screen of the state showed whole
    /// where its type ran: it is judged against the baseline like any
    /// finding. Then the stale baseline entries, which matched no finding. A
    /// type whose call did not run on some screen skips the stale check: the
    /// missing finding may sit on that screen.
    public func finish(state: String) -> [String] {
        var problems: [String] = []
        for type in types where type.rule != .failing {
            let pair = Pair(state: state, type: type.name)
            let unpaid = (owed[pair] ?? []).subtracting(shownWhole[pair] ?? [])
            for element in unpaid.sorted() {
                if case .fails(let why) = judgeAgainstBaseline(element, pair: pair) {
                    problems.append("never whole on a screen of \(state) where \(type.name) ran, so \(why)")
                }
            }
            guard !incomplete.contains(pair) else { continue }
            let missing = (baseline[pair] ?? []).subtracting(seen[pair] ?? [])
            for element in missing.sorted() {
                problems.append("AuditBaseline.json: the \(state) \(type.name) entry \(element) matched no finding in \(config); remove \(config) from it")
            }
        }
        return problems
    }

    private func judgeAgainstBaseline(_ element: AuditElementKey, pair: Pair) -> AuditVerdict {
        seen[pair, default: []].insert(element)
        if baseline[pair]?.contains(element) == true {
            return .reported("in the baseline")
        }
        return .fails("new: AuditBaseline.json has no \(pair.state) \(pair.type) entry for \(element) in \(config)")
    }

    /// Waivers for this configuration that matched no finding.
    public var unusedWaivers: [ClippedTextWaiver] {
        waivers.indices.filter { waiverHits[$0] == 0 }.map { waivers[$0] }
    }

    /// Every ratcheted finding judged so far, one entry per state, type and
    /// element, sorted, with no reason: this configuration's part of a
    /// proposed baseline.
    public var observed: [BaselineFinding] {
        seen.flatMap { pair, elements in
            elements.map { BaselineFinding(state: pair.state, type: pair.type, key: $0, configs: [config], reason: "") }
        }
        .sorted { ($0.state, $0.type, $0.key) < ($1.state, $1.type, $1.key) }
    }
}
