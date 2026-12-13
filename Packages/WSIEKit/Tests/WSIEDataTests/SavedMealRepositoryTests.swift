import DishEngine
import Foundation
import Testing
@testable import WSIEData

@Suite("SavedMealRepository")
struct SavedMealRepositoryTests {
    let yelpPlace = Fixture.yelpPlace
    let applePlace = Fixture.applePlace

    @Test("saves a dish with or without a place, newest first")
    func saveAndList() throws {
        let clock = TestClock()
        let meals = try Fixture.store(clock: clock).savedMeals
        let first = try meals.save(dishId: "pho-bo", sessionId: nil, mode: .guided).meal
        clock.advance(seconds: 10)
        let second = try meals.save(dishId: "ramen", place: yelpPlace, note: "  ask for extra egg ",
                                    sessionId: nil, mode: .guided).meal

        #expect(first.place == nil)
        #expect(first.note == nil)
        #expect(first.savedAt == Fixture.start)
        #expect(second.place == yelpPlace)
        #expect(scalars(second.note) == scalars("  ask for extra egg "))
        #expect(try meals.all().map(\.id) == [second.id, first.id])
    }

    @Test("a new save logs one saved event with the session; a re-save logs none")
    func saveLogsOnce() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        let first = try store.savedMeals.save(dishId: "pho-bo", place: yelpPlace, sessionId: "s1", mode: .instant,
                                              slot: "lunch")
        #expect(first.isNew)
        clock.advance(seconds: 5)
        let again = try store.savedMeals.save(dishId: "pho-bo", place: yelpPlace, sessionId: "s2", mode: .guided)
        #expect(!again.isNew)
        #expect(again.meal.id == first.meal.id)
        #expect(try store.events.engineHistory() == [
            HistoryEvent(dishId: "pho-bo", type: .saved, timestamp: Fixture.start, slot: "lunch", mode: .instant),
        ])
    }

    @Test("a saved meal and its event are written together or not at all")
    func saveIsAtomic() throws {
        let store = try Fixture.store()
        try store.database.refuseTasteEvents()
        #expect(throws: (any Error).self) {
            try store.savedMeals.save(dishId: "pho-bo", note: "kept?", sessionId: nil, mode: .guided)
        }
        #expect(try store.database.rowCount("saved_meal") == 0)
    }

    @Test("saving the same dish and place again moves it up and keeps the note unless a new one is given")
    func resave() throws {
        let clock = TestClock()
        let meals = try Fixture.store(clock: clock).savedMeals
        let original = try meals.save(dishId: "pho-bo", place: yelpPlace, note: "great broth", sessionId: nil,
                                      mode: .guided).meal
        clock.advance(seconds: 5)
        try meals.save(dishId: "tacos", sessionId: nil, mode: .guided)
        clock.advance(seconds: 5)
        let again = try meals.save(dishId: "pho-bo", place: yelpPlace, sessionId: nil, mode: .guided).meal
        #expect(again.id == original.id)
        #expect(again.note == "great broth")
        #expect(again.savedAt == Fixture.start.addingTimeInterval(10))
        #expect(try meals.all().first?.id == original.id)

        let renoted = try meals.save(dishId: "pho-bo", place: yelpPlace, note: "go early", sessionId: nil,
                                     mode: .guided).meal
        #expect(renoted.note == "go early")
        #expect(try meals.all().count == 2)
    }

    @Test("a re-save erases only when a new note replaces a different one")
    func resaveErasesOnlyOnNewNote() throws {
        let store = try Fixture.store()
        try store.savedMeals.save(dishId: "pho-bo", sessionId: nil, mode: .guided)
        try store.savedMeals.save(dishId: "pho-bo", note: "first", sessionId: nil, mode: .guided)
        try store.savedMeals.save(dishId: "pho-bo", note: "first", sessionId: nil, mode: .guided)
        try store.savedMeals.save(dishId: "pho-bo", sessionId: nil, mode: .guided)
        #expect(try store.database.currentEraseSeq() == 0)
        try store.savedMeals.save(dishId: "pho-bo", note: "second", sessionId: nil, mode: .guided)
        #expect(try store.database.currentEraseSeq() == 1)
        #expect(try store.savedMeals.meal(dishId: "pho-bo", place: nil)?.note == "second")
    }

    @Test("the same dish at different places, or with no place, are separate meals")
    func distinctPlaces() throws {
        let meals = try Fixture.store().savedMeals
        let bare = try meals.save(dishId: "pho-bo", sessionId: nil, mode: .guided).meal
        try meals.save(dishId: "pho-bo", place: yelpPlace, sessionId: nil, mode: .guided)
        let atApple = try meals.save(dishId: "pho-bo", place: applePlace, sessionId: nil, mode: .guided).meal
        try meals.save(dishId: "pho-bo", sessionId: nil, mode: .guided)
        #expect(try meals.all().count == 3)
        #expect(try meals.meal(dishId: "pho-bo", place: nil) == bare)
        #expect(try meals.meal(dishId: "pho-bo", place: applePlace) == atApple)
        #expect(try meals.meal(dishId: "pho-bo", place: Fixture.place(.apple, "other")) == nil)
        #expect(try meals.meal(dishId: "ramen", place: nil) == nil)
    }

    @Test("remove by dish and place removes only that meal")
    func removeByDishAndPlace() throws {
        let meals = try Fixture.store().savedMeals
        try meals.save(dishId: "pho-bo", sessionId: nil, mode: .guided)
        let atYelp = try meals.save(dishId: "pho-bo", place: yelpPlace, sessionId: nil, mode: .guided).meal
        #expect(try meals.remove(dishId: "pho-bo", place: nil))
        #expect(try !meals.remove(dishId: "pho-bo", place: nil))
        #expect(try meals.all().map(\.id) == [atYelp.id])
    }

    @Test("set note replaces or clears it; remove deletes the meal")
    func noteAndRemove() throws {
        let meals = try Fixture.store().savedMeals
        let meal = try meals.save(dishId: "pho-bo", note: "first", sessionId: nil, mode: .guided).meal
        #expect(try meals.setNote("second", for: meal.id))
        #expect(try meals.meal(meal.id)?.note == "second")
        #expect(try meals.setNote("   ", for: meal.id))
        #expect(try meals.meal(meal.id)?.note == nil)
        #expect(try !meals.setNote("x", for: "no-such-meal"))
        #expect(try meals.remove(meal.id))
        #expect(try !meals.remove(meal.id))
        #expect(try meals.all().isEmpty)
        #expect(try meals.meal(meal.id) == nil)
    }

    @Test("every change stamps updated_at; saved_at moves only on a save")
    func updatedAtTracksEdits() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        let meal = try store.savedMeals.save(dishId: "pho-bo", sessionId: nil, mode: .guided).meal
        #expect(try store.database.updatedAt("saved_meal", uid: meal.id) == Fixture.start.timeIntervalSince1970)
        clock.advance(seconds: 30)
        try store.savedMeals.setNote("spicy", for: meal.id)
        #expect(try store.database.updatedAt("saved_meal", uid: meal.id) == Fixture.start.timeIntervalSince1970 + 30)
        #expect(try store.savedMeals.meal(meal.id)?.savedAt == Fixture.start)
    }
}
