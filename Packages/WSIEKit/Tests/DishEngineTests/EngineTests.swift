import Foundation
import StrictJSON
import Testing
@testable import DishCatalogue
@testable import DishEngine

func context(hour: Int = 12, day: Int = 8, seed: UInt64 = 7, restrictions: RestrictionSettings = .init(),
             history: [HistoryEvent] = [], opener: String? = nil) -> SessionContext {
    SessionContext(restrictions: restrictions, now: instant(day: day, hour: hour), timeZone: Fixture.utc,
                   history: history, seed: seed, previousOpener: opener)
}

/// Answers every question with `pick` until the engine recommends.
func run(_ engine: Engine, _ ctx: SessionContext, pick: (AskedQuestion) -> String) -> (Session, [AskedQuestion]) {
    var s = engine.startSession(context: ctx)
    var asked: [AskedQuestion] = []
    while case let .ask(q) = s.nextStep {
        asked.append(q)
        let next = s.answering(q.answer(pick(q)))
        precondition(next.questionsAnswered == s.questionsAnswered + 1)
        s = next
    }
    return (s, asked)
}

func randomPick(_ seed: UInt64) -> (AskedQuestion) -> String {
    var rng = SplitMix64(seed: seed)
    return { q in q.options[rng.nextInt(below: q.options.count)].id }
}

func toyIndex(_ dishes: [Dish], config: EngineConfig = .default) -> CatalogueIndex {
    CatalogueIndex(Fixture.catalogue(dishes), config: config)
}

@Suite struct EngineTests {
    let engine = Engine(catalogue: Fixture.catalogue)

    @Test func twoDishToyHasOneBit() {
        let post = Posterior(indices: [0, 1], p: [0.5, 0.5])
        #expect(Planner.eig(post, likelihood: [[1, 0], [0, 1]], answerEntropy: [0, 0]) == 1)

        // The same through a compiled question: no noise, so each dish
        // gives one answer for sure.
        var c = EngineConfig()
        c.epsilon = 0
        c.nu = 0
        c.gamma = 0
        let base = Fixture.dish("pho-bo-house")
        let idx = toyIndex([base.with(id: "a-light", attr: attrs(base, rich: 0)),
                            base.with(id: "b-hearty", attr: attrs(base, rich: 4))], config: c)
        let q = idx.questions[idx.questionById["light_or_hearty"]!]
        let plan = Planner.staticPlan(q, Posterior(indices: [0, 1], p: [0.5, 0.5]))
        #expect(abs(plan.eig - 1) < 1e-12)
        #expect(abs(plan.score - 0.5) < 1e-12)
    }

    @Test func identicalLikelihoodsGiveZero() {
        let post = Posterior(indices: [0, 1], p: [0.3, 0.7])
        #expect(Planner.eig(post, likelihood: [[0.6, 0.6], [0.4, 0.4]], answerEntropy: [0.971, 0.971]) < 1e-3)
        let d = Fixture.dish("pho-bo-house")
        let idx = toyIndex([d, d.with(id: "pho-twin")])
        let p = Posterior(indices: [0, 1], p: [0.5, 0.5])
        for q in idx.questions {
            let g = q.question.dynamicOptions ? (Planner.dynamicPlan(q, p, core: idx)?.eig ?? 0) : Planner.staticPlan(q, p).eig
            #expect(abs(g) < 1e-12, "\(q.id)")
        }
    }

