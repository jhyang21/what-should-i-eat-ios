import Foundation

/// One finding of one audit call, as the tour reads it from XCTest.
public struct AuditFinding: Sendable {
    /// An `AuditPolicy.types` name.
    public let type: String
    /// The element the finding names; nil when it names none.
    public let element: AuditElementKey?
    /// Whether the frame the audit reports for the element, read in its
    /// handler after the audit's own scroll, shows whole by
    /// `AuditScreen.measuredWhole`: where it measured the element. Whether the
    /// ledger judges or owes the finding rests on the frames read before the
    /// audit, not on this; when it judges a finding measured outside, on a
    /// type that depends on the place (`AuditTypePolicy.judgedWhereMeasured`),
    /// its verdict says so.
    public let measuredWhole: Bool
    /// The audit's own text for the finding (`detailedDescription`), which
    /// names the class of the element's view.
    public let auditText: String

    public init(type: String, element: AuditElementKey, measuredWhole: Bool, auditText: String) {
        self.type = type
        self.element = element
        self.measuredWhole = measuredWhole
        self.auditText = auditText
    }

    /// A finding that names no element.
    public init(type: String) {
        self.type = type
        self.element = nil
        self.measuredWhole = false
        self.auditText = ""
    }

    /// True when `frame` shows whole in `visible`, a part of the screen: on
    /// it and, across and down each on its own, inside it or longer than it,
    /// since such an element is never more whole that way. The ledger judges a finding only on a
    /// screen that shows its element whole (DesignDoc.md, section 9).
    /// Reads only `origin` and `size`: on Apple platforms `width`, `minX` and
    /// the rest come from CoreGraphics, which this Foundation-only target does
    /// not import (CI run 48901655245).
    public static func showsWhole(_ frame: CGRect, in visible: CGRect) -> Bool {
        fits(frame.origin.x, frame.size.width, in: visible.origin.x, visible.size.width)
            && fits(frame.origin.y, frame.size.height, in: visible.origin.y, visible.size.height)
    }

