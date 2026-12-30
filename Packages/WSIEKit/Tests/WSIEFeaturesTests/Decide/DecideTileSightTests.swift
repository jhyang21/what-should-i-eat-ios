#if DEBUG
import CoreGraphics
import Testing
@testable import WSIEFeatures

/// An "Or maybe" tile counts as seen only by the part of it above the
/// pinned bar (app-spec 2.4): a tile under the bar is never reported, so
/// it logs no impression.
nonisolated struct DecideTileSightTests {
    /// 200 points tall, from y 600 to 800.
    let tile = CGRect(x: 0, y: 600, width: 160, height: 200)

    @Test func aTileUnderTheBarIsNotSeen() {
        #expect(!DecideTileSight.isSeen(inScroll: true, frame: tile, barTop: 500))
        #expect(!DecideTileSight.isSeen(inScroll: true, frame: tile, barTop: 600))
        #expect(!DecideTileSight.isSeen(inScroll: true, frame: tile, barTop: 699))
    }

    @Test func aTileHalfAboveTheBarIsSeen() {
        #expect(DecideTileSight.isSeen(inScroll: true, frame: tile, barTop: 700))
        #expect(DecideTileSight.isSeen(inScroll: true, frame: tile, barTop: 900))
    }

    /// Before the bar's first layout its top is minus infinity: nothing
    /// is uncovered, so no tile is seen yet.
    @Test func beforeTheBarIsMeasuredNoTileIsSeen() {
        #expect(!DecideTileSight.isSeen(inScroll: true, frame: tile, barTop: -.infinity))
    }

    /// No bar (accessibility sizes, or outside the layout): the scroll
    /// view alone decides.
    @Test func withNoBarTheScrollViewDecides() {
        #expect(DecideTileSight.isSeen(inScroll: true, frame: tile, barTop: nil))
        #expect(!DecideTileSight.isSeen(inScroll: false, frame: tile, barTop: nil))
        #expect(!DecideTileSight.isSeen(inScroll: true, frame: .zero, barTop: nil))
    }
}
#endif
