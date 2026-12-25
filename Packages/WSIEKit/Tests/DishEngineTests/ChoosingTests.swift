import Foundation
import Testing
@testable import DishCatalogue
@testable import DishEngine

/// The choose act (spec section 5, "Choose"): a tapped alternative swaps
/// places with the primary; any other dish the session may show leads with
/// alternatives picked around it; a dish it may not show gives nil. The
/// posterior never moves, a later refinement hands the lead back to the
/// engine, and undo, restore and replay give the same screen.
@Suite struct ChoosingTests {
    let engine = Engine(catalogue: Fixture.catalogue)
    var idx: CatalogueIndex { engine.core }

    func guided(_ seed: UInt64, restrictions: RestrictionSettings = .init()) -> (Session, Recommendation)? {
        let (s, _) = run(engine, context(seed: seed, restrictions: restrictions), pick: randomPick(seed))
        return recommendation(s).map { (s, $0) }
    }

    func ids(_ r: Recommendation) -> [String] { ([r.primary] + r.alternatives).map(\.dish.id) }

    /// The dishes the session may show that are not on screen, in
    /// catalogue order.
    func offScreen(_ s: Session) -> [String] {
        let shown = Set(recommendation(s).map(ids) ?? [])
        return s.state.candidates(s.base).map { s.base.core.dishes[$0].id }.filter { !shown.contains($0) }
    }

    /// The per-dish fields a swap keeps.
    func sameDishFacts(_ a: DishPick, _ b: DishPick) -> Bool {
        a.dish == b.dish && a.notices == b.notices && a.ask == b.ask && a.search == b.search && a.probability == b.probability
    }

    @Test func aShownAlternativeSwapsPlacesWithThePrimary() throws {
        var swaps = 0
        for seed in UInt64(0)..<40 {
            guard let (s, rec) = guided(seed) else { continue }
            for (k, alt) in rec.alternatives.enumerated() {
                let c = try #require(s.choosing(alt.dish.id), "seed \(seed)")
                let r = try #require(recommendation(c))
                swaps += 1
                #expect(c.actions == s.actions + [.choose(dishId: alt.dish.id)])
                var order = rec.alternatives.map(\.dish.id)
                order[k] = rec.primary.dish.id
                #expect(r.alternatives.map(\.dish.id) == order, "only the two dishes move")
                // The new primary's reason is recomputed as a primary's.
                #expect(r.primary.reason == alt.reason && r.primary.citations == alt.citations)
                #expect(r.primary.contrast == nil && !r.primary.isWildcard)
                let lead = try #require(idx.indexById[alt.dish.id])
                for p in r.alternatives {
                    let i = try #require(idx.indexById[p.dish.id])
                    #expect(p.contrast == Recommender.contrast(i, to: lead, core: idx))
                    let before = try #require(([rec.primary] + rec.alternatives).first { $0.dish.id == p.dish.id })
                    #expect(sameDishFacts(p, before))
                    // The wildcard flag stays with its dish while it is an alternative.
                    #expect(p.isWildcard == before.isWildcard)
                }
                #expect(sameDishFacts(r.primary, alt))
                #expect(r.disclosures == rec.disclosures && r.mode == rec.mode)
                // The posterior does not move.
                #expect(c.state.logw == s.state.logw && c.state.excluded == s.state.excluded)
            }
        }
        #expect(swaps > 60)
    }

    @Test func anyDishTheSessionMayShowLeads() throws {
        var forced = 0
        for seed in UInt64(0)..<40 {
            guard let (s, _) = guided(seed) else { continue }
            for id in offScreen(s).prefix(3) {
                let c = try #require(s.choosing(id), "seed \(seed) \(id)")
                let r = try #require(recommendation(c))
                forced += 1
                #expect(r.primary.dish.id == id)
                // Alternatives are picked around the new primary, as for any primary.
                let input = s.state.recommenderInput(s.state.posterior(s.base), s.base)
                var at = input
                let lead = try #require(idx.indexById[id])
                at.primaryPosition = input.post.indices.firstIndex(of: lead)
                let l = try #require(Recommender.layout(at))
                #expect(r.alternatives.map(\.dish.id) == l.alternatives.map { idx.dishes[$0].id })
                for p in r.alternatives {
                    let i = try #require(idx.indexById[p.dish.id])
                    #expect(p.dish.family != r.primary.dish.family)
                    #expect(p.contrast == Recommender.contrast(i, to: lead, core: idx))
                }
            }
        }
        #expect(forced > 60)
    }

