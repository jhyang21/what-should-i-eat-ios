import DishCatalogue
import Foundation

/// The dish picker. Build one per catalogue and keep it: it compiles the
/// catalogue once and every session shares that work.
public struct Engine: Sendable {
    let core: CatalogueIndex

    /// With the default config, which `EngineConfigTests` validates.
    public init(catalogue: Catalogue) {
        core = CatalogueIndex(catalogue, config: .default)
    }

    /// Throws `EngineConfigError` when `config` fails `validate()`.
    public init(catalogue: Catalogue, config: EngineConfig) throws {
        try config.validate(attributes: Set(catalogue.vocabulary.attributes.map(\.id)))
        core = CatalogueIndex(catalogue, config: config)
    }

    public var config: EngineConfig { core.config }

    /// Checks one custom entry as the user types it, without a session
    /// (spec section 1, "Custom free-text entries", step 7): one part per
    /// result, in order. The filter resolves entries the same way.
    public func checkEntry(_ typed: String) -> [EntryPart] {
        core.entries.check(typed)
    }

    public func startSession(context: SessionContext) -> Session {
        let base = SessionBase(context, core: core)
        return Session(base: base, actions: [], state: SessionState.start(base))
    }

    /// The `JSONDecoder.userInfo` key that carries the engine when a saved
    /// `Session` is decoded.
    public static let userInfoKey = CodingUserInfoKey(rawValue: "WSIEKit.DishEngine.Engine")!

    /// Decodes a session saved with `JSONEncoder`, replaying its actions.
    public func restoreSession(from data: Data) throws -> Session {
        let decoder = JSONDecoder()
        decoder.userInfo[Engine.userInfoKey] = self
        return try decoder.decode(Session.self, from: data)
    }
}

/// What the app shows next.
public enum Step: Sendable, Hashable {
    case ask(AskedQuestion)
    case recommend(Recommendation)
    /// The restrictions leave no dish.
    case noDishes(NoDishes)
}

/// A question with the options to show, in order. Run-time questions (the
/// cuisine family) show only the options the engine picked.
public struct AskedQuestion: Sendable, Hashable {
    public let question: Question
    public let options: [QuestionOption]
    /// 1 for the first question.
    public let number: Int

    public func answer(_ optionId: String) -> Answer {
        Answer(questionId: question.id, optionId: optionId)
    }
}

public struct Answer: Sendable, Hashable, Codable {
    public var questionId: String
    public var optionId: String

    public init(questionId: String, optionId: String) {
        self.questionId = questionId
        self.optionId = optionId
    }
}

/// A change to the current pick (spec section 5). `dishId` names the dish it
/// is about; nil means the current primary.
public struct Refinement: Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Hashable, Codable, CaseIterable {
        case notThis, moreLike, lighter, cheaper, lessSpicy, warmer
    }

    public var kind: Kind
    public var dishId: String?

    public init(_ kind: Kind, dishId: String? = nil) {
        self.kind = kind
        self.dishId = dishId
    }

    public static let notThis = Refinement(.notThis)
    public static let moreLike = Refinement(.moreLike)
    public static let lighter = Refinement(.lighter)
    public static let cheaper = Refinement(.cheaper)
    public static let lessSpicy = Refinement(.lessSpicy)
    public static let warmer = Refinement(.warmer)
}

public enum RefineResult: Sendable {
    case refined(Session)
    /// No remaining dish is strictly better on that attribute. The session
    /// is unchanged; `closest` is the dish that comes nearest, built like
    /// every other pick (ask, notices, reason, contrast with the refined
    /// dish). It is a dish the session may show (inside the current strict
    /// rule), never the refined dish, the one leading now or a held-back
    /// course, so on a recommendation `choosing` accepts it. Nil when no
    /// such dish is left, or when the refinement names a dish that is
    /// unknown or not approved.
    case noStrictImprovement(closest: DishPick?)
}

/// One user action. A session is its context plus these, in order.
public enum SessionAction: Sendable, Hashable, Codable {
    case answer(Answer)
    case refine(Refinement)
    case recommendNow
    /// The diner tapped a dish to lead (spec section 5, "Choose").
    case choose(dishId: String)
}

