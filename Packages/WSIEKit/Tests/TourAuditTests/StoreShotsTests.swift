import Foundation
import Testing
@testable import TourAudit

private let shipped = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("UITests/StoreShots.json")

@Test func theShippedShotsAreRead() throws {
    #expect(try !StoreShots.decode(Data(contentsOf: shipped)).shots.isEmpty)
}

@Test func aShotsFileNameGivesItsPlaceInTwoDigits() {
    let shot = StoreShot(state: "meals-apple", fixture: "store-meals-apple")
    #expect(shot.fileName(at: 0) == "01-meals-apple.png")
    #expect(shot.fileName(at: 9) == "10-meals-apple.png")
}