    @Test func aDishTheSessionMayNotShowGivesNil() throws {
        // No recommendation on screen yet.
        let start = engine.startSession(context: context())
        guard case .ask = start.nextStep else { Issue.record("expected a question"); return }
        #expect(start.choosing(Fixture.catalogue.dishes[0].id) == nil)

        let (s, rec) = try #require(guided(3))
        #expect(s.choosing(rec.primary.dish.id) == nil, "the primary already leads")
        #expect(s.choosing("no-such-dish") == nil)

        // Outside the restrictions.
        var outside = 0
        for seed in UInt64(0)..<20 {
            let r = RestrictionSettings(presets: ["vegetarian"])
            guard let (v, _) = guided(seed, restrictions: r) else { continue }
            for i in idx.dishes.indices where !v.base.allowed[i] {
                #expect(v.choosing(idx.dishes[i].id) == nil, "\(idx.dishes[i].id)")
                outside += 1
            }
        }
        #expect(outside > 0)

        // Excluded this session by "not this" and by "more like this".
        let n = try #require(refined(s.refining(.notThis)))
        #expect(n.choosing(rec.primary.dish.id) == nil)
        let m = try #require(refined(s.refining(.moreLike)))
        #expect(m.choosing(rec.primary.dish.id) == nil)

        // Outside a directional refinement's strict rule.
        var strict = 0
        for seed in UInt64(0)..<40 {
            guard let (g, gr) = guided(seed), let l = refined(g.refining(.lighter)) else { continue }
            let x = gr.primary.dish.attr["rich"] ?? 0
            for d in Fixture.catalogue.dishes where (d.attr["rich"] ?? 0) >= x {
                #expect(l.choosing(d.id) == nil, "\(d.id)")
                strict += 1
            }
        }
        #expect(strict > 0)
    }

    @Test func chainedSwapsStayLiteral() throws {
        for seed in UInt64(0)..<20 {
            guard let (s, rec) = guided(seed), rec.alternatives.count >= 2 else { continue }
            let p = rec.primary.dish.id
            let a = rec.alternatives[0].dish.id
            let b = rec.alternatives[1].dish.id
            let rest = rec.alternatives.dropFirst(2).map(\.dish.id)
            let first = try #require(s.choosing(a))
            let second = try #require(first.choosing(b))
            #expect(ids(try #require(recommendation(second))) == [b, p, a] + rest)
            // Choosing the engine's pick again puts every dish back.
            let back = try #require(first.choosing(p))
            #expect(recommendation(back) == rec)
        }
    }

    /// A refinement's reason is about the dish it picked, so it shows only
    /// while that dish leads.
    @Test func aRefinementReasonStaysWithItsDish() throws {
        var checked = 0
        for seed in UInt64(0)..<40 {
            guard let (s, _) = guided(seed), let l = refined(s.refining(.lighter)),
                  let lr = recommendation(l), let alt = lr.alternatives.first else { continue }
            let c = try #require(l.choosing(alt.dish.id))
            let r = try #require(recommendation(c))
            #expect(r.primary.reason == alt.reason)
            let old = try #require(r.alternatives.first { $0.dish.id == lr.primary.dish.id })
            #expect(old.reason != lr.primary.reason, "the override left with the lead")
            #expect(recommendation(try #require(c.choosing(lr.primary.dish.id))) == lr)
            checked += 1
        }
        #expect(checked > 10)
    }