public enum SessionError: Error, Sendable, Equatable {
    case missingEngine
    case actionDoesNotApply(index: Int)
}

/// One guided or instant session. A value: every call returns a new
/// session and leaves this one as it was. Encodes as its context and
/// action log; decoding replays the log against the engine.
public struct Session: Sendable {
    let base: SessionBase
    public let actions: [SessionAction]
    let state: SessionState

    public var nextStep: Step { state.step }
    public var context: SessionContext { base.context }
    public var mode: SessionMode { state.mode }
    public var questionsAnswered: Int { state.asked.count }

    /// The session after `answer`. An answer to anything but the question
    /// being asked returns the session unchanged.
    public func answering(_ answer: Answer) -> Session {
        guard let s = state.answering(answer, base) else { return self }
        return Session(base: base, actions: actions + [.answer(answer)], state: s)
    }

    /// The session before the last action, or nil at the start.
    public func undoing() -> Session? {
        guard !actions.isEmpty else { return nil }
        return try? Session.replay(base, Array(actions.dropLast()))
    }

    public func refining(_ op: Refinement) -> RefineResult {
        switch state.refining(op, base) {
        case let .success(s):
            return .refined(Session(base: base, actions: actions + [.refine(op)], state: s))
        case let .failure(f):
            return .noStrictImprovement(closest: f.closest)
        }
    }

    /// Stops asking and recommends. With no answers yet this is instant
    /// mode; otherwise it skips the remaining questions.
    public func recommendNow() -> Session {
        guard let s = state.recommendingNow(base) else { return self }
        return Session(base: base, actions: actions + [.recommendNow], state: s)
    }

    /// The session with `dishId` leading (spec section 5, "Choose"): an
    /// alternative on screen swaps places with the primary; any other dish
    /// the session may show leads with alternatives picked around it. Nil
    /// when no recommendation is showing, for the primary itself, for an
    /// unknown dish, and for a dish the session may not show: outside the
    /// restrictions, removed by "not this" or "more like this", or outside
    /// a directional refinement's strict rule.
    public func choosing(_ dishId: String) -> Session? {
        guard let s = state.choosing(dishId, base) else { return nil }
        return Session(base: base, actions: actions + [.choose(dishId: dishId)], state: s)
    }

    static func replay(_ base: SessionBase, _ actions: [SessionAction]) throws -> Session {
        var s = SessionState.start(base)
        for (n, a) in actions.enumerated() {
            let next: SessionState?
            switch a {
            case let .answer(x): next = s.answering(x, base)
            case let .refine(r):
                if case let .success(v) = s.refining(r, base) { next = v } else { next = nil }
            case .recommendNow: next = s.recommendingNow(base)
            case let .choose(id): next = s.choosing(id, base)
            }
            guard let ok = next else { throw SessionError.actionDoesNotApply(index: n) }
            s = ok
        }
        return Session(base: base, actions: actions, state: s)
    }
}

extension Session: Codable {
    enum CodingKeys: String, CodingKey { case context, actions }

    public init(from decoder: Decoder) throws {
        guard let engine = decoder.userInfo[Engine.userInfoKey] as? Engine else {
            throw SessionError.missingEngine
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let context = try c.decode(SessionContext.self, forKey: .context)
        let actions = try c.decode([SessionAction].self, forKey: .actions)
        self = try Session.replay(SessionBase(context, core: engine.core), actions)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(base.context, forKey: .context)
        try c.encode(actions, forKey: .actions)
    }
}

/// What a session works out once from its context.
final class SessionBase: Sendable {
    let core: CatalogueIndex
    let context: SessionContext
    let filter: HardFilter
    let prior: PriorModel
    let allowed: [Bool]

    init(_ context: SessionContext, core: CatalogueIndex) {
        self.core = core
        self.context = context
        let f = HardFilter(context.restrictions, core: core)
        filter = f
        prior = PriorModel(context: context, core: core)
        allowed = core.dishes.indices.map { f.allows($0, core) }
    }
}

/// One answered question, kept for the update record and the reasons.
struct AnswerRecord: Sendable {
    let question: Int
    /// Index into the question's `options`.
    let chosen: Int
    let axis: String
    /// P(chosen | d) per dish.
    let row: [Double]
    /// Σ_d p_prev(d) · P(chosen | d).
    let predictive: Double
    /// m(d) of the chosen answer; nil for answers that are never cited
    /// (either, not sure, surprise me).
    let match: [Double]?
    let phrase: String?
}

/// The latest directional refinement: only dishes strictly better on the
/// attribute remain.
struct StrictBetter: Sendable {
    let attribute: String
    let reference: Int
    let lower: Bool

