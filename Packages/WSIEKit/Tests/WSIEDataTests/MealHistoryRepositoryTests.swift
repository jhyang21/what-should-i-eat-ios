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
        // Recording a choice logs nothing by itself: the caller logs `accepted`.
        #expect(try store.events.count() == 0)
    }

    @Test("attach place sets the reference")
    func attachPlace() throws {
        let store = try Fixture.store()
        let entry = try store.history.record(dishId: "pho-bo", sessionId: nil, mode: .instant)
        let place = PlaceRef(provider: .apple, id: "apple-place-1")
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
        try store.history.attachPlace(PlaceRef(provider: .yelp, id: "yelp-business-1"), to: entry.id)
        #expect(try store.database.updatedAt("meal_history", uid: entry.id) == start + 10)
        clock.advance(seconds: 10)
        try store.history.confirm(entry.id, ate: false)
        #expect(try store.database.updatedAt("meal_history", uid: entry.id) == start + 20)
        #expect(try store.history.entry(entry.id)?.chosenAt == Fixture.start)
    }

    @Test("'Yes, I ate it' confirms once and logs confirmedEaten with the meal's session data")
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
            HistoryEvent(dishId: "pho-bo", type: .confirmedEaten, timestamp: Fixture.start.addingTimeInterval(3 * 3600),
                         slot: "dinner", mode: .guided),
        ])

        // A second answer is refused and logs nothing more.
        #expect(try !store.history.confirm(entry.id, ate: true))
        #expect(try !store.history.confirm(entry.id, ate: false))
        #expect(try store.events.count() == 1)
        #expect(try store.history.pending().isEmpty)
    }

    @Test("'No' records the answer and logs no event")
    func confirmNotEaten() throws {
        let store = try Fixture.store()
        let entry = try store.history.record(dishId: "pho-bo", sessionId: nil, mode: .guided)
        #expect(try store.history.confirm(entry.id, ate: false))
        #expect(try store.history.entry(entry.id)?.confirmation == .notEaten)
        #expect(try store.events.count() == 0)
        #expect(try !store.history.confirm("no-such-entry", ate: true))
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
        try store.history.remove(first.id)
        #expect(try store.history.all().map(\.id) == [second.id])
        #expect(try store.events.count() == 1)
    }
}
