import DishEngine
import Foundation
import GRDB
import Testing
@testable import WSIEData

/// The test hook (`StoreFaults`, app-spec 4.1): where it exists, what it
/// throws, which call it hits, and that a planned write fault in each
/// write of more than one statement leaves no partial row.
@Suite("StoreFaults")
struct StoreFaultTests {
    @Test("only the in-memory store has the hook; the store on disk has none")
    func onlyInMemoryHasIt() throws {
        let file = try TemporaryDatabaseFile()
        #expect(try DataStore.onDisk(url: file.url, clock: TestClock().wall).faults == nil)
        let store = try Fixture.store()
        let faults = try #require(store.faults)
        #expect(faults.thrown == 0)
    }

    @Test("a read fault throws the chosen code once; writes still pass, and the next read passes (Try again)")
    func readFault() throws {
        let store = try Fixture.store()
        let faults = try #require(store.faults)
        faults.arm(.read, code: .ioError)
        try store.savedMeals.save(dishId: "pho-bo", sessionId: nil, mode: .guided)
        let error = try #require(throws: DatabaseError.self) { try store.savedMeals.all() }
        #expect(error.resultCode == .SQLITE_IOERR)
        #expect(faults.thrown == 1)
        // One throw ends a plan that does not repeat: "Try again" reads.
        #expect(try store.savedMeals.all().map(\.dishId) == ["pho-bo"])
        #expect(faults.thrown == 1)
    }

    @Test("skip lets that many calls of the access pass; repeats throws until disarmed")
    func skipAndRepeat() throws {
        let store = try Fixture.store()
        let faults = try #require(store.faults)
        faults.arm(.read, skip: 1, repeats: true)
        #expect(try store.savedMeals.all().isEmpty)
        for _ in 0..<2 {
            let error = try #require(throws: DatabaseError.self) { try store.savedMeals.all() }
            #expect(error.resultCode == .SQLITE_FULL)
        }
        #expect(faults.thrown == 2)
        faults.disarm()
        #expect(try store.savedMeals.all().isEmpty)
    }

    // MARK: Rollback

    /// Arms a write fault, runs `act`, and expects the hook's error.
    private func expectFault(_ store: DataStore, _ act: () throws -> Void) throws {
        let faults = try #require(store.faults)
        let before = faults.thrown
        faults.arm(.write, code: .diskFull)
        let error = try #require(throws: DatabaseError.self) { try act() }
        #expect(error.resultCode == .SQLITE_FULL)
        #expect(faults.thrown == before + 1)
    }

    /// Arms a write fault after one write, then runs `act`: a second write
    /// would throw out of it. So the act is one write transaction, and the
    /// fault in `expectFault` hit all of it.
    private func expectOneWrite(_ store: DataStore, _ act: () throws -> Void) throws {
        let faults = try #require(store.faults)
        faults.arm(.write, skip: 1)
        try act()
        faults.disarm()
    }

    @Test("a failed save leaves no meal and no saved event; the save is one write")
    func saveRollsBack() throws {
        let store = try Fixture.store()
        try expectFault(store) {
            try store.savedMeals.save(dishId: "pho-bo", note: "kept?", sessionId: "s1", mode: .guided)
        }
        #expect(try store.database.rowCount("saved_meal") == 0)
        #expect(try store.events.count() == 0)

        try expectOneWrite(store) {
            try store.savedMeals.save(dishId: "pho-bo", note: "kept?", sessionId: "s1", mode: .guided)
        }
        #expect(try store.database.rowCount("saved_meal") == 1)
        #expect(try store.events.count() == 1)
    }

    @Test("a failed choice leaves no history entry and no accepted event; the choice is one write")
    func recordRollsBack() throws {
        let store = try Fixture.store()
        try expectFault(store) {
            try store.history.record(dishId: "pho-bo", sessionId: "s1", mode: .guided, place: Fixture.yelpPlace)
        }
        #expect(try store.database.rowCount("meal_history") == 0)
        #expect(try store.events.count() == 0)

        try expectOneWrite(store) {
            try store.history.record(dishId: "pho-bo", sessionId: "s1", mode: .guided, place: Fixture.yelpPlace)
        }
        #expect(try store.database.rowCount("meal_history") == 1)
        #expect(try store.events.count() == 1)
    }

    @Test("a failed forget keeps the dish's events, the snapshot and the erase count; the forget is one write")
    func forgetRollsBack() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        try Fixture.write(store, clock, "pho-bo")
        try Fixture.write(store, clock, "ramen")
        try store.sessionSnapshot.saveNow(Data("s".utf8))
        let eraseSeq = try store.database.currentEraseSeq()

        try expectFault(store) { try store.events.forgetDish("pho-bo") }
        #expect(try store.events.count() == 2)
        #expect(try store.sessionSnapshot.load() != nil)
        #expect(try store.database.rowCount("forgotten_dish") == 0)
        #expect(try store.database.currentEraseSeq() == eraseSeq)

        try expectOneWrite(store) { try store.events.forgetDish("pho-bo") }
        #expect(try store.events.count() == 1)
        #expect(try store.sessionSnapshot.load() == nil)
        #expect(try store.database.rowCount("forgotten_dish") == 1)
        #expect(try store.database.currentEraseSeq() == eraseSeq + 1)
    }
}