    func passes(_ x: Int) -> Bool { lower ? x < reference : x > reference }
}

struct InstantPick: Sendable {
    let dish: Int
    /// Dishes the instant-mode rules keep off screen.
    let blocked: Set<Int>
}

struct SessionState: Sendable {
    var logw: [Double]
    var excluded: [Bool]
    var asked: [AnswerRecord] = []
    var spentAxes: Set<String> = []
    var indifferent: Set<String> = []
    var strict: StrictBetter?
    var mode: SessionMode = .guided
    var finished = false
    var instant: InstantPick?
    var reasonOverride: String?
    /// The dishes on screen after a choose act; nil shows the engine's own
    /// pick. A refinement starts a new pick, so it clears this.
    var layout: Recommender.Layout?
    var pending: QuestionPlan?
    var step: Step = .noDishes(NoDishes(disclosures: [], notices: []))

    static func start(_ base: SessionBase) -> SessionState {
        let lp = base.prior.logPrior
        var s = SessionState(
            logw: base.core.dishes.indices.map { base.allowed[$0] ? lp[$0] : -.infinity },
            excluded: Array(repeating: false, count: base.core.dishes.count))
        s.advance(base)
        return s
    }

    func candidates(_ base: SessionBase) -> [Int] {
        var out: [Int] = []
        for i in logw.indices where logw[i].isFinite && !excluded[i] {
            if let st = strict, !st.passes(base.core.attr(i, st.attribute)) { continue }
            out.append(i)
        }
        return out
    }

    func posterior(_ base: SessionBase) -> Posterior {
        Posterior(logw: logw, candidates: candidates(base))
    }

    /// The step after the last action.
    mutating func advance(_ base: SessionBase) {
        let core = base.core
        let c = core.config
        pending = nil
        let post = posterior(base)
        let none = Step.noDishes(NoDishes(disclosures: base.filter.disclosures, notices: base.filter.missNotices))
        // Only held-back dishes left counts as empty: the engine never leads with one.
        if !post.indices.contains(where: { !core.isHeld[$0] }) {
            step = none
            return
        }
        if !finished && post.indices.count > 1 && asked.count < c.questionCap {
            // A plan that splits nothing is dropped, so with none left the
            // engine recommends, even before `minQuestions`.
            let plans = Planner.candidates(self, post, core: core, previousOpener: base.context.previousOpener)
            var rng = SplitMix64(seed: SplitMix64.derive(base.context.seed, UInt64(100 + asked.count)))
            if let topScore = plans.map(\.score).max(),
               asked.count < c.minQuestions || !shouldStop(post, topScore: topScore, core: core),
               let next = Planner.choose(plans, rng: &rng, tieBand: c.tieBand) {
                pending = next
                let q = core.questions[next.question]
                step = .ask(AskedQuestion(question: q.question, options: next.options.map { q.question.options[$0] },
                                          number: asked.count + 1))
                return
            }
        }
        step = recommendation(post, base).map(Step.recommend) ?? none
    }

    /// The stop rules (spec section 3, "Stop"), on the showable ranking.
    /// `topScore` is the best plan's score, whichever plan the RNG would ask.
    func shouldStop(_ post: Posterior, topScore: Double, core: CatalogueIndex) -> Bool {
        let c = core.config
        if topScore < c.stopMinScore { return true }
        let r = Recommender.showable(post, core: core)
        guard let top = r.first else { return true }
        let p1 = post.p[top]
        let p2 = r.count > 1 ? post.p[r[1]] : 0
        if p1 >= c.stopTopMass && (p2 == 0 || p1 / p2 >= c.stopTopRatio) { return true }
        return Recommender.diverseMass(post, first: top, admitted: core.admitted(asked), core: core) >= c.stopDiverseMass
    }

