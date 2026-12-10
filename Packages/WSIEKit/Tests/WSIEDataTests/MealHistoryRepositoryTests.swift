import DishEngine
import Foundation
import Testing
@testable import WSIEData

@Suite("MealHistoryRepository")
struct MealHistoryRepositoryTests {
    @Test("a recorded meal starts pending")
    func recordPending() throws {
        let store = try Fixture.store()
        let entry = try store.history.record(dishId: "pho-bo", sessionId: "s1", mode: .guided, slot: "lunch")
        #expect(entry.confirmation == .pending)
        #expect(entry.confirmedAt == nil)
        #expect(entry.chosenAt == Fixture.start)
        #expect(entry.place == nil)
        #expect(try store.history.pending().map(\.id) == [entry.id])
        #expect(try store.events.engineHistory() == [
            HistoryEvent(dishId: "pho-bo", type: .accepted, timestamp: Fixture.start, slot: "lunch", mode: .guided),
        ])
    }

    @Test("a choice and its accepted event are written together or not at all")
    func recordIsAtomic() throws {
        let store = try Fixture.store()
        try store.database.refuseTasteEvents()
        #expect(throws: (any Error).self) {
            try store.history.record(dishId: "pho-bo", sessionId: nil, mode: .guided)
        }
        #expect(try store.database.rowCount("meal_history") == 0)
    }

    @Test("pending is capped by its limit")
    func pendingLimit() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        let first = try store.history.record(dishId: "a", sessionId: nil, mode: .guided)
        clock.advance(seconds: 1)
        let second = try store.history.record(dishId: "b", sessionId: nil, mode: .guided)
        #expect(try store.history.pending(limit: 1).map(\.id) == [second.id])
        #expect(try store.history.pending().map(\.id) == [second.id, first.id])
    }

    @Test("attach place sets the reference")
    func attachPlace() throws {
        let store = try Fixture.store()
        let entry = try store.history.record(dishId: "pho-bo", sessionId: nil, mode: .instant)
        let place = Fixture.applePlace
        #expect(try store.history.attachPlace(place, to: entry.id))
        #expect(try store.history.entry(entry.id)?.place == place)
        #expect(try !store.history.attachPlace(place, to: "no-such-entry"))
    }

    @Test("every change keeps the id and stamps updated_at")
    func updatedAtTracksEdits() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        let entry = try store.history.record(dishId: "pho-bo", sessionId: nil, mode: .guided)
        let start = Fixture.start.timeIntervalSince1970
        #expect(try store.database.updatedAt("meal_history", uid: entry.id) == start)
        clock.advance(seconds: 10)
        try store.history.attachPlace(Fixture.yelpPlace, to: entry.id)
        #expect(try store.database.updatedAt("meal_history", uid: entry.id) == start + 10)
        clock.advance(seconds: 10)
        try store.history.confirm(entry.id, ate: false)
        #expect(try store.database.updatedAt("meal_history", uid: entry.id) == start + 20)
        #expect(try store.history.entry(entry.id)?.chosenAt == Fixture.start)
    }

    @Test("'Yes, I ate it' confirms once and logs confirmedEaten at the time the meal was chosen")
    func confirmEaten() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        let entry = try store.history.record(dishId: "pho-bo", sessionId: "s1", mode: .guided, slot: "dinner")
        clock.advance(hours: 3)
        #expect(try store.history.confirm(entry.id, ate: true))

        let confirmed = try #require(try store.history.entry(entry.id))
        #expect(confirmed.confirmation == .eaten)
        #expect(confirmed.confirmedAt == Fixture.start.addingTimeInterval(3 * 3600))
        #expect(try store.events.engineHistory() == [
            HistoryEvent(dishId: "pho-bo", type: .accepted, timestamp: Fixture.start, slot: "dinner", mode: .guided),
            HistoryEvent(dishId: "pho-bo", type: .confirmedEaten, timestamp: Fixture.start, slot: "dinner",
                         mode: .guided),
        ])

        // A second answer is refused and logs nothing more.
        #expect(try !store.history.confirm(entry.id, ate: true))
        #expect(try !store.history.confirm(entry.id, ate: false))
        #expect(try store.events.count() == 2)
        #expect(try store.history.pending().isEmpty)
    }

    @Test("'No' records the answer and logs no event")
    func confirmNotEaten() throws {
        let store = try Fixture.store()
        let entry = try store.history.record(dishId: "pho-bo", sessionId: nil, mode: .guided)
        #expect(try store.history.confirm(entry.id, ate: false))
        #expect(try store.history.entry(entry.id)?.confirmation == .notEaten)
        #expect(try store.events.engineHistory().map(\.type) == [.accepted])
        #expect(try !store.history.confirm("no-such-entry", ate: true))
    }

    @Test("a meal chosen before Reset taste and eaten after teaches nothing")
    func resetTasteHoldsForPendingMeals() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        let before = try store.history.record(dishId: "pho-bo", sessionId: nil, mode: .guided)
        clock.advance(hours: 1)
        try store.resetTaste()
        clock.advance(hours: 1)
        let after = try store.history.record(dishId: "ramen", sessionId: nil, mode: .guided)
        clock.advance(hours: 1)

        #expect(try store.history.confirm(before.id, ate: true))
        #expect(try store.history.entry(before.id)?.confirmation == .eaten)
        #expect(try store.events.engineHistory().map(\.dishId) == ["ramen"])

        #expect(try store.history.confirm(after.id, ate: true))
        #expect(try store.events.engineHistory().map(\.type) == [.accepted, .confirmedEaten])
    }

    @Test("a meal chosen before Forget this dish and eaten after teaches nothing")
    func forgetHoldsForPendingMeals() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        let meal = try store.history.record(dishId: "pho-bo", sessionId: nil, mode: .guided)
        clock.advance(hours: 1)
        try store.events.forgetDish("pho-bo")
        clock.advance(hours: 1)
        #expect(try store.history.confirm(meal.id, ate: true))
        #expect(try store.history.entry(meal.id)?.confirmation == .eaten)
        #expect(try store.events.count() == 0)
    }

    @Test("a meal chosen at the same instant as an erase teaches nothing")
    func erasedAtTheSameInstant() throws {
        let store = try Fixture.store()
        let forgotten = try store.history.record(dishId: "pho-bo", sessionId: nil, mode: .guided)
        try store.events.forgetDish("pho-bo")
        let reset = try store.history.record(dishId: "ramen", sessionId: nil, mode: .guided)
        try store.resetTaste()
        #expect(try store.history.confirm(forgotten.id, ate: true))
        #expect(try store.history.confirm(reset.id, ate: true))
        #expect(try store.events.count() == 0)
    }

    @Test("forgetting one dish does not stop another dish's meal from teaching")
    func forgetCoversOnlyItsDish() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        let ramen = try store.history.record(dishId: "ramen", sessionId: nil, mode: .guided)
        clock.advance(hours: 1)
        try store.events.forgetDish("pho-bo")
        clock.advance(hours: 1)
        #expect(try store.history.confirm(ramen.id, ate: true))
        #expect(try store.events.engineHistory().map(\.type) == [.accepted, .confirmedEaten])
    }

    @Test("a dish chosen again after Forget this dish teaches again")
    func choosingAgainAfterForget() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        try store.history.record(dishId: "pho-bo", sessionId: nil, mode: .guided)
        clock.advance(hours: 1)
        try store.events.forgetDish("pho-bo")
        clock.advance(hours: 1)
        let again = try store.history.record(dishId: "pho-bo", sessionId: nil, mode: .guided)
        clock.advance(hours: 1)
        #expect(try store.history.confirm(again.id, ate: true))
        #expect(try store.events.engineHistory().map(\.type) == [.accepted, .confirmedEaten])

        // Forgetting it again moves the time forward.
        clock.advance(hours: 1)
        let third = try store.history.record(dishId: "pho-bo", sessionId: nil, mode: .guided)
        clock.advance(hours: 1)
        try store.events.forgetDish("pho-bo")
        #expect(try store.history.confirm(third.id, ate: true))
        #expect(try store.events.count() == 0)
    }

    @Test("all lists newest first; remove keeps the taste events")
    func listAndRemove() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        let first = try store.history.record(dishId: "a", sessionId: nil, mode: .guided)
        clock.advance(seconds: 1)
        let second = try store.history.record(dishId: "b", sessionId: nil, mode: .guided)
        #expect(try store.history.all().map(\.id) == [second.id, first.id])
        #expect(try store.history.all(limit: 1).map(\.id) == [second.id])

        try store.history.confirm(first.id, ate: true)
        #expect(try store.history.remove(first.id))
        #expect(try !store.history.remove(first.id))
        #expect(try store.history.all().map(\.id) == [second.id])
        #expect(try store.events.count() == 3)
    }
}
