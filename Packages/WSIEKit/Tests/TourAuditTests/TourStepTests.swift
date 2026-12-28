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

/// `TourStep.down` with a 600-pt clear part and 5 drags unless given,
/// where `rests` gives each wait's result in turn, the first being the wait
/// after the audit.
private func step(from shownY: CGFloat, maxStep: CGFloat = 600, maxDrags: Int = 5,
                  rests: [CGFloat?]) -> (end: TourStep.End, drags: Int) {
    var waits = rests[...]
    var drags = 0
    let end = TourStep.down(from: shownY, maxStep: maxStep, maxDrags: maxDrags,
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

/// One pixel at 3x: the smallest move a screen shows.
private let pixel: CGFloat = 1.0 / 3

@Test func aDragThatLeavesThePageInPlaceIsTheBottom() {
    let still = 700 + AuditScreen.frameNoise / 2
    #expect(step(from: 700, rests: [700, still]).end == .rests(still))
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

@Test func theBottomAndThePassAreMeasuredBeyondFrameNoise() {
    // A drag that moves the line one pixel is a scroll, not the bottom
    // (screenshots runs 49098849350, 49104220515 and 49149211578: reads of
    // a page at rest agree to the bit).
    let one = step(from: 700, rests: [900, 900 - pixel, 860, 400])
    #expect(one.end == .rests(400))
    #expect(one.drags == 3)
    // The shown line counts as passed one pixel above it, not within
    // frame noise of it.
    #expect(step(from: 700, rests: [900, 700 - pixel]).end == .rests(700 - pixel))
    let near = step(from: 700, rests: [900, 700 - AuditScreen.frameNoise / 2, 420])
    #expect(near.end == .rests(420))
    #expect(near.drags == 2)
}

@Test func theBottomIsAStepThatEndsWhereTheScreenWasShown() {
    #expect(TourStep.isBottom(restY: 700 + AuditScreen.frameNoise / 2, shownY: 700))
    #expect(!TourStep.isBottom(restY: 700 - pixel, shownY: 700))
    #expect(!TourStep.isBottom(restY: 700 + pixel, shownY: 700))
}

@Test func theBottomIsMeasuredFromTheLastRestNotTheFirst() {
    // The second drag leaves the line where the first left it, within
    // frame noise, so the page is at its bottom, far as it is from 900.
    let still = 700 + AuditScreen.frameNoise / 2
    let bottom = step(from: 500, rests: [900, 700, still])
    #expect(bottom.end == .rests(still))
    #expect(bottom.drags == 2)
}

@Test func aStepTheAuditAlreadyTookNeedsNoDrag() {
    // Blind review of PR 33, L1: a drag after an audit that left the
    // page past the shown line made the step longer than one drag.
    let taken = step(from: 700, rests: [700 - pixel])
    #expect(taken.end == .rests(700 - pixel))
    #expect(taken.drags == 0)
    #expect(step(from: 700, rests: [300]).end == .rests(300))
}

@Test func aStepThatLeavesNoOverlapFails() {
    // The audit left the page a whole clear part down: no drag, and fail.
    let byAudit = step(from: 700, rests: [100])
    #expect(byAudit.end == .pastOverlap(100, drags: 0))
    #expect(byAudit.drags == 0)
    #expect(step(from: 700, rests: [100 + pixel]).end == .rests(100 + pixel))
    // A drag that took the page a clear part or more down fails too, after
    // the audit left it in place or above.
    #expect(step(from: 700, rests: [700, 100]).end == .pastOverlap(100, drags: 1))
    #expect(step(from: 700, rests: [900, 760, 50]).end == .pastOverlap(50, drags: 2))
    #expect(step(from: 700, maxStep: 700, rests: [700, 50]).end == .rests(50))
}

@Test func noDragsAllowedOnlyEndsAStepTheAuditTook() {
    let none = step(from: 700, maxDrags: 0, rests: [700])
    #expect(none.end == .stuck)
    #expect(none.drags == 0)
    #expect(step(from: 700, maxDrags: 0, rests: [400]).end == .rests(400))
}

/// The reveal's chip row on the small phone (screenshots run on PR 58),
/// scrolled `offset` pt; `hidden` when a scroll view around it cuts it.
private func chipRow(offset: CGFloat = 0, label: String = "Refine", hidden: Bool = false) -> TourRow {
    let chips: [(String, CGFloat, CGFloat)] = [
        ("Not this", 24, 88.7), ("Lighter", 120.7, 82), ("Cheaper", 210.7, 92.3), ("Less spicy", 311, 106.7),
        ("More like this", 425.7, 128),
    ]
    func frame(_ x: CGFloat, _ width: CGFloat) -> CGRect {
        CGRect(origin: CGPoint(x: x, y: 430), size: CGSize(width: width, height: 44))
    }
    return TourRow(label: label, frame: frame(0, 390),
                   items: chips.map { .init(label: $0.0, frame: frame($0.1 - offset, $0.2)) }, visible: frame(hidden ? 200 : 0, 390))
}

@Test func aRowIsCutUntilItsLastItemShowsWhole() {
    let start = chipRow()
    #expect(start.isCut)
    #expect(start.last?.label == "More like this")
    #expect(start.whole == ["Not this", "Lighter", "Cheaper"])
    let end = chipRow(offset: 187.7)
    #expect(!end.isCut)
    #expect(end.whole == ["Cheaper", "Less spicy", "More like this"])
    #expect(start.whole.union(end.whole) == Set(start.items.map(\.label)))
}

/// Only a drag settles a cut row. The page's own scroll view has no label
/// either, so one that shows whole must not clear a cut row with none.
@Test func aCutRowTheTourNeverDraggedIsNamed() {
    #expect(chipRow().isInView)
    #expect(!chipRow(hidden: true).isInView)
    let rows = [chipRow(label: "Sort", hidden: true), chipRow(hidden: true), chipRow()]
    #expect(TourRow.neverDragged(rows, dragged: []) == ["Refine", "Sort"])
    #expect(TourRow.neverDragged(rows, dragged: ["Refine"]) == ["Sort"])
    #expect(TourRow.neverDragged([chipRow(offset: 187.7, hidden: true)], dragged: []).isEmpty)
    #expect(TourRow.neverDragged([chipRow(offset: 187.7, label: ""), chipRow(label: "", hidden: true)], dragged: []) == [""])
}

@Test func aRowWithNoItemsIsNotCut() {
    let row = TourRow(label: "Empty", frame: chipRow().frame, items: [], visible: chipRow().visible)
    #expect(!row.isCut)
    #expect(row.last == nil)
    let left = CGRect(origin: CGPoint(x: -500, y: 430), size: chipRow().frame.size)
    #expect(!TourRow(label: "", frame: left, items: [], visible: chipRow().visible).isCut)
}

/// `TourStep.moveForRetry` from 700 with 371-pt drags, 5 unless given.
private func move(maxDrags: Int = 5, rests: [CGFloat?]) -> (end: TourStep.End, drags: [CGFloat]) {
    var waits = rests[...]
    var drags: [CGFloat] = []
    let end = TourStep.moveForRetry(from: 700, maxDrag: 371, maxDrags: maxDrags,
                                    rested: { waits.popFirst() ?? nil }, drag: { drags.append($0) })
    return (end, drags)
}

@Test func aRetryMoveTakesThePageDownFromWhereItWasShown() {
    let there = 700 + TourStep.retryMove
    let one = move(rests: [700, there + 1])
    #expect(one.end == .rests(there + 1))
    #expect(one.drags == [TourStep.retryMove + TourStep.dragSlop])
    // The audit left the page further down, then too far down for one drag.
    #expect(move(rests: [there + 73, there]).drags == [-83])
    #expect(move(rests: [there + 500, there + 139, there]).drags == [-371, -149])
    // The audit left it where the move would.
    #expect(move(rests: [there - TourStep.moveTolerance]).drags.isEmpty)
    // The last drag allowed can be the one that arrives.
    #expect(move(maxDrags: 1, rests: [700, there]).end == .rests(there))
}

@Test func aRetryMoveEndsAtThePagesTopOrWhenItCannotRest() {
    let top = move(rests: [700, 720, 720])
    #expect(top.end == .rests(720))
    #expect(top.drags.count == 2)
    #expect(move(rests: [nil]).end == .moving(drags: 0))
    #expect(move(rests: [700, nil]).end == .moving(drags: 1))
    #expect(move(maxDrags: 2, rests: [700, 710, 720]).end == .stuck)
}