    /// Nil when no dish that is not held back is left to lead with.
    func recommendation(_ post: Posterior, _ base: SessionBase) -> Recommendation? {
        let input = recommenderInput(post, base)
        return Recommender.layout(input).map { Recommender.build($0, input) }
    }

    func recommenderInput(_ post: Posterior, _ base: SessionBase) -> Recommender.Input {
        var shown = post
        var allowed: (Int) -> Bool = { _ in true }
        var primary: Int?
        if let pick = instant {
            shown = Instant.tempered(post, base.core.config)
            let blocked = pick.blocked
            let idx = shown.indices
            allowed = { !blocked.contains(idx[$0]) }
            primary = idx.firstIndex(of: pick.dish)
        }
        return Recommender.Input(
            post: shown, base: base, answers: asked, indifferent: indifferent, mode: mode,
            allowed: allowed, primaryReason: reasonOverride, primaryPosition: primary)
    }

    /// A choose act (spec section 5, "Choose"). The posterior does not
    /// move; only the order on screen does.
    func choosing(_ dishId: String, _ base: SessionBase) -> SessionState? {
        guard case let .recommend(rec) = step, dishId != rec.primary.dish.id,
              let d = base.core.indexById[dishId] else { return nil }
        let input = recommenderInput(posterior(base), base)
        // Only a dish the session may show: inside the restrictions, not
        // excluded, inside the strict rule.
        guard let position = input.post.indices.firstIndex(of: d),
              let current = layout ?? Recommender.layout(input) else { return nil }
        var chosen: Recommender.Layout
        if let k = current.alternatives.firstIndex(of: d) {
            chosen = current
            chosen.alternatives[k] = current.primary
            chosen.primary = d
        } else {
            var forced = input
            forced.primaryPosition = position
            guard let l = Recommender.layout(forced) else { return nil }
            chosen = l
            chosen.own = current.own
        }
        var next = self
        next.layout = chosen
        next.step = .recommend(Recommender.build(chosen, input))
        return next
    }

    func answering(_ a: Answer, _ base: SessionBase) -> SessionState? {
        guard let plan = pending else { return nil }
        let core = base.core
        let q = core.questions[plan.question]
        guard q.id == a.questionId,
              let k = plan.options.firstIndex(where: { q.question.options[$0].id == a.optionId })
        else { return nil }
        let chosen = plan.options[k]
        let option = q.question.options[chosen]
        let row = plan.likelihood[k]
        let post = posterior(base)
        var predictive = 0.0
        for (j, i) in post.indices.enumerated() { predictive += post.p[j] * row[i] }
        var next = self
        let tau = core.config.tau
        for i in next.logw.indices where next.logw[i].isFinite {
            next.logw[i] += tau * DMath.log(row[i])
        }
        next.asked.append(AnswerRecord(
            question: plan.question, chosen: chosen, axis: q.axis, row: row, predictive: predictive,
            match: SessionState.answerMatch(q, chosen), phrase: option.reasonPhrase))
        next.spentAxes.insert(q.axis)
        if option.role == .notSure { next.indifferent.insert(q.axis) }
        next.advance(base)
        return next
    }

    /// m(d) of the chosen option: its own match, or 1 − m(yes) for "no".
    static func answerMatch(_ q: CompiledQuestion, _ chosen: Int) -> [Double]? {
        let opts = q.question.options
        switch opts[chosen].role {
        case .a, .b, .choice, .yes:
            return q.match[chosen].isEmpty ? nil : q.match[chosen]
        case .no:
            guard let y = opts.firstIndex(where: { $0.role == .yes }), !q.match[y].isEmpty else { return nil }
            return q.match[y].map { 1 - $0 }
        case .either, .notSure, .surprise:
            return nil
        }
    }

    func recommendingNow(_ base: SessionBase) -> SessionState? {
        guard case .ask = step else { return nil }
        var next = self
        next.finished = true
        if asked.isEmpty {
            next.mode = .instant
            next.instant = Instant.pick(posterior(base), base)
        }
        next.advance(base)
        return next
    }

    /// The dish a refinement is about: the named one, else the primary. Nil
    /// for a named dish that is unknown or not approved.
    func subject(_ op: Refinement, _ base: SessionBase) -> Int? {
        if let id = op.dishId {
            guard let i = base.core.indexById[id], base.core.dishes[i].isApproved else { return nil }
            return i
        }
        if case let .recommend(r) = step { return base.core.indexById[r.primary.dish.id] }
        let post = posterior(base)
        return post.ranked().first.map { post.indices[$0] }
    }