    @Test func undoRestoreAndReplayGiveTheSameScreen() throws {
        for seed in UInt64(0)..<20 {
            guard let (s, rec) = guided(seed), let alt = rec.alternatives.last else { continue }
            let c = try #require(s.choosing(alt.dish.id))
            let other = try #require(offScreen(s).first)
            let f = try #require(c.choosing(other))
            #expect(recommendation(try #require(f.undoing())) == recommendation(c))
            #expect(recommendation(try #require(c.undoing())) == rec)
            let back = try engine.restoreSession(from: JSONEncoder().encode(f))
            #expect(back.nextStep == f.nextStep && back.actions == f.actions)
            // Replayed through the public calls, as the app's rebuild does.
            var x = engine.startSession(context: f.context)
            for a in f.actions {
                switch a {
                case let .answer(v): x = x.answering(v)
                case let .refine(r): x = try #require(refined(x.refining(r)))
                case .recommendNow: x = x.recommendNow()
                case let .choose(id): x = try #require(x.choosing(id))
                }
            }
            #expect(x.nextStep == f.nextStep && x.actions == f.actions)
        }
    }

    /// Any act after a choose starts from the dish the diner chose, and the
    /// engine leads again.
    @Test func aRefinementAfterAChooseActsOnTheChosenDish() throws {
        var checked = 0
        for seed in UInt64(0)..<40 {
            guard let (s, rec) = guided(seed), let alt = rec.alternatives.first else { continue }
            let c = try #require(s.choosing(alt.dish.id))
            let n = try #require(refined(c.refining(.notThis)))
            #expect(n.state.layout == nil)
            if let r = recommendation(n) {
                #expect(!ids(r).contains(alt.dish.id), "\"not this\" removed the chosen dish")
                #expect(r == recommendation(try #require(refined(s.refining(Refinement(.notThis, dishId: alt.dish.id))))))
                // A choose after the refinement swaps on the new screen.
                if let next = r.alternatives.first {
                    let c2 = try #require(n.choosing(next.dish.id))
                    let r2 = try #require(recommendation(c2))
                    #expect(ids(r2) == [next.dish.id, r.primary.dish.id] + r.alternatives.dropFirst().map(\.dish.id))
                }
            }
            if let l = refined(c.refining(.lighter)), let lr = recommendation(l) {
                let word = try #require(idx.config.text.contrast["rich"]?.first)
                #expect(lr.primary.reason == "\(word) than \(alt.dish.name)")
            }
            checked += 1
        }
        #expect(checked > 20)
    }

    @Test func instantModeSwapsToo() throws {
        var checked = 0
        for seed in UInt64(0)..<20 {
            let s = engine.startSession(context: context(seed: seed)).recommendNow()
            guard let rec = recommendation(s), let alt = rec.alternatives.first else { continue }
            let c = try #require(s.choosing(alt.dish.id))
            let r = try #require(recommendation(c))
            #expect(r.primary.dish.id == alt.dish.id && r.mode == .instant)
            #expect(r.alternatives.map(\.dish.id) == [rec.primary.dish.id] + rec.alternatives.dropFirst().map(\.dish.id))
            checked += 1
        }
        #expect(checked > 10)
    }

