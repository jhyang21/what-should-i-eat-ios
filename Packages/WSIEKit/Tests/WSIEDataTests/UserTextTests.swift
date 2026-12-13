import DishCatalogue
import DishEngine
import Foundation
import GRDB
import Testing
@testable import WSIEData

/// Text the user typed comes back from the store scalar for scalar, and the
/// store compares it as the engine does (`UserText`, engine-spec "Custom
/// free-text entries"). Every check compares `unicodeScalars`: `String ==`
/// calls canonically equivalent texts equal, so it would pass a changed
/// text.
@Suite("User text")
struct UserTextTests {
    static let bom = "\u{FEFF}peanuts"
    static let zeroWidth = "pea\u{200B}nuts"
    static let capitalSharpS = "\u{1E9E}"
    static let composed = "caf\u{E9}"
    static let decomposed = "cafe\u{301}"
    /// Mathematical bold capitals: "PEANUTS" after NFKD.
    static let bold = "\u{1D40F}\u{1D404}\u{1D400}\u{1D40D}\u{1D414}\u{1D413}\u{1D412}"
    /// White_Space at both ends: kept, the engine trims it itself.
    static let padded = "  peanuts\u{3000}"
    /// No two of these are equal scalar for scalar.
    static let texts = [bom, zeroWidth, capitalSharpS, composed, decomposed, bold, padded, "Peanuts", "peanuts"]

    @Test("custom entries come back from a file scalar for scalar, in load and in the session context")
    func customEntriesRoundTrip() throws {
        let file = try TemporaryDatabaseFile()
        try DataStore.onDisk(url: file.url, clock: TestClock().wall).restrictions
            .save(RestrictionSettings(custom: Self.texts))
        let store = try DataStore.onDisk(url: file.url, clock: TestClock().wall)
        #expect(scalars(try store.restrictions.load().custom) == scalars(Self.texts))
        let context = try store.sessionContext(timeZone: .gmt, seed: 1)
        #expect(scalars(context.restrictions.custom) == scalars(Self.texts))
    }

    @Test("repeats are judged scalar by scalar, as the engine judges them")
    func repeatsAsTheEngineJudges() throws {
        let typed = Self.texts + [Self.composed, Self.bom, "peanuts", Self.padded]
        let engine = UnicodeText.distinct(typed)
        #expect(engine.count == Self.texts.count)
        let repo = try Fixture.store().restrictions
        try repo.save(RestrictionSettings(custom: typed))
        #expect(scalars(try repo.load().custom) == scalars(engine))
    }

    @Test("the table keeps two entries apart unless their scalars are equal")
    func tableComparesScalars() throws {
        let store = try Fixture.store()
        try store.database.write { db in
            for (position, entry) in [Self.composed, Self.decomposed, "Peanuts", "peanuts"].enumerated() {
                try db.execute(
                    sql: "INSERT INTO restriction_custom (position, entry) VALUES (?, ?)", arguments: [position, entry])
            }
        }
        #expect(try store.database.rowCount("restriction_custom") == 4)
        #expect(throws: DatabaseError.self) {
            try store.database.write { db in
                try db.execute(
                    sql: "INSERT INTO restriction_custom (position, entry) VALUES (9, ?)", arguments: [Self.composed])
            }
        }
    }

    @Test("notes come back from a file scalar for scalar, saved and set")
    func notesRoundTrip() throws {
        let file = try TemporaryDatabaseFile()
        var ids: [String] = []
        do {
            let store = try DataStore.onDisk(url: file.url, clock: TestClock().wall)
            for (i, text) in Self.texts.enumerated() {
                ids.append(try store.savedMeals.save(dishId: "dish-\(i)", note: text, sessionId: nil, mode: .guided)
                    .meal.id)
            }
            let set = try store.savedMeals.save(dishId: "dish-set", sessionId: nil, mode: .guided).meal.id
            try store.savedMeals.setNote(Self.bom, for: set)
            ids.append(set)
        }
        let store = try DataStore.onDisk(url: file.url, clock: TestClock().wall)
        let notes = try ids.map { id in try #require(try store.savedMeals.meal(id)?.note) }
        #expect(scalars(notes) == scalars(Self.texts + [Self.bom]))
    }

    @Test("a new note that differs only in scalars replaces the old one and erases it from the files")
    func canonicallyEqualNoteErases() throws {
        let file = try TemporaryDatabaseFile()
        let tag = UUID().uuidString
        let old = Self.decomposed + tag, new = Self.composed + tag
        let store = try DataStore.onDisk(url: file.url, clock: TestClock().wall)
        try store.savedMeals.save(dishId: "pho-bo", note: old, sessionId: nil, mode: .guided)
        let meal = try store.savedMeals.save(dishId: "pho-bo", note: new, sessionId: nil, mode: .guided).meal
        #expect(scalars(meal.note) == scalars(new))
        #expect(file.filesContaining(old) == [])
    }

    @Test("text holding U+0000 is refused, and nothing changes")
    func nullIsRefused() throws {
        let store = try Fixture.store()
        try store.restrictions.save(RestrictionSettings(custom: ["kiwi"]))
        #expect(throws: TextHoldsNull.self) {
            try store.restrictions.save(RestrictionSettings(custom: ["\u{0}peanuts"]))
        }
        #expect(try store.restrictions.load().custom == ["kiwi"])
        #expect(throws: TextHoldsNull.self) {
            try store.savedMeals.save(dishId: "pho-bo", note: "pea\u{0}nuts", sessionId: nil, mode: .guided)
        }
        #expect(try store.savedMeals.all().isEmpty)
        let meal = try store.savedMeals.save(dishId: "pho-bo", note: "good", sessionId: nil, mode: .guided).meal
        #expect(throws: TextHoldsNull.self) { try store.savedMeals.setNote("bad\u{0}", for: meal.id) }
        #expect(try store.savedMeals.meal(meal.id)?.note == "good")
    }

    @Test("blank text is dropped; format characters are kept")
    func blankDropped() throws {
        let format = try UserText.kept("\u{FEFF}")
        #expect(scalars(format) == scalars("\u{FEFF}"))
        #expect(try UserText.kept(" \u{3000}") == nil)
        #expect(try UserText.kept("") == nil)
    }
}