    /// `showsWhole` along one axis, to within `AuditScreen.frameNoise`.
    private static func fits(_ start: CGFloat, _ length: CGFloat, in from: CGFloat, _ room: CGFloat) -> Bool {
        let (end, limit, noise) = (start + length, from + room, AuditScreen.frameNoise)
        return length > 0 && start < limit && end > from
            && (length > room + noise || (start + noise >= from && end <= limit + noise))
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

/// Where one element sits on a screen: its frame, and the frames of the
/// scroll views that hold it, outermost first. The element tree gives a
/// frame to an element scrolled out of its scroll view, and that frame can
/// lie inside the clear part (DesignDoc.md, section 9).
public struct AuditPlace: Sendable {
    public let frame: CGRect
    public let scrollViews: [CGRect]

    public init(frame: CGRect, scrollViews: [CGRect]) {
        self.frame = frame
        self.scrollViews = scrollViews
    }

    /// The part of a finding's log line on `places`, its element's places
    /// before the audit: their frames, and in the same order the frame of the
    /// outermost scroll view that holds each, which tells why a finding reads
    /// `measured=outside` when its frame is inside the clear part.
    public static func log(_ places: [AuditPlace]) -> String {
        guard !places.isEmpty else { return "before=none" }
        let before = "before=" + list(places.map(\.frame))
        guard places.contains(where: { !$0.scrollViews.isEmpty }) else { return before }
        return before + " outermostScrollViews=" + list(places.map(\.scrollViews.first))
    }

    private static func list(_ frames: [CGRect?]) -> String {
        let texts = frames.map { frame in
            frame.map { "(\($0.origin.x), \($0.origin.y), \($0.size.width), \($0.size.height))" } ?? "none"
        }
        return "[" + texts.joined(separator: ", ") + "]"
    }
}

/// What one screen leaves uncovered, read from the element tree before the
/// screen's audit calls. The pinned action bar is opaque: a page element
/// under it is covered, and only the bar's own elements show whole inside
/// it. The tour asks it of the places read before the audit (`showsWhole`:
/// which elements the screen shows whole) and of the frames read in the
/// audit's handler (`measuredWhole`).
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

    /// The part of `open` that every one of `scrollViews` shows: where an
    /// element they hold can be seen.
    public func visible(in scrollViews: [CGRect]) -> CGRect {
        scrollViews.reduce(open) { part, view in
            let x = max(part.origin.x, view.origin.x)
            let y = max(part.origin.y, view.origin.y)
            let right = min(part.origin.x + part.size.width, view.origin.x + view.size.width)
            let bottom = min(part.origin.y + part.size.height, view.origin.y + view.size.height)
            return CGRect(origin: CGPoint(x: x, y: y), size: CGSize(width: max(0, right - x), height: max(0, bottom - y)))
        }
    }

    /// True when the element at `place` shows whole: in every scroll view
    /// that holds it, and in the clear part, or for one of the bar's own
    /// elements, inside the bar. Each scroll view is asked on its own, not
    /// cut to the clear part first: an element taller than the part of a row
    /// left on screen would count as too big to show more of.
    public func showsWhole(_ place: AuditPlace, key: AuditElementKey) -> Bool {
        guard place.scrollViews.allSatisfy({ AuditFinding.showsWhole(place.frame, in: $0) }) else { return false }
        if AuditFinding.showsWhole(place.frame, in: open) { return true }
        guard let bar, barElements.contains(key) else { return false }
        return AuditFinding.showsWhole(place.frame, in: bar)
    }

    /// True when `frame`, read in the audit's handler, shows whole. The
    /// handler gives no tree, so the scroll views come from `before`, the
    /// element's places read before the audit. Only the outermost counts:
    /// the audit's scroll moves the ones inside it, not the outermost.
    public func measuredWhole(_ frame: CGRect, key: AuditElementKey, before: [AuditPlace]) -> Bool {
        let holders: [[CGRect]] = before.isEmpty ? [[]] : before.map { Array($0.scrollViews.prefix(1)) }
        return holders.contains { showsWhole(AuditPlace(frame: frame, scrollViews: $0), key: key) }
    }

    /// True when a text among `elements` rests wholly between the top of the
    /// screen and the clear part: the audit's contrast call can run out of
    /// time with one under the status bar (DesignDoc.md, section 9). The
    /// tour reads the clear top, not the bar's edge just above it, so this
    /// also holds for a text partly below the bar.
    public func hidesText(_ elements: [AuditElementKey: [AuditPlace]]) -> Bool {
        elements.contains { key, places in
            key.element == "staticText" && places.contains { place in
                let (top, height) = (place.frame.origin.y, place.frame.size.height)
                return height > 0 && top >= -Self.frameNoise && top + height <= open.origin.y + Self.frameNoise
            }
        }
    }

    /// How far an edge of `inner` may pass `outer`'s and still count as held.
    /// One snapshot gives frames at two precisions: a combined tile on
    /// gallery-glyphs read 152.3333282470703 wide (single precision) and its
    /// text 152.33333333333331 (screenshots run 49092293282). Single
    /// precision is off by under 0.005 pt below y 65536; a layout moves
    /// edges by a pixel or more (1/3 pt at 3x). Users: `holds` (nesting,
    /// showing whole, the clear-top container rule), `ClearTop` (an element
    /// above the clear top, and two reads of it that disagree),
    /// `TourStep.rest` (two reads of the end line that agree to it show a
    /// page at rest), `TourStep.down` and `TourStep.isBottom` (a move
    /// past it is a scroll), `TourStep.moveForRetry` (the same),
    /// `hidesText` (a text's edges) and `TourRow.isCut` (an item past the row's
    /// right edge). Owner: design module. Goes when every frame reads at one
    /// precision.
    public static let frameNoise: CGFloat = 0.01

    /// True when `outer` holds `inner`: every edge of `inner` on or inside
    /// `outer`'s, to within `frameNoise`. Reads only `origin` and `size`.
    public static func holds(_ outer: CGRect, _ inner: CGRect) -> Bool {
        outer.origin.x <= inner.origin.x + frameNoise && outer.origin.y <= inner.origin.y + frameNoise
            && outer.origin.x + outer.size.width + frameNoise >= inner.origin.x + inner.size.width
            && outer.origin.y + outer.size.height + frameNoise >= inner.origin.y + inner.size.height
    }

    /// How many separate elements the frames of one key mark on a screen:
    /// the frames that hold no other. A frame that holds another is one
    /// element with it: an element whose children are combined keeps them in
    /// the tree with its label, as the dish names on gallery-glyphs and
    /// 'Closed now' on gallery-map show (screenshots run 49080437047). Equal
    /// frames are one element.
    public static func separate(_ frames: [CGRect]) -> Int {
        var distinct: [CGRect] = []
        for frame in frames where !distinct.contains(where: { holds($0, frame) && holds(frame, $0) }) {
            distinct.append(frame)
        }
        return distinct.indices.filter { index in
            !distinct.indices.contains { $0 != index && holds(distinct[index], distinct[$0]) }
        }.count
    }
}

/// The tour takes the top of the clear part from the gallery index heading
/// right after launch. That holds only while the heading is the first thing
/// below the status bar and stays put, so the tour fails when either rule
/// breaks (DesignDoc.md, section 9). Reads only `origin` and `size`, like
/// `AuditFinding.showsWhole`.
public enum ClearTop {
    /// True when two reads of the clear top in one run disagree by more than
    /// `AuditScreen.frameNoise`. Reads agree to float noise
    /// (77.99999999999989 pt both times in screenshots run 48923844138), and
    /// edges sit on pixels (1/3 pt at 3x), so a move of one pixel fails.
    public static func moved(_ first: CGFloat, _ second: CGFloat) -> Bool {
        abs(first - second) > AuditScreen.frameNoise
    }

