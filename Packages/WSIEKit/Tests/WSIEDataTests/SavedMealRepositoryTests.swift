import Foundation
import Testing
@testable import WSIEData

@Suite("SavedMealRepository")
struct SavedMealRepositoryTests {
    let yelpPlace = PlaceRef(provider: .yelp, id: "yelp-business-1")
    let applePlace = PlaceRef(provider: .apple, id: "apple-place-1")

    @Test("saves a dish with or without a place, newest first")
    func saveAndList() throws {
        let clock = TestClock()
        let meals = try Fixture.store(clock: clock).savedMeals
        let first = try meals.save(dishId: "pho-bo")
        clock.advance(seconds: 10)
        let second = try meals.save(dishId: "ramen", place: yelpPlace, note: "  ask for extra egg ")

        #expect(first.place == nil)
        #expect(first.note == nil)
        #expect(first.savedAt == Fixture.start)
        #expect(second.place == yelpPlace)
        #expect(second.note == "ask for extra egg")
        #expect(try meals.all().map(\.id) == [second.id, first.id])
    }

    @Test("saving the same dish and place again moves it up and keeps the note unless a new one is given")
    func resave() throws {
        let clock = TestClock()
        let meals = try Fixture.store(clock: clock).savedMeals
        let original = try meals.save(dishId: "pho-bo", place: yelpPlace, note: "great broth")
        clock.advance(seconds: 5)
        try meals.save(dishId: "tacos")
        clock.advance(seconds: 5)
        let again = try meals.save(dishId: "pho-bo", place: yelpPlace)
        #expect(again.id == original.id)
        #expect(again.note == "great broth")
        #expect(again.savedAt == Fixture.start.addingTimeInterval(10))
        #expect(try meals.all().first?.id == original.id)

        let renoted = try meals.save(dishId: "pho-bo", place: yelpPlace, note: "go early")
        #expect(renoted.note == "go early")
        #expect(try meals.all().count == 2)
    }

    @Test("the same dish at different places, or with no place, are separate meals")
    func distinctPlaces() throws {
        let meals = try Fixture.store().savedMeals
        try meals.save(dishId: "pho-bo")
        try meals.save(dishId: "pho-bo", place: yelpPlace)
        try meals.save(dishId: "pho-bo", place: applePlace)
        try meals.save(dishId: "pho-bo")
        #expect(try meals.all().count == 3)
        #expect(try meals.isSaved(dishId: "pho-bo"))
        #expect(try meals.isSaved(dishId: "pho-bo", place: applePlace))
        #expect(try !meals.isSaved(dishId: "pho-bo", place: PlaceRef(provider: .apple, id: "other")))
        #expect(try !meals.isSaved(dishId: "ramen"))
    }

    @Test("set note replaces or clears it; remove deletes the meal")
    func noteAndRemove() throws {
        let meals = try Fixture.store().savedMeals
        let meal = try meals.save(dishId: "pho-bo", note: "first")
        #expect(try meals.setNote("second", for: meal.id))
        #expect(try meals.meal(meal.id)?.note == "second")
        #expect(try meals.setNote("   ", for: meal.id))
        #expect(try meals.meal(meal.id)?.note == nil)
        #expect(try !meals.setNote("x", for: "no-such-meal"))
        try meals.remove(meal.id)
        #expect(try meals.all().isEmpty)
        #expect(try meals.meal(meal.id) == nil)
    }

    @Test("every change stamps updated_at; saved_at moves only on a save")
    func updatedAtTracksEdits() throws {
        let clock = TestClock()
        let store = try Fixture.store(clock: clock)
        let meal = try store.savedMeals.save(dishId: "pho-bo")
        #expect(try store.database.updatedAt("saved_meal", uid: meal.id) == Fixture.start.timeIntervalSince1970)
        clock.advance(seconds: 30)
        try store.savedMeals.setNote("spicy", for: meal.id)
        #expect(try store.database.updatedAt("saved_meal", uid: meal.id) == Fixture.start.timeIntervalSince1970 + 30)
        #expect(try store.savedMeals.meal(meal.id)?.savedAt == Fixture.start)
    }
}
