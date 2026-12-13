import Foundation
import Testing
@testable import DishCatalogue
@testable import DishEngine

/// Every dish the engine hands the app is a `DishPick`, built in one place
/// (`Recommender.pick`), so it always carries its "Ask without" entry and
/// its notices (spec sections 1 and 9).
@Suite struct ShownPickTests {
    static let sources = Fixture.packageRoot.appendingPathComponent("Sources/DishEngine")

    static func sourceLines() throws -> [(file: String, line: Int, text: String)] {
        let names = try FileManager.default.contentsOfDirectory(atPath: sources.path).filter { $0.hasSuffix(".swift") }.sorted()
        return try names.flatMap { name in
            try String(contentsOf: sources.appendingPathComponent(name), encoding: .utf8)
                .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                .enumerated().map { (name, $0.offset + 1, String($0.element)) }
        }
    }

    /// A bare `Dish` in a public declaration or an enum case (which is as
    /// public as its enum) would let a shown dish skip its ask and notices.
    /// `DishPick.dish` is the one place a `Dish` goes out.
    @Test func thePublicSurfaceHandsOutDishPicksOnly() throws {
        let bare = try NSRegularExpression(pattern: #"\bDish\b(?![.\w])"#)
        var found: [String] = []
        for (file, line, text) in try Self.sourceLines() {
            let t = text.trimmingCharacters(in: .whitespaces)
            guard !t.hasPrefix("//"), t.contains("public ") || t.hasPrefix("case ") else { continue }
            if bare.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil { found.append("\(file): \(t)") }
        }
        #expect(found == ["Recommend.swift: public let dish: Dish"], "\(found)")
    }

    @Test func oneConstructionPath() throws {
        let built = try Self.sourceLines().filter { $0.text.contains("DishPick(") }.map(\.file)
        #expect(built == ["Recommend.swift"], "\(built)")
    }

    /// "Lighter" from the lightest open dish: the only lighter one is a
    /// held-back drink, which can neither satisfy the refinement nor be the
    /// closest dish. The closest dish passes vegetarian only through "Ask
    /// without", and carries that entry.
    @Test func closestIsAShownPickAndNeverHeldBack() throws {
        func rich(_ d: Dish, _ x: Int) -> [String: Int] { d.attr.merging(["rich": x]) { $1 } }
        let oats = Fixture.dish("oatmeal")
        let toast = Fixture.dish("avocado-toast")
        let star = oats.with(id: "star", attr: rich(oats, 1))
        let drink = oats.with(id: "held-drink", attr: rich(oats, 0), course: "drink")
        let ask = toast.with(id: "toast", attr: rich(toast, 2))
        let engine = Engine(catalogue: Fixture.catalogue([star, drink, ask]))
        #expect(engine.core.isHeld[engine.core.indexById["held-drink"]!])
        let s = engine.startSession(context: context(restrictions: .init(presets: ["vegetarian"])))
        guard case let .noStrictImprovement(closest) = s.refining(Refinement(.lighter, dishId: "star")) else {
            Issue.record("expected noStrictImprovement")
            return
        }
        let c = try #require(closest)
        #expect(c.dish.id == "toast")
        #expect(c.ask == toast.adaptable.first)
        #expect(c.contrast != nil)
    }
}