    /// True when an element with this frame shows on screen, starts above
    /// `top` and does not hold `heading`, so something other than the status
    /// bar sits over the top of the page (a navigation bar or a banner, say).
    /// On the gallery index `top` is its heading's top, which the tour takes
    /// as the clear top; on every state's first screen it is that clear top
    /// and `heading` is the state's ready element. An element whose frame
    /// holds the heading's is a container whatever its type: iOS 26 puts a
    /// full-window 'Toolbar' in every page's tree (screenshots run
    /// 49000989956), so the tour judges by geometry, not by a list of
    /// container types. A heading may run past `window`'s bottom, as a
    /// results card taller than the screen does; only its part above that
    /// edge has to be held, since no frame of the window can hold the rest
    /// (nearby-long-names, screenshots run 52202490380). Frames that end above
    /// the window's top are scrolled off screen.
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
    public static func sitsAbove(_ f: CGRect, top: CGFloat, heading: CGRect, window: CGRect,
                                 isOther: Bool, label: String, identifier: String) -> Bool {
        if isOther && ((label.isEmpty && identifier.isEmpty) || f.size.width < AuditTokens.minTapTarget) {
            return false
        }
        return f.size.width > 0 && f.size.height > 0 && !AuditScreen.holds(f, shown(heading, in: window))
            && f.origin.y + f.size.height > window.origin.y
            && f.origin.y < top - AuditScreen.frameNoise
    }

