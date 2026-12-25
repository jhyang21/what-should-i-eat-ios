import Foundation
import Testing
@testable import DishCatalogue
@testable import DishEngine

/// The held-back rule (spec section 3, "Held-back courses"): a dish whose
/// course is in `questions.json` → `heldBack` is never the engine's own
/// primary or instant pick (the diner may still choose one to lead;
/// `ChoosingTests`); at most one alternative is held back, and only after
/// an answer whose `admits` names its course. Every course and answer id
/// here comes from the vocabulary.
@Suite struct HeldBackTests {
    static let vocabulary = Fixture.catalogue.vocabulary

    /// The vocabulary with `heldBack` and one option's `admits` widened
    /// to `extra`, through JSON, as a data edit would do it.
    static func vocabulary(adding extra: String) throws -> Vocabulary {
        var o = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(vocabulary)) as? [String: Any])
        o["heldBack"] = vocabulary.heldBack + [extra]
        var qs = try #require(o["questions"] as? [[String: Any]])
        let held = Set(vocabulary.heldBack)
        let qi = try #require(vocabulary.questions.firstIndex { $0.options.contains { !held.isDisjoint(with: $0.admits ?? []) } },
                              "no option admits a held-back course")
        let oi = try #require(vocabulary.questions[qi].options.firstIndex { !held.isDisjoint(with: $0.admits ?? []) })
        var opts = try #require(qs[qi]["options"] as? [[String: Any]])
        opts[oi]["admits"] = (opts[oi]["admits"] as? [String] ?? []) + [extra]
        qs[qi]["options"] = opts
        o["questions"] = qs
        return try JSONDecoder().decode(Vocabulary.self, from: JSONSerialization.data(withJSONObject: o))
    }

    @Test func everyHeldCourseHasAnAdmittingAnswer() {
        let v = Self.vocabulary
        #expect(!v.heldBack.isEmpty)
        for c in v.heldBack {
            #expect(v.questions.contains { $0.options.contains { $0.admits?.contains(c) == true } }, "\(c)")
        }
        #expect(!Fixture.index.admits.isEmpty)
    }

    /// Fixtures plus copies of a few of them in each held-back course.
    static func engine(_ v: Vocabulary) -> Engine {
        let ds = Fixture.catalogue.dishes
        let held = v.heldBack.flatMap { c in ds.prefix(8).map { $0.with(id: "\($0.id)-\(c)", course: c) } }
        return Engine(catalogue: Catalogue(vocabulary: v, dishes: ds + held))
    }

    /// Half the runs choose an admitting answer whenever one is offered.
    static func check(_ v: Vocabulary) {
        let engine = engine(v)
        let held = Set(v.heldBack)
        var admitOf: [String: [String: Set<String>]] = [:]
        for q in v.questions {
            for o in q.options where !held.isDisjoint(with: o.admits ?? []) {
                admitOf[q.id, default: [:]][o.id] = held.intersection(o.admits ?? [])
            }
        }
        var shown: Set<String> = []
        for seed in UInt64(0)..<300 {
            var admitted: Set<String> = []
            let pickRandom = randomPick(seed)
            let pick: (AskedQuestion) -> String = { q in
                let offer = q.options.first { admitOf[q.question.id]?[$0.id] != nil }
                let id = seed % 2 == 0 ? offer?.id ?? pickRandom(q) : pickRandom(q)
                admitted.formUnion(admitOf[q.question.id]?[id] ?? [])
                return id
            }
            let ctx = context(hour: Int(seed % 24), day: 6 + Int(seed % 7), seed: seed)
            let (s, _) = run(engine, ctx, pick: pick)
            if let r = instantPick(engine, ctx) { #expect(!held.contains(r.primary.dish.course), "instant \(seed)") }
            guard let rec = recommendation(s) else { continue }
            #expect(!held.contains(rec.primary.dish.course), "\(seed)")
            let alts = rec.alternatives.map(\.dish.course).filter(held.contains)
            #expect(alts.count <= engine.config.heldBackAlternatives, "\(seed)")
            #expect(alts.allSatisfy(admitted.contains), "\(seed)")
            shown.formUnion(alts)
        }
        #expect(shown == held)
    }

    @Test func heldBackFollowsTheRule() {
        Self.check(Self.vocabulary)
    }

    /// A second held-back course needs a data edit only.
    @Test func aNewHeldCourseNeedsNoCode() throws {
        Self.check(try Self.vocabulary(adding: "dessert"))
    }

    /// With only held-back dishes allowed, the engine says no dishes at
    /// once, rather than ask questions or lead with one.
    @Test func onlyHeldMeansNoDishes() {
        let c = Self.vocabulary.heldBack.first!
        let held = Fixture.catalogue.dishes.prefix(5).map { $0.with(course: c) }
        let engine = Engine(catalogue: Fixture.catalogue(held))
        let (s, asked) = run(engine, context(), pick: randomPick(1))
        #expect(asked.isEmpty)
        guard case .noDishes = s.nextStep else {
            Issue.record("expected no dishes, got \(s.nextStep)")
            return
        }
    }
}