    /// A tap is the diner's own choice, so a held-back dish may lead; the
    /// next act hands the lead back to the engine, which never leads with
    /// one (spec section 3, "Held-back courses").
    @Test func aChosenHeldBackDishLeadsUntilTheNextAct() throws {
        let v = HeldBackTests.vocabulary
        let e = HeldBackTests.engine(v)
        let held = Set(v.heldBack)
        var checked = 0
        for seed in UInt64(0)..<20 {
            let (s, _) = run(e, context(seed: seed), pick: randomPick(seed))
            guard recommendation(s) != nil else { continue }
            let id = try #require(e.core.dishes.first { held.contains($0.course) }?.id)
            let c = try #require(s.choosing(id))
            #expect(recommendation(c)?.primary.dish.id == id)
            let n = try #require(refined(c.refining(.notThis)))
            if let r = recommendation(n) { #expect(!held.contains(r.primary.dish.course)) }
            checked += 1
        }
        #expect(checked > 10)
    }

    /// How a session reached the screen a closest dish is offered on.
    enum ClosestPath: CaseIterable {
        case guided, instant, refined, chosen, refinedThenChosen, heldBackChosen
    }

    /// A refinement with no strictly better dish offers its closest dish
    /// for the diner to tap, so that dish must be one the session may show
    /// (spec section 5, "Refinement"): inside the current strict rule, not
    /// the refined dish, not the dish leading now, never held back. A
    /// refinement that succeeds never leads with a held-back dish either.
    /// Checked for the primary and for each named alternative, and counted
    /// per path to the screen, so no path can pass with nothing checked.
    func checkClosestDishes(_ e: Engine, paths: [ClosestPath]) {
        let directions: [Refinement.Kind] = [.lighter, .cheaper, .lessSpicy, .warmer]
        func isHeld(_ id: String) -> Bool { e.core.isHeld[e.core.indexById[id]!] }
        /// The screens after a tap on the first alternative and on the
        /// first dish off screen.
        func chosen(_ s: Session) -> [Session] {
            [recommendation(s)?.alternatives.first?.dish.id, offScreen(s).first].compactMap { $0.flatMap(s.choosing) }
        }
        var picks: [ClosestPath: Int] = [:]
        var bad: [String] = []
        for seed in UInt64(0)..<60 {
            let (g, _) = run(e, context(seed: seed), pick: randomPick(seed))
            let narrowed = directions.compactMap { refined(g.refining(Refinement($0))) }
            for path in paths {
                let sessions: [Session] = switch path {
                case .guided: [g]
                case .instant: [e.startSession(context: context(seed: seed)).recommendNow()]
                case .refined: narrowed
                case .chosen: chosen(g)
                case .refinedThenChosen: narrowed.flatMap(chosen)
                case .heldBackChosen: ([g] + narrowed).compactMap { s in offScreen(s).first(where: isHeld).flatMap(s.choosing) }
                }
                for s in sessions {
                    guard let rec = recommendation(s) else { continue }
                    for kind in directions {
                        for named in [nil] + rec.alternatives.map(\.dish.id) {
                            var faults: [String] = []
                            let id: String
                            switch s.refining(Refinement(kind, dishId: named)) {
                            case let .refined(n):
                                guard let lead = recommendation(n)?.primary.dish.id else { continue }
                                id = lead
                            case let .noStrictImprovement(closest):
                                guard let closest else { continue }
                                id = closest.dish.id
                                picks[path, default: 0] += 1
                                if id == named ?? rec.primary.dish.id { faults.append("the refined dish") }
                                if s.choosing(id) == nil { faults.append("not choosable") }
                            }
                            if isHeld(id) { faults.append("held back") }
                            if !faults.isEmpty {
                                bad.append("\(path) seed \(seed) \(kind) on \(named ?? "primary"): \(id) (\(faults.joined(separator: ", ")))")
                            }
                        }
                    }
                }
            }
        }
        for path in paths { #expect(picks[path, default: 0] > 20, "\(path) screens") }
        #expect(bad.isEmpty, "\(bad.count): \(bad.prefix(3))")
    }

    @Test func everyClosestDishIsChoosable() {
        checkClosestDishes(engine, paths: ClosestPath.allCases.filter { $0 != .heldBackChosen })
    }

    @Test func everyClosestDishIsChoosableWithHeldBackCourses() {
        checkClosestDishes(HeldBackTests.engine(HeldBackTests.vocabulary), paths: ClosestPath.allCases)
    }

    /// The acts are the app's saved session (its snapshot keeps them), so
    /// their JSON is pinned: a change here needs a new snapshot version.
    @Test func actionEncodingIsPinned() throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let cases: [(SessionAction, String)] = [
            (.answer(Answer(questionId: "q", optionId: "o")), #"{"answer":{"_0":{"optionId":"o","questionId":"q"}}}"#),
            (.refine(Refinement(.lighter, dishId: "d")), #"{"refine":{"_0":{"dishId":"d","kind":"lighter"}}}"#),
            (.recommendNow, #"{"recommendNow":{}}"#),
            (.choose(dishId: "pad-thai"), #"{"choose":{"dishId":"pad-thai"}}"#),
        ]
        for (a, json) in cases {
            #expect(String(decoding: try enc.encode(a), as: UTF8.self) == json)
            #expect(try JSONDecoder().decode(SessionAction.self, from: Data(json.utf8)) == a)
        }
    }
}