    /// `heading` cut at the bottom of `window`; all of it when none of it is
    /// above that edge.
    private static func shown(_ heading: CGRect, in window: CGRect) -> CGRect {
        let above = window.origin.y + window.size.height - heading.origin.y
        guard above > 0, above < heading.size.height else { return heading }
        return CGRect(origin: heading.origin, size: CGSize(width: heading.size.width, height: above))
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
/// saw, so a waiver, a timeout or a baseline entry that matched nothing can
/// fail.
///
/// Per screen the tour calls `showScreen`, then each audit call ends in
/// `didRun` or `didNotRun`, after one more call when `retry` gives one; per
/// state it calls `finish(state:)` once every screen is audited.
public final class AuditLedger {
    private let config: String
    private let accessibilitySize: Bool
    private let types: [AuditTypePolicy]
    private let timeouts: [AuditTimeout]
    private let components: [AcceptedComponentFinding]
    /// The clipped-text rules an accessibility text size must do without.
    private let sizeGates: [AcceptedComponentFinding]
    /// Findings each `AcceptedComponentFinding` accepted, by name.
    public private(set) var componentHits: [String: Int] = [:]
    private let waivers: [ClippedTextWaiver]
    private var waiverHits: [Int]
    /// Baseline elements per state and type, this configuration only.
    private let baseline: [Pair: Set<AuditElementKey>]
    /// Elements of ratcheted findings judged, per state and type.
    private var seen: [Pair: Set<AuditElementKey>] = [:]
    /// Elements `sizeGate` failed: no stale check for their baseline entries,
    /// and never in `observed`.
    private var gated: [Pair: Set<AuditElementKey>] = [:]
    /// The current screen's number in its state, from 1.
    private var screen = 0
    /// Every element key in the current screen's tree.
    private var present: Set<AuditElementKey> = []
    /// Every element key read on the current state so far.
    private var met: Set<AuditElementKey> = []
    /// Keys more than one element of the current screen carries, with how
    /// many (`AuditScreen.separate`).
    private var shared: [AuditElementKey: Int] = [:]
    /// Elements the current screen shows whole.
    private var whole: Set<AuditElementKey> = []
    /// Elements shown whole on a screen where the type's call ran.
    private var shownWhole: [Pair: Set<AuditElementKey>] = [:]
    /// Elements of findings on screens that did not show them whole: owed
    /// until a screen of the state shows them whole (`finish(state:)`). A
    /// finding on an element its own screen shows whole is never owed, or
    /// that screen would pay it unjudged.
    private var owed: [Pair: Set<AuditElementKey>] = [:]
    /// Elements on screens where the type's call did not run: no stale
    /// check for them, since their finding may sit there.
    private var skipped: [Pair: Set<AuditElementKey>] = [:]
    /// Types whose call `retry` gave a second call on the current screen.
    private var retried: Set<String> = []
    /// Per type on the current screen, what the screen of a first call that
    /// `retry` gave a second showed whole and held, until the second ends.
    private var pending: [String: (whole: Set<AuditElementKey>, present: Set<AuditElementKey>)] = [:]
    /// Elements a first call's screen showed whole and the screen of its
    /// second call, which ran, did not: another screen where the type's call
    /// ran must show them whole.
    private var unjudged: [Pair: Set<AuditElementKey>] = [:]

    private struct Pair: Hashable {
        let state: String
        let type: String
    }

    /// Keeps only the waivers, timeouts, accepted components and baseline
    /// entries for `config`, and at an accessibility text size every
    /// clipped-text rule as a gate (`sizeGate`).
    /// `accessibilitySize` is true when the configuration runs at an
    /// accessibility text size, where `.wsieLineLimit` lifts every cap.
    public init(
        config: String,
        accessibilitySize: Bool,
        waivers: [ClippedTextWaiver],
        baseline: [BaselineFinding],
        components: [AcceptedComponentFinding],
        types: [AuditTypePolicy] = AuditPolicy.types,
        timeouts: [AuditTimeout] = AuditPolicy.timeouts
    ) {
        self.config = config
        self.accessibilitySize = accessibilitySize
        self.types = types
        self.timeouts = timeouts.filter { $0.configs.contains(config) }
        self.components = components.filter { $0.configs.contains(config) }
        self.sizeGates = accessibilitySize ? components.filter { $0.type == "textClipped" } : []
        for component in self.components {
            componentHits[component.name] = 0
        }
        self.waivers = waivers.filter { $0.configs.contains(config) }
        self.waiverHits = Array(repeating: 0, count: self.waivers.count)
        var keys: [Pair: Set<AuditElementKey>] = [:]
        for entry in baseline where entry.configs.contains(config) {
            keys[Pair(state: entry.state, type: entry.type), default: []].insert(entry.key)
        }
        self.baseline = keys
    }

    /// Screen `number` of a state (from 1): the places of every element in
    /// its tree by key, read before its audit calls run, and what the screen
    /// leaves uncovered. An element shows whole when one of its places does
    /// (`AuditScreen.showsWhole`). `moved` is true when the tour moved screen
    /// `number` for a second call (`retry`), which gets no third.
    public func showScreen(_ number: Int, elements: [AuditElementKey: [AuditPlace]], parts: AuditScreen,
                           moved: Bool = false) {
        screen = number
        if !moved { (retried, pending) = ([], [:]) }
        present = Set(elements.keys)
        met.formUnion(present)
        whole = Set(elements.filter { key, places in places.contains { parts.showsWhole($0, key: key) } }.keys)
        shared = elements.compactMapValues { places in
            let count = AuditScreen.separate(places.map(\.frame))
            return count > 1 ? count : nil
        }
    }

    /// The verdict on one finding on `state`.
    public func judge(_ finding: AuditFinding, state: String) -> AuditVerdict {
        guard let policy = types.first(where: { $0.name == finding.type }) else {
            return .fails("\(finding.type) is not an AuditPolicy type")
        }
        if AuditPolicy.mapLegalLink.accepts(finding) {
            return .reported("MapKit's own link, accepted on every state (AuditPolicy.mapLegalLink)")
        }
        let map = AuditPolicy.liveMap
        if map.accepts(finding, state: state) {
            return .reported("text on Apple's map, accepted on this state only; \(map.twin) fails on it (AuditPolicy.liveMap)")
        }
        guard case .failing = policy.rule else {
            guard let element = finding.element else {
                return .fails("names no element, so nothing can match it")
            }
            let pair = Pair(state: state, type: finding.type)
            // A baseline entry or a waiver names a key, so on a key two
            // elements carry it would accept a new fault on the other one
            // (blind review of PR 3, third round, H1).
            if let copies = shared[element] {
                seen[pair, default: []].insert(element)
                return .fails("""
                    \(copies) elements on this screen carry \(element), so no baseline entry or waiver can tell \
                    them apart; give each its own identifier or label (DesignDoc.md, section 9)
                    """)
            }
            if case .ratchetedUnlessCapped = policy.rule, !accessibilitySize,
               AuditPolicy.lineLimited.contains(element.identifier) {
                guard let index = waivers.firstIndex(where: {
                    $0.state == state && $0.type == finding.type && $0.identifier == element.identifier
                }) else {
                    return .fails("capped text that no AuditWaivers.json entry names for \(state) \(finding.type)")
                }
                waiverHits[index] += 1
                return .reported("waived")
            }
            guard whole.contains(element) else {
                owed[pair, default: []].insert(element)
                return .reported("not whole on this screen; owed until a screen of \(state) shows it whole")
            }
            let verdict = judgeAgainstBaseline(element, pair: pair)
            guard policy.judgedWhereMeasured, !finding.measuredWhole else { return verdict }
            let place = "whole on this screen but measured outside the clear part; "
            return switch verdict {
            case .fails(let why): .fails(place + why)
            case .reported(let why): .reported(place + why)
            }
        }
        return .fails("\(finding.type) fails on every finding")
    }

    /// A call of `type` ran on the current screen of `state`: a finding owed
    /// on `state` whose element this screen shows whole is paid, judged here
    /// or passed here.
    public func didRun(type: String, state: String) {
        shownWhole[Pair(state: state, type: type), default: []].formUnion(whole)
        if let first = pending.removeValue(forKey: type) {
            unjudged[Pair(state: state, type: type), default: []].formUnion(first.whole)
        }
    }

    /// The line for `<state>.audit.txt` when a call of `type` that ended
    /// with `error` on the current screen of `state`, `seconds` after it
    /// began, gets a second call; nil when it does not, and the tour passes
    /// the error to `didNotRun`. Only for the audit's time limit, once per
    /// call, and never for a call that judged a finding before it ended
    /// (`judged`), since the ledger already holds those verdicts. `moves`
    /// is true when the tour moves the page first (`AuditScreen.hidesText`);
    /// a call in place on a state and type an `AuditPolicy.timeouts` entry
    /// names gets no second one. `endLine` is the identifier of the tour's
    /// own last line, no part of an app screen, which a move at the bottom
    /// can push off the screen: nothing has to judge it. contact_sheet.py
    /// counts these lines and fails a run over its ceiling (DesignDoc.md,
    /// section 9).
    public func retry(type: String, state: String, error: AuditCallError, judged: Int,
                      seconds: TimeInterval, moves: Bool, endLine: String) -> String? {
        guard error == .timeLimit, judged == 0, moves || !hasTimeout(type: type, state: state),
              retried.insert(type).inserted else { return nil }
        pending[type] = (whole.filter { $0.identifier != endLine }, present)
        return "\(stem(state)): [\(type)] retried after the audit's time limit; first call "
            + String(format: "%.1f", seconds) + " s" + (moves ? "; second call on \(Self.movedStem(stem(state))).png" : "")
    }

    /// The PNG name of the screen `stem` once the tour moved it for a second
    /// call. contact_sheet.py takes no such name for a screen of its own.
    public static func movedStem(_ stem: String) -> String { "\(stem)-moved" }

    /// The verdict on a call of `type` that ended with `error` on the
    /// current screen of `state`. A time-limit error on a state and type an
    /// `AuditPolicy.timeouts` entry names is reported; any other fails.
    /// Either way the elements of this screen, and of the first call's when
    /// this was a second, skip the stale check for the type, and only they.
    public func didNotRun(type: String, state: String, error: AuditCallError) -> AuditVerdict {
        let first = pending.removeValue(forKey: type)?.present ?? []
        skipped[Pair(state: state, type: type), default: []].formUnion(present.union(first))
        guard error == .timeLimit else {
            return .fails("did not run with \(error.domain) code \(error.code), not the audit's time limit")
        }
        guard hasTimeout(type: type, state: state) else {
            return .fails("did not run, and no AuditPolicy timeout names \(state) \(type) in \(config)")
        }
        if let known = knownNonRun(type: type, state: state) {
            return .reported("a known non-run in AuditPolicy.swift; not judged by the audit; measured by hand "
                + "in run \(known.measuredInRun): \(known.measured)")
        }
        return .reported("allowed by an AuditPolicy timeout; contact_sheet.py fails the run if no configuration ran it")
    }

    /// The current screen's PNG name, as the tour saves it.
    private func stem(_ state: String) -> String {
        "\(state)-" + String(format: "%02d", screen)
    }

    private func knownNonRun(type: String, state: String) -> KnownNonRun? {
        let screen = stem(state)
        return timeouts.lazy.filter { $0.state == state && $0.type == type }
            .flatMap(\.knownNonRuns).first { $0.config == self.config && $0.screen == screen }
    }

    /// What fails `state` once its screens are all audited. First every
    /// finding still owed, whose element no screen of the state showed whole
    /// where its type ran: it is judged against the baseline like any
    /// finding. Then the stale baseline entries, which matched no finding,
    /// except for elements on a screen where the type's call did not run:
    /// the missing finding may sit there. Then, for every type, each element
    /// a second call's screen did not show whole and no other screen did
    /// where the type's call ran (`unjudged`). Then every waiver for the
    /// state that matched nothing in this configuration. A timeout never
    /// fails here: a call that ran is what the tour wants.
    public func finish(state: String) -> [String] {
        defer { met = [] }
        var problems: [String] = []
        for type in types where type.rule != .failing {
            let pair = Pair(state: state, type: type.name)
            let unpaid = (owed[pair] ?? []).subtracting(shownWhole[pair] ?? [])
            for element in unpaid.sorted() {
                if case .fails(let why) = judgeAgainstBaseline(element, pair: pair) {
                    problems.append("never whole on a screen of \(state) where \(type.name) ran, so \(why)")
                }
            }
            let missing = (baseline[pair] ?? []).subtracting(seen[pair] ?? []).subtracting(gated[pair] ?? [])
                .subtracting(skipped[pair] ?? [])
            for element in missing.sorted() {
                problems.append("AuditBaseline.json: the \(state) \(type.name) entry \(element) matched no finding in \(config); remove \(config) from it")
            }
        }
        for type in types {
            let pair = Pair(state: state, type: type.name)
            let unseen = (unjudged[pair] ?? []).subtracting(shownWhole[pair] ?? [])
            for element in unseen.sorted() {
                problems.append("\(state): \(element) was whole only on a screen whose \(type.name) call ran out of time, so its second call did not judge it")
            }
        }
        for (index, waiver) in waivers.enumerated() where waiver.state == state && waiverHits[index] == 0 {
            problems.append("AuditWaivers.json: the \(state) \(waiver.type) waiver for '\(waiver.identifier)' matched no finding in \(config); remove \(config) from it")
        }
        return problems
    }

    /// True when a timeout names `type` on `state`.
    private func hasTimeout(type: String, state: String) -> Bool {
        timeouts.contains { $0.state == state && $0.type == type }
    }

    /// A finding an `AcceptedComponentFinding` accepts passes here and stays
    /// out of `observed`, so a proposed baseline never lists it.
    private func judgeAgainstBaseline(_ element: AuditElementKey, pair: Pair) -> AuditVerdict {
        if let component = components.first(where: { $0.accepts(element, type: pair.type) }) {
            componentHits[component.name, default: 0] += 1
            return .reported("accepted on every state: \(component.name) (AuditComponents.json)")
        }
        if let rule = sizeGate(element, type: pair.type) {
            gated[pair, default: []].insert(element)
            return .fails("""
                \(element) has the words of '\(rule.name)' (AuditComponents.json), which passes at default text sizes \
                only because \(config) must pass it, so no baseline entry counts here; look at the PNG, then follow \
                the rule's removeWhen
                """)
        }
        seen[pair, default: []].insert(element)
        if baseline[pair]?.contains(element) == true {
            return .reported("in the baseline")
        }
        return .fails("new: AuditBaseline.json has no \(pair.state) \(pair.type) entry for \(element) in \(config)"
            + missedRules(element, type: pair.type))
    }

    /// For a new finding, one clause per accepted component of its type whose
    /// identifier may have missed the element: another element read on the
    /// state so far has it with the same words, or the rule has matched no
    /// finding yet. The clause gives what the rule is keyed on and what
    /// carries that key, so one run shows what to key it on instead.
    private func missedRules(_ element: AuditElementKey, type: String) -> String {
        components.filter { $0.type == type }.compactMap { rule in
            let carriers = met.filter { rule.names($0.identifier) }.sorted()
            let sameWords = carriers.filter { $0.label == element.label }
            guard !sameWords.isEmpty || componentHits[rule.name] == 0 else { return nil }
            let carrier = (sameWords.isEmpty ? carriers : sameWords).map(\.description).joined(separator: ", ")
            let longer = rule.names(rule.identifier + ".x") ? " (or that, a dot and more)" : ""
            return "; AuditComponents.json '\(rule.name)' did not match: it takes a \(rule.element) with identifier "
                + "'\(rule.identifier)'\(longer), which the tour has read on \(carrier.isEmpty ? "no element" : carrier) of this state"
        }.joined()
    }

    /// The clipped-text rule that covers the element's words at default text
    /// sizes, when this configuration must judge them with no exception: the
    /// element carries the rule's identifier, or another element read on the
    /// state so far does with the same words.
    private func sizeGate(_ element: AuditElementKey, type: String) -> AcceptedComponentFinding? {
        sizeGates.first { rule in
            rule.type == type
                && (rule.names(element.identifier) || met.contains { rule.names($0.identifier) && $0.label == element.label })
        }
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