    func refining(_ op: Refinement, _ base: SessionBase) -> Result<SessionState, RefineFailure> {
        let core = base.core
        let c = core.config
        guard let star = subject(op, base) else { return .failure(RefineFailure(closest: nil)) }
        let name = core.dishes[star].name
        var next = self
        next.finished = true
        next.instant = nil
        next.layout = nil
        switch op.kind {
        case .notThis:
            next.excluded[star] = true
            for i in next.logw.indices where next.logw[i].isFinite {
                next.logw[i] -= c.notThisPenalty * core.similarity(i, star)
            }
            next.reasonOverride = nil
        case .moreLike:
            for i in next.logw.indices where next.logw[i].isFinite {
                let sim = core.similarity(i, star)
                next.logw[i] += c.moreLikeEta * sim
                if sim > c.moreLikeMaxSimilarity { next.excluded[i] = true }
            }
            next.excluded[star] = true
            next.reasonOverride = UnicodeText.filling(c.text.moreLike, "{dish}", with: name)
        case .lighter, .cheaper, .lessSpicy, .warmer:
            guard let axis = c.refineAxes[op.kind.rawValue] else { return .failure(RefineFailure(closest: nil)) }
            let ref = core.attr(star, axis.attribute)
            let rule = StrictBetter(attribute: axis.attribute, reference: ref, lower: axis.lower)
            next.strict = nil
            // The engine never leads with a held-back course, so one can
            // neither satisfy the refinement nor stand in for it.
            let others = next.candidates(base).filter { $0 != star && !core.isHeld[$0] }
            if !others.contains(where: { rule.passes(core.attr($0, axis.attribute)) }) {
                // The closest dish is offered for the diner to tap, so it
                // comes from what `choosing` accepts on this screen: inside
                // the current strict rule, neither the refined dish nor the
                // one leading now.
                var lead: Int?
                if case let .recommend(r) = step { lead = core.indexById[r.primary.dish.id] }
                let shown = recommenderInput(posterior(base), base).post.indices
                var pool = shown.filter { $0 != star && $0 != lead && !core.isHeld[$0] }
                let post = Posterior(logw: logw, candidates: pool)
                pool.sort { a, b in
                    let da = abs(core.attr(a, axis.attribute) - ref)
                    let db = abs(core.attr(b, axis.attribute) - ref)
                    if da != db { return da < db }
                    let pa = post.p[post.indices.firstIndex(of: a)!]
                    let pb = post.p[post.indices.firstIndex(of: b)!]
                    return pa != pb ? pa > pb : a < b
                }
                let input = Recommender.Input(
                    post: post, base: base, answers: asked, indifferent: indifferent, mode: mode,
                    allowed: { _ in true }, primaryReason: nil, primaryPosition: nil)
                return .failure(RefineFailure(closest: pool.first.map {
                    Recommender.pick($0, input, contrastTo: star, wildcard: false, reasonOverride: nil)
                }))
            }
            let eps = c.refineEpsilon
            for i in next.logw.indices where next.logw[i].isFinite {
                let x = core.attr(i, axis.attribute)
                let diff = Double(axis.lower ? ref - x : x - ref)
                let m = DMath.sigmoid(c.refineSlope * diff)
                let yes = eps + (1 - 2 * eps) * m
                let ns = c.nu * (1 + c.beta * 4 * m * (1 - m))
                next.logw[i] += DMath.log(yes / (1 + ns))
                if !rule.passes(x) { next.logw[i] += DMath.log(c.refineWorseFactor) }
            }
            next.strict = rule
            let words = c.text.contrast[axis.attribute] ?? []
            let word = words.count == 2 ? words[axis.lower ? 0 : 1] : ""
            next.reasonOverride = UnicodeText.filling(UnicodeText.filling(c.text.refined, "{word}", with: word),
                                                      "{dish}", with: name)
        }
        next.advance(base)
        return .success(next)
    }
}

struct RefineFailure: Error {
    let closest: DishPick?
}
