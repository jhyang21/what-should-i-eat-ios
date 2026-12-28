import Foundation

/// The scroll step the screenshot tour takes between two screens, as logic
/// over reads of the end line's y, so it runs without a simulator. The tour
/// gives the reads, the pause between them and the drag.
public enum TourStep {
    /// How a step down ended.
    public enum End: Equatable, Sendable {
        /// The end line rests at this y.
        case rests(CGFloat)
        /// `maxDrags` drags neither passed `shownY` nor left the page in place.
        case stuck
        /// The end line had not come to rest after the drags made so far: 0
        /// when the page still moved after the audit, before any drag.
        case moving(drags: Int)
        /// The end line rests at this y, `maxStep` or more above `shownY`, so
        /// the next screen would not overlap the one shown and the strip
        /// between them would be neither shot nor judged; `drags` is 0 when
        /// the audit moved the page that far.
        case pastOverlap(CGFloat, drags: Int)
    }

    /// Reads the end line, then reads it again after each `pause` until two
    /// reads in a row agree to `AuditScreen.frameNoise`, and returns the last
    /// read; nil when it still moves after `maxReads` pauses.
    public static func rest(maxReads: Int, read: () -> CGFloat, pause: () -> Void) -> CGFloat? {
        var last = read()
        for _ in 0..<maxReads {
            pause()
            let now = read()
            if abs(now - last) <= AuditScreen.frameNoise { return now }
            last = now
        }
        return nil
    }

    /// Takes the page one step down from the screen shown with the end line
    /// at `shownY`: drags until the end line rests above `shownY` (the next
    /// screen) or a drag leaves it where it rested (the bottom), both to
    /// `AuditScreen.frameNoise`: a page at rest reads the same to the bit
    /// (DesignDoc.md, section 9), so any move larger is a scroll.
    ///
    /// The step must end with the next screen overlapping the one shown:
    /// less than `maxStep` (the height of the part that shows the page) past
    /// `shownY`, or the step fails as `pastOverlap`. If the audit already
    /// left the page past `shownY`, the step takes no drag; if not, it
    /// stops at the first rest past `shownY`. `rested` waits for the page to
    /// rest (`rest`), and every wait must end at rest, the first included,
    /// since the audit can scroll the page and a step measured from a moving
    /// read can call the bottom early (fourth blind review of PR 3, L1).
    /// With `maxDrags` below 1 a step that needs a drag is `stuck`.
    public static func down(from shownY: CGFloat, maxStep: CGFloat, maxDrags: Int,
                            rested: () -> CGFloat?, drag: () -> Void) -> End {
        guard var y = rested() else { return .moving(drags: 0) }
        var drags = 0
        while y >= shownY - AuditScreen.frameNoise {
            guard drags < maxDrags else { return .stuck }
            drag()
            drags += 1
            guard let after = rested() else { return .moving(drags: drags) }
            if abs(after - y) <= AuditScreen.frameNoise { return .rests(after) }
            y = after
        }
        return shownY - y < maxStep ? .rests(y) : .pastOverlap(y, drags: drags)
    }

    /// True when the step after a screen shown with its end line at
    /// `shownY` ended at rest at `restY`: the page did not move, so the
    /// screen shown was the bottom. A step that ended at the bottom but
    /// below `shownY` still has a screen to shoot there.
    public static func isBottom(restY: CGFloat, shownY: CGFloat) -> Bool {
        abs(restY - shownY) <= AuditScreen.frameNoise
    }
}

/// A row the page scrolls sideways, as one screen shows it: what the tour
/// needs to step it to its end (DesignDoc.md, section 9).
public struct TourRow: Sendable {
    public struct Item: Sendable {
        public let label: String
        public let frame: CGRect

        public init(label: String, frame: CGRect) {
            self.label = label
            self.frame = frame
        }
    }

    public let label: String
    public let frame: CGRect
    public let items: [Item]
    /// The part of the screen that shows the row (`AuditScreen.visible`).
    public let visible: CGRect

    public init(label: String, frame: CGRect, items: [Item], visible: CGRect) {
        self.label = label
        self.frame = frame
        self.items = items
        self.visible = visible
    }

    /// The item that reaches farthest right, nil when the row is empty.
    public var last: Item? {
        items.max { Self.edge($0.frame) < Self.edge($1.frame) }
    }

    /// The right edge of `last`.
    public var trailing: CGFloat { last.map { Self.edge($0.frame) } ?? 0 }

    /// True when an item passes the row's right edge.
    public var isCut: Bool { last != nil && trailing > Self.edge(frame) + AuditScreen.frameNoise }

    /// True when the screen shows the row whole, so the tour can drag it.
    public var isInView: Bool { AuditScreen.holds(visible, frame) }

    /// The labels, sorted, of the cut rows among `rows`, a state's rows on
    /// all its screens, that are not in `dragged`, the labels of the rows
    /// the tour dragged: nothing judged their cut items.
    public static func neverDragged(_ rows: [TourRow], dragged: Set<String>) -> [String] {
        Set(rows.filter(\.isCut).map(\.label)).subtracting(dragged).sorted()
    }

    /// The labels of the items the row shows whole.
    public var whole: Set<String> {
        Set(items.filter { AuditScreen.holds(frame, $0.frame) }.map(\.label))
    }

    private static func edge(_ frame: CGRect) -> CGFloat { frame.origin.x + frame.size.width }
}
