import Foundation
import Testing
@testable import TourAudit

/// Reads that come off a list, one per call; the last repeats.
private final class Reads {
    private var values: [CGFloat]
    private(set) var count = 0

    init(_ values: [CGFloat]) { self.values = values }

    func next() -> CGFloat {
        count += 1
        return values.count > 1 ? values.removeFirst() : values[0]
    }
}

/// `TourStep.down` with `still` 1 and 5 drags, where `rests` gives each
/// wait's result in turn, the first being the wait after the audit.
private func step(from shownY: CGFloat, rests: [CGFloat?]) -> (end: TourStep.End, drags: Int) {
    var waits = rests[...]
    var drags = 0
    let end = TourStep.down(from: shownY, still: 1, maxDrags: 5,
                            rested: { waits.popFirst() ?? nil }, drag: { drags += 1 })
    return (end, drags)
}

@Test func restEndsWhenTwoReadsInARowAgree() {
    let reads = Reads([765, 761, 759, 759.005])
    var pauses = 0
    #expect(TourStep.rest(maxReads: 25, read: reads.next, pause: { pauses += 1 }) == 759.005)
    #expect(reads.count == 4)
    #expect(pauses == 3)
}

@Test func restGivesUpAfterItsReads() {
    var y: CGFloat = 800
    var pauses = 0
    let rest = TourStep.rest(maxReads: 3, read: { y -= AuditScreen.frameNoise * 2; return y },
                             pause: { pauses += 1 })
    #expect(rest == nil)
    #expect(pauses == 3)
}

@Test func restTakesMotionOverFrameNoiseAsMoving() {
    let reads = Reads([700, 700 + AuditScreen.frameNoise * 1.5, 700 + AuditScreen.frameNoise * 3])
    #expect(TourStep.rest(maxReads: 2, read: reads.next, pause: {}) == nil)
}

@Test func aPageStillMovingAfterTheAuditFailsBeforeAnyDrag() {
    // Fourth blind review of PR 3, L1: the wait after the audit was
    // dropped, so a step could start from a moving read.
    let moving = step(from: 700, rests: [nil])
    #expect(moving.end == .moving(drags: 0))
    #expect(moving.drags == 0)
}

@Test func aPageStillMovingAfterADragFails() {
    #expect(step(from: 700, rests: [700, nil]).end == .moving(drags: 1))
    #expect(step(from: 700, rests: [760, 730, nil]).end == .moving(drags: 2))
}

@Test func aDragPastTheShownLineEndsTheStep() {
    let next = step(from: 700, rests: [700, 400])
    #expect(next.end == .rests(400))
    #expect(next.drags == 1)
}

@Test func aDragThatLeavesThePageInPlaceIsTheBottom() {
    #expect(step(from: 700, rests: [700, 700.5]).end == .rests(700.5))
}

@Test func theStepIsMeasuredFromWhereTheAuditLeftThePage() {
    // The audit scrolled the page up to 900; the first drag brings it back
    // to 760, still below the shown line, so a second drag steps down.
    let back = step(from: 700, rests: [900, 760, 420])
    #expect(back.end == .rests(420))
    #expect(back.drags == 2)
}

@Test func dragsThatNeitherPassNorRestAreStuck() {
    let stuck = step(from: 700, rests: [900, 880, 860, 840, 820, 800])
    #expect(stuck.end == .stuck)
    #expect(stuck.drags == 5)
}

@Test func theBottomAndThePassAreMeasuredBeyondStill() {
    // A drag of exactly `still` is motion, and the shown line counts as
    // passed only `still` above it, so a read one pixel off decides neither.
    let one = step(from: 700, rests: [900, 899, 860, 400])
    #expect(one.end == .rests(400))
    #expect(one.drags == 3)
    let near = step(from: 700, rests: [900, 699.5, 420])
    #expect(near.end == .rests(420))
    #expect(near.drags == 2)
}

@Test func theBottomIsMeasuredFromTheLastRestNotTheFirst() {
    // The second drag moves the line half a point from where the first
    // left it, so the page is at its bottom, far as it is from 900.
    let bottom = step(from: 500, rests: [900, 700, 700.5])
    #expect(bottom.end == .rests(700.5))
    #expect(bottom.drags == 2)
}
