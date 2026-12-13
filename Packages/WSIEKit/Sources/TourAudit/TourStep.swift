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

    /// Drags until the end line rests above `shownY` (the next screen) or a
    /// drag leaves it within `still` of where it rested (the bottom).
    /// Stopping at the first drag past `shownY` keeps a step to one drag at
    /// most, so screens still overlap. `rested` waits for the page to rest
    /// (`rest`), and every wait must end at rest, the first included, since
    /// the audit can scroll the page and a step measured from a moving read
    /// can call the bottom early (fourth blind review of PR 3, L1).
    public static func down(from shownY: CGFloat, still: CGFloat, maxDrags: Int,
                            rested: () -> CGFloat?, drag: () -> Void) -> End {
        guard var y = rested() else { return .moving(drags: 0) }
        for drags in 1...maxDrags {
            drag()
            guard let after = rested() else { return .moving(drags: drags) }
            if abs(after - y) < still || after < shownY - still {
                return .rests(after)
            }
            y = after
        }
        return .stuck
    }
}
