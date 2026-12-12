import Foundation

/// One finding of one audit call, as the tour reads it from XCTest.
public struct AuditFinding: Sendable {
    /// An `AuditPolicy.types` name.
    public let type: String
    /// The element's accessibility identifier and label; nil when the
    /// finding names no element.
    public let element: (identifier: String, label: String)?
    /// The element fits the screen's clear part but part of it lies outside:
    /// see `isCut(_:visible:)`.
    public let cutByScreenEdge: Bool

    public init(type: String, identifier: String, label: String, cutByScreenEdge: Bool = false) {
        self.type = type
        self.element = (identifier, label)
        self.cutByScreenEdge = cutByScreenEdge
    }

    /// A finding that names no element.
    public init(type: String) {
        self.type = type
        self.element = nil
        self.cutByScreenEdge = false
    }

    /// True when `frame` would fit inside `visible`, the part of the screen
    /// nothing covers, but part of it lies outside. Where the drag stops
    /// decides how much shows, so the audit flags such an element on one run
    /// and not the next (DesignDoc.md, section 9). Screens overlap, so an
    /// element that fits is whole on some screen and judged there; one
    /// larger than `visible` is never cut.
    /// Reads only `origin` and `size`: on Apple platforms `width`, `minX` and
    /// the rest come from CoreGraphics, which this Foundation-only target does
    /// not import (CI run 48901655245).
    public static func isCut(_ frame: CGRect, visible: CGRect) -> Bool {
        let (f, w) = (frame, visible)
        guard f.size.width <= w.size.width, f.size.height <= w.size.height else { return false }
        return f.origin.x < w.origin.x || f.origin.x + f.size.width > w.origin.x + w.size.width
            || f.origin.y < w.origin.y || f.origin.y + f.size.height > w.origin.y + w.size.height
    }
}

/// The tour takes the top of the clear part from the gallery index heading
/// right after launch. That holds only while the heading is the first thing
/// below the status bar and stays put, so the tour fails when either rule
/// breaks (DesignDoc.md, section 9). Reads only `origin` and `size`, like
/// `AuditFinding.isCut`.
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

    /// True when an element with this frame shows on screen and starts above
    /// the heading's top, so the heading is not the first thing below the
    /// status bar (a navigation bar or a banner, say). Frames that end above
    /// `windowTop` are scrolled off screen.
    public static func sitsAbove(_ frame: CGRect, headingTop: CGFloat, windowTop: CGFloat) -> Bool {
        frame.size.width > 0 && frame.size.height > 0
            && frame.origin.y + frame.size.height > windowTop
            && frame.origin.y < headingTop - tolerance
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
public final class AuditLedger {
    private let config: String
    private let accessibilitySize: Bool
    private let types: [AuditTypePolicy]
    private let timeouts: [AuditTimeout]
    private let waivers: [ClippedTextWaiver]
    private var waiverHits: [Int]
    /// Baseline keys per state and type, this configuration only.
    private let baseline: [Pair: Set<String>]
    /// Keys of ratcheted findings seen, per state and type.
    private var seen: [Pair: Set<String>] = [:]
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
        var keys: [Pair: Set<String>] = [:]
        for entry in baseline where entry.configs.contains(config) {
            keys[Pair(state: entry.state, type: entry.type), default: []].insert(entry.key)
        }
        self.baseline = keys
    }

    /// The verdict on one finding on `state`.
    public func judge(_ finding: AuditFinding, state: String) -> AuditVerdict {
        guard let rule = AuditPolicy.rule(for: finding.type, in: types) else {
            return .fails("\(finding.type) is not an AuditPolicy type")
        }
        guard case .failing = rule else {
            guard let element = finding.element else {
                return .fails("names no element, so nothing can match it")
            }
            if case .ratchetedUnlessCapped = rule, !accessibilitySize,
               AuditPolicy.lineLimited.contains(element.identifier) {
                guard let index = waivers.firstIndex(where: { $0.identifier == element.identifier }) else {
                    return .fails("capped text that no AuditWaivers.json entry names")
                }
                waiverHits[index] += 1
                return .reported("waived")
            }
            if finding.cutByScreenEdge {
                return .reported("cut by the screen edge; judged on the screen that shows it whole")
            }
            let pair = Pair(state: state, type: finding.type)
            let key = AuditBaseline.key(identifier: element.identifier, label: element.label)
            seen[pair, default: []].insert(key)
            if baseline[pair]?.contains(key) == true {
                return .reported("in the baseline")
            }
            return .fails("new: AuditBaseline.json has no \(state) \(finding.type) entry '\(key)' for \(config)")
        }
        return .fails("\(finding.type) fails on every finding")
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

    /// Baseline entries for `state` in this configuration that its visit did
    /// not see: stale, so the visit fails. Call once the state's screens are
    /// all audited. A type whose call did not run on some screen is skipped:
    /// the missing finding may sit on that screen.
    public func stale(state: String) -> [String] {
        var problems: [String] = []
        for type in types where type.rule != .failing {
            let pair = Pair(state: state, type: type.name)
            guard !incomplete.contains(pair) else { continue }
            let missing = (baseline[pair] ?? []).subtracting(seen[pair] ?? [])
            for key in missing.sorted() {
                problems.append("AuditBaseline.json: the \(state) \(type.name) entry '\(key)' matched no finding in \(config); remove \(config) from it")
            }
        }
        return problems
    }

    /// Waivers for this configuration that matched no finding.
    public var unusedWaivers: [ClippedTextWaiver] {
        waivers.indices.filter { waiverHits[$0] == 0 }.map { waivers[$0] }
    }

    /// Every ratcheted finding seen so far, one entry per state, type and
    /// key, sorted: this configuration's part of a proposed baseline.
    public var observed: [BaselineFinding] {
        seen.flatMap { pair, keys in
            keys.map { BaselineFinding(state: pair.state, type: pair.type, key: $0, configs: [config]) }
        }
        .sorted { ($0.state, $0.type, $0.key) < ($1.state, $1.type, $1.key) }
    }
}