    @Test func notSureWithBetaZeroLeavesThePosterior() {
        var c = EngineConfig()
        c.beta = 0
        let idx = CatalogueIndex(Fixture.catalogue, config: c)
        let base = SessionBase(context(), core: idx)
        var s = SessionState.start(base)
        let q = idx.questions[idx.questionById["want_spicy"]!]
        s.pending = Planner.staticPlan(q, s.posterior(base))
        let before = s.posterior(base)
        let after = s.answering(Answer(questionId: "want_spicy", optionId: "not_sure"), base)!
        let p = after.posterior(base)
        #expect(p.indices == before.indices)
        for k in p.p.indices { #expect(abs(p.p[k] - before.p[k]) < 1e-12) }
        #expect(after.indifferent == ["spice"])
        // With β > 0 "not sure" does move it.
        let base2 = SessionBase(context(), core: Fixture.index)
        var s2 = SessionState.start(base2)
        s2.pending = Planner.staticPlan(Fixture.index.questions[q.index], s2.posterior(base2))
        let moved = s2.answering(Answer(questionId: "want_spicy", optionId: "not_sure"), base2)!.posterior(base2)
        #expect(zip(moved.p, s2.posterior(base2).p).contains { abs($0 - $1) > 1e-6 })
    }

    @Test func pacingRulesHoldOverManySessions() {
        for seed in UInt64(0)..<60 {
            let ctx = context(hour: Int(seed % 24), day: 6 + Int(seed % 7), seed: seed)
            let (s, asked) = run(engine, ctx, pick: randomPick(seed))
            let first = asked[0].question
            #expect(first.kind == .pair && first.stage == .broad)
            let axes = asked.map(\.question.axis)
            #expect(Set(axes).count == axes.count, "axis repeated: \(axes)")
            for k in asked.indices.dropFirst(2) {
                let kinds = asked[(k - 2)...k].map(\.question.kind)
                #expect(!(kinds[0] == kinds[1] && kinds[1] == kinds[2]), "three \(kinds[0]) in a row")
            }
            #expect(asked.count >= 2 && asked.count <= 6)
            guard case .recommend = s.nextStep else {
                Issue.record("no recommendation")
                continue
            }
        }
    }

    @Test func stopsAtTheCap() throws {
        var c = EngineConfig()
        c.stopTopMass = 2
        c.stopDiverseMass = 2
        c.stopMinScore = 0
        let e = try Engine(catalogue: Fixture.catalogue, config: c)
        for seed in UInt64(0)..<10 {
            let (s, asked) = run(e, context(seed: seed), pick: randomPick(seed))
            #expect(asked.count == 6)
            #expect(s.questionsAnswered == 6)
        }
    }

    @Test func asksAtLeastTwoEvenWhenTheStopRuleHolds() throws {
        var c = EngineConfig()
        c.stopMinScore = 1_000
        let (_, asked) = run(try Engine(catalogue: Fixture.catalogue, config: c), context(), pick: randomPick(1))
        #expect(asked.count == 2)
    }

    @Test func dynamicCuisineOptionsAreChosenGreedily() {
        let idx = Fixture.index
        let q = idx.questions[idx.questionById["pick_cuisine"]!]
        let n = idx.dishes.count
        let plan = Planner.dynamicPlan(q, Posterior(indices: Array(0..<n), p: Array(repeating: 1 / Double(n), count: n)), core: idx)!
        let roles = plan.options.map { q.question.options[$0].role }
        #expect(roles.last == .surprise)
        #expect(roles.filter { $0 == .choice }.count >= 2 && roles.filter { $0 == .choice }.count <= 4)
        // Rows are a distribution per dish.
        for i in 0..<n {
            let total = plan.likelihood.reduce(0) { $0 + $1[i] }
            #expect(abs(total - 1) < 1e-12)
        }
        // Mass rule: a family holding under 3% never shows.
        var p = Array(repeating: 0.0, count: n)
        let thai = idx.dishes.indices.filter { idx.dishes[$0].cuisines.contains("thai") }
        for i in idx.dishes.indices { p[i] = thai.contains(i) ? 0.99 / Double(thai.count) : 0.01 / Double(n - thai.count) }
        #expect(Planner.dynamicPlan(q, Posterior(indices: Array(0..<n), p: p), core: idx) == nil)
    }

    @Test func sameSeedSameSessionAndRestoreReplays() throws {
        let ctx = context(seed: 99)
        let (a, qa) = run(engine, ctx, pick: randomPick(5))
        let (b, qb) = run(engine, ctx, pick: randomPick(5))
        #expect(qa == qb)
        #expect(a.nextStep == b.nextStep)
        let data = try JSONEncoder().encode(a)
        let restored = try engine.restoreSession(from: data)
        #expect(restored.nextStep == a.nextStep)
        #expect(restored.actions == a.actions)
        // Without the engine in userInfo decoding fails cleanly.
        #expect(throws: SessionError.missingEngine) { try JSONDecoder().decode(Session.self, from: data) }
    }

    /// A saved session goes through `JSONDecoder`; its custom entries must
    /// come back scalar for scalar, or a restored session could match
    /// differently (BannedTextCallTests.allowedIn).
    @Test func savedSessionKeepsEntriesScalarForScalar() throws {
        let texts = ["\u{FEFF}peanuts", "cafe\u{301}", "caf\u{E9}", "\u{212A}", "\u{1D40F}eanuts", "a\u{200B}b"]
        let s = engine.startSession(context: context(restrictions: RestrictionSettings(custom: texts)))
        let restored = try engine.restoreSession(from: JSONEncoder().encode(s))
        #expect(restored.context.restrictions.custom.map(ScalarText.init) == texts.map(ScalarText.init))
    }

    @Test func undoReturnsThePreviousStep() {
        let s0 = engine.startSession(context: context())
        guard case let .ask(q) = s0.nextStep else { Issue.record("no question"); return }
        let s1 = s0.answering(q.answer(q.options[0].id))
        #expect(s1.undoing()?.nextStep == s0.nextStep)
        #expect(s0.undoing() == nil)
        // Answers to a question that is not being asked change nothing.
        let wrong = s1.answering(Answer(questionId: q.question.id, optionId: q.options[0].id))
        #expect(wrong.actions == s1.actions)
    }

    @Test func openerRepeatIsDamped() throws {
        let (_, plain) = run(engine, context(), pick: randomPick(3))
        let opener = plain[0].question.id
        var c = EngineConfig()
        c.openerRepeatFactor = 0
        let (_, damped) = run(try Engine(catalogue: Fixture.catalogue, config: c), context(opener: opener), pick: randomPick(3))
        #expect(damped[0].question.id != opener)
    }

    @Test func noDishesWhenRestrictionsLeaveNothing() {
        let s = engine.startSession(context: context(restrictions: .init(presets: ["no_such_preset"], custom: ["mango"])))
        guard case let .noDishes(n) = s.nextStep else { Issue.record("expected noDishes"); return }
        #expect(n.notices == ["We can't check 'mango'. Confirm with the restaurant."])
    }

    @Test func instantModeOnAFreshSession() {
        let s = engine.startSession(context: context()).recommendNow()
        #expect(s.mode == .instant)
        guard case let .recommend(r) = s.nextStep else { Issue.record("no pick"); return }
        #expect(r.mode == .instant)
        // Skipping after an answer stays guided.
        let s0 = engine.startSession(context: context())
        guard case let .ask(q) = s0.nextStep else { return }
        let g = s0.answering(q.answer(q.options[0].id)).recommendNow()
        #expect(g.mode == .guided)
        if case .recommend = g.nextStep {} else { Issue.record("no recommendation after skip") }
    }
}

func attrs(_ d: Dish, rich: Int) -> [String: Int] {
    var a = d.attr
    a["rich"] = rich
    return a
}
